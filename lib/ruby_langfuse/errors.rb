# frozen_string_literal: true

module RubyLangfuse
  # The parent of every error that this gem raises on purpose.
  class Error < StandardError; end

  class ConfigurationError < Error; end

  # The server could not be reached, or did not answer in time.
  class ConnectionError < Error; end

  # The server answered with an error.
  class ApiError < Error
    # @return [Integer] the HTTP status
    attr_reader :status
    # @return [String, nil] the body of the response, as received
    attr_reader :body

    def self.for(status, body)
      type = { 401 => UnauthorizedError, 403 => ForbiddenError, 404 => NotFoundError, 429 => RateLimitError }
      type.fetch(status, self).new(status, body)
    end

    def initialize(status, body)
      @status = status
      @body = body
      super("Langfuse answered with status #{status}: #{body.to_s[0, 500]}")
    end
  end

  class UnauthorizedError < ApiError; end
  class ForbiddenError < ApiError; end
  class NotFoundError < ApiError; end
  class RateLimitError < ApiError; end
end
