# frozen_string_literal: true

require "test_helper"

# What is added to the spans, as Langfuse does not read it where OpenTelemetry has it.
class EnrichingTest < Test::Unit::TestCase
  include ClientHelper

  METADATA = "langfuse.observation.metadata"
  STATUS_MESSAGE = "langfuse.observation.status_message"

  def test_the_type_and_stacktrace_of_an_exception_are_metadata
    client = new_client

    assert_raise(RuntimeError) do
      client.observe("work") do
        raise ArgumentError, "the root"
      rescue ArgumentError
        raise "it failed"
      end
    end

    attributes = spans(client).fetch("work").attributes
    assert_equal("RuntimeError", attributes["#{METADATA}.exception_type"])
    assert_match(/it failed/, attributes["#{METADATA}.exception_stacktrace"])
    assert_match(/the root/, attributes["#{METADATA}.exception_stacktrace"])
    assert_equal("RuntimeError: it failed", attributes[STATUS_MESSAGE])
  end

  def test_a_span_that_was_enriched_can_be_encoded_for_langfuse
    stub_request(:post, "#{BASE_URL}/api/public/otel/v1/traces")
    client = new_client(span_exporter: nil)

    assert_raise(RuntimeError) { client.observe("work") { raise "it failed" } }

    assert_true client.flush
    assert_requested :post, "#{BASE_URL}/api/public/otel/v1/traces"
  end

  def test_an_exporter_that_is_not_one_is_refused
    assert_raise(ArgumentError) { new_client(span_exporter: Object.new) }
  end

  def test_the_error_type_of_a_failed_span_is_its_status_message
    client = new_client
    span = client.tracer_provider.tracer("llm").start_span("chat", attributes: { "gen_ai.operation.name" => "chat",
                                                                                 "error.type" => "RateLimitError" })
    span.status = OpenTelemetry::Trace::Status.error

    span.finish

    assert_equal("RateLimitError", spans(client).fetch("chat").attributes[STATUS_MESSAGE])
  end

  def test_the_time_to_the_first_chunk_is_the_completion_start_time
    client = new_client
    span = client.tracer_provider.tracer("llm").start_span(
      "chat", start_timestamp: Time.utc(2026, 1, 2, 3, 4, 5),
              attributes: { "gen_ai.response.time_to_first_chunk" => 1.25 }
    )

    span.finish

    assert_equal("2026-01-02T03:04:06.250000Z",
                 spans(client).fetch("chat").attributes["langfuse.observation.completion_start_time"])
  end

  def test_a_span_that_cannot_be_enriched_is_sent_as_it_is
    client = new_client
    client.tracer_provider.tracer("llm").start_span(
      "chat", attributes: { "gen_ai.response.time_to_first_chunk" => Float::NAN }
    ).finish

    assert_nil(spans(client).fetch("chat").attributes["langfuse.observation.completion_start_time"])
    assert_match(/"chat"/, @log.string)
  end

  def test_the_stacktrace_goes_through_the_mask
    client = new_client(mask: ->(value) { value.gsub("hunter2", "***") })

    assert_raise(RuntimeError) { client.observe("work") { raise "wrong password hunter2" } }

    stacktrace = spans(client).fetch("work").attributes["#{METADATA}.exception_stacktrace"]
    assert_match(/wrong password \*\*\*/, stacktrace)
    refute_match(/hunter2/, stacktrace)
  end

  def test_what_the_span_has_already_wins
    client = new_client

    assert_raise(RuntimeError) do
      client.observe("work") do |observation|
        observation.span.set_attribute("#{METADATA}.exception_type", "Mine")
        raise "it failed"
      end
    end

    assert_equal("Mine", spans(client).fetch("work").attributes["#{METADATA}.exception_type"])
  end

  def test_the_other_exporters_of_a_provider_see_the_span_unchanged
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    other = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
    provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(other))
    client = new_client(tracer_provider: provider)

    assert_raise(RuntimeError) { client.observe("work") { raise "it failed" } }

    assert_include(spans(client).fetch("work").attributes.keys, "#{METADATA}.exception_type")
    assert_not_include(other.finished_spans.first.attributes.keys, "#{METADATA}.exception_type")
  end
end
