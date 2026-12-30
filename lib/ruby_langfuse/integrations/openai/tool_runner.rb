# frozen_string_literal: true

require_relative "call"

module RubyLangfuse
  module Integrations
    module OpenAI
      # The agent observation of a run_tools loop. Its rounds are generations of their own, so it has no model and no
      # usage, which Langfuse would count twice.
      #
      # @api private
      class ToolRunnerCall < Call
        NAME = "openai.chat.completions.run_tools"
        TYPE = :agent

        def self.trace(client, params)
          new(client, self, params).run { yield traced(client, params) }
        end

        # @return [Hash] a copy of the params whose handlers record a tool observation for each call. What is not a
        #   handler stays as it is, so that the openai gem raises its own errors.
        def self.traced(client, params)
          # Without the key, the gem tells that it is missing.
          return params unless params.key?(:tool_handlers) && params[:tool_handlers].respond_to?(:to_h)

          handlers = params[:tool_handlers].to_h.to_h do |name, handler|
            [name, handler.respond_to?(:call) ? tool(client, name, handler) : handler]
          end
          params.merge(tool_handlers: handlers)
        rescue StandardError => e
          client.config.logger.warn("Could not trace the tools of OpenAI: #{e.class}: #{e.message}")
          params
        end

        def self.tool(client, name, handler)
          lambda do |arguments|
            client.observe(name, as_type: :tool, input: arguments, capture_output: false) do |observation|
              handler.call(arguments).tap { observation.update(output: it) }
            end
          end
        end
        private_class_method :traced, :tool

        private

        def record_request(params)
          safely do
            @observation.update(input: Operations::Chat.input(params), metadata: { model: params[:model] }.compact)
          end
        end

        def record(response)
          safely { @observation.update(output: Operations::Chat.output(Operations.fields(response))) }
        end
      end
    end
  end
end
