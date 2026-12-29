# frozen_string_literal: true

require "test_helper"
require_relative "openai_helper"

class OpenAiIntegrationTest < Test::Unit::TestCase
  include ClientHelper
  include OpenAiHelper

  def test_a_chat_completion_is_a_generation
    stub_openai("chat/completions", completion)
    client = new_client
    openai = client.trace_openai(openai_client)

    response = client.observe("answer") { openai.chat.completions.create(model: "gpt-test", messages: QUESTION) }

    assert_equal("Paris", response.choices.first.message.content)
    sent = spans(client)
    generation = sent.fetch("openai.chat.completions")
    assert_equal(sent.fetch("answer").span_id, generation.parent_span_id)
    assert_equal("generation", generation.attributes["langfuse.observation.type"])
    assert_equal(QUESTION.map { it.transform_keys(&:to_s) }, json(generation, "input"))
    assert_equal({ "role" => "assistant", "content" => "Paris" }, json(generation, "output"))
    assert_equal("gpt-test-2026", generation.attributes["langfuse.observation.model.name"])
  end

  def test_tracing_a_client_twice_records_one_generation
    stub_openai("chat/completions", completion)
    client = new_client
    openai = client.trace_openai(openai_client)

    assert_same(openai, client.trace_openai(openai))
    openai.chat.completions.create(model: "gpt-test", messages: QUESTION)

    client.flush
    assert_equal(1, @exporter.finished_spans.size)
  end

  def test_what_is_not_a_client_of_openai_is_refused
    client = new_client
    other = Class.new { def chat(_parameters = {}) = flunk("a request was made") }

    [Object.new, other.new].each do |object|
      assert_raise(ArgumentError) { client.trace_openai(object) }
    end
  end

  def test_the_simple_model_parameters_of_the_request_are_recorded
    stub_openai("chat/completions", completion)
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.chat.completions.create(model: "gpt-test", messages: QUESTION, temperature: 0.2, max_completion_tokens: 10,
                                   reasoning_effort: :low, user: "someone")

    assert_equal({ "temperature" => 0.2, "max_completion_tokens" => 10, "reasoning_effort" => "low" },
                 json(spans(client).fetch("openai.chat.completions"), "model.parameters"))
  end

  def test_tools_are_part_of_the_input_and_request_options_are_not_recorded
    stub_openai("chat/completions", completion)
    client = new_client
    openai = client.trace_openai(openai_client)
    tools = [{ type: :function, function: { name: "lookup" } }]

    openai.chat.completions.create(model: "gpt-test", messages: QUESTION, tools:,
                                   request_options: { extra_headers: { "x-secret" => "hunter2" } })

    generation = spans(client).fetch("openai.chat.completions")
    assert_equal(%w[messages tools], json(generation, "input").keys)
    assert_equal("lookup", json(generation, "input").dig("tools", 0, "function", "name"))
    refute_match(/hunter2/, generation.attributes.to_s)
  end

  def test_the_output_of_several_choices_is_an_array
    choices = %w[Paris Lyon].each_with_index.map do |content, index|
      { index:, message: { role: "assistant", content: }, finish_reason: "stop" }
    end
    stub_openai("chat/completions", completion.merge(choices:))
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.chat.completions.create(model: "gpt-test", messages: QUESTION, n: 2)

    output = json(spans(client).fetch("openai.chat.completions"), "output")
    assert_equal(%w[Paris Lyon], output.map { it["content"] })
  end

  def test_usage_is_recorded_as_counts_that_do_not_overlap
    usage = { prompt_tokens: 100, completion_tokens: 50, total_tokens: 150,
              prompt_tokens_details: { cached_tokens: 30, cache_write_tokens: 10 },
              completion_tokens_details: { reasoning_tokens: 20 } }
    stub_openai("chat/completions", completion(usage:))

    assert_equal({ "input" => 60, "input_cached_tokens" => 30, "input_cache_write_tokens" => 10, "output" => 30,
                   "output_reasoning_tokens" => 20, "total" => 150 }, usage_of_a_completion)
  end

  def test_details_of_usage_that_are_zero_are_left_out
    usage = { prompt_tokens: 5, completion_tokens: 0, total_tokens: 5,
              prompt_tokens_details: { cached_tokens: 0 }, completion_tokens_details: nil }
    stub_openai("chat/completions", completion(usage:))

    assert_equal({ "input" => 5, "output" => 0, "total" => 5 }, usage_of_a_completion)
  end

  def test_a_failed_request_marks_the_generation_and_raises_the_same_error
    stub_openai("chat/completions", { error: { message: "no such model" } }, status: 404)
    client = new_client
    openai = client.trace_openai(openai_client)

    error = assert_raise(OpenAI::Errors::NotFoundError) do
      openai.chat.completions.create(model: "nope", messages: QUESTION)
    end

    assert_match(/status=404/, error.message)
    generation = spans(client).fetch("openai.chat.completions")
    assert_equal("ERROR", generation.attributes["langfuse.observation.level"])
    assert_match(/NotFoundError/, generation.attributes["langfuse.observation.status_message"])
  end

  def test_a_response_that_cannot_be_read_is_logged_and_returned
    stub_openai("chat/completions", completion(usage: { prompt_tokens: "many" }))
    client = new_client
    openai = client.trace_openai(openai_client)

    response = openai.chat.completions.create(model: "gpt-test", messages: QUESTION)

    assert_equal("Paris", response.choices.first.message.content)
    generation = spans(client).fetch("openai.chat.completions")
    assert_equal("Paris", json(generation, "output")["content"])
    assert_nil(generation.attributes["langfuse.observation.level"])
    assert_match(/OpenAI/, @log.string)
  end

  def test_a_response_is_a_generation
    stub_openai("responses", response_body)
    client = new_client
    openai = client.trace_openai(openai_client)

    response = openai.responses.create(model: "gpt-test", input: "Capital of France?", max_output_tokens: 20,
                                       reasoning: { effort: "low" })

    assert_equal("Paris", response.output_text)
    generation = spans(client).fetch("openai.responses")
    assert_equal("generation", generation.attributes["langfuse.observation.type"])
    assert_equal("Capital of France?", generation.attributes["langfuse.observation.input"])
    assert_equal("Paris", json(generation, "output").dig(0, "content", 0, "text"))
    assert_equal("gpt-test-2026", generation.attributes["langfuse.observation.model.name"])
    assert_equal({ "max_output_tokens" => 20, "reasoning_effort" => "low" }, json(generation, "model.parameters"))
    assert_equal(RESPONSE_USAGE, json(generation, "usage_details"))
  end

  def test_instructions_and_tools_are_part_of_the_input_of_a_response
    stub_openai("responses", response_body)
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.responses.create(model: "gpt-test", input: "Hi", instructions: "Be brief",
                            tools: [{ type: :function, name: "lookup" }])

    input = json(spans(client).fetch("openai.responses"), "input")
    assert_equal(%w[input instructions tools], input.keys)
    assert_equal("Be brief", input["instructions"])
  end

  def test_an_embedding_is_recorded_without_its_vectors
    data = [[0.125, 0.25, 0.5], [1.0, 2.0, 3.0]].each_with_index.map do |embedding, index|
      { object: "embedding", index:, embedding: }
    end
    stub_openai("embeddings", { object: "list", model: "embed-test", data:,
                                usage: { prompt_tokens: 4, total_tokens: 4 } })
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.embeddings.create(model: "embed", input: %w[a b])

    embedding = spans(client).fetch("openai.embeddings")
    assert_equal("embedding", embedding.attributes["langfuse.observation.type"])
    assert_equal(%w[a b], json(embedding, "input"))
    assert_equal({ "count" => 2, "dimensions" => 3 }, json(embedding, "output"))
    assert_equal({ "input" => 4, "total" => 4 }, json(embedding, "usage_details"))
    assert_equal("embed-test", embedding.attributes["langfuse.observation.model.name"])
  end

  def test_the_dimensions_of_an_embedding_in_base64_are_counted
    data = [{ object: "embedding", index: 0, embedding: [[0.5, 1.0].pack("e*")].pack("m0") }]
    stub_openai("embeddings", { object: "list", model: "embed-test", data: })
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.embeddings.create(model: "embed", input: "a", encoding_format: :base64)

    assert_equal({ "count" => 1, "dimensions" => 2 }, json(spans(client).fetch("openai.embeddings"), "output"))
  end

  def test_params_may_be_an_object_of_openai
    stub_openai("chat/completions", completion)
    client = new_client
    openai = client.trace_openai(openai_client)

    params = OpenAI::Chat::CompletionCreateParams.new(model: "gpt-test", messages: QUESTION, temperature: 0.1)
    openai.chat.completions.create(params)

    generation = spans(client).fetch("openai.chat.completions")
    assert_equal("user", json(generation, "input").dig(0, "role"))
    assert_equal({ "temperature" => 0.1 }, json(generation, "model.parameters"))
  end

  def test_a_call_works_the_same_with_tracing_off
    stub_openai("chat/completions", completion)
    openai = new_client(tracing_enabled: false).trace_openai(openai_client)

    response = openai.chat.completions.create(model: "gpt-test", messages: QUESTION)

    assert_equal("Paris", response.choices.first.message.content)
  end

  def test_a_server_that_leaves_fields_out_is_tolerated
    stub_openai("chat/completions", { choices: [{ message: { content: "Paris" } }], usage: nil, model: nil })
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.chat.completions.create(model: "local", messages: QUESTION)

    generation = spans(client).fetch("openai.chat.completions")
    assert_equal({ "content" => "Paris" }, json(generation, "output"))
    assert_equal("local", generation.attributes["langfuse.observation.model.name"])
    assert_nil(generation.attributes["langfuse.observation.usage_details"])
    assert_empty(@log.string)
  end

  def test_a_raw_stream_is_recorded_once_it_is_consumed
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)

    stream = openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION)
    assert_empty(spans(client))
    chunks = stream.to_a

    assert_equal(5, chunks.size)
    generation = spans(client).fetch("openai.chat.completions")
    assert_equal({ "role" => "assistant", "content" => "Paris" }, json(generation, "output"))
    assert_equal({ "input" => 5, "output" => 2, "total" => 7 }, json(generation, "usage_details"))
    assert_equal("gpt-test-2026", generation.attributes["langfuse.observation.model.name"])
    assert_equal("user", json(generation, "input").dig(0, "role"))
  end

  def test_tool_calls_and_refusals_of_a_stream_are_put_together
    stub_openai_stream("chat/completions", [
                         chunk({ role: "assistant", refusal: "No" }),
                         chunk({ refusal: "pe", tool_calls: [{ index: 0, id: "call_1", type: "function",
                                                               function: { name: "lookup", arguments: "" } }] }),
                         chunk({ tool_calls: [{ index: 0, function: { arguments: "{\"a\":" } },
                                              { index: 1, id: "call_2", type: "function",
                                                function: { name: "add", arguments: "{}" } }] }),
                         chunk({ tool_calls: [{ index: 0, function: { arguments: "1}" } }] })
                       ])
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION).each { nil }

    output = json(spans(client).fetch("openai.chat.completions"), "output")
    assert_equal("Nope", output["refusal"])
    assert_equal([{ "id" => "call_1", "type" => "function",
                    "function" => { "name" => "lookup", "arguments" => "{\"a\":1}" } },
                  { "id" => "call_2", "type" => "function", "function" => { "name" => "add", "arguments" => "{}" } }],
                 output["tool_calls"])
  end

  def test_a_stream_that_is_left_early_ends_the_generation
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION).each do |event|
      break if event.choices.first.delta.content == "Par"
    end

    generation = spans(client).fetch("openai.chat.completions")
    assert_equal("Par", json(generation, "output")["content"])
    assert_nil(generation.attributes["langfuse.observation.level"])
  end

  def test_a_stream_that_is_closed_without_being_read_ends_the_generation
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION).close

    generation = spans(client).fetch("openai.chat.completions")
    assert_nil(generation.attributes["langfuse.observation.output"])
  end

  def test_a_stream_that_fails_marks_the_generation
    stub_openai_stream("chat/completions", [chunk({ content: "Par" }), { error: { message: "overloaded" } }])
    client = new_client
    openai = client.trace_openai(openai_client)
    stream = openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION)

    assert_raise(OpenAI::Errors::APIStatusError) { stream.each { nil } }

    generation = spans(client).fetch("openai.chat.completions")
    assert_equal("ERROR", generation.attributes["langfuse.observation.level"])
    assert_equal("Par", json(generation, "output")["content"])
  end

  def test_an_error_of_the_block_that_reads_a_stream_is_not_one_of_the_generation
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)
    stream = openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION)

    reader = ->(_event) { raise ArgumentError, "mine" }
    assert_raise(ArgumentError) { stream.each(&reader) }

    generation = spans(client).fetch("openai.chat.completions")
    assert_nil(generation.attributes["langfuse.observation.level"])
  end

  def test_a_stream_that_cannot_be_opened_marks_the_generation
    stub_openai("chat/completions", { error: {} }, status: 401)
    client = new_client
    openai = client.trace_openai(openai_client)

    assert_raise(OpenAI::Errors::AuthenticationError) do
      openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION)
    end

    generation = spans(client).fetch("openai.chat.completions")
    assert_equal("ERROR", generation.attributes["langfuse.observation.level"])
  end

  def test_the_time_of_the_first_token_of_a_stream_is_recorded
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)

    before = Time.now.utc
    stream = openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION)
    between = nil
    stream.each { |event| between ||= Time.now.utc if event.choices.first&.delta&.content == "is" }

    generation = spans(client).fetch("openai.chat.completions")
    start = Time.iso8601(generation.attributes.fetch("langfuse.observation.completion_start_time"))
    assert_operator(start, :>=, before.floor(6))
    assert_operator(start, :<=, between)
  end

  def test_the_stream_helper_of_chat_completions_counts_the_content_once
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)

    events = openai.chat.completions.stream(model: "gpt-test", messages: QUESTION).to_a

    assert_include(events.map(&:type), :"content.delta")
    generation = spans(client).fetch("openai.chat.completions")
    assert_equal("Paris", json(generation, "output")["content"])
    assert_equal({ "input" => 5, "output" => 2, "total" => 7 }, json(generation, "usage_details"))
    assert_not_nil(generation.attributes["langfuse.observation.completion_start_time"])
  end

  def test_the_text_of_a_chat_completion_stream_can_still_be_read
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)

    stream = openai.chat.completions.stream(model: "gpt-test", messages: QUESTION)

    assert_equal(["", "Par", "is"], stream.text.to_a)
    assert_equal("Paris", stream.get_final_completion.choices.first.message.content)
    assert_equal("Paris", json(spans(client).fetch("openai.chat.completions"), "output")["content"])
  end

  def test_the_final_chat_completion_of_an_unread_stream_records_it
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)

    final = openai.chat.completions.stream(model: "gpt-test", messages: QUESTION).get_final_completion

    assert_equal("Paris", final.choices.first.message.content)
    assert_equal("Paris", json(spans(client).fetch("openai.chat.completions"), "output")["content"])
  end

  def test_a_raw_stream_of_a_response_records_the_final_response
    stub_openai_stream("responses", response_events)
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.responses.stream_raw(model: "gpt-test", input: "Capital of France?").each { nil }

    generation = spans(client).fetch("openai.responses")
    assert_equal("Paris", json(generation, "output").dig(0, "content", 0, "text"))
    assert_equal(RESPONSE_USAGE, json(generation, "usage_details"))
    assert_equal("gpt-test-2026", generation.attributes["langfuse.observation.model.name"])
    assert_not_nil(generation.attributes["langfuse.observation.completion_start_time"])
  end

  def test_the_stream_helper_of_responses_keeps_working
    stub_openai_stream("responses", response_events)
    client = new_client
    openai = client.trace_openai(openai_client)

    stream = openai.responses.stream(model: "gpt-test", input: "Capital of France?")

    assert_equal("Paris", stream.get_final_response.output.first.content.first.text)
    generation = spans(client).fetch("openai.responses")
    assert_equal("Paris", json(generation, "output").dig(0, "content", 0, "text"))
    assert_equal(RESPONSE_USAGE, json(generation, "usage_details"))
  end

  def test_a_response_that_failed_marks_the_generation
    error = { code: "server_error", message: "overloaded" }
    stub_openai_stream("responses", response_events(status: "failed", error:))
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.responses.stream_raw(model: "gpt-test", input: "Hi").each { nil }

    generation = spans(client).fetch("openai.responses")
    assert_equal("ERROR", generation.attributes["langfuse.observation.level"])
    assert_equal("overloaded", generation.attributes["langfuse.observation.status_message"])
  end

  def test_a_stream_may_be_read_in_another_fiber_and_is_not_the_current_observation
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)
    stream = client.observe("answer") do
      openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION).tap do
        assert_equal(client.current_observation_id, OpenTelemetry::Trace.current_span.context.hex_span_id)
      end
    end

    # A new fiber starts without a current observation. The openai gem itself cannot read a stream on another thread.
    current = []
    Fiber.new { stream.each { current << client.current_observation_id } }.resume

    assert_equal([nil], current.uniq)
    sent = spans(client)
    assert_equal(sent.fetch("answer").span_id, sent.fetch("openai.chat.completions").parent_span_id)
  end

  def test_a_stream_read_one_event_at_a_time_ends_the_generation
    stub_openai_stream("chat/completions", paris_chunks)
    client = new_client
    openai = client.trace_openai(openai_client)
    events = openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION).to_enum

    loop { events.next }

    assert_equal("Paris", json(spans(client).fetch("openai.chat.completions"), "output")["content"])
  end

  def test_a_stream_of_an_unknown_shape_is_returned_as_it_is_with_one_warning
    client = new_client
    openai = client.trace_openai(other_shape_client)

    streams = Array.new(2) { openai.chat.completions.stream_raw(model: "gpt-test", messages: QUESTION) }

    assert_equal([%w[a b], %w[a b]], streams.map(&:to_a))
    client.flush
    assert_equal(2, @exporter.finished_spans.size)
    assert_nil(@exporter.finished_spans.first.attributes["langfuse.observation.output"])
    assert_equal(1, @log.string.scan("cannot be recorded").size)
  end
end
