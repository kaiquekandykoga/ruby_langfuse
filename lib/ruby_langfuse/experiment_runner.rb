# frozen_string_literal: true

require "digest"

require_relative "attributes"
require_relative "experiment"
require_relative "propagation"
require_relative "serializer"

module RubyLangfuse
  # Runs one item of an experiment in a trace of its own.
  # @api private
  class ExperimentRunner
    ENVIRONMENT = "sdk-experiment"

    # A score that cannot be created does not stop the experiment.
    def self.score(logger, evaluation)
      yield
    rescue StandardError => e
      logger.error("the score #{evaluation.name.inspect} failed: #{e.class}: #{e.message}")
    end

    def initialize(client, task:, name:, run_name:, description:, metadata:, dataset_version:, experiment_id:,
                   evaluators:)
      @client = client
      @task = task
      @name = name
      @run_name = run_name
      @description = description
      @metadata = metadata
      @experiment_id = experiment_id
      @evaluators = evaluators
      @dataset_version = dataset_version.is_a?(Time) ? Serializer.timestamp(dataset_version) : dataset_version
    end

    # @return [ExperimentItemResult]
    def call(item)
      fields = { input: item.input, metadata: metadata_of(item) }
      @client.observe("experiment-item-run", **fields) do |root|
        task = @client.start_observation("experiment-item-task", **fields)
        described = description_of(item)
        root.span.add_attributes(described)
        attributes = propagated(item, task)
        task.span.add_attributes(described.merge(attributes))
        # This also sets them on the root, which is the current span.
        Propagation.with(attributes) { run(item, root, task) }
      end
    end

    private

    # What Langfuse wants only on the root and the task.
    def description_of(item)
      {
        Attributes::EXPERIMENT_DESCRIPTION => @description && Serializer.dump(@description),
        Attributes::EXPERIMENT_ITEM_EXPECTED_OUTPUT => masked(item.expected_output),
        Attributes::EXPERIMENT_ITEM_VERSION => item.dataset_id && @dataset_version
      }.compact
    end

    def masked(value)
      Attributes.masked(value, @client.config.mask)
    end

    # The last ones win.
    def metadata_of(item)
      own = item.metadata.is_a?(Hash) ? item.metadata : {}
      run = { experiment_name: @name, experiment_run_name: @run_name }
      run.update(dataset_id: item.dataset_id, dataset_item_id: item.id) if item.dataset_id
      # With text keys only, or a key could be there twice.
      [own, @metadata || {}, run].map { |hash| hash.to_h.transform_keys(&:to_s) }.reduce(:merge)
    end

    def run(item, root, task)
      output = run_task(item, task)
    rescue StandardError => e
      root.fail(e)
      @client.config.logger.error("an item of the experiment failed: #{e.class}: #{e.message}")
      ExperimentItemResult.new(item:, trace_id: root.trace_id, error: e)
    else
      root.update(output:)
      evaluations = evaluate(item, output)
      evaluations.each { |evaluation| score(task, evaluation) }
      ExperimentItemResult.new(item:, output:, evaluations:, trace_id: root.trace_id)
    end

    def run_task(item, task)
      output = task.activate { @task.call(item) }
      task.update(output:)
      output
    rescue StandardError => e
      task.fail(e)
      raise
    ensure
      task.end
    end

    def score(task, evaluation)
      self.class.score(@client.config.logger, evaluation) { task.score(**evaluation.to_h) }
    end

    def evaluate(item, output)
      return [] if @evaluators.empty?

      arguments = { input: item.input, output:, expected_output: item.expected_output, metadata: item.metadata }
      @client.observe("experiment-item-evaluation") do
        @evaluators.flat_map { |evaluator| run_evaluator(evaluator, arguments) }
      end
    end

    def run_evaluator(evaluator, arguments)
      name = (evaluator.name if evaluator.respond_to?(:name)) || "evaluator"
      @client.observe(name, as_type: :evaluator, input: arguments) do |observation|
        evaluations = Evaluation.list(evaluator.call(**arguments))
        observation.update(output: evaluations.map { |evaluation| evaluation.to_h.compact })
        evaluations
      end
    rescue StandardError => e
      @client.config.logger.error("an evaluator failed: #{e.class}: #{e.message}")
      []
    end

    # What every span of the item gets.
    def propagated(item, task)
      {
        Attributes::EXPERIMENT_ID => @experiment_id,
        Attributes::EXPERIMENT_NAME => @run_name,
        Attributes::EXPERIMENT_METADATA => @metadata && Serializer.dump(@metadata),
        Attributes::EXPERIMENT_DATASET_ID => item.dataset_id,
        Attributes::EXPERIMENT_ITEM_ID => item.id || Digest::SHA256.hexdigest(Serializer.dump(item.input))[0, 16],
        Attributes::EXPERIMENT_ITEM_METADATA => (masked(item.metadata) if item.metadata.is_a?(Hash)),
        Attributes::EXPERIMENT_ITEM_ROOT_OBSERVATION_ID => task.id,
        Attributes::ENVIRONMENT => ENVIRONMENT
      }.compact
    end
  end
end
