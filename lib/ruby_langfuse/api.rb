# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "opentelemetry"

require_relative "errors"
require_relative "serializer"
require_relative "version"

module RubyLangfuse
  # Requests to the REST API of Langfuse, for what has no method in {Client}.
  # See https://api.reference.langfuse.com
  #
  #   client.api.get("/api/public/v2/observations", traceId: trace_id)
  class Api
    REQUESTS = {
      get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch, put: Net::HTTP::Put,
      delete: Net::HTTP::Delete
    }.freeze
    CONNECTION_ERRORS = [SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError,
                         Net::HTTPBadResponse, Net::ProtocolError].freeze
    RETRIED_STATUSES = [429, 500, 502, 503, 504].freeze
    ATTEMPTS = 3
    RETRY_DELAY = 0.2

    # @param config [Configuration]
    def initialize(config)
      @config = config
    end

    def get(path, **query)
      request(:get, path, query:, retries: true)
    end

    def post(path, body, retries: false)
      request(:post, path, body:, retries:)
    end

    def patch(path, body, retries: false)
      request(:patch, path, body:, retries:)
    end

    def put(path, body)
      request(:put, path, body:)
    end

    def delete(path, **query)
      request(:delete, path, query:)
    end

    # A request to a presigned URL of a storage, which does not get the keys or the headers of Langfuse.
    #
    # @api private
    # @return [Net::HTTPResponse] a successful one
    def presigned(verb, url, body: nil, headers: {})
      uri = URI(url)
      request = REQUESTS.fetch(verb).new(uri)
      headers.each { |name, value| request[name] = value }
      request.body = body
      with_retries(ATTEMPTS) do
        response = perform(uri, request)
        status = response.code.to_i
        raise ApiError.for(status, response.body) unless status.between?(200, 299)

        response
      end
    rescue URI::Error, ArgumentError
      # Their messages have the URL, and its query is a secret.
      raise ConnectionError.new("The presigned URL is not valid"), cause: nil
    end

    private

    # @return [Object, nil] the parsed JSON of the response
    # @raise [ApiError] when the server answers with an error
    # @raise [ConnectionError] when there is no answer
    def request(verb, path, query: {}, body: nil, retries: false)
      raise ConfigurationError, "public_key and secret_key are required" unless @config.credentials?

      uri = URI("#{@config.base_url.chomp("/")}#{path}")
      query = query.compact
      uri.query = URI.encode_www_form(query) unless query.empty?
      request = build(REQUESTS.fetch(verb), uri, body)
      attempts = retries ? ATTEMPTS : 1
      with_retries(attempts) { parse(perform(uri, request)) }
    end

    def build(type, uri, body)
      request = type.new(uri)
      request.basic_auth(@config.public_key, @config.secret_key)
      request["Accept"] = "application/json"
      request["User-Agent"] = "ruby_langfuse/#{VERSION}"
      request["X-Langfuse-Sdk-Name"] = "ruby"
      request["X-Langfuse-Sdk-Version"] = VERSION
      request["X-Langfuse-Public-Key"] = @config.public_key
      if body
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(Serializer.plain(body))
      end
      request
    end

    def perform(uri, request)
      timeout = @config.timeout
      options = { use_ssl: uri.scheme == "https", open_timeout: timeout, read_timeout: timeout, write_timeout: timeout,
                  max_retries: 0 }
      # Untraced, or an instrumented Net::HTTP would put these requests in the traces.
      OpenTelemetry::Common::Utilities.untraced do
        Net::HTTP.start(uri.hostname, uri.port, options) { |http| http.request(request) }
      end
    rescue *CONNECTION_ERRORS => e
      raise ConnectionError, "No answer from #{uri.host}: #{e.message} (#{e.class})"
    end

    def parse(response)
      status = response.code.to_i
      raise ApiError.for(status, response.body) unless status.between?(200, 299)

      JSON.parse(response.body) unless response.body.to_s.empty?
    rescue JSON::ParserError
      raise ApiError.new(status, response.body)
    end

    def with_retries(attempts)
      attempt = 1
      begin
        yield
      rescue ConnectionError, ApiError => e
        raise if attempt >= attempts || (e.is_a?(ApiError) && !RETRIED_STATUSES.include?(e.status))

        sleep(RETRY_DELAY * (2**(attempt - 1)))
        attempt += 1
        retry
      end
    end
  end
end
