# frozen_string_literal: true

module RubyLangfuse
  module Integrations
    module OpenAI
      # Turns the usage of a response into usage_details. Langfuse prices each key on its own, so no token is counted
      # twice: the cached and reasoning tokens, which OpenAI counts as part of the input and output, are taken out.
      #
      # @api private
      module Usage
        module_function

        # @param usage [Hash] with Symbol keys, as of chat completions, responses or embeddings
        # @return [Hash{Symbol => Integer}, nil]
        def details(usage)
          result = input(usage).merge(output(usage), total: usage[:total_tokens]).compact
          result unless result.empty?
        end

        def input(usage)
          details = Operations.fields(usage[:prompt_tokens_details] || usage[:input_tokens_details])
          split(usage[:prompt_tokens] || usage[:input_tokens], :input,
                input_cached_tokens: details[:cached_tokens], input_cache_write_tokens: details[:cache_write_tokens])
        end

        def output(usage)
          details = Operations.fields(usage[:completion_tokens_details] || usage[:output_tokens_details])
          split(usage[:completion_tokens] || usage[:output_tokens], :output,
                output_reasoning_tokens: details[:reasoning_tokens])
        end

        # @return [Hash] what is left of the total under its name, and the parts that are not zero
        def split(total, name, **parts)
          parts = parts.compact.select { |_, count| count.positive? }
          return parts unless total

          { name => [total - parts.values.sum, 0].max, **parts }
        end
      end
    end
  end
end
