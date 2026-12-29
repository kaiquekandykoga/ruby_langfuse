# frozen_string_literal: true

require "test_helper"
require "ruby_llm"

class RubyLlmIntegrationTest < Test::Unit::TestCase
  include ClientHelper

  COMPLETION = {
    id: "chatcmpl-1", object: "chat.completion", created: 0, model: "gpt-test",
    choices: [{ index: 0, message: { role: "assistant", content: "Paris" }, finish_reason: "stop" }],
    usage: { prompt_tokens: 5, completion_tokens: 1, total_tokens: 6 }
  }.freeze

  def setup
    super
    @global_provider = OpenTelemetry.tracer_provider
  end

  def teardown
    RubyLLM::OpenTelemetry.disable
    # Setting a provider delegates the proxy of OpenTelemetry to it for good, so it takes a new one to undo it.
    proxy = OpenTelemetry::Internal::ProxyTracerProvider
    OpenTelemetry.tracer_provider = @global_provider.is_a?(proxy) ? proxy.new : @global_provider
    super
  end

  def test_spans_of_ruby_llm_are_sent_as_children_of_the_observation
    stub_request(:post, "https://openai.test/v1/chat/completions")
      .to_return(body: JSON.generate(COMPLETION), headers: { "content-type" => "application/json" })
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    client = new_client(tracer_provider: provider)
    OpenTelemetry.tracer_provider = client.tracer_provider
    RubyLLM::OpenTelemetry.enable(content: true)

    client.observe("answer") { chat.ask("Capital of France?") }

    sent = spans(client)
    answer = sent.delete("answer")
    child = sent.values.fetch(0)
    assert_equal([answer.trace_id, answer.span_id], [child.trace_id, child.parent_span_id])
    assert_equal("gpt-test", child.attributes["gen_ai.request.model"])
  end

  private

  def chat
    context = RubyLLM.context do |config|
      config.openai_api_key = "key"
      config.openai_api_base = "https://openai.test/v1"
    end
    context.chat(model: "gpt-test", provider: :openai, assume_model_exists: true, protocol: :chat_completions)
  end
end
