# frozen_string_literal: true

require "logger"

require_relative "errors"

module RubyLangfuse
  # The settings of a {Client}. The defaults come from the environment variables that the other SDKs use.
  class Configuration
    DEFAULT_BASE_URL = "https://cloud.langfuse.com"
    ENVIRONMENT_FORMAT = /\A(?!langfuse)[a-z0-9_-]{1,40}\z/

    # @return [String, nil] LANGFUSE_PUBLIC_KEY
    attr_accessor :public_key
    # @return [String, nil] LANGFUSE_SECRET_KEY
    attr_accessor :secret_key
    # @return [String] LANGFUSE_BASE_URL, the region or the self-hosted server
    attr_accessor :base_url
    # @return [String, nil] LANGFUSE_TRACING_ENVIRONMENT, as "production"
    attr_accessor :environment
    # @return [String, nil] LANGFUSE_RELEASE, as the commit that is deployed
    attr_accessor :release
    # @return [String, nil] OTEL_SERVICE_NAME, the application that the traces come from. With {tracer_provider}, the
    #   resource of that provider has it.
    attr_accessor :service_name
    # @return [Boolean] LANGFUSE_TRACING_ENABLED; without it, traces and scores are not sent
    attr_accessor :tracing_enabled
    # @return [Boolean] LANGFUSE_MEDIA_UPLOAD_ENABLED; without it, data URIs and the like are left as they are, and no
    #   media is uploaded
    attr_accessor :media_upload_enabled
    # @return [Float] LANGFUSE_SAMPLE_RATE, the part of the traces to send, from 0 to 1
    attr_accessor :sample_rate
    # @return [Numeric] LANGFUSE_TIMEOUT, in seconds, for each request
    attr_accessor :timeout
    # @return [Integer] LANGFUSE_FLUSH_AT, the most spans in a request
    attr_accessor :flush_at
    # @return [Numeric] LANGFUSE_FLUSH_INTERVAL, in seconds, the longest that data waits to be sent
    attr_accessor :flush_interval
    # @return [Numeric] LANGFUSE_PROMPT_CACHE_DEFAULT_TTL_SECONDS
    attr_accessor :prompt_cache_ttl
    # @return [Logger]
    attr_accessor :logger
    # @return [Boolean] whether the result of the block of {Client#observe} becomes the output of its observation
    attr_accessor :capture_output
    # @return [#call, nil] receives each input, output and metadata, and returns what to send in its place
    attr_accessor :mask
    # @return [#call, nil] receives a span that ended, and returns whether to send it to Langfuse. It matters with
    #   {tracer_provider}, where spans of other libraries arrive too. By default, the spans of this gem and of RubyLLM,
    #   and the ones with gen_ai.* attributes, are sent.
    attr_accessor :should_export_span
    # @return [OpenTelemetry::SDK::Trace::TracerProvider, nil] the provider to create spans with, to also send the spans
    #   of other OpenTelemetry libraries. By default the client has a provider for itself.
    attr_accessor :tracer_provider
    # @return [Object, nil] the OpenTelemetry exporter to use instead of the one that sends to Langfuse
    attr_accessor :span_exporter

    def initialize(env: ENV)
      @env = env
      @public_key = read("LANGFUSE_PUBLIC_KEY")
      @secret_key = read("LANGFUSE_SECRET_KEY")
      @base_url = read("LANGFUSE_BASE_URL") || read("LANGFUSE_HOST") || DEFAULT_BASE_URL
      @environment = read("LANGFUSE_TRACING_ENVIRONMENT")
      @release = read("LANGFUSE_RELEASE")
      @service_name = read("OTEL_SERVICE_NAME")
      @tracing_enabled = enabled?("LANGFUSE_TRACING_ENABLED")
      @media_upload_enabled = enabled?("LANGFUSE_MEDIA_UPLOAD_ENABLED")
      @sample_rate = number("LANGFUSE_SAMPLE_RATE", 1.0)
      @timeout = number("LANGFUSE_TIMEOUT", 5.0)
      @flush_at = number("LANGFUSE_FLUSH_AT", 512).to_i
      @flush_interval = number("LANGFUSE_FLUSH_INTERVAL", 5.0)
      @capture_output = false
      @prompt_cache_ttl = number("LANGFUSE_PROMPT_CACHE_DEFAULT_TTL_SECONDS", 60.0)
      @logger = Logger.new($stderr, level: Logger::WARN, progname: "ruby_langfuse")
    end

    def credentials?
      [public_key, secret_key].none? { |key| key.to_s.empty? }
    end

    # Whether traces and scores are sent.
    def tracing?
      tracing_enabled && credentials?
    end

    # @raise [ConfigurationError] when a setting has a value that cannot work
    def validate!
      raise ConfigurationError, "sample_rate must be from 0 to 1" unless sample_rate.between?(0, 1)
      raise ConfigurationError, "flush_at must be positive" unless flush_at.positive?
      raise ConfigurationError, "flush_interval must be positive" unless flush_interval.positive?
      raise ConfigurationError, "base_url must start with http:// or https://" unless base_url.match?(%r{\Ahttps?://})
      return if environment.nil? || environment.match?(ENVIRONMENT_FORMAT)

      raise ConfigurationError, "environment must have at most 40 lowercase letters, digits, hyphens and " \
                                "underscores, and not start with \"langfuse\""
    end

    # Keeps the secret key out of logs and consoles.
    def inspect
      "#<#{self.class} public_key=#{public_key.inspect} base_url=#{base_url.inspect}>"
    end

    private

    def read(name)
      value = @env[name].to_s.strip
      value unless value.empty?
    end

    # On, unless it is "false" or "0".
    def enabled?(name)
      !%w[false 0].include?(read(name)&.downcase)
    end

    def number(name, default)
      value = read(name)
      value ? Float(value) : default
    rescue ArgumentError
      raise ConfigurationError, "#{name} must be a number, not #{value.inspect}"
    end
  end
end
