# frozen_string_literal: true

require "opentelemetry"

require_relative "attributes"

module RubyLangfuse
  # A step of a trace: an LLM call, a tool, a retrieval or any other work. {Client#observe} and
  # {Client#start_observation} create it.
  class Observation
    TYPES = %w[span generation event embedding agent tool chain retriever guardrail evaluator].freeze
    CONTEXT_KEY = OpenTelemetry::Context.create_key("langfuse.observation")
    private_constant :CONTEXT_KEY

    # @api private
    # @return [Observation, nil] see {Client#current_observation}
    def self.current
      OpenTelemetry::Context.current.value(CONTEXT_KEY)
    end

    # @return [OpenTelemetry::Trace::Span]
    attr_reader :span

    # @api private
    def initialize(client, span, metadata: nil, output: nil)
      @client = client
      @span = span
      @metadata = metadata
      # The output is whatever the application has, which may be a BasicObject: no method is called on it.
      @has_output = !nil.equal?(output)
    end

    # @return [String] 32 hexadecimal digits
    def trace_id
      span.context.hex_trace_id
    end

    # @return [String] 16 hexadecimal digits
    def id
      span.context.hex_span_id
    end

    # Sets fields of the observation. Metadata that is a Hash is merged with the one set before.
    #
    # In input, output and metadata, {Media} and base64 data URIs, also the ones in the messages of model providers, are
    # uploaded on their own, and references take their place.
    #
    # @param input [Object] any object that can become JSON
    # @param output [Object] any object that can become JSON
    # @param metadata [Hash]
    # @param level [String, Symbol] DEBUG, DEFAULT, WARNING or ERROR
    # @param status_message [String]
    # @param version [String] the version of the part of the application that does this step
    # @param model [String]
    # @param model_parameters [Hash]
    # @param usage_details [Hash{Symbol => Integer}] tokens, as { input: 10, output: 20 }
    # @param cost_details [Hash{Symbol => Float}] dollars; without it, Langfuse computes the cost from the usage
    # @param completion_start_time [Time] when the first token arrived
    # @param prompt [Prompt] the prompt that was used, to link it to the generation
    # @return [self]
    def update(metadata: nil, **fields)
      @metadata = @metadata.is_a?(Hash) && metadata.is_a?(Hash) ? @metadata.merge(metadata) : metadata || @metadata
      @has_output ||= !nil.equal?(fields[:output])
      media = []
      attributes = @client.build_attributes(media, **fields, metadata: metadata && @metadata)
      span.add_attributes(attributes) unless attributes.empty?
      @client.queue_media(media, span)
      self
    end

    # Makes the result of the block of the observation its output, unless it has one already. An observation says
    # nothing as an output: it is what {#update} returns, so often the last value of a block.
    #
    # @api private
    def capture(result)
      update(output: result) unless @has_output || Observation === result # rubocop:disable Style/CaseEquality
    end

    # Marks the observation as failed.
    # @return [self]
    def fail(exception)
      span.record_exception(exception)
      span.status = OpenTelemetry::Trace::Status.error(exception.class.name.to_s)
      update(level: "ERROR", status_message: "#{exception.class}: #{exception.message}")
    end

    # Ends the observation, which is what sends it. Only the first call counts.
    # @param end_time [Time, nil] now, when it is not given
    # @return [self]
    def end(end_time: nil)
      span.finish(end_timestamp: end_time) if span.recording?
      self
    end

    # Starts an observation inside of this one, that has to be ended by hand.
    # @see Client#start_observation
    def start_observation(name, **)
      activate { @client.start_observation(name, **) }
    end

    # Runs the block with an observation inside of this one.
    # @see Client#observe
    def observe(name, **, &)
      activate { @client.observe(name, **, &) }
    end

    # Makes this the current observation during the block, so that new ones are created inside of it.
    def activate
      OpenTelemetry::Trace.with_span(span) do
        OpenTelemetry::Context.with_value(CONTEXT_KEY, self) { yield }
      end
    end

    # Scores this observation.
    # @see Client#create_score
    def score(name:, value:, **)
      @client.create_score(name:, value:, trace_id:, observation_id: id, **) if sampled?
    end

    # Scores the whole trace.
    # @see Client#create_score
    def score_trace(name:, value:, **)
      @client.create_score(name:, value:, trace_id:, **) if sampled?
    end

    # Whether the observation is sent, and not left out by the sample rate.
    def sampled?
      span.context.trace_flags.sampled?
    end
  end
end
