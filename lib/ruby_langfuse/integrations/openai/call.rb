# frozen_string_literal: true

require_relative "operations"
require_relative "stream"
require_relative "usage"

module RubyLangfuse
  module Integrations
    module OpenAI
      # The observation of one request.
      #
      # @api private
      class Call
        attr_reader :logger

        def self.trace(client, operation, params)
          new(client, operation, params).run { yield }
        end

        def self.trace_stream(client, operation, params)
          new(client, operation, params).run_stream { yield }
        end

        def initialize(client, operation, params)
          @operation = operation
          @logger = client.config.logger
          @observation = client.start_observation(operation::NAME, as_type: operation::TYPE)
          record_request(params)
        end

        # The observation is the current one only during the request.
        def run
          response = @observation.activate { yield }
          record(response)
          response
        rescue Exception => e # rubocop:disable Lint/RescueException
          fail_with(e)
          raise
        ensure
          @observation.end
        end

        # The observation ends when the stream does. It is not the current one while the stream is read, which may
        # happen elsewhere, as in another fiber.
        def run_stream
          stream = @observation.activate { yield }
          safely { Stream.new(self, @operation.accumulator).follow(stream) }
          stream
        rescue Exception => e # rubocop:disable Lint/RescueException
          fail_with(e)
          @observation.end
          raise
        end

        def first_token
          @observation.update(completion_start_time: Time.now)
        end

        def fail_with(exception)
          @failed = true
          @observation.fail(exception)
        end

        def finish(response)
          record(response)
          @observation.end
        end

        # What goes wrong while tracing is logged, and does not reach the caller.
        def safely
          yield
        rescue StandardError => e
          @logger.warn("Could not trace a call of OpenAI: #{e.class}: #{e.message}")
          nil
        end

        private

        def record_request(params)
          safely do
            params = Operations.fields(params)
            @observation.update(input: @operation.input(params), model: params[:model],
                                model_parameters: Operations.model_parameters(params))
          end
          # On its own, as the input is recorded even when this fails.
          safely { @observation.update(metadata: Operations.request_metadata(Operations.fields(params))) }
        end

        # One part that cannot be read does not lose the others.
        def record(response)
          data = safely { Operations.fields(response) } || {}
          safely { @observation.update(output: @operation.output(data), model: data[:model]) }
          safely { @observation.update(usage_details: Usage.details(Operations.fields(data[:usage]))) }
          safely { @observation.update(metadata: @operation.metadata(data)) }
          safely { record_cut(data) }
          safely { record_failure(data) }
        end

        # A request that failed stays an error.
        def record_cut(data)
          message = @operation.cut(data)
          @observation.update(level: "WARNING", status_message: message) if message && !@failed
        end

        # A response can fail without an exception, as at the end of a stream.
        def record_failure(data)
          return unless data[:status].to_s == "failed"

          @observation.update(level: "ERROR", status_message: Operations.fields(data[:error])[:message])
        end
      end
    end
  end
end
