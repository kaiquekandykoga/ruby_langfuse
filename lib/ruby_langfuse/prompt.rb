# frozen_string_literal: true

module RubyLangfuse
  # A version of a prompt that is managed in Langfuse. {Client#get_prompt} returns it.
  class Prompt
    VARIABLE = /\{\{(.*?)\}\}/m

    # @return [String]
    attr_reader :name
    # @return [Integer, nil] nil for a fallback
    attr_reader :version
    # @return [String, Array<Hash>] the text or the messages, before {compile}
    attr_reader :prompt
    # @return [Object] any JSON that was saved with the prompt, as the name of the model
    attr_reader :config
    # @return [Array<String>]
    attr_reader :labels
    # @return [Array<String>]
    attr_reader :tags
    # @return [String, nil]
    attr_reader :commit_message

    # @param data [Hash] the prompt as the API returns it
    # @return [TextPrompt, ChatPrompt]
    def self.from_api(data)
      (data["type"] == "chat" ? ChatPrompt : TextPrompt).new(data)
    end

    # @param prompt [String, Array<Hash>]
    # @return [TextPrompt, ChatPrompt] what to use when Langfuse cannot be reached
    def self.fallback(name, prompt)
      data = { "name" => name, "prompt" => prompt }
      (prompt.is_a?(Array) ? ChatPrompt : TextPrompt).new(data, fallback: true)
    end

    def initialize(data, fallback: false)
      @name = data["name"]
      @version = data["version"]
      @prompt = data["prompt"]
      @config = data["config"] || {}
      @labels = data["labels"] || []
      @tags = data["tags"] || []
      @commit_message = data["commitMessage"]
      @fallback = fallback
    end

    # Whether this is the fallback given to {Client#get_prompt} and not a prompt of Langfuse.
    def fallback?
      @fallback
    end

    private

    # Replaces the variables that are known and leaves the others as they are.
    def fill(text, values)
      text.gsub(VARIABLE) do |match|
        name = Regexp.last_match(1).strip
        values.key?(name) ? values[name].to_s : match
      end
    end

    def names_in(text)
      text.scan(VARIABLE).map { |(name)| name.strip }
    end
  end

  class TextPrompt < Prompt
    # @example
    #   prompt.compile(name: "Ana") # "Hello {{name}}" becomes "Hello Ana"
    # @return [String]
    def compile(**values)
      fill(prompt, values.transform_keys(&:to_s))
    end

    # @return [Array<String>]
    def variables
      names_in(prompt).uniq
    end
  end

  class ChatPrompt < Prompt
    def initialize(data, **)
      super
      @prompt = @prompt.map { |message| message.transform_keys(&:to_sym) }
    end

    # Replaces the variables, and the placeholders by lists of messages, which are inserted without changes. What has
    # no value is left as it is.
    #
    # @example
    #   prompt.compile(name: "Ana", history: [{ role: "user", content: "Hi" }])
    # @return [Array<Hash>] messages as { role: "user", content: "Hello" }
    def compile(**values)
      values = values.transform_keys(&:to_s)
      prompt.flat_map do |message|
        next values.fetch(message[:name], [message]) if placeholder?(message)

        message.except(:type).merge(content: fill(message[:content], values))
      end
    end

    # @return [Array<String>]
    def variables
      prompt.reject { |message| placeholder?(message) }.flat_map { |message| names_in(message[:content]) }.uniq
    end

    # @return [Array<String>]
    def placeholders
      prompt.select { |message| placeholder?(message) }.map { |message| message[:name] }
    end

    private

    def placeholder?(message)
      message[:type] == "placeholder"
    end
  end
end
