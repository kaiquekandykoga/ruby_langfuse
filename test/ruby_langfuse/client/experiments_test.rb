# frozen_string_literal: true

require "test_helper"

class ExperimentsTest < Test::Unit::TestCase
  include ClientHelper

  def setup
    super
    @projects = stub_json(:get, "/api/public/projects", { data: [{ id: "p" }] })
    @scores = []
    stub_request(:post, "#{BASE_URL}/api/public/scores").to_return do |request|
      @scores.concat(JSON.parse(request.body))
      { status: 202, body: '{"message":"Accepted"}' }
    end
  end

  def test_runs_the_block_for_each_item
    data = [{ input: { city: "a" }, expected_output: "A", metadata: { n: 1 } },
            { "id" => "i2", "datasetId" => "d", "input" => "b", "expectedOutput" => "B", "metadata" => nil }]

    result = new_client.run_experiment(name: "capitals", data: data.lazy) { |item| item.input.to_s.upcase }

    first, second = result.item_results.map(&:item)
    assert_equal [{ city: "a" }, "A", { n: 1 }, nil, nil], first.to_h.values
    assert_equal ["b", "B", nil, "i2", "d"], second.to_h.values
    assert_equal "B", result.item_results.last.output
    assert_equal "capitals", result.name
  end

  def test_needs_a_block_and_a_positive_concurrency
    client = new_client
    assert_raise(ArgumentError) { client.run_experiment(name: "a", data: []) }
    [0, -1].each do |max_concurrency|
      assert_raise(ArgumentError) { client.run_experiment(name: "a", data: [], max_concurrency:) { nil } }
    end
  end

  def test_runs_items_in_at_most_max_concurrency_threads
    started = Thread::Queue.new
    release = Thread::Queue.new
    client = new_client
    run = Thread.new do
      client.run_experiment(name: "a", data: inputs(1, 2, 3), max_concurrency: 2) do |item|
        started << item.input
        release.pop(timeout: 10)
        item.input
      end
    end

    2.times { assert_not_nil started.pop(timeout: 5) }
    assert_nil started.pop(timeout: 0.05)
    3.times { release << true }

    assert_equal([1, 2, 3], run.value.item_results.map(&:output))
  end

  def test_an_item_that_fails_does_not_stop_the_others
    result = new_client.run_experiment(name: "a", data: inputs(1, 0, 2), max_concurrency: 1) { |item| 2 / item.input }

    assert_equal([2, nil, 1], result.item_results.map(&:output))
    assert_equal([NilClass, ZeroDivisionError, NilClass], result.item_results.map { |item| item.error.class })
    assert_include @log.string, "divided by 0"
  end

  def test_starts_no_new_items_when_the_caller_is_interrupted
    started = Thread::Queue.new
    release = Thread::Queue.new
    client = new_client
    threads = nil
    run = Thread.new do
      client.run_experiment(name: "a", data: inputs(1, 2, 3), max_concurrency: 1) do |item|
        threads = Thread.current
        started << item.input
        release.pop(timeout: 10)
      end
    end
    run.report_on_exception = false
    interruption = Class.new(RuntimeError)

    assert_equal 1, started.pop(timeout: 5)
    run.raise(interruption)
    assert_raise(interruption) { run.value }
    3.times { release << true }

    assert_not_nil threads.join(5)
    assert_true started.empty?
  end

  def test_each_item_is_a_trace_with_a_task
    client = new_client
    result = client.observe("caller") do
      client.run_experiment(name: "a", data: [{ input: "in" }]) do
        client.observe("call") { "out" }
      end
    end

    spans = spans(client)
    root = spans["experiment-item-run"]
    task = spans["experiment-item-task"]
    assert_equal result.item_results.first.trace_id, root.hex_trace_id
    assert_not_equal spans["caller"].hex_trace_id, root.hex_trace_id
    assert_equal OpenTelemetry::Trace::INVALID_SPAN_ID, root.parent_span_id
    assert_equal root.span_id, task.parent_span_id
    assert_equal task.span_id, spans["call"].parent_span_id
    assert_equal "span", task.attributes["langfuse.observation.type"]
    [root, task].each do |span|
      assert_equal %w[in out], span.attributes.values_at("langfuse.observation.input", "langfuse.observation.output")
    end
  end

  def test_merges_the_metadata_of_the_item_the_experiment_and_the_run
    client = new_client
    client.run_experiment(name: "a", run_name: "r", metadata: { model: "m", n: 2 },
                          data: [{ "input" => 1, "datasetId" => "d", "id" => "i", "metadata" => { n: 1, x: 1 } }]) { 1 }

    expected = { "n" => 2, "x" => 1, "model" => "m", "experiment_name" => "a", "experiment_run_name" => "r",
                 "dataset_id" => "d", "dataset_item_id" => "i" }
    spans(client).values_at("experiment-item-run", "experiment-item-task").each do |span|
      assert_equal expected, JSON.parse(span.attributes["langfuse.observation.metadata"])
    end
  end

  def test_names_the_run_after_the_time
    result = new_client.run_experiment(name: "a", data: [], description: "why") { nil }

    assert_match(/\Aa - \d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z\z/, result.run_name)
    assert_equal "why", result.description
  end

  def test_describes_the_experiment_on_the_root_and_the_task
    client = new_client(mask: ->(value) { value == "secret" ? "***" : value })
    data = [{ "input" => 1, "expectedOutput" => "secret", "datasetId" => "d", "id" => "i" }]
    client.run_experiment(name: "a", data:, description: "why", dataset_version: Time.utc(2026)) do
      client.observe("child") { nil }
    end

    spans = spans(client)
    keys = %w[description item.expected_output item.version].map { |key| "langfuse.experiment.#{key}" }
    spans.values_at("experiment-item-run", "experiment-item-task").each do |span|
      assert_equal ["why", "***", "2026-01-01T00:00:00.000000Z"], span.attributes.values_at(*keys)
    end
    assert_equal [nil, nil, nil], spans["child"].attributes.values_at(*keys)
  end

  def test_has_no_version_for_data_that_is_not_of_a_dataset
    client = new_client
    client.run_experiment(name: "a", data: inputs(1), dataset_version: "2026-01-01") { nil }

    assert_nil spans(client)["experiment-item-task"].attributes["langfuse.experiment.item.version"]
  end

  def test_identifies_a_run_of_a_dataset_like_the_other_sdks
    data = [{ input: 1 }, { "input" => 2, "datasetId" => "d", "id" => "i" }]

    result = new_client.run_experiment(name: "a", run_name: "r", data:) { nil }

    id = Digest::SHA256.hexdigest('["langfuse-experiment-v1","p","d","r"]')[0, 16]
    assert_equal id, result.experiment_id
    assert_equal "#{BASE_URL}/project/p/experiments/results?baseline=#{id}", result.experiment_url
  end

  def test_identifies_a_run_of_local_data_at_random
    client = new_client
    ids = Array.new(2) { client.run_experiment(name: "a", run_name: "r", data: inputs(1)) { nil }.experiment_id }

    ids.each { |id| assert_match(/\A\h{16}\z/, id) }
    assert_equal 2, ids.uniq.size
    assert_not_include @log.string, "project"
  end

  def test_runs_without_the_id_of_the_project
    stub_json(:get, "/api/public/projects", { message: "no" }, status: 400)
    data = [{ "input" => 1, "datasetId" => "d", "id" => "i" }]

    result = new_client.run_experiment(name: "a", data:) { 2 }

    assert_equal 2, result.item_results.first.output
    assert_match(/\A\h{16}\z/, result.experiment_id)
    assert_nil result.experiment_url
    assert_include @log.string, "the id of the project could not be loaded"
  end

  def test_loads_the_project_id_once
    client = new_client
    client.run_experiment(name: "a", data: []) { nil }

    assert_equal "#{BASE_URL}/project/p/traces/t", client.trace_url("t")
    assert_requested @projects, times: 1
  end

  def test_marks_every_span_of_an_item_as_of_the_experiment
    client = new_client(environment: "production", mask: ->(value) { value == { secret: 1 } ? "***" : value })
    data = [{ "input" => 1, "datasetId" => "d", "id" => "i", "metadata" => { secret: 1 } }]
    result = client.run_experiment(name: "a", run_name: "r", data:, metadata: { m: 2 }) do
      client.observe("child") { nil }
    end

    spans = spans(client)
    expected = {
      "langfuse.experiment.id" => result.experiment_id,
      "langfuse.experiment.name" => "r",
      "langfuse.experiment.metadata" => '{"m":2}',
      "langfuse.experiment.dataset.id" => "d",
      "langfuse.experiment.item.id" => "i",
      "langfuse.experiment.item.metadata" => "***",
      "langfuse.experiment.item.root_observation_id" => spans["experiment-item-task"].hex_span_id,
      "langfuse.environment" => "sdk-experiment"
    }
    assert_equal %w[child experiment-item-run experiment-item-task], spans.keys.sort
    spans.each_value { |span| assert_equal expected, span.attributes.slice(*expected.keys), span.name }
  end

  def test_masks_the_metadata_of_the_experiment
    client = new_client(mask: ->(value) { value == { key: "secret" } ? "***" : value })
    client.run_experiment(name: "a", data: inputs(1), metadata: { key: "secret" }) { nil }

    assert_equal "***", spans(client)["experiment-item-task"].attributes["langfuse.experiment.metadata"]
  end

  def test_identifies_local_items_by_their_input
    client = new_client
    client.run_experiment(name: "a", data: [{ input: { q: 1 }, metadata: "text" }]) { nil }

    attributes = spans(client)["experiment-item-task"].attributes
    assert_equal Digest::SHA256.hexdigest('{"q":1}')[0, 16], attributes["langfuse.experiment.item.id"]
    %w[metadata item.metadata dataset.id].each do |key|
      assert_false attributes.key?("langfuse.experiment.#{key}"), key
    end
  end

  def test_marks_the_task_and_the_root_as_failed
    client = new_client
    client.run_experiment(name: "a", data: inputs(1)) { raise KeyError, "missing" }

    spans(client).values_at("experiment-item-run", "experiment-item-task").each do |span|
      assert_equal "ERROR", span.attributes["langfuse.observation.level"], span.name
      assert_equal "KeyError: missing", span.attributes["langfuse.observation.status_message"]
    end
  end

  def test_evaluates_each_item
    received = []
    accuracy = lambda do |input:, output:, expected_output:, metadata:|
      received << [input, output, expected_output, metadata]
      RubyLangfuse::Evaluation.new(name: "accuracy", value: 1)
    end
    several = ->(**) { [{ name: "a", value: 2 }, { "name" => "b", "value" => "good", "comment" => "c" }] }
    nothing = ->(**) {}
    data = [{ input: 1, expected_output: 2, metadata: { m: 3 } }]

    result = new_client.run_experiment(name: "a", data:, evaluators: [accuracy, several, nothing]) { 4 }

    assert_equal [[1, 4, 2, { m: 3 }]], received
    evaluations = result.item_results.first.evaluations
    assert_equal(%w[accuracy a b], evaluations.map(&:name))
    assert_equal ["b", "good", "c", nil, nil, nil], evaluations.last.to_h.values
  end

  def test_traces_the_evaluators
    client = new_client
    exact = Module.new do
      def self.name = "exact"
      def self.call(**) = { name: "exact", value: 1 }
    end
    data = [{ input: 1, expected_output: 2 }]
    client.run_experiment(name: "a", data:, evaluators: [exact, ->(**) { client.observe("judge") { nil } }]) { 3 }

    spans = spans(client)
    evaluation = spans["experiment-item-evaluation"]
    assert_equal spans["experiment-item-run"].span_id, evaluation.parent_span_id
    %w[exact evaluator].each do |name|
      assert_equal evaluation.span_id, spans[name].parent_span_id, name
      assert_equal "evaluator", spans[name].attributes["langfuse.observation.type"]
      assert_equal "sdk-experiment", spans[name].attributes["langfuse.environment"]
    end
    assert_equal '{"input":1,"output":3,"expected_output":2,"metadata":null}',
                 spans["exact"].attributes["langfuse.observation.input"]
    assert_equal '[{"name":"exact","value":1}]', spans["exact"].attributes["langfuse.observation.output"]
    assert_equal spans["evaluator"].span_id, spans["judge"].parent_span_id
    assert_nil evaluation.attributes["langfuse.experiment.item.expected_output"]
  end

  def test_has_no_evaluation_span_without_evaluators
    client = new_client
    client.run_experiment(name: "a", data: inputs(1)) { nil }

    assert_not_include spans(client).keys, "experiment-item-evaluation"
  end

  def test_an_evaluator_that_fails_does_not_stop_the_others
    client = new_client
    evaluators = [->(**) { raise KeyError, "broken" }, ->(**) { { name: "ok", value: 1 } }]

    result = client.run_experiment(name: "a", data: inputs(1), evaluators:) { 2 }

    item = result.item_results.first
    assert_equal([["ok"], nil], [item.evaluations.map(&:name), item.error])
    exported = spans(client) && @exporter.finished_spans.select { |span| span.name == "evaluator" }
    assert_equal(["ERROR", nil], exported.map { |span| span.attributes["langfuse.observation.level"] })
    assert_include @log.string, "broken"
  end

  def test_scores_the_task_with_each_evaluation
    client = new_client
    evaluator = lambda do |**|
      { name: "n", value: true, comment: "c", metadata: { k: 1 }, data_type: "BOOLEAN", config_id: "cfg" }
    end

    result = client.run_experiment(name: "a", data: inputs(1), evaluators: [evaluator]) { 2 }

    task = spans(client)["experiment-item-task"]
    expected = { "name" => "n", "value" => 1, "comment" => "c", "metadata" => { "k" => 1 }, "dataType" => "BOOLEAN",
                 "configId" => "cfg", "traceId" => result.item_results.first.trace_id,
                 "observationId" => task.hex_span_id }
    assert_equal([expected], @scores.map { |score| score.except("id", "timestamp", "environment") })
  end

  def test_leaves_out_the_scores_of_traces_that_are_not_sampled
    client = new_client(sample_rate: 0.0)
    result = client.run_experiment(name: "a", data: inputs(1), evaluators: [->(**) { { name: "n", value: 1 } }]) { 2 }
    client.flush

    assert_equal 1, result.item_results.first.evaluations.size
    assert_empty @scores
  end

  def test_a_score_that_raises_does_not_stop_the_run
    broken = Object.new
    def broken.to_s = raise("no type")
    evaluator = ->(**) { [{ name: "bad", value: 1, data_type: broken }, { name: "good", value: 1 }] }
    client = new_client

    result = client.run_experiment(name: "a", data: inputs(1), evaluators: [evaluator]) { 2 }
    client.flush

    assert_nil result.item_results.first.error
    assert_equal(%w[bad good], result.item_results.first.evaluations.map(&:name))
    assert_equal(["good"], @scores.map { |score| score["name"] })
    assert_include @log.string, "no type"
  end

  def test_sends_everything_before_returning
    new_client.run_experiment(name: "a", data: inputs(1), evaluators: [->(**) { { name: "n", value: 1 } }]) { 2 }

    assert_equal 1, @scores.size
    assert_equal(3, @exporter.finished_spans.count { |span| span.name != "evaluator" })
  end

  def test_runs_the_run_evaluators_on_the_successful_items
    received = nil
    total = lambda do |item_results:|
      received = item_results
      { name: "total", value: item_results.sum(&:output) }
    end
    broken = ->(**) { raise KeyError, "broken run evaluator" }

    result = new_client.run_experiment(name: "a", data: inputs(1, 0, 2), run_evaluators: [broken, total]) do |item|
      2 / item.input
    end

    assert_equal([2, 1], received.map(&:output))
    assert_equal(["total"], result.run_evaluations.map(&:name))
    assert_equal([["total", 3, result.experiment_id, nil]],
                 @scores.map { |score| score.values_at("name", "value", "datasetRunId", "traceId") })
    assert_include @log.string, "broken run evaluator"
  end

  def test_a_run_score_that_raises_does_not_stop_the_others
    broken = Object.new
    def broken.to_s = raise("no type")
    evaluator = ->(**) { [{ name: "bad", value: 1, data_type: broken }, { name: "good", value: 1 }] }

    result = new_client.run_experiment(name: "a", data: [], run_evaluators: [evaluator]) { nil }

    assert_equal(%w[bad good], result.run_evaluations.map(&:name))
    assert_equal(["good"], @scores.map { |score| score["name"] })
  end

  def test_runs_with_tracing_disabled
    [{ tracing_enabled: false }, { public_key: nil, secret_key: nil }].each do |settings|
      client = new_client(**settings)
      result = client.run_experiment(name: "a", data: [{ "input" => 1, "datasetId" => "d", "id" => "i" }],
                                     evaluators: [->(output:, **) { { name: "n", value: output } }],
                                     run_evaluators: [->(item_results:) { { name: "t", value: item_results.size } }]) do
        2
      end

      assert_equal [2, 1], [result.item_results.first.evaluations.first.value, result.run_evaluations.first.value]
      assert_nil result.experiment_url
    end
    assert_not_requested :any, /langfuse/
    assert_empty @exporter.finished_spans
    assert_not_include @log.string, "random id"
  end

  def test_is_available_on_the_shared_client
    assert_respond_to RubyLangfuse, :run_experiment
  end

  def test_keeps_an_expected_output_that_is_false
    result = new_client.run_experiment(name: "a", data: [{ input: 1, expected_output: false }]) { nil }

    assert_equal false, result.item_results.first.item.expected_output
  end

  def test_accepts_metadata_with_any_keys
    client = new_client
    result = client.run_experiment(name: "a", data: [{ input: 1, metadata: { 1 => "one" } }]) { 2 }

    assert_equal 2, result.item_results.first.output
    metadata = spans(client)["experiment-item-run"].attributes["langfuse.observation.metadata"]
    assert_equal "one", JSON.parse(metadata)["1"]
  end

  private

  def inputs(*values)
    values.map { |input| { input: } }
  end
end
