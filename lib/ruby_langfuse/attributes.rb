# frozen_string_literal: true

require_relative "serializer"

module RubyLangfuse
  # The names that Langfuse gives to the attributes of spans, and how the fields of an observation become attributes.
  # See https://langfuse.com/integrations/native/opentelemetry#property-mapping
  module Attributes
    TRACE_NAME = "langfuse.trace.name"
    TRACE_TAGS = "langfuse.trace.tags"
    TRACE_METADATA = "langfuse.trace.metadata"
    USER_ID = "user.id"
    SESSION_ID = "session.id"

    TYPE = "langfuse.observation.type"
    INPUT = "langfuse.observation.input"
    OUTPUT = "langfuse.observation.output"
    METADATA = "langfuse.observation.metadata"
    LEVEL = "langfuse.observation.level"
    STATUS_MESSAGE = "langfuse.observation.status_message"
    MODEL = "langfuse.observation.model.name"
    MODEL_PARAMETERS = "langfuse.observation.model.parameters"
    USAGE_DETAILS = "langfuse.observation.usage_details"
    COST_DETAILS = "langfuse.observation.cost_details"
    COMPLETION_START_TIME = "langfuse.observation.completion_start_time"
    EXCEPTION_TYPE = "#{METADATA}.exception_type".freeze
    EXCEPTION_STACKTRACE = "#{METADATA}.exception_stacktrace".freeze
    PROMPT_NAME = "langfuse.observation.prompt.name"
    PROMPT_VERSION = "langfuse.observation.prompt.version"

    ENVIRONMENT = "langfuse.environment"
    RELEASE = "langfuse.release"
    VERSION = "langfuse.version"
    AS_ROOT = "langfuse.internal.as_root"
    IS_APP_ROOT = "langfuse.internal.is_app_root"

    EXPERIMENT_ID = "langfuse.experiment.id"
    EXPERIMENT_NAME = "langfuse.experiment.name"
    EXPERIMENT_METADATA = "langfuse.experiment.metadata"
    EXPERIMENT_DATASET_ID = "langfuse.experiment.dataset.id"
    EXPERIMENT_ITEM_ID = "langfuse.experiment.item.id"
    EXPERIMENT_ITEM_METADATA = "langfuse.experiment.item.metadata"
    EXPERIMENT_ITEM_ROOT_OBSERVATION_ID = "langfuse.experiment.item.root_observation_id"
    EXPERIMENT_DESCRIPTION = "langfuse.experiment.description"
    EXPERIMENT_ITEM_EXPECTED_OUTPUT = "langfuse.experiment.item.expected_output"
    EXPERIMENT_ITEM_VERSION = "langfuse.experiment.item.version"

    # Of the semantic conventions of OpenTelemetry, which other libraries use.
    ERROR_TYPE = "error.type"
    TIME_TO_FIRST_CHUNK = "gen_ai.response.time_to_first_chunk"

    LEVELS = %w[DEBUG DEFAULT WARNING ERROR].freeze
    MASK_FAILED = "<fully masked due to failed mask function>"

    module_function

    # Fields that are nil are left out, so that an update does not erase what was set before.
    #
    # @param mask [#call, nil]
    # @param media [#call, nil] receives a masked input, output or metadata, and its field, and returns the attribute
    # @return [Hash{String => Object}]
    def build(mask: nil, media: nil, input: nil, output: nil, metadata: nil, level: nil, status_message: nil,
              version: nil, model: nil, model_parameters: nil, usage_details: nil, cost_details: nil,
              completion_start_time: nil, prompt: nil)
      {
        INPUT => masked(input, mask, field: "input", media:),
        OUTPUT => masked(output, mask, field: "output", media:),
        # One JSON object, and not an attribute for each key: Langfuse decodes the values of such attributes only when
        # they come from its Python and JavaScript SDKs.
        METADATA => masked(metadata, mask, field: "metadata", media:),
        LEVEL => level && level_name(level),
        STATUS_MESSAGE => dump(status_message),
        VERSION => dump(version),
        MODEL => dump(model),
        MODEL_PARAMETERS => dump(model_parameters),
        USAGE_DETAILS => dump(usage_details),
        COST_DETAILS => dump(cost_details),
        COMPLETION_START_TIME => time(completion_start_time),
        **prompt_link(prompt)
      }.compact
    end

    # @return [Hash] what links a generation to the version of a prompt
    def prompt_link(prompt)
      return {} if prompt.nil? || prompt.fallback?

      { PROMPT_NAME => prompt.name, PROMPT_VERSION => prompt.version }
    end

    def level_name(level)
      name = level.to_s.upcase
      return name if LEVELS.include?(name)

      raise ArgumentError, "unknown level #{level.inspect}, expected one of #{LEVELS.join(", ")}"
    end

    # @api private
    # @param media [#call, nil] receives the masked value and its field, and returns the attribute
    # @return [String, nil] the value as an attribute, after the mask
    def masked(value, mask, field: nil, media: nil)
      return if value.nil?

      value = mask.call(value) if mask
      return if value.nil?

      media ? media.call(value, field) : dump(value)
    rescue StandardError
      MASK_FAILED
    end

    def dump(value)
      Serializer.dump(value) unless value.nil?
    end
    private_class_method :dump

    def time(value)
      value.is_a?(Time) ? Serializer.timestamp(value) : dump(value)
    end
    private_class_method :time
  end
end
