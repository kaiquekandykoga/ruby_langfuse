# frozen_string_literal: true

require_relative "attributes"
require_relative "serializer"

module RubyLangfuse
  # Adds to each span, before it is sent, what Langfuse does not read where OpenTelemetry has it: it ignores the events
  # that record exceptions, and the time to the first chunk.
  #
  # The attributes of a span are shared with the other exporters of its provider, so the span that is sent is a copy.
  #
  # @api private
  class EnrichingExporter
    def initialize(exporter, logger:, mask: nil)
      @exporter = exporter
      @logger = logger
      @mask = mask
    end

    def export(spans, timeout: nil) = @exporter.export(spans.map { enriched(it) }, timeout:)

    def force_flush(timeout: nil) = @exporter.force_flush(timeout:)

    def shutdown(timeout: nil) = @exporter.shutdown(timeout:)

    private

    def enriched(data)
      attributes = data.attributes.to_h
      added = failure(data, attributes).merge(completion_start(data, attributes)).except(*attributes.keys)
      return data if added.empty?

      copy = data.dup
      copy.attributes = attributes.merge(added).freeze
      # The exporter takes what is missing from this count for attributes that were dropped.
      copy.total_recorded_attributes += added.size
      copy
    rescue StandardError => e
      # The span matters more than what would be added to it.
      @logger.warn("Could not add to the span #{data.name.inspect}: #{e.class}: #{e.message}")
      data
    end

    # @return [Hash] of the last exception that was recorded, or else of the kind of error that some libraries record
    def failure(data, attributes)
      event = data.events.to_a.reverse_each.find { it.name == "exception" }
      event ? exception(data, event) : error_type(data, attributes)
    end

    def error_type(data, attributes)
      return {} unless error?(data) && data.status.description.to_s.empty?

      { Attributes::STATUS_MESSAGE => attributes[Attributes::ERROR_TYPE] }.compact
    end

    def exception(data, event)
      type, message, stacktrace =
        event.attributes.to_h.values_at("exception.type", "exception.message", "exception.stacktrace")
      added = { Attributes::EXCEPTION_TYPE => type,
                Attributes::EXCEPTION_STACKTRACE => Attributes.masked(stacktrace, @mask) }
      added[Attributes::STATUS_MESSAGE] = [type, message].compact.join(": ") if error?(data) && type
      added.compact
    end

    # @return [Hash] as Langfuse ignores the time to the first chunk, but not the time when it arrived
    def completion_start(data, attributes)
      seconds = attributes[Attributes::TIME_TO_FIRST_CHUNK]
      return {} unless seconds.is_a?(Numeric)

      time = Time.at(Rational(data.start_timestamp + (seconds * 1_000_000_000).round, 1_000_000_000))
      { Attributes::COMPLETION_START_TIME => Serializer.timestamp(time) }
    end

    def error?(data)
      data.status&.code == OpenTelemetry::Trace::Status::ERROR
    end
  end
end
