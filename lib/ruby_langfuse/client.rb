# frozen_string_literal: true

require "erb"
require "opentelemetry/sdk"

require_relative "api"
require_relative "client/datasets"
require_relative "client/experiments"
require_relative "client/integrations"
require_relative "client/media"
require_relative "client/prompts"
require_relative "client/scores"
require_relative "client/tracing"
require_relative "configuration"
require_relative "errors"
require_relative "media_queue"
require_relative "media_uploader"
require_relative "prompt_cache"
require_relative "score_queue"
require_relative "span_processor"
require_relative "version"

module RubyLangfuse
  # Everything that can be done with a project of Langfuse. Most applications use the shared client, through the methods
  # of {RubyLangfuse}. A client created by hand has to be stopped with {shutdown} before the process ends.
  class Client
    include Tracing
    include Scores
    include Prompts
    include Datasets
    include Experiments
    include Integrations
    include MediaSupport

    # @return [Configuration]
    attr_reader :config
    # @return [Api] for the endpoints that have no method here
    attr_reader :api
    # For the libraries that create spans of their own, so that they are sent to Langfuse too.
    #
    # @return [OpenTelemetry::Trace::TracerProvider] the one of the config, or the own one of this client. When tracing
    #   is off, one that records nothing.
    attr_reader :tracer_provider

    # @param config [Configuration]
    def initialize(config = Configuration.new)
      config.validate!
      @config = config
      @api = Api.new(config)
      @scores = ScoreQueue.new(@api, interval: config.flush_interval, logger: config.logger)
      @prompts = PromptCache.new(logger: config.logger)
      @uploader = MediaUploader.new(@api)
      @media_queue = MediaQueue.new(@uploader, interval: config.flush_interval, logger: config.logger)
      start_tracing
    end

    # @return [Boolean] whether the server accepts the keys
    # @raise [ConnectionError] when the server cannot be reached
    def auth_check
      api.get("/api/public/projects")
      true
    rescue UnauthorizedError, ForbiddenError
      false
    end

    # Sends what is pending, and waits for it. Call it at the end of short processes, as of a serverless function.
    #
    # @param timeout [Numeric, nil] in seconds, for everything. What is not sent by then goes on in a thread.
    # @return [Boolean] whether everything was sent, also what was sent from a thread since the last call
    def flush(timeout: nil)
      within(timeout) { send_pending(timeout) }
    end

    # Sends what is pending and stops the threads. The client cannot be used after it.
    #
    # @param timeout [Numeric, nil] in seconds, for everything
    # @return [Boolean] whether everything was sent, also what was sent from a thread since the last {flush}
    def shutdown(timeout: nil)
      return @sent_all if @stopped

      @stopped = true
      @sent_all = false
      @sent_all = within(timeout) do
        sent = send_pending(timeout)
        @processor&.shutdown(timeout:)
        # Both have to run, whatever the other one does.
        media = @media_queue.shutdown
        @scores.shutdown && media && sent
      end
    end

    private

    # The traces go first, as a score is of no use without its trace.
    def send_pending(timeout)
      traces = @processor.nil? || @processor.deliver(timeout:)
      media = @media_queue.flush
      @scores.flush && media && traces
    end

    # On a thread, because the requests of the scores and the pauses between retries do not know the timeout. The thread
    # is not killed, which could leave a connection in the middle of a response.
    def within(timeout, &)
      return yield unless timeout

      thread = Thread.new(&)
      return thread.value if thread.join(timeout)

      config.logger.error("not everything was sent in #{timeout} seconds")
      false
    end

    def start_tracing
      if config.tracing?
        provider = config.tracer_provider || own_provider
        provider.add_span_processor(@processor = SpanProcessor.new(config))
      else
        config.logger.warn("Tracing is off: public_key and secret_key are not set") if config.tracing_enabled
        provider = OpenTelemetry::Trace::TracerProvider.new
      end
      @tracer_provider = provider
      @tracer = provider.tracer(SpanProcessor::TRACER_NAME, VERSION)
    end

    # The sampler looks only at the trace id, so that a trace is sent whole or not at all.
    def own_provider
      sampler = OpenTelemetry::SDK::Trace::Samplers.trace_id_ratio_based(config.sample_rate)
      resource = OpenTelemetry::SDK::Resources::Resource.create({ "service.name" => config.service_name }.compact)
      OpenTelemetry::SDK::Trace::TracerProvider.new(sampler:, resource:)
    end

    # Names may have slashes, which are folders and not parts of the path.
    def escape(name)
      ERB::Util.url_encode(name)
    end
  end
end
