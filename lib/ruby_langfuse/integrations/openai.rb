# frozen_string_literal: true

require_relative "openai/accumulators"
require_relative "openai/call"
require_relative "openai/tool_runner"

module RubyLangfuse
  module Integrations
    # Traces the official openai gem, which this gem does not depend on. It is not required here: the caller has it.
    #
    # @api private
    module OpenAI
      module ChatCompletions
        def create(params)
          Call.trace(@ruby_langfuse, Operations::Chat, params) { super }
        end

        def stream_raw(params)
          Call.trace_stream(@ruby_langfuse, Operations::Chat, params) { super }
        end

        def stream(params)
          Call.trace_stream(@ruby_langfuse, Operations::Chat, params) { super }
        end

        def run_tools(**params)
          ToolRunnerCall.trace(@ruby_langfuse, params) { |traced| super(**traced) }
        end

        # What run_tools calls for each of its rounds.
        def create_for_tool_runner(params)
          Call.trace(@ruby_langfuse, Operations::Chat, params) { super }
        end
      end

      module Responses
        def create(params = {})
          Call.trace(@ruby_langfuse, Operations::Responses, params) { super }
        end

        def stream_raw(params = {})
          Call.trace_stream(@ruby_langfuse, Operations::Responses, params) { super }
        end

        def stream(params)
          Call.trace_stream(@ruby_langfuse, Operations::Responses, params) { super }
        end
      end

      module Embeddings
        def create(params)
          Call.trace(@ruby_langfuse, Operations::Embeddings, params) { super }
        end
      end

      def self.instrument(openai, client)
        unless official?(openai)
          raise ArgumentError, "#{openai.class} is not a client of the official openai gem (OpenAI::Client)"
        end

        trace(openai.chat.completions, ChatCompletions, client)
        trace(openai.responses, Responses, client)
        trace(openai.embeddings, Embeddings, client)
        openai
      end

      # The methods must not take arguments: in the ruby-openai gem, chat and embeddings are requests.
      def self.official?(openai)
        reader?(openai, :chat) && reader?(openai.chat, :completions) && reader?(openai, :responses) &&
          reader?(openai, :embeddings)
      end

      def self.reader?(object, name)
        object.respond_to?(name) && object.method(name).parameters.empty?
      end

      def self.trace(resource, methods, client)
        resource.instance_variable_set(:@ruby_langfuse, client)
        resource.extend(methods)
      end
      private_class_method :official?, :reader?, :trace
    end
  end
end
