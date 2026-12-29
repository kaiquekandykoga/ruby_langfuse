# frozen_string_literal: true

require_relative "api"
require_relative "errors"

module RubyLangfuse
  # Keeps prompts in memory. One that expired is still returned while a thread gets it again, so that only the first
  # use of a prompt waits for a request.
  class PromptCache
    # For how long, in seconds, a failure to load is remembered. Without it, each use of a fallback during an outage
    # would wait for the attempts and their timeouts.
    FAILURE_TTL = 10

    Entry = Struct.new(:prompt, :expires_at)
    Failure = Struct.new(:error, :expires_at)
    MONOTONIC_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    private_constant :Entry, :Failure, :MONOTONIC_CLOCK

    # @param clock [#call] returns the seconds of a clock that only goes forward
    def initialize(logger:, clock: MONOTONIC_CLOCK)
      @logger = logger
      @clock = clock
      @entries = {}
      # How many times each name was deleted, to not keep what was loading at that time.
      @generations = Hash.new(0)
      @failures = {}
      @refreshes = {}
      @mutex = Mutex.new
    end

    # @param key [Array] the name of the prompt and what else identifies it
    # @param ttl [Numeric] in seconds; 0 always gets the prompt again
    # @param fail_fast [Boolean] whether to raise a recent failure to load it again, rather than to try once more
    # @yieldreturn [Prompt]
    def fetch(key, ttl:, fail_fast: false, &load)
      entry, generation = @mutex.synchronize { [(@entries[key] if ttl.positive?), @generations[key.first]] }
      unless entry
        raise_recent_failure(key) if fail_fast && ttl.positive?
        return load_and_store(key, ttl, generation, load)
      end

      refresh(key, ttl, load) if entry.expires_at <= now
      entry.prompt
    end

    # Forgets every version of a prompt.
    def delete(name)
      @mutex.synchronize do
        @generations[name] += 1
        @entries.delete_if { |key, _| key.first == name }
        @failures.delete_if { |key, _| key.first == name }
        # An older refresh that still runs must not stop a new one.
        @refreshes.delete_if { |key, _| key.first == name }
      end
    end

    private

    def raise_recent_failure(key)
      failure = @mutex.synchronize { @failures[key] }
      raise failure.error if failure && now < failure.expires_at
    end

    def load_and_store(key, ttl, generation, load)
      store(key, ttl, generation, load.call)
    rescue ConnectionError, ApiError => e
      remember_failure(key, generation, e) if ttl.positive? && passing?(e)
      raise
    end

    # Whether the same request may work later, as it does not for a prompt that does not exist.
    def passing?(error)
      !error.is_a?(ApiError) || Api::RETRIED_STATUSES.include?(error.status)
    end

    def remember_failure(key, generation, error)
      @mutex.synchronize do
        @failures[key] = Failure.new(error, now + FAILURE_TTL) if @generations[key.first] == generation
      end
    end

    # @param generation [Integer] the one of the name when the load began
    def store(key, ttl, generation, prompt)
      @mutex.synchronize do
        @failures.delete(key)
        @entries[key] = Entry.new(prompt, now + ttl) if ttl.positive? && @generations[key.first] == generation
      end
      prompt
    end

    def refresh(key, ttl, load)
      @mutex.synchronize do
        generation = @generations[key.first]
        # The thread is not alive in a process that was forked while it was running.
        return if @refreshes[key]&.alive?

        @refreshes[key] = Thread.new do
          store(key, ttl, generation, load.call)
        rescue NotFoundError
          @mutex.synchronize { @entries.delete(key) if @generations[key.first] == generation }
        rescue StandardError => e
          @logger.warn("The prompt #{key.first.inspect} was not refreshed: #{e.message}")
        end
      end
    end

    def now
      @clock.call
    end
  end
end
