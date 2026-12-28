# frozen_string_literal: true

require_relative "errors"

module RubyLangfuse
  # Keeps prompts in memory. One that expired is still returned while a thread gets it again, so that only the first
  # use of a prompt waits for a request.
  class PromptCache
    Entry = Struct.new(:prompt, :expires_at)
    private_constant :Entry

    def initialize(logger:)
      @logger = logger
      @entries = {}
      @refreshes = {}
      @mutex = Mutex.new
    end

    # @param key [Array] the name of the prompt and what else identifies it
    # @param ttl [Numeric] in seconds; 0 always gets the prompt again
    # @yieldreturn [Prompt]
    def fetch(key, ttl:, &load)
      entry = @mutex.synchronize { @entries[key] } if ttl.positive?
      return store(key, ttl, load.call) unless entry

      refresh(key, ttl, load) if entry.expires_at <= now
      entry.prompt
    end

    # Forgets every version of a prompt.
    def delete(name)
      @mutex.synchronize { @entries.delete_if { |key, _| key.first == name } }
    end

    private

    def store(key, ttl, prompt)
      @mutex.synchronize { @entries[key] = Entry.new(prompt, now + ttl) } if ttl.positive?
      prompt
    end

    def refresh(key, ttl, load)
      @mutex.synchronize do
        # The thread is not alive in a process that was forked while it was running.
        return if @refreshes[key]&.alive?

        @refreshes[key] = Thread.new do
          store(key, ttl, load.call)
        rescue NotFoundError
          @mutex.synchronize { @entries.delete(key) }
        rescue StandardError => e
          @logger.warn("The prompt #{key.first.inspect} was not refreshed: #{e.message}")
        end
      end
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
