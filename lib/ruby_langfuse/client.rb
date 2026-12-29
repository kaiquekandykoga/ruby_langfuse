# frozen_string_literal: true

require "digest"
require "erb"
require "securerandom"

require_relative "api"
require_relative "configuration"
require_relative "observation"
require_relative "prompt"
require_relative "prompt_cache"
require_relative "score_queue"
require_relative "span_processor"

module RubyLangfuse
  # Everything that can be done with a project of Langfuse. Most applications use the shared client, through the methods
  # of {RubyLangfuse}. A client created by hand has to be stopped with {shutdown} before the process ends.
  class Client
    # @return [Configuration]
    attr_reader :config
    # @return [Api] for the endpoints that have no method here
    attr_reader :api

    # @param config [Configuration]
    def initialize(config = Configuration.new)
      config.validate!
      @config = config
      @api = Api.new(config)
      @scores = ScoreQueue.new(@api, interval: config.flush_interval, logger: config.logger)
      @prompts = PromptCache.new(logger: config.logger)
      start_tracing
    end

    # Runs the block with a new observation, which is the parent of the ones created inside. An exception marks the
    # observation as failed and is raised again.
    #
    # @param name [String]
    # @param as_type [Symbol, String] one of {Observation::TYPES}
    # @param options what {start_observation} accepts
    # @yieldparam observation [Observation]
    # @return [Object] the result of the block
    def observe(name, as_type: :span, **)
      observation = start_observation(name, as_type:, **)
      begin
        observation.activate { yield observation }
      rescue Exception => e # rubocop:disable Lint/RescueException
        observation.fail(e)
        raise
      ensure
        observation.end
      end
    end

    # Starts an observation that has to be ended with {Observation#end}. It is created inside of the current one, but
    # does not become the current one.
    #
    # @param name [String]
    # @param as_type [Symbol, String] one of {Observation::TYPES}
    # @param trace_id [String, nil] 32 hexadecimal digits, to use a trace that is not the current one
    # @param parent_observation_id [String, nil] 16 hexadecimal digits, the parent in the trace of trace_id
    # @param start_time [Time, nil] now, when it is not given
    # @param fields what {Observation#update} accepts
    # @return [Observation]
    def start_observation(name, as_type: :span, trace_id: nil, parent_observation_id: nil, start_time: nil, **fields)
      attributes = { Attributes::TYPE => type_name(as_type), **build_attributes(**fields) }
      attributes[Attributes::AS_ROOT] = true if trace_id && !parent_observation_id
      span = @tracer.start_span(name.to_s, with_parent: parent_context(trace_id, parent_observation_id),
                                           start_timestamp: start_time, attributes:)
      Observation.new(self, span, metadata: fields[:metadata])
    end

    # Records something that has no duration.
    #
    # @param options what {start_observation} accepts
    # @return [Observation]
    def create_event(name, **)
      start_observation(name, as_type: :event, **).end
    end

    # Adds attributes to the current observation and to every one that is created during the block. Values have at most
    # 200 characters. Langfuse needs them on each observation, so call it as early as possible.
    #
    # @param user_id [String]
    # @param session_id [String] groups traces, as the ones of a conversation
    # @param trace_name [String]
    # @param version [String]
    # @param environment [String]
    # @param tags [Array<String>] added to the ones of an outer block
    # @param metadata [Hash] merged with the one of an outer block
    # @param prompt [Prompt] linked to the generations, as the ones that another library creates
    # @return [Object] the result of the block
    def propagate_attributes(**, &)
      Propagation.with(Propagation.build(logger: config.logger, **), &)
    end

    # @return [String, nil] the id of the current trace
    def current_trace_id
      context = OpenTelemetry::Trace.current_span.context
      context.hex_trace_id if context.valid?
    end

    # @return [String, nil] the id of the current observation
    def current_observation_id
      context = OpenTelemetry::Trace.current_span.context
      context.hex_span_id if context.valid?
    end

    # @param seed [String, nil] the same seed gives the same id, to find a trace by an id of the application
    # @return [String] an id for the trace_id of {start_observation}
    def create_trace_id(seed: nil)
      seed ? Digest::SHA256.hexdigest(seed.to_s)[0, 32] : OpenTelemetry::Trace.generate_trace_id.unpack1("H*")
    end

    # @return [String] the page of a trace. The first call makes a request, to get the id of the project.
    def trace_url(trace_id)
      @project_id ||= api.get("/api/public/projects").fetch("data").first.fetch("id")
      "#{config.base_url.chomp("/")}/project/#{@project_id}/traces/#{trace_id}"
    end

    # Scores a trace, an observation, a session or a dataset run. It is sent later, from a thread.
    #
    # @param name [String]
    # @param value [Numeric, Boolean, String]
    # @param data_type [String, nil] NUMERIC, BOOLEAN, CATEGORICAL, TEXT or CORRECTION. By default it depends on the
    #   value, and text is CATEGORICAL.
    # @param id [String] a score with an id that exists already, and the same timestamp, replaces it
    # @param config_id [String, nil] the score config, which defines the data type
    # @return [String, nil] the id of the score, or nil when tracing is disabled
    def create_score(name:, value:, trace_id: nil, observation_id: nil, session_id: nil, dataset_run_id: nil,
                     data_type: nil, comment: nil, metadata: nil, config_id: nil, environment: config.environment,
                     id: SecureRandom.uuid, timestamp: Time.now)
      unless trace_id || session_id || dataset_run_id
        raise ArgumentError, "a score needs a trace_id, a session_id or a dataset_run_id"
      end
      return unless config.tracing?

      data_type ||= default_data_type(value) unless config_id
      value = { true => 1, false => 0 }.fetch(value, value)
      @scores.push({ id:, name:, value:, traceId: trace_id, observationId: observation_id, sessionId: session_id,
                     datasetRunId: dataset_run_id, dataType: data_type&.to_s&.upcase, comment:, metadata:,
                     configId: config_id, environment:, timestamp: }.compact)
      id
    end

    # Gets a prompt, from memory when it was used recently.
    #
    # @param name [String]
    # @param version [Integer, nil]
    # @param label [String, nil] "production", when there is no version or label
    # @param fallback [String, Array<Hash>, nil] what to use when the prompt cannot be loaded
    # @param cache_ttl [Numeric] in seconds; 0 does not use the memory
    # @return [TextPrompt, ChatPrompt]
    # @raise [Error] when the prompt cannot be loaded and there is no fallback
    def get_prompt(name, version: nil, label: nil, fallback: nil, cache_ttl: config.prompt_cache_ttl)
      raise ArgumentError, "give a version or a label, not both" if version && label

      label ||= "production" unless version
      @prompts.fetch([name, version, label], ttl: cache_ttl) do
        Prompt.from_api(api.get(prompt_path(name), version:, label:))
      end
    rescue Error => e
      raise unless fallback

      config.logger.warn("Using the fallback of the prompt #{name.inspect}: #{e.message}")
      Prompt.fallback(name, fallback)
    end

    # Creates a prompt, or a new version of the one that has this name.
    #
    # @param prompt [String, Array<Hash>] text, or messages as { role: "system", content: "You are {{name}}" } and
    #   placeholders as { type: "placeholder", name: "history" }
    # @param labels [Array<String>] "production" makes it the version that {get_prompt} returns by default
    # @return [TextPrompt, ChatPrompt]
    def create_prompt(name:, prompt:, labels: [], tags: nil, config: nil, commit_message: nil)
      type = prompt.is_a?(Array) ? "chat" : "text"
      body = { name:, type:, prompt:, labels:, tags:, config:, commitMessage: commit_message }.compact
      Prompt.from_api(api.post("/api/public/v2/prompts", body)).tap { @prompts.delete(name) }
    end

    # Changes the labels of a version of a prompt, as to deploy it.
    # @return [TextPrompt, ChatPrompt]
    def update_prompt(name:, version:, new_labels:)
      data = api.patch("#{prompt_path(name)}/versions/#{Integer(version)}", { newLabels: new_labels })
      Prompt.from_api(data).tap { @prompts.delete(name) }
    end

    # @return [Hash] the dataset, as the API returns it
    def get_dataset(name)
      api.get("/api/public/v2/datasets/#{escape(name)}")
    end

    # @return [Hash]
    def create_dataset(name:, description: nil, metadata: nil)
      api.post("/api/public/v2/datasets", { name:, description:, metadata: }.compact)
    end

    # @return [Enumerator::Lazy<Hash>] the items, each page being loaded when it is needed
    def dataset_items(dataset_name, page_size: 50)
      pages = Enumerator.produce(1, &:succ).lazy.map do |page|
        api.get("/api/public/dataset-items", datasetName: dataset_name, page:, limit: page_size).fetch("data")
      end
      pages.take_while(&:any?).flat_map(&:itself)
    end

    # @param id [String, nil] an id that exists already replaces the item
    # @return [Hash]
    def create_dataset_item(dataset_name:, input: nil, expected_output: nil, metadata: nil, id: nil,
                            source_trace_id: nil, source_observation_id: nil, status: nil)
      body = { datasetName: dataset_name, input:, expectedOutput: expected_output, metadata:, id:,
               sourceTraceId: source_trace_id, sourceObservationId: source_observation_id, status: }
      api.post("/api/public/dataset-items", body.compact)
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
        @scores.shutdown && sent
      end
    end

    # @api private
    def build_attributes(**)
      Attributes.build(mask: config.mask, **)
    end

    private

    # The traces go first, as a score is of no use without its trace.
    def send_pending(timeout)
      traces = @processor.nil? || @processor.deliver(timeout:)
      @scores.flush && traces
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
      @tracer = provider.tracer(SpanProcessor::TRACER_NAME, VERSION)
    end

    # The sampler looks only at the trace id, so that a trace is sent whole or not at all.
    def own_provider
      sampler = OpenTelemetry::SDK::Trace::Samplers.trace_id_ratio_based(config.sample_rate)
      resource = OpenTelemetry::SDK::Resources::Resource.create({ "service.name" => config.service_name }.compact)
      OpenTelemetry::SDK::Trace::TracerProvider.new(sampler:, resource:)
    end

    def type_name(type)
      name = type.to_s
      return name if Observation::TYPES.include?(name)

      raise ArgumentError, "unknown type #{type.inspect}, expected one of #{Observation::TYPES.join(", ")}"
    end

    # @return [OpenTelemetry::Context, nil] nil for the current one
    def parent_context(trace_id, parent_observation_id)
      raise ArgumentError, "parent_observation_id needs a trace_id" if parent_observation_id && !trace_id
      return unless trace_id

      span_context = OpenTelemetry::Trace::SpanContext.new(
        trace_id: binary_id(trace_id, 32),
        span_id: parent_observation_id ? binary_id(parent_observation_id, 16) : OpenTelemetry::Trace.generate_span_id,
        trace_flags: OpenTelemetry::Trace::TraceFlags::SAMPLED,
        remote: true
      )
      OpenTelemetry::Trace.context_with_span(OpenTelemetry::Trace.non_recording_span(span_context))
    end

    def binary_id(id, length)
      return [id].pack("H*") if id.match?(/\A(?!0+\z)\h{#{length}}\z/)

      raise ArgumentError, "#{id.inspect} is not an id of #{length} hexadecimal digits"
    end

    def default_data_type(value)
      case value
      when true, false then "BOOLEAN"
      when Numeric then "NUMERIC"
      else "CATEGORICAL"
      end
    end

    def prompt_path(name)
      "/api/public/v2/prompts/#{escape(name)}"
    end

    # Names may have slashes, which are folders and not parts of the path.
    def escape(name)
      ERB::Util.url_encode(name)
    end
  end
end
