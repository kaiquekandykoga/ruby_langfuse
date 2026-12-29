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
