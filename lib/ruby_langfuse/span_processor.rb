# frozen_string_literal: true

require "opentelemetry/sdk"
require "opentelemetry/exporter/otlp"

require_relative "attributes"
require_relative "baggage"
require_relative "delivery"
require_relative "enriching_exporter"
require_relative "propagation"
require_relative "splitting_exporter"
require_relative "version"

module RubyLangfuse
  # Sends spans to Langfuse in batches, from a thread. The {Client} creates it, but it can also be added by hand to a
  # TracerProvider, to send only the spans of other OpenTelemetry libraries.
  class SpanProcessor < OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor
    TRACER_NAME = "langfuse-sdk"
    # Not all of the spans of RubyLLM have gen_ai.* attributes, as the ones of code execution.
    RUBY_LLM_TRACER_NAME = "ruby_llm"
    EXPORT_PATH = "/api/public/otel/v1/traces"
    MAX_QUEUE_SIZE = 2048

    DEFAULT_FILTER = lambda do |span|
      [TRACER_NAME, RUBY_LLM_TRACER_NAME].include?(span.instrumentation_scope.name) ||
        span.attributes.any? { |name, _| name.start_with?("gen_ai.") }
    end

    # @param config [Configuration]
    def initialize(config)
      @logger = config.logger
      @mask = config.mask
      @filter = config.should_export_span || DEFAULT_FILTER
      @defaults = { Attributes::ENVIRONMENT => config.environment, Attributes::RELEASE => config.release }.compact
      @delivery = Delivery.new(logger: config.logger)
      @exported_ids = Set.new
      @exported_ids_mutex = Mutex.new
      @shut_down = false
      super(
        enriching(config.span_exporter || exporter(config)),
        schedule_delay: config.flush_interval * 1000.0,
        max_export_batch_size: config.flush_at,
        max_queue_size: [MAX_QUEUE_SIZE, config.flush_at].max,
        metrics_reporter: @delivery
      )
    end

    # A provider keeps its processors, so this one is still told about spans after it is shut down.
    def shutdown(timeout: nil)
      @shut_down = true
      super
    end

    def on_start(span, parent_context)
      return if @shut_down

      super
      # What was given to the span itself wins.
      attributes = @defaults.merge(Propagation.effective(parent_context)).except(*span.attributes.keys)
      attributes[Attributes::IS_APP_ROOT] = true if app_root?(span, parent_context)
      span.add_attributes(attributes) unless attributes.empty?
    end

    def on_finish(span)
      return if @shut_down

      @exported_ids_mutex.synchronize { @exported_ids.delete(span.context.span_id) }
      return unless export?(span)

      @delivery.expect if span.context.trace_flags.sampled?
      super
    end

    # @return [Boolean] whether the span, which has not ended, is one that is sent to Langfuse
    def sends?(span)
      span.recording? && span.context.trace_flags.sampled? &&
        @exported_ids_mutex.synchronize { @exported_ids.include?(span.context.span_id) }
    end

    # Sends every span that ended, and waits for the ones that the thread is sending, which force_flush does not.
    #
    # @param timeout [Numeric, nil] in seconds
    # @return [Boolean] whether they were sent, and none was lost since the last call
    def deliver(timeout: nil)
      start = OpenTelemetry::Common::Utilities.timeout_timestamp
      flushed = force_flush(timeout:) == OpenTelemetry::SDK::Trace::Export::SUCCESS
      flushed &&= @delivery.wait(timeout: OpenTelemetry::Common::Utilities.maybe_timeout(timeout, start))
      lost = @delivery.take_loss
      flushed && !lost
    end

    private

    # Whether the span is the first one of its trace that Langfuse receives. Its parent may be a span that is not sent,
    # as the one of a web request, and Langfuse has to know that it should not wait for it.
    def app_root?(span, parent_context)
      return false unless export?(span)

      parent_id = OpenTelemetry::Trace.current_span(parent_context).context.span_id
      @exported_ids_mutex.synchronize do
        @exported_ids.add(span.context.span_id)
        !@exported_ids.include?(parent_id) && !claimed?(span, parent_context)
      end
    end

    # Whether an upstream service says that it sent the root of the trace of the span.
    def claimed?(span, parent_context)
      OpenTelemetry::Baggage.value(Baggage::TRACE_ID, context: parent_context) == span.context.hex_trace_id
    end

    def export?(span)
      @filter.call(span)
    rescue StandardError => e
      @logger.error("should_export_span failed, so the span #{span.name.inspect} is not sent: #{e.message}")
      false
    end

    # The superclass cannot tell that a wrapped exporter is not one.
    def enriching(exporter)
      unless OpenTelemetry::Common::Utilities.valid_exporter?(exporter)
        raise ArgumentError, "exporter #{exporter.inspect} does not appear to be a valid exporter"
      end

      EnrichingExporter.new(exporter, logger: @logger, mask: @mask)
    end

    def exporter(config)
      SplittingExporter.new(
        delivery: @delivery,
        endpoint: "#{config.base_url.chomp("/")}#{EXPORT_PATH}",
        headers: {
          "Authorization" => "Basic #{["#{config.public_key}:#{config.secret_key}"].pack("m0")}",
          "x-langfuse-sdk-name" => "ruby",
          "x-langfuse-sdk-version" => VERSION,
          "x-langfuse-public-key" => config.public_key,
          # Without it, the data shows up in Langfuse only after about 10 minutes.
          "x-langfuse-ingestion-version" => "4"
        },
        compression: "gzip",
        timeout: config.timeout
      )
    end
  end
end
