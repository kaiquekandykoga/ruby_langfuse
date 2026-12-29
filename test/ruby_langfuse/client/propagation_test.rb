# frozen_string_literal: true

require "test_helper"

class PropagationTest < Test::Unit::TestCase
  include ClientHelper

  def test_spans_get_the_attributes_of_the_baggage
    client = new_client

    with_baggage("langfuse_user_id" => "u1", "langfuse_session_id" => "s1", "langfuse_version" => "v1",
                 "langfuse_trace_name" => "chat", "langfuse_environment" => "staging",
                 "langfuse_prompt_name" => "greet", "langfuse_prompt_version" => "3",
                 "langfuse_metadata_plan" => "pro") do
      client.observe("work") { :done }
    end

    assert_equal({ "user.id" => "u1", "session.id" => "s1", "langfuse.version" => "v1",
                   "langfuse.trace.name" => "chat", "langfuse.environment" => "staging",
                   "langfuse.observation.prompt.name" => "greet", "langfuse.observation.prompt.version" => 3,
                   "langfuse.trace.metadata.plan" => "pro" },
                 propagated(spans(client).fetch("work")))
  end

  def test_invalid_baggage_is_ignored
    client = new_client

    with_baggage("langfuse_user_id" => "u" * 201, "langfuse_session_id" => "\xff".b, "langfuse_version" => "",
                 "langfuse_trace_name" => nil, "langfuse_environment" => "Not Valid",
                 "langfuse_prompt_version" => "1.5", "langfuse_metadata_" => "x", "langfuse_metadata_big" => "m" * 201,
                 "langfuse_unknown" => "x", "langfuse_trace_id" => "0" * 32, "other" => "x", nil => nil) do
      client.observe("work") { :done }
    end

    assert_equal({}, propagated(spans(client).fetch("work")))
  end

  def test_tags_of_the_baggage_are_split
    client = new_client

    with_baggage("langfuse_tags" => ",a,,b,#{"t" * 201},") { client.observe("work") { :done } }

    assert_equal(%w[a b], spans(client).fetch("work").attributes["langfuse.trace.tags"])
  end

  def test_attributes_of_this_process_and_of_the_span_win_over_the_baggage
    client = new_client(environment: "production")

    with_baggage("langfuse_environment" => "staging", "langfuse_user_id" => "remote", "langfuse_version" => "remote",
                 "langfuse_session_id" => "remote") do
      client.propagate_attributes(user_id: "local") { client.observe("work", version: "own") { :done } }
    end

    attributes = spans(client).fetch("work").attributes
    assert_equal(%w[staging local own remote],
                 attributes.values_at("langfuse.environment", "user.id", "langfuse.version", "session.id"))
  end

  def test_inner_tags_are_added_to_the_ones_of_the_baggage
    client = new_client

    with_baggage("langfuse_tags" => "a,b") do
      client.observe("outer") do
        client.propagate_attributes(tags: %w[b c]) { client.observe("inner") { :done } }
      end
    end

    sent = spans(client)
    assert_equal(%w[a b c], sent.fetch("inner").attributes["langfuse.trace.tags"])
    assert_equal(%w[a b c], sent.fetch("outer").attributes["langfuse.trace.tags"])
  end

  def test_a_trace_claimed_by_an_upstream_service_has_no_app_root_here
    client = new_client
    trace_id = client.create_trace_id

    with_baggage("langfuse_trace_id" => trace_id) do
      client.observe("claimed", trace_id:) { client.observe("child") { :done } }
      client.observe("other", trace_id: client.create_trace_id) { :done }
    end

    sent = spans(client)
    assert_nil(sent.fetch("claimed").attributes["langfuse.internal.is_app_root"])
    assert_nil(sent.fetch("child").attributes["langfuse.internal.is_app_root"])
    assert_true(sent.fetch("other").attributes["langfuse.internal.is_app_root"])
  end

  def test_as_baggage_puts_the_attributes_in_the_baggage_during_the_block
    client = new_client
    headers = {}

    with_baggage("other" => "kept", "langfuse_tags" => "upstream") do
      client.propagate_attributes(as_baggage: true, user_id: "u1", session_id: "s1", version: "v1", trace_name: "chat",
                                  environment: "staging", tags: %w[a b], metadata: { plan: "pro", seats: 3 }) do
        OpenTelemetry::Baggage::Propagation::TextMapPropagator.new.inject(headers)
      end

      assert_equal({ "other" => "kept", "langfuse_tags" => "upstream" }, OpenTelemetry::Baggage.values)
    end

    assert_equal({ "other" => "kept", "langfuse_user_id" => "u1", "langfuse_session_id" => "s1",
                   "langfuse_version" => "v1", "langfuse_trace_name" => "chat",
                   "langfuse_environment" => "staging", "langfuse_tags" => "upstream,a,b",
                   "langfuse_metadata_plan" => "pro", "langfuse_metadata_seats" => "3" },
                 decode(headers.fetch("baggage")))
  end

  def test_attributes_are_not_in_the_baggage_by_default
    client = new_client

    client.propagate_attributes(user_id: "u1") do
      assert_equal({}, OpenTelemetry::Baggage.values)
    end
  end

  def test_propagation_headers_describe_the_current_observation_and_attributes
    client = new_client

    with_baggage("other" => "kept") do
      client.observe("work") do |observation|
        client.propagate_attributes(user_id: "u1") do
          headers = client.propagation_headers

          assert_equal(%w[baggage traceparent], headers.keys.sort)
          assert_equal("00-#{observation.trace_id}-#{observation.id}-01", headers.fetch("traceparent"))
          assert_equal({ "other" => "kept", "langfuse_user_id" => "u1", "langfuse_trace_id" => observation.trace_id },
                       decode(headers.fetch("baggage")))
        end
      end
      assert_equal({ "other" => "kept" }, OpenTelemetry::Baggage.values)
    end
  end

  def test_propagation_headers_without_anything_to_send
    assert_equal({}, new_client.propagation_headers)
  end

  def test_continue_trace_joins_the_trace_of_the_caller
    caller_client = new_client
    callee_client = new_client
    headers = nil
    metadata = { city: "S\u00E3o Paulo, a=b; 100%" }

    caller_client.observe("caller") do
      caller_client.propagate_attributes(user_id: "u1", tags: %w[a b], metadata:) do
        headers = caller_client.propagation_headers
      end
    end
    result = Thread.new do
      callee_client.continue_trace(headers) { callee_client.observe("callee") { :done } }
    end.value

    assert_equal(:done, result)
    callee_client.flush
    sent = spans(caller_client)
    caller_span = sent.fetch("caller")
    callee_span = sent.fetch("callee")
    assert_equal(caller_span.trace_id, callee_span.trace_id)
    assert_equal(caller_span.span_id, callee_span.parent_span_id)
    assert_equal("u1", callee_span.attributes["user.id"])
    assert_equal(%w[a b], callee_span.attributes["langfuse.trace.tags"])
    assert_equal(metadata[:city], callee_span.attributes["langfuse.trace.metadata.city"])
    assert_true(caller_span.attributes["langfuse.internal.is_app_root"])
    assert_nil(callee_span.attributes["langfuse.internal.is_app_root"])
  end

  def test_continue_trace_reads_names_of_any_case_and_a_rack_env
    client = new_client
    trace_id = client.create_trace_id
    traceparent = "00-#{trace_id}-#{"a" * 16}-01"
    # As the headers of ActionDispatch, which are Enumerable and have no each_pair.
    enumerable = Class.new do
      include Enumerable

      def initialize(env) = @env = env
      def each(&) = @env.each(&)
    end

    [{ "TraceParent" => traceparent, "Baggage" => "langfuse_user_id=u1" },
     { traceparent:, baggage: "langfuse_user_id=u1" },
     { "HTTP_TRACEPARENT" => traceparent.b, "HTTP_BAGGAGE" => "langfuse_user_id=u1".b, "rack.input" => StringIO.new },
     enumerable.new({ "HTTP_TRACEPARENT" => traceparent, "HTTP_BAGGAGE" => "langfuse_user_id=u1" })].each do |headers|
      client.continue_trace(headers) do
        assert_equal(trace_id, client.current_trace_id, headers.inspect)
        assert_equal("u1", OpenTelemetry::Baggage.value("langfuse_user_id"), headers.inspect)
      end
    end
  end

  def test_continue_trace_just_runs_the_block_without_valid_headers
    client = new_client
    traceparent = "00-#{client.create_trace_id}-#{"a" * 16}-01"

    [nil, {}, "garbage", { "traceparent" => "garbage", "baggage" => "garbage" }, { "traceparent" => "\xff".b },
     { "traceparent" => 1, "baggage" => ["a"] }, { "baggage" => "%,;,=,a" },
     { "baggage" => "langfuse_user_id=%FF,;x" }].each do |headers|
      assert_equal(:done, client.continue_trace(headers) { client.observe("work") { :done } }, headers.inspect)
    end
    client.observe("outer") do |outer|
      client.continue_trace({ "traceparent" => "garbage" }) do
        assert_equal(outer.id, client.current_observation_id)
      end
      client.continue_trace({ "traceparent" => traceparent }) do
        assert_not_equal(outer.trace_id, client.current_trace_id)
      end
    end

    assert_nil(spans(client).fetch("work").attributes["user.id"])
  end

  def test_propagation_with_tracing_disabled
    client = new_client(tracing_enabled: false)
    traceparent = "00-#{client.create_trace_id}-#{"a" * 16}-01"

    assert_equal({}, client.propagation_headers)
    client.continue_trace({ "traceparent" => traceparent, "baggage" => "langfuse_user_id=u1" }) do
      client.observe("work") do
        client.propagate_attributes(as_baggage: true, session_id: "s1") do
          assert_equal(traceparent, client.propagation_headers.fetch("traceparent"))
        end
      end
    end
    assert_equal({}, spans(client))
  end

  def test_the_shared_client_has_the_methods
    assert_respond_to(RubyLangfuse, :propagation_headers)
    assert_respond_to(RubyLangfuse, :continue_trace)
  end

  def test_no_claim_for_a_span_that_is_filtered_out
    client = new_client(should_export_span: ->(span) { span.name != "skipped" })

    client.observe("skipped") { assert_no_claim(client) }
  end

  def test_no_claim_for_an_unsampled_span
    client = new_client(sample_rate: 0.0)

    client.observe("work") { assert_no_claim(client) }
  end

  def test_no_claim_for_a_remote_span_without_one
    client = new_client
    traceparent = "00-#{client.create_trace_id}-#{"a" * 16}-01"

    client.continue_trace({ "traceparent" => traceparent }) { assert_no_claim(client) }
  end

  def test_no_claim_with_tracing_disabled
    client = new_client(tracing_enabled: false)
    traceparent = "00-#{client.create_trace_id}-#{"a" * 16}-01"

    client.continue_trace({ "traceparent" => traceparent }) do
      client.observe("work") { assert_no_claim(client) }
    end
  end

  def test_a_claim_for_the_current_trace_is_passed_on
    client = new_client(tracing_enabled: false)
    trace_id = client.create_trace_id
    headers = { "traceparent" => "00-#{trace_id}-#{"a" * 16}-01", "baggage" => "langfuse_trace_id=#{trace_id}" }

    client.continue_trace(headers) do
      assert_equal(trace_id, decode(client.propagation_headers.fetch("baggage"))["langfuse_trace_id"])
    end
  end

  def test_continue_trace_reads_the_plus_of_python_as_a_space
    client = new_client

    client.continue_trace({ "baggage" => "langfuse_trace_name=my+trace%2B1" }) do
      client.observe("work") { :done }
    end

    assert_equal("my trace+1", spans(client).fetch("work").attributes["langfuse.trace.name"])
  end

  private

  def assert_no_claim(client)
    headers = client.propagation_headers
    assert_include(headers.keys, "traceparent")
    assert_not_include(headers["baggage"].to_s, "langfuse_trace_id")
  end

  def decode(header)
    header.split(",").to_h { |entry| entry.split("=").map { |part| URI.decode_uri_component(part) } }
  end

  def with_baggage(entries, &)
    context = OpenTelemetry::Baggage.build { |builder| entries.each { |key, value| builder.set_value(key, value) } }
    OpenTelemetry::Context.with_current(context, &)
  end

  # @return [Hash] the attributes of the span that did not come from its own fields
  def propagated(span)
    span.attributes.except("langfuse.observation.type", "langfuse.internal.is_app_root")
  end
end
