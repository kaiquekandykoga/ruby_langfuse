# frozen_string_literal: true

require "openai"

module OpenAiHelper
  QUESTION = [{ role: "user", content: "Capital of France?" }].freeze

  def openai_client
    OpenAI::Client.new(api_key: "key", base_url: "https://openai.test/v1", max_retries: 0)
  end

  def stub_openai(path, body, status: 200)
    stub_request(:post, "https://openai.test/v1/#{path}")
      .to_return(status:, body: JSON.generate(body), headers: { "content-type" => "application/json" })
  end

  def completion(message: { role: "assistant", content: "Paris" }, **fields)
    { id: "chatcmpl-1", object: "chat.completion", created: 0, model: "gpt-test-2026",
      choices: [{ index: 0, message:, finish_reason: "stop" }], **fields }
  end

  def json(span, field)
    JSON.parse(span.attributes.fetch("langfuse.observation.#{field}"))
  end

  def usage_of_a_completion
    client = new_client
    client.trace_openai(openai_client).chat.completions.create(model: "gpt-test", messages: QUESTION)
    json(spans(client).fetch("openai.chat.completions"), "usage_details")
  end

  def response_body(status: "completed", **fields)
    output = [{ type: "message", id: "msg_1", role: "assistant", status:,
                content: [{ type: "output_text", text: "Paris", annotations: [] }] }]
    { id: "resp_1", object: "response", created_at: 0, model: "gpt-test-2026", status:, output:,
      usage: { input_tokens: 10, output_tokens: 4, total_tokens: 14, input_tokens_details: { cached_tokens: 2 },
               output_tokens_details: { reasoning_tokens: 1 } }, **fields }
  end

  RESPONSE_USAGE = { "input" => 8, "input_cached_tokens" => 2, "output" => 3, "output_reasoning_tokens" => 1,
                     "total" => 14 }.freeze

  def stub_openai_stream(path, events)
    body = events.map { "data: #{JSON.generate(it)}\n\n" }.join
    stub_request(:post, "https://openai.test/v1/#{path}")
      .to_return(body: "#{body}data: [DONE]\n\n", headers: { "content-type" => "text/event-stream" })
  end

  def chunk(delta = nil, finish_reason: nil, **fields)
    choices = delta ? [{ index: 0, delta:, finish_reason: }] : []
    { id: "chatcmpl-1", object: "chat.completion.chunk", created: 0, model: "gpt-test-2026", choices:, **fields }
  end

  def paris_chunks
    [chunk({ role: "assistant", content: "" }), chunk({ content: "Par" }), chunk({ content: "is" }),
     chunk({}, finish_reason: "stop"),
     chunk(usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 })]
  end

  # The events of a streamed response, which ends as the final response says.
  def response_events(status: "completed", **fields)
    item = { type: "message", id: "msg_1", role: "assistant", status: "in_progress", content: [] }
    part = { type: "output_text", text: "", annotations: [] }
    events = [
      { type: "response.created", response: response_body(status: "in_progress", output: [], usage: nil) },
      { type: "response.output_item.added", output_index: 0, item: },
      { type: "response.content_part.added", output_index: 0, content_index: 0, item_id: "msg_1", part: },
      { type: "response.output_text.delta", output_index: 0, content_index: 0, item_id: "msg_1", delta: "Paris",
        logprobs: [] },
      { type: "response.#{status}", response: response_body(status:, **fields) }
    ]
    events.each_with_index.map { |event, index| event.merge(sequence_number: index) }
  end

  # A client whose streams are not made as the ones of the gem are.
  def other_shape_client
    completions = Class.new { def stream_raw(_params) = %w[a b] }.new
    def completions.create(_params) = nil
    resource = Class.new { def create(_params) = nil }
    chat = Struct.new(:completions).new(completions)
    Struct.new(:chat, :responses, :embeddings).new(chat, resource.new, resource.new)
  end
end
