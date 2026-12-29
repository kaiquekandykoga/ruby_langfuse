# frozen_string_literal: true

require "strscan"

module RubyLangfuse
  # A version of a prompt that is managed in Langfuse. {Client#get_prompt} returns it.
  class Prompt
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
      split_at_variables(text).map do |literal, variable|
        next literal unless variable

        name = variable.strip
        literal + (values.key?(name) ? values[name].to_s : "{{#{variable}}}")
      end.join
    end

    def names_in(text)
      split_at_variables(text).filter_map { |_, variable| variable&.strip }
    end

    # Pairs of a literal text and what is between the braces after it. The last pair has only the rest of the text.
    # It is not one regex, so that it is plainly linear.
    def split_at_variables(text)
      scanner = StringScanner.new(text)
      pairs = []
      loop do
        start = scanner.pos
        literal = scanner.scan_until(/\{\{/)
        variable = literal && scanner.scan_until(/\}\}/)
        unless variable
          scanner.pos = start
          return pairs << [scanner.rest]
        end

        pairs << [literal.delete_suffix("{{"), variable.delete_suffix("}}")]
      end
    end
  end
end
