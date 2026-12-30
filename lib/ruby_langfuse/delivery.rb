# frozen_string_literal: true

module RubyLangfuse
  # Counts the spans that were given to the {SpanProcessor} and what became of them. The processor and the exporter tell
  # it as their metrics reporter, which is the only way to know about the batches that a thread sends.
  class Delivery
    # In seconds, when there is no timeout. More than the exporter takes, except for long pauses between its retries.
    LONGEST_WAIT = 60

    def initialize(logger:)
      @logger = logger
      @mutex = Mutex.new
      @changed = ConditionVariable.new
      reset
    end

    # Counts a span that is about to be queued.
    def expect
      synchronize { @expected += 1 }
    end

    # Waits until the spans that were queued before the call are sent or lost.
    #
    # @return [Boolean] false when it takes longer than the timeout
    def wait(timeout: nil)
      deadline = now + (timeout || LONGEST_WAIT)
      synchronize do
        target = @expected
        while @settled < target
          remaining = deadline - now
          return false unless remaining.positive?

          @changed.wait(@mutex, remaining)
        end
      end
      true
    end

    # @return [Boolean] whether spans were lost since the last call
    def take_loss
      synchronize { @lost.tap { @lost = false } }
    end

    # Tells of a span that no request can take. It does not count it as settled, as the processor does that for the
    # whole batch that it is in.
    #
    # @api private
    def lose_too_large(name, bytes)
      lose_unsettled("1 spans were not sent: #{name.inspect} is larger than the server accepts (413), " \
                     "with #{bytes} bytes before compression")
    end

    # Tells of a span that was sent without a part of its data. As it did not all get there, it counts as a loss.
    #
    # @api private
    def tell_truncated(name)
      lose_unsettled("the span #{name.inspect} was sent with truncated attributes, as it is larger than the server " \
                     "accepts (413)")
    end

    # Tells of the spans of a split batch that are not sent, as a request for some of them failed. As {#lose_too_large},
    # it does not count them as settled.
    #
    # @api private
    def lose_part(count, status)
      lose_unsettled(not_sent(count, "export-failure", status))
    end

    # @api private
    def add_to_counter(metric, increment: 1, labels: {})
      case metric
      when "otel.otlp_exporter.failure" then synchronize { @failure = labels["reason"] }
      when "otel.bsp.exported_spans" then sent(increment)
      when "otel.bsp.dropped_spans" then lost(increment, labels["reason"])
      end
    end

    # @api private
    def record_value(metric, value:, labels: {}); end

    # @api private
    def observe_value(metric, value:, labels: {}); end

    private

    def sent(count)
      synchronize do
        settle(count)
        @failure = nil
        @full = false
      end
    end

    def lost(count, reason)
      message = synchronize do
        settle(count)
        @lost = true
        # A full queue loses spans one by one, so only the first is told until something is sent again.
        next if reason == "buffer-full" && @full

        @full = reason == "buffer-full"
        not_sent(count, reason, @failure)
      end
      @logger.error(message) if message
    end

    def lose_unsettled(message)
      synchronize { @lost = true }
      @logger.error(message)
    end

    def not_sent(count, reason, status)
      "#{count} spans were not sent: #{reason}#{" (#{status})" if status}"
    end

    def settle(count)
      @settled += count
      @changed.broadcast
    end

    # A process that was forked starts with an empty queue.
    def synchronize
      @mutex.synchronize do
        reset if @pid != Process.pid
        yield
      end
    end

    def reset
      @pid = Process.pid
      @expected = 0
      @settled = 0
      @lost = false
      @full = false
      @failure = nil
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
