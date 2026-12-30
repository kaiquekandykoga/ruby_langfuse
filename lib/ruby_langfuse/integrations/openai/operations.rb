# frozen_string_literal: true

module RubyLangfuse
  module Integrations
    module OpenAI
      # What is recorded of the requests and responses of each endpoint.
      #
      # @api private
      module Operations
        PARAMETERS = %i[temperature top_p max_tokens max_completion_tokens max_output_tokens frequency_penalty
                        presence_penalty seed reasoning_effort verbosity service_tier n parallel_tool_calls
                        max_tool_calls logprobs top_logprobs truncation store background tool_choice stop dimensions
                        encoding_format].freeze

        REQUEST_METADATA = %i[metadata user safety_identifier previous_response_id conversation response_format
                              text].freeze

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

        # What else the request says. tool_choice and stop are model parameters when they are simple.
        #
        # @return [Hash, nil]
        def request_metadata(params)
          values = params.slice(*REQUEST_METADATA)
          %i[response_format text].each { values[it] = schema(values[it]) if values.key?(it) }
          %i[tool_choice stop].each { values[it] = params[it] unless simple?(params[it]) }
          values.compact!
          values unless values.empty?
        end

        # The class of a structured output says more as the schema that is sent.
        def schema(format)
          format.respond_to?(:to_json_schema) ? format.to_json_schema : format
        end

        # @return [Hash, nil] the values that are not nil
        def present(values)
          values = values.compact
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
          # The finish reasons of an answer that is not whole.
          CUT = %w[length content_filter].freeze

          def self.input(params)
            params[:tools] ? params.slice(:messages, :tools) : params[:messages]
          end

          def self.metadata(response)
            reasons = finish_reasons(response).uniq
            Operations.present(response_id: response[:id], finish_reason: reasons.size > 1 ? reasons : reasons.first,
                               service_tier: response[:service_tier],
                               system_fingerprint: response[:system_fingerprint])
          end

          # @return [String, nil] why the answer is not whole
          def self.cut(response)
            reason = finish_reasons(response).find { CUT.include?(it) }
            "The answer was cut: finish_reason #{reason}" if reason
          end

          def self.finish_reasons(response)
            response[:choices].to_a.filter_map { |choice| Operations.fields(choice)[:finish_reason]&.to_s }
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

          def self.metadata(_response)
            nil
          end

          def self.cut(_response)
            nil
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

          # The keys that make the input more than the text or items of params[:input].
          CONTEXT = %i[instructions tools prompt].freeze

          def self.input(params)
            params.values_at(*CONTEXT).any? ? params.slice(:input, *CONTEXT) : params[:input]
          end

          def self.metadata(response)
            Operations.present(response_id: response[:id], service_tier: response[:service_tier],
                               status: response[:status], incomplete_details: response[:incomplete_details])
          end

          def self.cut(response)
            return unless response[:status].to_s == "incomplete"

            reason = Operations.fields(response[:incomplete_details])[:reason]
            "The response is incomplete#{": #{reason}" if reason}"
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
