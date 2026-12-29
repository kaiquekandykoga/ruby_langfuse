# frozen_string_literal: true

module RubyLangfuse
  module Integrations
    module OpenAI
      # What is recorded of the requests and responses of each endpoint.
      #
      # @api private
      module Operations
        PARAMETERS = %i[temperature top_p max_tokens max_completion_tokens max_output_tokens frequency_penalty
                        presence_penalty seed reasoning_effort verbosity service_tier].freeze

        module_function

        # @return [Hash] a model, a params object or a Hash with any keys, as a Hash with Symbol keys
        def fields(value)
          value.to_h.transform_keys(&:to_sym)
        end

        # Only what is listed here is taken: the request_options may hold secrets.
        #
        # @return [Hash, nil]
        def model_parameters(params)
          values = params.slice(*PARAMETERS)
          values[:reasoning_effort] ||= fields(params[:reasoning])[:effort]
          values = values.select { |_, value| simple?(value) }
          values unless values.empty?
        end

        def simple?(value)
          case value
          when String, Symbol, Numeric, true, false then true
          else false
          end
        end

        module Chat
          NAME = "openai.chat.completions"
          TYPE = :generation

          def self.input(params)
            params[:tools] ? params.slice(:messages, :tools) : params[:messages]
          end

          def self.accumulator
            Accumulators::Chat.new
          end

          def self.output(response)
            messages = response[:choices].to_a.map { |choice| Operations.fields(choice)[:message] }
            messages.size > 1 ? messages : messages.first
          end
        end

        module Embeddings
          NAME = "openai.embeddings"
          TYPE = :embedding

          def self.input(params)
            params[:input]
          end

          # The vectors are large and say nothing to a reader, so only their number and size are kept.
          def self.output(response)
            data = response[:data].to_a
            return if data.empty?

            { count: data.size, dimensions: dimensions(Operations.fields(data.first)[:embedding]) }.compact
          end

          # @param vector [Array<Float>, String] a String is 32-bit floats in base64
          def self.dimensions(vector)
            case vector
            when Array then vector.size
            when String then vector.unpack1("m").bytesize / 4
            end
          end
        end

        module Responses
          NAME = "openai.responses"
          TYPE = :generation

          def self.input(params)
            params[:instructions] || params[:tools] ? params.slice(:input, :instructions, :tools) : params[:input]
          end

          def self.accumulator
            Accumulators::Responses.new
          end

          def self.output(response)
            response[:output]
          end
        end
      end
    end
  end
end
