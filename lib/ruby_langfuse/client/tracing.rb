# frozen_string_literal: true

require "digest"
require "opentelemetry"

require_relative "../attributes"
require_relative "../observation"
require_relative "../propagation"

module RubyLangfuse
  class Client
    # The methods of {Client} that create observations and identify traces.
    module Tracing
      # Runs the block with a new observation, which is the parent of the ones created inside. An exception marks the
      # observation as failed and is raised again.
      #
      # @param name [String]
      # @param as_type [Symbol, String] one of {Observation::TYPES}
      # @param capture_output [Boolean] whether the result of the block becomes the output, when it is not nil and no
      #   output was set on the observation
      # @param options what {start_observation} accepts
      # @yieldparam observation [Observation]
      # @return [Object] the result of the block
      def observe(name, as_type: :span, capture_output: config.capture_output, **)
        observation = start_observation(name, as_type:, **)
        begin
          result = observation.activate { yield observation }
          observation.capture(result) if capture_output
          result
        rescue Exception => e # rubocop:disable Lint/RescueException
          observation.fail(e)
          raise
        ensure
          observation.end
        end
      end

      # Starts an observation that has to be ended with {Observation#end}. It is created inside of the current one, but
      # does not become the current one.
      #
      # @param name [String]
      # @param as_type [Symbol, String] one of {Observation::TYPES}
      # @param trace_id [String, nil] 32 hexadecimal digits, to use a trace that is not the current one
      # @param parent_observation_id [String, nil] 16 hexadecimal digits, the parent in the trace of trace_id
      # @param start_time [Time, nil] now, when it is not given
      # @param fields what {Observation#update} accepts
      # @return [Observation]
      def start_observation(name, as_type: :span, trace_id: nil, parent_observation_id: nil, start_time: nil, **fields)
        media = []
        attributes = { Attributes::TYPE => type_name(as_type), **build_attributes(media, **fields) }
        attributes[Attributes::AS_ROOT] = true if trace_id && !parent_observation_id
        span = @tracer.start_span(name.to_s, with_parent: parent_context(trace_id, parent_observation_id),
                                             start_timestamp: start_time, attributes:)
        queue_media(media, span)
        Observation.new(self, span, metadata: fields[:metadata], output: fields[:output])
      end

      # Records something that has no duration.
      #
      # @param options what {start_observation} accepts
      # @return [Observation]
      def create_event(name, **)
        start_observation(name, as_type: :event, **).end
      end

      # Adds attributes to the current observation and to every one that is created during the block. Values have at
      # most 200 characters. Langfuse needs them on each observation, so call it as early as possible.
      #
      # A new thread or fiber starts without them: see {bind_context}.
      #
      # @param user_id [String]
      # @param session_id [String] groups traces, as the ones of a conversation
      # @param trace_name [String]
      # @param version [String]
      # @param environment [String]
      # @param tags [Array<String>] added to the ones of an outer block
      # @param metadata [Hash] merged with the one of an outer block
      # @param prompt [Prompt] linked to the generations, as the ones that another library creates
      # @param as_baggage [Boolean] whether to also put them in the OpenTelemetry baggage during the block, so that
      #   HTTP instrumentation with a baggage propagator sends them to the services that are called. They go in clear,
      #   in HTTP headers, also to third parties: use it only when you trust every service that is called.
      # @return [Object] the result of the block
      def propagate_attributes(as_baggage: false, **, &)
        Propagation.with(Propagation.build(logger: config.logger, **), as_baggage:, &)
      end

      # The headers to add to a request to another service, so that what it does is part of the current trace and gets
      # the attributes of {propagate_attributes}: traceparent, tracestate and baggage, which keeps the entries that the
      # application has. It is not needed with OpenTelemetry HTTP instrumentation, which sends the headers itself.
      #
      # The attributes are always in them, whatever as_baggage was, and go in clear: send them only to services that
      # you trust.
      #
      # @return [Hash{String => String}] empty when there is nothing to send
      def propagation_headers
        claim = @processor ? @processor.sends?(OpenTelemetry::Trace.current_span) : false
        Propagation.headers(OpenTelemetry::Context.current, claim:)
      end

      # Runs the block in the context of a request from another service, so that its observations are part of the trace
      # of the caller and get its attributes. See {propagation_headers}.
      #
      # What the caller says is believed, also about the user and the session: use it only for requests from services
      # that you trust.
      #
      # @param headers [Hash, #each_pair, #to_h] the headers of the request, or a Rack env. Names have any case. When
      #   they are missing or invalid, the block only runs.
      # @return [Object] the result of the block
      def continue_trace(headers)
        context = Propagation.extract(headers, OpenTelemetry::Context.current)
        OpenTelemetry::Context.with_current(context) { yield }
      end

      # For code that is deep inside of a block of {observe}, as in
      # current_observation&.update(metadata: { attempts: 2 }).
      #
      # A new thread or fiber starts without one: see {bind_context}.
      #
      # @return [Observation, nil] the innermost observation of this gem whose block is running
      def current_observation
        Observation.current
      end

      # The context of OpenTelemetry belongs to the current fiber, so a new thread or fiber, as one of a pool, starts
      # without the current observation, the trace and the attributes of {propagate_attributes}. This takes them along,
      # as in Thread.new(&bind_context { work }).
      #
      # @return [Proc] that runs the block in the context of the moment of this call, with its own arguments, and
      #   returns what the block returns
      # @raise [ArgumentError] without a block
      def bind_context(&block)
        raise ArgumentError, "bind_context needs a block" unless block

        context = OpenTelemetry::Context.current
        proc do |*arguments, **options|
          OpenTelemetry::Context.with_current(context) { block.call(*arguments, **options) }
        end
      end

      # @return [String, nil] the id of the current trace
      def current_trace_id
        context = OpenTelemetry::Trace.current_span.context
        context.hex_trace_id if context.valid?
      end

      # @return [String, nil] the id of the current observation
      def current_observation_id
        context = OpenTelemetry::Trace.current_span.context
        context.hex_span_id if context.valid?
      end

      # @param seed [String, nil] the same seed gives the same id, to find a trace by an id of the application
      # @return [String] an id for the trace_id of {start_observation}
      def create_trace_id(seed: nil)
        seed ? Digest::SHA256.hexdigest(seed.to_s)[0, 32] : OpenTelemetry::Trace.generate_trace_id.unpack1("H*")
      end

      # @return [String] the page of a trace. The first call makes a request, to get the id of the project.
      def trace_url(trace_id)
        "#{config.base_url.chomp("/")}/project/#{project_id}/traces/#{trace_id}"
      end

      # @api private
      # @param media [Array, nil] gets each media of the fields, with its field
      def build_attributes(media = nil, **)
        Attributes.build(mask: config.mask, media: media && media_replacer(media), **)
      end

      private

      # @return [String] of the project of the keys
      def project_id
        @project_id ||= api.get("/api/public/projects").fetch("data").first.fetch("id")
      end

      def type_name(type)
        name = type.to_s
        return name if Observation::TYPES.include?(name)

        raise ArgumentError, "unknown type #{type.inspect}, expected one of #{Observation::TYPES.join(", ")}"
      end

      # @return [OpenTelemetry::Context, nil] nil for the current one
      def parent_context(trace_id, parent_observation_id)
        raise ArgumentError, "parent_observation_id needs a trace_id" if parent_observation_id && !trace_id
        return unless trace_id

        span_context = OpenTelemetry::Trace::SpanContext.new(
          trace_id: binary_id(trace_id, 32),
          span_id: parent_observation_id ? binary_id(parent_observation_id, 16) : OpenTelemetry::Trace.generate_span_id,
          trace_flags: OpenTelemetry::Trace::TraceFlags::SAMPLED,
          remote: true
        )
        OpenTelemetry::Trace.context_with_span(OpenTelemetry::Trace.non_recording_span(span_context))
      end

      def binary_id(id, length)
        return [id].pack("H*") if id.match?(/\A(?!0+\z)\h{#{length}}\z/)

        raise ArgumentError, "#{id.inspect} is not an id of #{length} hexadecimal digits"
      end
    end
  end
end
