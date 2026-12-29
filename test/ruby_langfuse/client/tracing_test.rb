# frozen_string_literal: true

require "test_helper"

class TracingTest < Test::Unit::TestCase
  include ClientHelper

  def test_nests_observations
    client = new_client
    result = client.observe("outer", as_type: :agent) do |outer|
      client.observe("inner") { |inner| assert_equal outer.trace_id, inner.trace_id }
      :result
    end

    spans = spans(client)
    assert_equal :result, result
    assert_equal spans["outer"].span_id, spans["inner"].parent_span_id
    assert_equal "agent", spans["outer"].attributes["langfuse.observation.type"]
    assert_true spans["outer"].attributes["langfuse.internal.is_app_root"]
    assert_nil spans["inner"].attributes["langfuse.internal.is_app_root"]
  end

  def test_sets_the_fields_of_a_generation
    client = new_client
    client.observe("call", as_type: :generation, model: "m", input: [{ role: "user", content: "Hi" }]) do |generation|
      generation.update(output: "Hello", usage_details: { input: 1, output: 2 }, model_parameters: { temperature: 0 },
                        completion_start_time: Time.utc(2026), level: :warning)
    end

    expected = {
      "langfuse.observation.type" => "generation",
      "langfuse.observation.model.name" => "m",
      "langfuse.observation.input" => '[{"role":"user","content":"Hi"}]',
      "langfuse.observation.output" => "Hello",
      "langfuse.observation.usage_details" => '{"input":1,"output":2}',
      "langfuse.observation.model.parameters" => '{"temperature":0}',
      "langfuse.observation.completion_start_time" => "2026-01-01T00:00:00.000000Z",
      "langfuse.observation.level" => "WARNING",
      "langfuse.internal.is_app_root" => true
    }
    assert_equal expected, spans(client)["call"].attributes
  end

  def test_merges_metadata
    client = new_client
    client.observe("a", metadata: { x: 1, y: 1 }) { |a| a.update(metadata: { y: "2" }).update(output: 1) }
    assert_equal '{"x":1,"y":"2"}', spans(client)["a"].attributes["langfuse.observation.metadata"]
  end

  def test_records_exceptions_and_raises_them
    client = new_client
    assert_raise(KeyError) { client.observe("a") { raise KeyError, "missing" } }

    span = spans(client)["a"]
    assert_equal "ERROR", span.attributes["langfuse.observation.level"]
    assert_equal "KeyError: missing", span.attributes["langfuse.observation.status_message"]
    assert_equal OpenTelemetry::Trace::Status::ERROR, span.status.code
    assert_equal ["exception"], span.events.map(&:name)
  end

  def test_starts_and_ends_by_hand
    client = new_client
    parent = client.start_observation("parent", start_time: Time.at(10))
    parent.start_observation("child").end
    parent.end(end_time: Time.at(12)).end

    spans = spans(client)
    assert_equal spans["parent"].span_id, spans["child"].parent_span_id
    assert_equal 2_000_000_000, spans["parent"].end_timestamp - spans["parent"].start_timestamp
    assert_nil client.current_trace_id
  end

  def test_uses_a_given_trace
    client = new_client
    trace_id = client.create_trace_id(seed: "order-1")
    assert_equal trace_id, client.create_trace_id(seed: "order-1")

    client.observe("root", trace_id:) { assert_equal trace_id, client.current_trace_id }
    client.observe("child", trace_id:, parent_observation_id: "00000000000000ab") { nil }

    spans = spans(client)
    assert_equal trace_id, spans["root"].hex_trace_id
    assert_true spans["root"].attributes["langfuse.internal.as_root"]
    assert_equal "00000000000000ab", spans["child"].hex_parent_span_id
    assert_nil spans["child"].attributes["langfuse.internal.as_root"]
  end

  def test_rejects_wrong_arguments
    client = new_client
    assert_raise(ArgumentError) { client.start_observation("a", as_type: :llm) }
    assert_raise(ArgumentError) { client.start_observation("a", level: "FATAL") }
    assert_raise(ArgumentError) { client.start_observation("a", trace_id: "1") }
    assert_raise(ArgumentError) { client.start_observation("a", parent_observation_id: "00000000000000ab") }
  end

  def test_propagates_attributes
    client = new_client(environment: "production", release: "v1")
    client.observe("before") do
      client.propagate_attributes(user_id: 7, tags: %w[a], metadata: { plan: "pro", seats: 3 }) do
        client.propagate_attributes(session_id: "s", tags: %w[b], environment: "staging") { client.create_event("in") }
      end
      client.create_event("after")
    end

    spans = spans(client)
    assert_equal({ "langfuse.observation.type" => "event", "user.id" => "7", "session.id" => "s",
                   "langfuse.trace.tags" => %w[a b], "langfuse.trace.metadata.plan" => "pro",
                   "langfuse.trace.metadata.seats" => 3, "langfuse.environment" => "staging",
                   "langfuse.release" => "v1" }, spans["in"].attributes)
    assert_equal "7", spans["before"].attributes["user.id"]
    assert_nil spans["after"].attributes["user.id"]
    assert_equal "production", spans["after"].attributes["langfuse.environment"]
  end

  def test_drops_propagated_values_that_langfuse_does_not_accept
    client = new_client
    client.propagate_attributes(user_id: "u" * 201, environment: "Production", session_id: "s") do
      client.create_event("a")
    end

    attributes = spans(client)["a"].attributes
    assert_equal [nil, nil, "s"], attributes.values_at("user.id", "langfuse.environment", "session.id")
    assert_include @log.string, "user.id was dropped"
  end

  def test_masks
    client = new_client(mask: ->(value) { value == "boom" ? raise : value.to_s.gsub(/\d/, "*") })
    client.create_event("a", input: "card 42", output: "boom")

    attributes = spans(client)["a"].attributes
    assert_equal "card **", attributes["langfuse.observation.input"]
    assert_equal RubyLangfuse::Attributes::MASK_FAILED, attributes["langfuse.observation.output"]
  end

  def test_samples
    client = new_client(sample_rate: 0)
    client.observe("a") do |a|
      a.score(name: "s", value: 1)
      client.create_event("b")
    end
    assert_empty spans(client)
  end

  def test_does_nothing_without_keys
    client = new_client(public_key: nil)
    assert_equal 1, client.observe("a", input: 1) { |a| a.update(output: 2) && 1 }
    assert_nil client.create_score(name: "s", value: 1, trace_id: "t")
    assert_true client.flush
    assert_empty @exporter.finished_spans
    assert_include @log.string, "Tracing is off"
  end

  def test_sends_the_llm_spans_of_a_shared_provider
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    client = new_client(tracer_provider: provider)
    other = provider.tracer("other")
    other.in_span("request") do
      client.observe("mine") { other.in_span("chat", attributes: { "gen_ai.system" => "x" }) { nil } }
    end

    spans = spans(client)
    assert_equal %w[chat mine], spans.keys.sort
    assert_true spans["mine"].attributes["langfuse.internal.is_app_root"]
    assert_nil spans["chat"].attributes["langfuse.internal.is_app_root"]
  end

  def test_a_filter_that_fails_does_not_break_the_application
    client = new_client(should_export_span: ->(_) { raise "no" })
    client.create_event("a")
    assert_empty spans(client)
    assert_include @log.string, "should_export_span failed"
  end

  def test_exports_to_langfuse
    request = nil
    stub_request(:post, "#{BASE_URL}/api/public/otel/v1/traces").to_return do |received|
      request = received
      { status: 200 }
    end
    client = new_client(span_exporter: nil)
    client.create_event("a", input: "hi")
    assert_true client.flush

    assert_equal ["Basic #{["pk:sk"].pack("m0")}", "4", "ruby"],
                 request.headers.values_at("Authorization", "X-Langfuse-Ingestion-Version", "X-Langfuse-Sdk-Name")
    message = Opentelemetry::Proto::Collector::Trace::V1::ExportTraceServiceRequest.decode(Zlib.gunzip(request.body))
    scope = message.resource_spans.first.scope_spans.first
    assert_equal %w[langfuse-sdk a], [scope.scope.name, scope.spans.first.name]
  end

  def test_names_the_service
    client = new_client(service_name: "shop")
    client.create_event("a")
    assert_equal({ "service.name" => "shop" }, spans(client)["a"].resource.attribute_enumerator.to_h)

    client = new_client
    client.create_event("b")
    assert_empty spans(client)["b"].resource.attribute_enumerator.to_h
  end

  def test_does_nothing_after_shutdown_on_a_shared_provider
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    old_log = StringIO.new
    filtered = []
    old_filter = lambda do |span|
      filtered << span.name
      true
    end
    new_client(tracer_provider: provider, logger: Logger.new(old_log), should_export_span: old_filter,
               span_exporter: OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new).shutdown
    client = new_client(tracer_provider: provider)

    names = Array.new(2100) { |i| "span#{i}" }
    names.each_slice(500) do |slice|
      slice.each { |name| client.create_event(name) }
      client.flush
    end

    assert_equal names, @exporter.finished_spans.map(&:name)
    assert_empty filtered
    assert_empty old_log.string
  end
end
