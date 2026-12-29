# frozen_string_literal: true

require "test_helper"

class PromptsTest < Test::Unit::TestCase
  include ClientHelper

  PATH = "/api/public/v2/prompts"

  def text(prompt = "Hello {{ name }}", version: 1)
    { type: "text", name: "greet", version:, prompt:, config: { model: "m" }, labels: ["production"], tags: [] }
  end

  def test_gets_and_compiles_text
    stub_json(:get, "#{PATH}/folder%2Fgreet?label=production", text("Hello {{ name }}, {{other}} {{name}}"))
    prompt = new_client.get_prompt("folder/greet")

    assert_equal "Hello $1 \\0, {{other}} $1 \\0", prompt.compile(name: "$1 \\0")
    assert_equal %w[name other], prompt.variables
    assert_equal [1, { "model" => "m" }, false], [prompt.version, prompt.config, prompt.fallback?]
  end

  def test_finds_variables_between_unusual_braces
    prompt = RubyLangfuse::Prompt.fallback("greet", "{{{name}}} {{}} {{a\nb}} {{ {{name}} }} {{name}}} {{é}} {{open")

    assert_equal "{{{name}}} {{}} {{a\nb}} {{ {{name}} }} Ana} ok {{open", prompt.compile(name: "Ana", "é": "ok")
    assert_equal ["{name", "", "a\nb", "{{name", "name", "é"], prompt.variables
    ["no variables", ""].each { |plain| assert_equal plain, RubyLangfuse::Prompt.fallback("greet", plain).compile }
  end

  def test_compiles_chat
    messages = [{ type: "message", role: "system", content: "You are {{who}}" },
                { type: "placeholder", name: "history" }, { type: "placeholder", name: "more" }]
    stub_json(:get, "#{PATH}/chat?version=3", { type: "chat", name: "chat", version: 3, prompt: messages })
    prompt = new_client.get_prompt("chat", version: 3)

    history = [{ role: "user", content: "what is {{who}}?" }]
    assert_equal [{ role: "system", content: "You are Bob" }, *history, { type: "placeholder", name: "more" }],
                 prompt.compile(who: "Bob", history:)
    assert_equal [%w[who], %w[history more]], [prompt.variables, prompt.placeholders]
  end

  def test_uses_the_cache
    request = stub_json(:get, "#{PATH}/greet?label=production", text)
    client = new_client
    2.times { client.get_prompt("greet") }
    assert_requested request, times: 1
    client.get_prompt("greet", cache_ttl: 0)
    assert_requested request, times: 2
  end

  def test_returns_the_expired_prompt_while_it_is_refreshed
    stub_request(:get, "#{BASE_URL}#{PATH}/greet?label=production")
      .to_return({ body: JSON.generate(text) }, { body: JSON.generate(text(version: 2)) })
    client = new_client(prompt_cache_ttl: 0.05)
    client.get_prompt("greet")
    sleep(0.06)

    assert_equal 1, client.get_prompt("greet", cache_ttl: 60).version
    100.times { client.get_prompt("greet").version == 2 ? break : sleep(0.02) }
    assert_equal 2, client.get_prompt("greet").version
  end

  def test_falls_back
    stub_request(:get, "#{BASE_URL}#{PATH}/greet?label=production").to_timeout
    client = new_client
    prompt = client.get_prompt("greet", fallback: "Hi {{name}}")
    client.create_event("a", prompt:)

    assert_equal ["Hi Ana", true], [prompt.compile(name: "Ana"), prompt.fallback?]
    assert_nil spans(client)["a"].attributes["langfuse.observation.prompt.name"]
    assert_raise(RubyLangfuse::ConnectionError) { client.get_prompt("greet") }
  end

  def test_links_prompts
    stub_json(:get, "#{PATH}/greet?label=production", text)
    client = new_client
    prompt = client.get_prompt("greet")
    client.create_event("direct", prompt:)
    client.propagate_attributes(prompt:) { client.create_event("propagated") }

    spans(client).each_value do |span|
      assert_equal ["greet", 1], span.attributes.values_at("langfuse.observation.prompt.name",
                                                           "langfuse.observation.prompt.version")
    end
  end

  def test_creates_and_updates
    stub_json(:post, PATH, text, body: { name: "greet", type: "text", prompt: "Hello", labels: ["production"] })
    stub_json(:patch, "#{PATH}/greet/versions/1", text, body: { newLabels: ["staging"] })
    client = new_client

    assert_instance_of RubyLangfuse::TextPrompt,
                       client.create_prompt(name: "greet", prompt: "Hello", labels: ["production"])
    assert_equal 1, client.update_prompt(name: "greet", version: 1, new_labels: ["staging"]).version
  end

  def test_rejects_a_version_with_a_label
    assert_raise(ArgumentError) { new_client.get_prompt("greet", version: 1, label: "a") }
  end

  def test_returns_the_fallback_at_once_after_a_failure
    request = stub_request(:get, "#{BASE_URL}#{PATH}/greet?label=production").to_timeout
    client = new_client
    2.times { assert_true client.get_prompt("greet", fallback: "Hi").fallback? }

    assert_requested request, times: 3
  end

  def test_tries_again_after_a_failure_without_a_fallback
    request = stub_request(:get, "#{BASE_URL}#{PATH}/greet?label=production").to_timeout
    client = new_client
    client.get_prompt("greet", fallback: "Hi")
    assert_raise(RubyLangfuse::ConnectionError) { client.get_prompt("greet") }

    assert_requested request, times: 6
  end

  def test_compiles_chat_without_text_content
    messages = [{ role: "assistant", content: nil, tool_calls: [] }, { role: "assistant", tool_calls: [] }]
    prompt = RubyLangfuse::Prompt.fallback("chat", messages)

    assert_equal messages, prompt.compile(who: "Bob")
    assert_empty prompt.variables
  end

  def test_compiles_chat_with_parts
    parts = [{ type: "text", text: "Hi {{name}}" },
             { type: "image_url", image_url: { url: "https://{{host}}/a.png", size: 1 } }]
    messages = [{ role: "user", content: parts }]
    prompt = RubyLangfuse::Prompt.fallback("chat", messages)
    original = Marshal.load(Marshal.dump(messages))

    compiled = [{ type: "text", text: "Hi Ana" },
                { type: "image_url", image_url: { url: "https://x.test/a.png", size: 1 } }]
    assert_equal [{ role: "user", content: compiled }], prompt.compile(name: "Ana", host: "x.test")
    assert_equal %w[name host], prompt.variables
    assert_equal original, prompt.prompt
    assert_equal original, messages
  end
end
