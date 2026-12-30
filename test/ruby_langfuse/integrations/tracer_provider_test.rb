# frozen_string_literal: true

require "test_helper"

class TracerProviderTest < Test::Unit::TestCase
  include ClientHelper

  def test_tracer_provider_is_the_one_of_the_config
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    client = new_client(tracer_provider: provider)

    assert_same(provider, client.tracer_provider)
  end

  def test_tracer_provider_is_the_own_one_of_the_client_without_one_in_the_config
    client = new_client

    client.tracer_provider.tracer("llm").start_span("chat", attributes: { "gen_ai.operation.name" => "chat" }).finish

    assert_equal(["chat"], spans(client).keys)
  end

  # As the ones of code execution, which have no gen_ai.* attribute.
  def test_every_span_of_ruby_llm_is_sent
    client = new_client

    client.tracer_provider.tracer("ruby_llm").start_span("execute ruby",
                                                         attributes: { "ruby_llm.code_execution.language" => "ruby" })
          .finish
    client.tracer_provider.tracer("other").start_span("query").finish

    assert_equal(["execute ruby"], spans(client).keys)
  end

  def test_tracer_provider_records_nothing_when_tracing_is_off
    client = new_client(tracing_enabled: false)

    span = client.tracer_provider.tracer("llm").start_span("chat")

    refute_predicate(span, :recording?)
  end

  def test_shared_client_gives_its_tracer_provider
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    RubyLangfuse.configure do |config|
      config.public_key = "pk"
      config.secret_key = "sk"
      config.tracer_provider = provider
      config.span_exporter = @exporter
    end

    assert_same(provider, RubyLangfuse.tracer_provider)
  ensure
    RubyLangfuse.shutdown
  end
end
