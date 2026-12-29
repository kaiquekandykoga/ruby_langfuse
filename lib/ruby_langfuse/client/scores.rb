# frozen_string_literal: true

require "securerandom"

require_relative "../serializer"

module RubyLangfuse
  class Client
    # The methods of {Client} for scores.
    module Scores
      # Scores a trace, an observation, a session or a dataset run. It is sent later, from a thread.
      #
      # @param name [String]
      # @param value [Numeric, Boolean, String]
      # @param data_type [String, nil] NUMERIC, BOOLEAN, CATEGORICAL, TEXT or CORRECTION. By default it depends on the
      #   value, and text is CATEGORICAL.
      # @param id [String] a score with an id that exists already, and the same timestamp, replaces it
      # @param config_id [String, nil] the score config, which defines the data type
      # @return [String, nil] the id of the score, or nil when tracing is disabled
      def create_score(name:, value:, trace_id: nil, observation_id: nil, session_id: nil, dataset_run_id: nil,
                       data_type: nil, comment: nil, metadata: nil, config_id: nil, environment: config.environment,
                       id: SecureRandom.uuid, timestamp: Time.now)
        unless trace_id || session_id || dataset_run_id
          raise ArgumentError, "a score needs a trace_id, a session_id or a dataset_run_id"
        end
        return unless config.tracing?

        data_type ||= default_data_type(value) unless config_id
        value = { true => 1, false => 0 }.fetch(value, value)
        score = { id:, name:, value:, traceId: trace_id, observationId: observation_id, sessionId: session_id,
                  datasetRunId: dataset_run_id, dataType: data_type&.to_s&.upcase, comment:, metadata:,
                  configId: config_id, environment:, timestamp: }.compact
        # A copy, or what the caller changes before it is sent would be sent too.
        @scores.push(Serializer.plain(score))
        id
      end

      private

      def default_data_type(value)
        case value
        when true, false then "BOOLEAN"
        when Numeric then "NUMERIC"
        else "CATEGORICAL"
        end
      end
    end
  end
end
