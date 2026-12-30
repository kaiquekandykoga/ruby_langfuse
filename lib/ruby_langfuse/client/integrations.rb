# frozen_string_literal: true

require_relative "../integrations/openai"

module RubyLangfuse
  class Client
    # The methods of {Client} that trace the calls of other libraries.
    module Integrations
      # Makes this client of the official openai gem record its chat completions, responses and embeddings, also the
      # streamed ones. Only this instance is changed. A stream is recorded once it was read to its end or closed.
      # chat.completions.run_tools is an agent observation, with a generation for each round and a tool observation for
      # each call of a handler.
      #
      # @param openai_client [OpenAI::Client]
      # @return [OpenAI::Client] the same one
      # @raise [ArgumentError] when it does not look like a client of the openai gem
      def trace_openai(openai_client)
        RubyLangfuse::Integrations::OpenAI.instrument(openai_client, self)
      end
    end
  end
end
