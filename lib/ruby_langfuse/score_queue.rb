# frozen_string_literal: true

require_relative "errors"

module RubyLangfuse
  # Sends scores in batches from a thread, so that scoring does not make the application wait for a request.
  class ScoreQueue
    PATH = "/api/public/scores"
    BATCH_SIZE = 100
    MAX_SIZE = 10_000

    def initialize(api, interval:, logger:)
      @api = api
      @interval = interval
      @logger = logger
      @scores = []
      @mutex = Mutex.new
      @send_mutex = Mutex.new
      @wake_up = ConditionVariable.new
      @closed = false
      @lost = false
      @pid = Process.pid
    end

    def push(score)
      @mutex.synchronize do
        return drop("the client is shut down") if @closed
        return drop("#{MAX_SIZE} are waiting already") if @scores.size >= MAX_SIZE

        start_thread
        @scores << score
        @wake_up.signal if @scores.size >= BATCH_SIZE
      end
    end

    # Sends every score that is waiting.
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
      @logger.warn("A score was dropped: #{reason}")
      nil
    end

    def send_waiting
      @send_mutex.synchronize do
        until (batch = @mutex.synchronize { @scores.shift(BATCH_SIZE) }).empty?
          @mutex.synchronize { @lost = true } unless deliver(batch)
        end
      end
    end

    # A process that was forked has a copy of the scores, which the parent sends, but not the thread.
    def start_thread
      if @pid != Process.pid
        @pid = Process.pid
        @scores.clear
        @lost = false
        @send_mutex = Mutex.new
      end
      @thread = Thread.new { work } unless @thread&.alive?
    end

    def work
      until @closed
        @mutex.synchronize { @wake_up.wait(@mutex, @interval) if @scores.size < BATCH_SIZE && !@closed }
        send_waiting
      end
    end

    # A score has an id, so sending it again after a failure does not duplicate it.
    #
    # @return [Boolean] whether Langfuse accepted all of them
    def deliver(batch)
      result = @api.post(PATH, batch, retries: true)
      errors = (result["errors"] if result.is_a?(Hash)) || []
      errors.each { |error| @logger.error("Langfuse rejected a score: #{error["message"]}") }
      errors.empty?
    rescue StandardError => e
      @logger.error("#{batch.size} scores were not sent: #{e.message}")
      false
    end
  end
end
