# frozen_string_literal: true

require_relative "prompt"

module RubyLangfuse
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
end
