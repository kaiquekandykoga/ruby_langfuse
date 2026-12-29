# frozen_string_literal: true

require "test_helper"
require "anthropic"

class AnthropicIntegrationTest < Test::Unit::TestCase
  include ClientHelper

  MESSAGE = {
    id: "msg_1", type: "message", role: "assistant", model: "claude-test",
    content: [{ type: "text", text: "Paris" }], stop_reason: "end_turn", usage: { input_tokens: 5, output_tokens: 1 }
  }.freeze

  def test_spans_of_anthropic_are_sent_as_children_of_the_observation
    stub_request(:post, "https://anthropic.test/v1/messages")
      .to_return(body: JSON.generate(MESSAGE), headers: { "content-type" => "application/json" })
    client = new_client
    anthropic = Anthropic::Client.new(
      api_key: "key", base_url: "https://anthropic.test",
      open_telemetry: { tracer_provider: client.tracer_provider, traces: { content_mode: :content } }
    )

    client.observe("answer") do
      anthropic.messages.create(model: "claude-test", max_tokens: 10,
                                messages: [{ role: "user", content: "Capital of France?" }])
    end

    sent = spans(client)
    answer = sent.delete("answer")
    child = sent.values.fetch(0)
    assert_equal([answer.trace_id, answer.span_id], [child.trace_id, child.parent_span_id])
    assert_equal("claude-test", child.attributes["gen_ai.request.model"])
  end
end
