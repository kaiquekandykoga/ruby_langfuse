# frozen_string_literal: true

require "test_helper"
require_relative "openai_helper"

# What is recorded of a request and its response besides the input, the output and the usage.
class OpenAiDetailsTest < Test::Unit::TestCase
  include ClientHelper
  include OpenAiHelper

  class Capital < OpenAI::BaseModel
    required :city, String
  end

  def test_more_parameters_of_the_request_are_recorded
    stub_openai("chat/completions", completion)

    generation = chat(n: 1, parallel_tool_calls: false, logprobs: true, top_logprobs: 2, store: false,
                      tool_choice: :none, stop: "END")
    assert_equal({ "n" => 1, "parallel_tool_calls" => false, "logprobs" => true, "top_logprobs" => 2,
                   "store" => false, "tool_choice" => "none", "stop" => "END" }, json(generation, "model.parameters"))
  end

  def test_the_parameters_of_responses_and_embeddings_are_recorded
    stub_openai("responses", response_body)
    stub_openai("embeddings", { object: "list", model: "embed-test", data: [] })
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.responses.create(model: "gpt-test", input: "Hi", max_tool_calls: 3, truncation: :auto, background: false)
    openai.embeddings.create(model: "embed", input: "a", dimensions: 2, encoding_format: :float)

    sent = spans(client)
    assert_equal({ "max_tool_calls" => 3, "truncation" => "auto", "background" => false },
                 json(sent.fetch("openai.responses"), "model.parameters"))
    assert_equal({ "dimensions" => 2, "encoding_format" => "float" },
                 json(sent.fetch("openai.embeddings"), "model.parameters"))
  end

  def test_what_else_the_request_says_is_metadata
    stub_openai("chat/completions", completion)
    choice = { type: "function", function: { name: "lookup" } }

    generation = chat(metadata: { run: "7" }, user: "someone", safety_identifier: "abc", stop: %w[a b],
                      tool_choice: choice, response_format: { type: "json_object" },
                      request_options: { extra_headers: { "x-secret" => "hunter2" } })

    assert_equal({ "metadata" => { "run" => "7" }, "user" => "someone", "safety_identifier" => "abc",
                   "stop" => %w[a b], "tool_choice" => JSON.parse(JSON.generate(choice)),
                   "response_format" => { "type" => "json_object" } },
                 json(generation, "metadata").except("response_id", "finish_reason"))
    refute_match(/hunter2/, generation.attributes.to_s)
  end

  def test_the_conversation_of_a_response_is_metadata
    stub_openai("responses", response_body)
    client = new_client
    openai = client.trace_openai(openai_client)

    openai.responses.create(model: "gpt-test", input: "Hi", previous_response_id: "resp_0", conversation: "conv_1",
                            text: { format: { type: "text" } })

    metadata = json(spans(client).fetch("openai.responses"), "metadata")
    assert_equal(["resp_0", "conv_1", { "format" => { "type" => "text" } }],
                 metadata.values_at("previous_response_id", "conversation", "text"))
  end

  def test_the_class_of_a_structured_output_is_recorded_as_its_schema
    stub_openai("chat/completions", completion(message: { role: "assistant", content: "{\"city\":\"Paris\"}" }))

    generation = chat(response_format: Capital)

    assert_equal(["city"], json(generation, "metadata").dig("response_format", "required"))
  end

  def test_what_the_response_says_about_itself_is_metadata
    stub_openai("chat/completions", completion(service_tier: "flex", system_fingerprint: "fp_1"))

    generation = chat(user: "someone")

    assert_equal({ "user" => "someone", "response_id" => "chatcmpl-1", "finish_reason" => "stop",
                   "service_tier" => "flex", "system_fingerprint" => "fp_1" }, json(generation, "metadata"))
  end

  def test_the_different_finish_reasons_of_several_choices_are_an_array
    choices = %w[stop length].each_with_index.map do |finish_reason, index|
      { index:, message: { role: "assistant", content: "Paris" }, finish_reason: }
    end
    stub_openai("chat/completions", completion.merge(choices:))

    assert_equal(%w[stop length], json(chat(n: 2), "metadata")["finish_reason"])
  end

  def test_the_status_of_a_response_is_metadata
    stub_openai("responses", response_body)
    client = new_client

    client.trace_openai(openai_client).responses.create(model: "gpt-test", input: "Hi")

    assert_equal({ "response_id" => "resp_1", "status" => "completed" },
                 json(spans(client).fetch("openai.responses"), "metadata"))
  end

  def test_an_embedding_has_no_metadata
    stub_openai("embeddings", { object: "list", model: "embed-test", data: [] })
    client = new_client

    client.trace_openai(openai_client).embeddings.create(model: "embed", input: "a")

    assert_nil(spans(client).fetch("openai.embeddings").attributes["langfuse.observation.metadata"])
  end

  def test_an_answer_that_was_cut_is_a_warning
    %w[length content_filter].each do |finish_reason|
      choices = [{ index: 0, message: { role: "assistant", content: "Par" }, finish_reason: }]
      stub_openai("chat/completions", completion.merge(choices:))

      attributes = chat.attributes

      assert_equal(["WARNING", "The answer was cut: finish_reason #{finish_reason}"], level(attributes))
    end
  end

  def test_an_incomplete_response_is_a_warning
    details = { reason: "max_output_tokens" }
    stub_openai("responses", response_body(status: "incomplete", incomplete_details: details))
    client = new_client

    client.trace_openai(openai_client).responses.create(model: "gpt-test", input: "Hi")

    attributes = spans(client).fetch("openai.responses").attributes
    assert_equal(["WARNING", "The response is incomplete: max_output_tokens"], level(attributes))
    assert_equal({ "reason" => "max_output_tokens" },
                 JSON.parse(attributes["langfuse.observation.metadata"])["incomplete_details"])
  end

  def test_the_error_of_a_stream_that_was_also_cut_wins
    stub_openai_stream("chat/completions", [chunk({ content: "Par" }, finish_reason: "length"),
                                            { error: { message: "overloaded" } }])
    client = new_client
    stream = client.trace_openai(openai_client).chat.completions.stream_raw(model: "gpt-test", messages: QUESTION)

    assert_raise(OpenAI::Errors::APIStatusError) { stream.each { nil } }

    assert_equal("ERROR", level(spans(client).fetch("openai.chat.completions").attributes).first)
  end

  def test_a_stream_keeps_what_a_response_says_about_itself
    stub_openai_stream("chat/completions", [
                         chunk({ role: "assistant", content: "Par" }, service_tier: "flex", system_fingerprint: "fp_1"),
                         chunk({}, finish_reason: "length")
                       ])

    generation = streamed_chat

    assert_equal({ "response_id" => "chatcmpl-1", "finish_reason" => "length", "service_tier" => "flex",
                   "system_fingerprint" => "fp_1" }, json(generation, "metadata"))
    assert_equal(["WARNING", "The answer was cut: finish_reason length"], level(generation.attributes))
    assert_equal({ "role" => "assistant", "content" => "Par" }, json(generation, "output"))
  end

  def test_the_reasoning_of_a_stream_is_put_together
    stub_openai_stream("chat/completions", [
                         chunk({ role: "assistant", reasoning_content: "Fra", reasoning: "Eur" }),
                         chunk({ reasoning_content: "nce", reasoning: "ope" }),
                         chunk({ content: "Paris", reasoning: { effort: 1 } }, finish_reason: "stop")
                       ])

    assert_equal({ "role" => "assistant", "content" => "Paris", "reasoning_content" => "France",
                   "reasoning" => "Europe" }, json(streamed_chat, "output"))
  end

  def test_a_stored_prompt_is_part_of_the_input_of_a_response
    stub_openai("responses", response_body)
    client = new_client
    prompt = { id: "pmpt_1", version: "2", variables: { city: "Paris" } }

    client.trace_openai(openai_client).responses.create(model: "gpt-test", prompt:)

    assert_equal(JSON.parse(JSON.generate(prompt)),
                 json(spans(client).fetch("openai.responses"), "input")["prompt"])
  end

  private

  def level(attributes)
    attributes.values_at("langfuse.observation.level", "langfuse.observation.status_message")
  end

  def streamed_chat
    client = new_client
    client.trace_openai(openai_client).chat.completions.stream_raw(model: "gpt-test", messages: QUESTION).each { nil }
    spans(client).fetch("openai.chat.completions")
  end

  # @return the span of a chat completion with the params
  def chat(**params)
    client = new_client
    client.trace_openai(openai_client).chat.completions.create(model: "gpt-test", messages: QUESTION, **params)
    spans(client).fetch("openai.chat.completions")
  end
end
