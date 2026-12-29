# frozen_string_literal: true

require "opentelemetry"

require_relative "attributes"
require_relative "configuration"

module RubyLangfuse
  # How the attributes of Langfuse travel in the OpenTelemetry baggage, with the names that the Python and JavaScript
  # SDKs use.
  module Baggage
    KEYS = {
      "langfuse_user_id" => Attributes::USER_ID,
      "langfuse_session_id" => Attributes::SESSION_ID,
      "langfuse_version" => Attributes::VERSION,
      "langfuse_trace_name" => Attributes::TRACE_NAME,
      "langfuse_environment" => Attributes::ENVIRONMENT,
      "langfuse_prompt_name" => Attributes::PROMPT_NAME,
      "langfuse_prompt_version" => Attributes::PROMPT_VERSION,
      "langfuse_tags" => Attributes::TRACE_TAGS
    }.freeze
    METADATA_PREFIX = "langfuse_metadata_"
    # Claims that an upstream service sent the root of the trace with this id. It never becomes an attribute.
    TRACE_ID = "langfuse_trace_id"

    module_function

    # The baggage comes from other services, so what Langfuse would not accept is left out.
    #
    # @return [Hash{String => Object}] the attributes that the baggage of the context has
    def attributes(context)
      OpenTelemetry::Baggage.values(context:).each_with_object({}) do |(key, value), attributes|
        name = attribute_name(key)
        value = name && attribute_value(name, value)
        attributes[name] = value if value
      end
    end

    # @return [OpenTelemetry::Context] the context with the attributes in its baggage too
    def add(context, attributes)
      OpenTelemetry::Baggage.build(context:) do |baggage|
        attributes.each do |name, value|
          key = key_of(name)
          baggage.set_value(key, Array(value).join(",")) if key
        end
      end
    end

    def key_of(name)
      return KEYS.key(name) unless name.start_with?("#{Attributes::TRACE_METADATA}.")

      "#{METADATA_PREFIX}#{name.delete_prefix("#{Attributes::TRACE_METADATA}.")}"
    end
    private_class_method :key_of

    def attribute_name(key)
      key = text(key)
      return KEYS[key] unless key&.start_with?(METADATA_PREFIX) && key != METADATA_PREFIX

      "#{Attributes::TRACE_METADATA}.#{key.delete_prefix(METADATA_PREFIX)}"
    end
    private_class_method :attribute_name

    def attribute_value(name, value)
      value = text(value)
      return if value.nil?

      case name
      when Attributes::TRACE_TAGS then tags(value)
      when Attributes::PROMPT_VERSION then Integer(value, 10) if short?(value) && value.match?(/\A\d+\z/)
      when Attributes::ENVIRONMENT then value if value.match?(Configuration::ENVIRONMENT_FORMAT)
      else value if short?(value)
      end
    end
    private_class_method :attribute_value

    # The limit is for each tag, as in {Client#propagate_attributes}, and not for all of them together.
    def tags(value)
      tags = value.split(",").select { |tag| !tag.empty? && short?(tag) }
      tags unless tags.empty?
    end
    private_class_method :tags

    def short?(value)
      value.length <= Propagation::MAX_LENGTH
    end
    private_class_method :short?

    # A header may arrive as bytes, which need not be UTF-8.
    #
    # @return [String, nil] nil when it is not a text, or is empty
    def text(value)
      return unless value.is_a?(String) && !value.empty?

      value = value.dup.force_encoding(Encoding::UTF_8)
      value if value.valid_encoding?
    end
    private_class_method :text
  end
end
