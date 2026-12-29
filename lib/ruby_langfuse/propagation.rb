# frozen_string_literal: true

require "opentelemetry"

require_relative "attributes"
require_relative "configuration"
require_relative "serializer"

module RubyLangfuse
  # Attributes that every span created inside of a block gets, such as the user. Langfuse filters and sums by
  # observation, so they must be on each one and not only on the first.
  #
  # They live in the context of OpenTelemetry, which belongs to the current fiber: a new thread starts without them.
  module Propagation
    MAX_LENGTH = 200
    CONTEXT_KEY = OpenTelemetry::Context.create_key("langfuse.propagated")
    private_constant :CONTEXT_KEY

    module_function

    def with(attributes)
      context = OpenTelemetry::Context.current
      merged = merge(from(context), attributes)
      OpenTelemetry::Trace.current_span.add_attributes(merged) unless merged.empty?
      OpenTelemetry::Context.with_current(context.set_value(CONTEXT_KEY, merged.freeze)) { yield }
    end

    # @return [Hash{String => Object}] the attributes that a span created in the context gets
    def from(context)
      context.value(CONTEXT_KEY) || {}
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
