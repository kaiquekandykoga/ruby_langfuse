# frozen_string_literal: true

require_relative "prompt"

module RubyLangfuse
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

        message.except(:type).to_h { |key, value| [key, key == :content ? fill_content(value, values) : value] }
      end
    end

    # @return [Array<String>]
    def variables
      prompt.reject { |message| placeholder?(message) }.flat_map { |message| names_in_content(message[:content]) }.uniq
    end

    # @return [Array<String>]
    def placeholders
      prompt.select { |message| placeholder?(message) }.map { |message| message[:name] }
    end

    private

    # The content is text, nil, or parts as { type: "text", text: "Hi {{name}}" }, with variables in any string.
    def fill_content(content, values)
      case content
      when String then fill(content, values)
      when Array then content.map { |item| fill_content(item, values) }
      when Hash then content.transform_values { |value| fill_content(value, values) }
      else content
      end
    end

    def names_in_content(content)
      case content
      when String then names_in(content)
      when Array then content.flat_map { |item| names_in_content(item) }
      when Hash then names_in_content(content.values)
      else []
      end
    end

    def placeholder?(message)
      message[:type] == "placeholder"
    end
  end
end
