# frozen_string_literal: true

require "opentelemetry/sdk"
require "opentelemetry/exporter/otlp"

require_relative "propagation"
require_relative "version"

module RubyLangfuse
  # Sends spans to Langfuse in batches, from a thread. The {Client} creates it, but it can also be added by hand to a
  # TracerProvider, to send only the spans of other OpenTelemetry libraries.
  class SpanProcessor < OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor
    TRACER_NAME = "langfuse-sdk"
    EXPORT_PATH = "/api/public/otel/v1/traces"
    MAX_QUEUE_SIZE = 2048

    DEFAULT_FILTER = lambda do |span|
      span.instrumentation_scope.name == TRACER_NAME ||
        span.attributes.any? { |name, _| name.start_with?("gen_ai.") }
    end

    # @param config [Configuration]
    def initialize(config)
      @logger = config.logger
      @filter = config.should_export_span || DEFAULT_FILTER
      @defaults = { Attributes::ENVIRONMENT => config.environment, Attributes::RELEASE => config.release }.compact
      @exported_ids = Set.new
      @exported_ids_mutex = Mutex.new
      super(
        config.span_exporter || exporter(config),
        schedule_delay: config.flush_interval * 1000.0,
        max_export_batch_size: config.flush_at,
        max_queue_size: [MAX_QUEUE_SIZE, config.flush_at].max
      )
    end

    def on_start(span, parent_context)
      super
      # What was given to the span itself wins.
      attributes = @defaults.merge(Propagation.from(parent_context)).except(*span.attributes.keys)
      attributes[Attributes::IS_APP_ROOT] = true if app_root?(span, parent_context)
      span.add_attributes(attributes) unless attributes.empty?
    end

    def on_finish(span)
      @exported_ids_mutex.synchronize { @exported_ids.delete(span.context.span_id) }
      super if export?(span)
    end

    private

    # Whether the span is the first one of its trace that Langfuse receives. Its parent may be a span that is not sent,
    # as the one of a web request, and Langfuse has to know that it should not wait for it.
    def app_root?(span, parent_context)
      return false unless export?(span)

      parent_id = OpenTelemetry::Trace.current_span(parent_context).context.span_id
      @exported_ids_mutex.synchronize do
        @exported_ids.add(span.context.span_id)
        !@exported_ids.include?(parent_id)
      end
    end

    def export?(span)
      @filter.call(span)
    rescue StandardError => e
      @logger.error("should_export_span failed, so the span #{span.name.inspect} is not sent: #{e.message}")
      false
    end

    def exporter(config)
      OpenTelemetry::Exporter::OTLP::Exporter.new(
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
