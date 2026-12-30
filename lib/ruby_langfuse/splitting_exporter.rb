# frozen_string_literal: true

require "opentelemetry/exporter/otlp"

require_relative "truncation"

module RubyLangfuse
  # The OTLP exporter, which sends a batch in two halves when the server says that its request is too large (413), and a
  # span that is too large on its own with its long attributes cut. It is the metrics reporter of that exporter, which
  # is the only way to know the status of a request.
  #
  # @api private
  class SplittingExporter
    SUCCESS = OpenTelemetry::SDK::Trace::Export::SUCCESS
    FAILURE = OpenTelemetry::SDK::Trace::Export::FAILURE

    # @param delivery [Delivery] is told what the exporter reports
    # The other keyword arguments are for the OTLP exporter.
    def initialize(delivery:, **)
      @delivery = delivery
      @failure = nil
      @size = nil
      @exporter = OpenTelemetry::Exporter::OTLP::Exporter.new(**, metrics_reporter: self)
    end

    # @param spans [Array<OpenTelemetry::SDK::Trace::SpanData>]
    # @param timeout [Numeric, nil] in seconds, for all the requests together
    # @return [Integer] FAILURE only when a batch that was not split fails, as the delivery is told of the spans that
    #   are lost after a split
    def export(spans, timeout: nil)
      start = OpenTelemetry::Common::Utilities.timeout_timestamp
      remaining = -> { OpenTelemetry::Common::Utilities.maybe_timeout(timeout, start) }
      parts = [spans]
      until parts.empty?
        part = parts.shift
        result = request(part, remaining.call)
        next if result == SUCCESS

        if @failure == "413"
          if part.size > 1
            parts.unshift(*part.each_slice((part.size + 1) / 2))
            next
          end
          result = send_truncated(part.first, remaining.call)
          next unless result
        end

        return result if part.equal?(spans)

        @delivery.lose_part(part.size + parts.sum(&:size), @failure)
        break
      end
      # Also when spans were lost. The result is for the whole batch, so a failure would make the processor report
      # the spans that were sent as lost too, and make force_flush stop before the next batches. The delivery knows of
      # the loss, so flush still returns false.
      SUCCESS
    end

    def force_flush(timeout: nil) = @exporter.force_flush(timeout:)

    def shutdown(timeout: nil) = @exporter.shutdown(timeout:)

    def add_to_counter(metric, increment: 1, labels: {})
      @failure = labels["reason"] if metric == "otel.otlp_exporter.failure"
      @delivery.add_to_counter(metric, increment:, labels:)
    end

    def record_value(metric, value:, **)
      @size = value if metric == "otel.otlp_exporter.message.uncompressed_size"
    end

    def observe_value(metric, value:, labels: {}); end

    private

    # Tries once more with a span that is too large on its own.
    #
    # @return [Integer, nil] nil when the delivery was told what became of the span, and else the failure, which is not
    #   one of its size
    def send_truncated(span, timeout)
      bytes = @size
      truncated = Truncation.apply(span)
      result = truncated && request([truncated], timeout)
      if result == SUCCESS
        @delivery.tell_truncated(span.name)
      elsif result.nil? || @failure == "413"
        @delivery.lose_too_large(span.name, bytes)
      else
        return result
      end
      nil
    end

    def request(spans, timeout)
      # The exporter can fail without a reason, so the one of an earlier request must not be taken for it.
      @failure = nil
      return @exporter.export(spans, timeout:) unless timeout&.zero?

      add_to_counter("otel.otlp_exporter.failure", labels: { "reason" => "timeout" })
      FAILURE
    end
  end
end
