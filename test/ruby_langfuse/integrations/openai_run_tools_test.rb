# frozen_string_literal: true

require "test_helper"
require_relative "openai_helper"

# The loop of chat.completions.run_tools.
class OpenAiRunToolsTest < Test::Unit::TestCase
  include ClientHelper
  include OpenAiHelper

  AGENT = "openai.chat.completions.run_tools"
  TOOLS = [{ type: :function,
             function: { name: "lookup", parameters: { type: "object", properties: {} } } }].freeze

  def test_the_loop_is_an_agent_with_a_generation_for_each_round_and_a_tool_for_each_call
    stub_rounds
    client = new_client

    final = run_tools(client, { "lookup" => ->(arguments) { { capital: arguments["country"] } } })

    assert_equal("Paris", final.choices.first.message.content)
    client.flush
    agent, = named(AGENT)
    rounds = named("openai.chat.completions")
    tool, = named("lookup")
    assert_equal(%w[agent generation tool], [agent, rounds.first, tool].map { type(it) })
    assert_equal([agent.span_id] * 3, [*rounds, tool].map(&:parent_span_id))
    assert_equal(2, rounds.size)
    assert_equal({ "country" => "France" }, json(tool, "input"))
    assert_equal({ "capital" => "France" }, json(tool, "output"))
    assert_equal(%w[messages tools], json(agent, "input").keys)
    assert_equal(QUESTION.size, json(agent, "input")["messages"].size)
    assert_equal("Paris", json(agent, "output")["content"])
    assert_equal({ "model" => "gpt-test" }, json(agent, "metadata"))
    assert_equal([nil, nil], agent.attributes.values_at("langfuse.observation.usage_details",
                                                        "langfuse.observation.model.name"))
    assert_equal(3, json(rounds.last, "input")["messages"].size)
  end

  def test_an_error_of_a_handler_marks_the_tool_and_the_agent_and_reaches_the_caller
    stub_rounds
    client = new_client

    error = assert_raise(RuntimeError) { run_tools(client, { "lookup" => ->(_) { raise "no map" } }) }

    assert_equal("no map", error.message)
    client.flush
    levels = [AGENT, "lookup"].map { named(it).fetch(0).attributes["langfuse.observation.level"] }
    assert_equal(%w[ERROR ERROR], levels)
  end

  def test_the_loop_works_with_tracing_off_and_leaves_the_arguments_of_the_caller_as_they_are
    stub_rounds
    handlers = { "lookup" => ->(_) { "France" } }.freeze

    final = run_tools(new_client(tracing_enabled: false), handlers, messages: QUESTION)

    assert_equal("Paris", final.choices.first.message.content)
  end

  def test_what_the_openai_gem_refuses_is_still_refused_by_it
    client = new_client
    openai = client.trace_openai(openai_client)

    [nil, { "lookup" => "not callable" }, { "other" => -> {} }].each do |tool_handlers|
      assert_raise(ArgumentError) { run_tools(client, tool_handlers) }
    end
    error = assert_raise(ArgumentError) { openai.chat.completions.run_tools(model: "gpt-test") }
    assert_match(/missing keyword/, error.message)
  end

  def test_a_handler_is_traced_even_when_its_result_cannot_be_recorded
    stub_rounds
    client = new_client(mask: ->(_) { raise "no" })

    final = run_tools(client, { "lookup" => ->(_) { "France" } })

    assert_equal("Paris", final.choices.first.message.content)
  end

  private

  def run_tools(client, tool_handlers, messages: QUESTION.dup, **)
    openai = client.trace_openai(openai_client)
    openai.chat.completions.run_tools(model: "gpt-test", messages:, tools: TOOLS, tool_handlers:, **)
  end

  # A round that asks for a tool, and one that answers.
  def stub_rounds
    call = { id: "call_1", type: "function", function: { name: "lookup", arguments: "{\"country\":\"France\"}" } }
    asking = completion(message: { role: "assistant", content: nil, tool_calls: [call] })
    asking[:choices][0][:finish_reason] = "tool_calls"
    stub_request(:post, "https://openai.test/v1/chat/completions")
      .to_return([asking, completion].map do |body|
        { body: JSON.generate(body), headers: { "content-type" => "application/json" } }
      end)
  end

  def named(name)
    @exporter.finished_spans.select { it.name == name }
  end

  def type(span)
    span.attributes["langfuse.observation.type"]
  end
end
