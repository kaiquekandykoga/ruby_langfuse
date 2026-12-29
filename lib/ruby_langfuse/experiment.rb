# frozen_string_literal: true

module RubyLangfuse
  # An item of the data of an experiment, which the task receives. The ids are nil for data that is not of a dataset.
  ExperimentItem = Data.define(:input, :expected_output, :metadata, :id, :dataset_id) do
    # @param item [Hash] with symbol or string keys, as written by hand or as the API returns a dataset item
    def self.from(item)
      item = item.to_h.transform_keys(&:to_s)
      new(input: item["input"], expected_output: item.fetch("expected_output") { item["expectedOutput"] },
          metadata: item["metadata"], id: item["id"], dataset_id: item["datasetId"])
    end
  end

  # What an evaluator returns, and becomes a score.
  Evaluation = Data.define(:name, :value, :comment, :metadata, :data_type, :config_id) do
    def initialize(name:, value:, comment: nil, metadata: nil, data_type: nil, config_id: nil)
      super
    end

    # @return [Array<Evaluation>] of what an evaluator returned
    def self.list(returned)
      case returned
      when nil then []
      when Evaluation then [returned]
      when Array then returned.flat_map { |value| list(value) }
      when Hash then [new(**returned.transform_keys(&:to_sym))]
      else raise ArgumentError, "an evaluator returned a #{returned.class} and not an Evaluation"
      end
    end
  end

  # What became of one item: its output and evaluations, or the exception of the task.
  ExperimentItemResult = Data.define(:item, :output, :evaluations, :trace_id, :error) do
    def initialize(item:, output: nil, evaluations: [], trace_id: nil, error: nil)
      super
    end
  end

  # What {Client#run_experiment} returns. The item results are in the order of the data.
  ExperimentResult = Data.define(:name, :run_name, :description, :item_results, :run_evaluations, :experiment_id,
                                 :experiment_url)
end
