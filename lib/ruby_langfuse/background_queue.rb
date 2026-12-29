# frozen_string_literal: true

module RubyLangfuse
  # Sends items from a thread, so that the application does not wait for a request. A subclass says how many go
  # together with batch_size, when there is no room with full_reason, what an item is called with noun, and sends them
  # with deliver, which returns whether it worked.
  class BackgroundQueue
    def initialize(interval:, logger:)
      @interval = interval
      @logger = logger
      @items = []
      @mutex = Mutex.new
      @send_mutex = Mutex.new
      @wake_up = ConditionVariable.new
      @closed = false
      @lost = false
      @pid = Process.pid
    end

    def push(item)
      @mutex.synchronize do
        return drop("the client is shut down") if @closed

        # Before the check of the room, as a forked process has a copy of the items of the parent.
        start_thread
        reason = full_reason(item)
        return drop(reason) if reason

        @items << item
        @wake_up.signal if @items.size >= batch_size
      end
    end

    # Sends every item that is waiting.
    #
    # @return [Boolean] whether they were sent, and none was lost since the last call
    def flush
      send_waiting
      @mutex.synchronize { !@lost.tap { @lost = false } }
    end

    def shutdown
      @mutex.synchronize do
        @closed = true
        @wake_up.signal
      end
      flush
    end

    private

    def drop(reason)
      @lost = true
      @logger.warn("A #{noun} was dropped: #{reason}")
      nil
    end

    def send_waiting
      @send_mutex.synchronize do
        until (batch = @mutex.synchronize { @items.shift(batch_size) }).empty?
          @mutex.synchronize { @lost = true } unless deliver(batch)
        end
      end
    end

    # A process that was forked has a copy of the items, which the parent sends, but not the thread.
    def start_thread
      if @pid != Process.pid
        @pid = Process.pid
        @items.clear
        @lost = false
        @send_mutex = Mutex.new
      end
      @thread = Thread.new { work } unless @thread&.alive?
    end

    def work
      until @closed
        @mutex.synchronize { @wake_up.wait(@mutex, @interval) if @items.size < batch_size && !@closed }
        send_waiting
      end
    end
  end
end
