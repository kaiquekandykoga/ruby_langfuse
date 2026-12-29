# frozen_string_literal: true

require_relative "background_queue"
require_relative "errors"

module RubyLangfuse
  # Sends scores in batches from a thread, so that scoring does not make the application wait for a request.
  class ScoreQueue < BackgroundQueue
    PATH = "/api/public/scores"
    BATCH_SIZE = 100
    MAX_SIZE = 10_000

    def initialize(api, interval:, logger:)
      super(interval:, logger:)
      @api = api
    end

    private

    def noun
      "score"
    end

    def batch_size
      BATCH_SIZE
    end

    def full_reason(_score)
      "#{MAX_SIZE} are waiting already" if @items.size >= MAX_SIZE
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
