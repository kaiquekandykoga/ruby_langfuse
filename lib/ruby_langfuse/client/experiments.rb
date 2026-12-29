# frozen_string_literal: true

require "digest"
require "json"
require "securerandom"
require "time"

require_relative "../experiment_runner"

module RubyLangfuse
  class Client
    # The methods of {Client} for experiments.
    module Experiments
      # Runs the block on each item of the data, in threads, with a trace for each one. An item that fails is recorded
      # in its result and does not stop the others. Everything is sent before it returns. With tracing disabled, the
      # block and the evaluators run and nothing is sent.
      #
      # An evaluator receives the keywords input:, output:, expected_output: and metadata:, and a run evaluator
      # receives item_results:, the successful ones. Both return an {Evaluation}, a Hash with its fields, an Array of
      # those or nil.
      #
      # @param name [String]
      # @param data [Enumerable<Hash>] as {Datasets#dataset_items} returns, or with input, expected_output and metadata
      # @param run_name [String, nil] the name and the time, when it is not given
      # @param description [String, nil]
      # @param metadata [Hash, nil]
      # @param evaluators [Array<#call>] each evaluation is a score of the task observation
      # @param run_evaluators [Array<#call>] each evaluation is a score of the whole experiment
      # @param max_concurrency [Integer] the most items that run at the same time
      # @param dataset_version [Time, String, nil] the version given to {Datasets#dataset_items}
      # @yieldparam item [ExperimentItem]
      # @return [ExperimentResult]
      def run_experiment(name:, data:, run_name: nil, description: nil, metadata: nil, evaluators: [],
                         run_evaluators: [], max_concurrency: 10, dataset_version: nil, &task)
        raise ArgumentError, "run_experiment needs a block" unless task
        unless max_concurrency.is_a?(Integer) && max_concurrency.positive?
          raise ArgumentError, "max_concurrency must be a positive number"
        end

        run_name ||= "#{name} - #{Time.now.utc.iso8601(6)}"
        items = data.to_a.map { |item| ExperimentItem.from(item) }
        project = experiment_project_id
        experiment_id = experiment_id_of(items, project, run_name)
        runner = ExperimentRunner.new(self, task:, name:, run_name:, description:, metadata:, dataset_version:,
                                            experiment_id:, evaluators:)
        results = in_threads(items, max_concurrency) { |item| runner.call(item) }
        run_evaluations = evaluate_run(run_evaluators, results.reject(&:error), experiment_id)
        flush
        ExperimentResult.new(name:, run_name:, description:, item_results: results, run_evaluations:, experiment_id:,
                             experiment_url: experiment_url(project, experiment_id))
      end

      private

      # @return [String, nil] nil when it cannot be loaded, which does not stop an experiment
      def experiment_project_id
        project_id if config.tracing?
      rescue StandardError => e
        config.logger.debug("#{e.class}: #{e.message}")
        nil
      end

      # The other SDKs derive the id in the same way, so that the same run of a dataset is the same experiment.
      def experiment_id_of(items, project, run_name)
        dataset_id = items.filter_map(&:dataset_id).first
        if dataset_id && project
          seed = JSON.generate(["langfuse-experiment-v1", project, dataset_id, run_name])
          return Digest::SHA256.hexdigest(seed)[0, 16]
        end

        if dataset_id && config.tracing?
          config.logger.warn("the id of the project could not be loaded, so the experiment gets a random id")
        end
        SecureRandom.hex(8)
      end

      def experiment_url(project, experiment_id)
        "#{config.base_url.chomp("/")}/project/#{project}/experiments/results?baseline=#{experiment_id}" if project
      end

      # @return [Array<Evaluation>]
      def evaluate_run(evaluators, item_results, experiment_id)
        evaluators.flat_map do |evaluator|
          evaluations = Evaluation.list(evaluator.call(item_results:))
          evaluations.each do |evaluation|
            ExperimentRunner.score(config.logger, evaluation) do
              create_score(**evaluation.to_h, dataset_run_id: experiment_id)
            end
          end
        rescue StandardError => e
          config.logger.error("a run evaluator failed: #{e.class}: #{e.message}")
          []
        end
      end

      # @return [Array] the result of the block for each item, in the order of the items
      def in_threads(items, size)
        queue = Thread::Queue.new(items.each_with_index).close
        results = Array.new(items.size)
        threads = Array.new([size, items.size].min) do
          Thread.new do
            while (item, index = queue.pop)
              results[index] = yield(item)
            end
          end
        end
        threads.each(&:join)
        results
      ensure
        # When the caller is interrupted, the items that did not start are left out.
        queue&.clear
      end
    end
  end
end
