# frozen_string_literal: true

require "opentelemetry"

require_relative "attributes"
require_relative "baggage"
require_relative "configuration"
require_relative "serializer"

module RubyLangfuse
  # Attributes that every span created inside of a block gets, such as the user. Langfuse filters and sums by
  # observation, so they must be on each one and not only on the first.
  #
  # They live in the context of OpenTelemetry, which belongs to the current fiber: a new thread starts without them,
  # unless its block is bound with {Client#bind_context}.
  module Propagation
    MAX_LENGTH = 200
    CONTEXT_KEY = OpenTelemetry::Context.create_key("langfuse.propagated")
    # Not the ones of OpenTelemetry.propagation, which the application chooses.
    TRACE_CONTEXT = OpenTelemetry::Trace::Propagation::TraceContext::TextMapPropagator.new
    BAGGAGE = OpenTelemetry::Baggage::Propagation::TextMapPropagator.new
    private_constant :CONTEXT_KEY, :TRACE_CONTEXT, :BAGGAGE

    module_function

    def with(attributes, as_baggage: false)
      context = OpenTelemetry::Context.current
      merged = merge(from(context), attributes)
      current = merge(Baggage.attributes(context), merged).slice(*merged.keys)
      OpenTelemetry::Trace.current_span.add_attributes(current) unless current.empty?
      inner = context.set_value(CONTEXT_KEY, merged.freeze)
      inner = Baggage.add(inner, effective(inner)) if as_baggage
      OpenTelemetry::Context.with_current(inner) { yield }
    end

    # @return [Hash{String => Object}] the attributes that a span created in the context gets
    def from(context)
      context.value(CONTEXT_KEY) || {}
    end

    # @param claim [Boolean] whether to say that Langfuse receives spans of the current trace from this service. A claim
    #   that came in the baggage is passed on in any case.
    # @return [Hash{String => String}] the headers that carry the context to another service
    def headers(context, claim:)
      outgoing = Baggage.add(context, effective(context))
      if claim
        trace_id = OpenTelemetry::Trace.current_span(context).context.hex_trace_id
        outgoing = OpenTelemetry::Baggage.set_value(Baggage::TRACE_ID, trace_id, context: outgoing)
      end
      [TRACE_CONTEXT, BAGGAGE].each_with_object({}) do |propagator, headers|
        propagator.inject(headers, context: outgoing)
      end
    end

    # @return [OpenTelemetry::Context] the context, with what the headers of the caller say
    def extract(headers, context)
      carrier = carrier(headers)
      [TRACE_CONTEXT, BAGGAGE].reduce(context) do |extracted, propagator|
        propagator.extract(carrier, context: extracted)
      end
    rescue StandardError
      # The headers come from outside, and must not fail the request.
      context
    end

    # @return [Hash] the headers with lowercase names, without the prefix of a Rack env
    def carrier(headers)
      headers = headers.to_h unless headers.respond_to?(:each_pair)
      carrier = headers.each_pair.to_h { |name, value| [name.to_s.downcase.delete_prefix("http_"), value] }
      # Python writes a space of the baggage as "+", which OpenTelemetry for Ruby does not decode. A real "+" comes as
      # %2B from every SDK.
      carrier["baggage"] = carrier["baggage"].gsub("+", "%20") if carrier["baggage"].is_a?(String)
      carrier
    end
    private_class_method :carrier

    # What was set in this process wins over what came in the baggage, and the tags of both are kept.
    #
    # @return [Hash{String => Object}] the attributes of the baggage and of {from} together
    def effective(context)
      merge(Baggage.attributes(context), from(context))
    end

    # Values that Langfuse would not accept are dropped with a warning.
    #
    # @return [Hash{String => Object}]
    def build(logger:, user_id: nil, session_id: nil, trace_name: nil, version: nil, environment: nil, tags: nil,
              metadata: nil, prompt: nil)
      values = {
        Attributes::USER_ID => user_id, Attributes::SESSION_ID => session_id,
        Attributes::TRACE_NAME => trace_name, Attributes::VERSION => version
      }
      metadata&.each { |key, value| values["#{Attributes::TRACE_METADATA}.#{key}"] = value }
      values = values.compact.to_h { |name, value| [name, scalar(name, value, logger)] }
      values[Attributes::TRACE_TAGS] = tags && Array(tags).filter_map { |tag| scalar("tags", tag.to_s, logger) }
      values[Attributes::ENVIRONMENT] = environment && environment_name(environment.to_s, logger)
      values.compact.merge(Attributes.prompt_link(prompt))
    end

    def merge(outer, inner)
      outer.merge(inner) do |name, old, new|
        name == Attributes::TRACE_TAGS ? old | new : new
      end
    end
    private_class_method :merge

    def scalar(name, value, logger)
      # Numbers and booleans in metadata keep their type; an id is always text.
      return value if name.start_with?(Attributes::TRACE_METADATA) && primitive?(value)

      text = Serializer.dump(value.is_a?(Symbol) ? value.name : value)
      return text if text.length <= MAX_LENGTH

      logger.warn("#{name} was dropped: it has #{text.length} characters, more than #{MAX_LENGTH}")
      nil
    end
    private_class_method :scalar

    def primitive?(value)
      case value
      when Integer, Float, true, false then true
      else false
      end
    end
    private_class_method :primitive?

    def environment_name(environment, logger)
      return environment if environment.match?(Configuration::ENVIRONMENT_FORMAT)

      logger.warn("The environment #{environment.inspect} was dropped: Langfuse does not accept this name")
      nil
    end
    private_class_method :environment_name
  end
end
