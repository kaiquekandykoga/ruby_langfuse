# frozen_string_literal: true

require "test_helper"
require "bigdecimal"

class ScoresTest < Test::Unit::TestCase
  include ClientHelper

  def setup
    super
    @sent = []
    stub_request(:post, "#{BASE_URL}/api/public/scores").to_return do |request|
      @sent.concat(JSON.parse(request.body))
      { status: 202, body: '{"message":"Accepted"}' }
    end
  end

  def test_sends_scores
    client = new_client(environment: "test")
    id = client.create_score(name: "ok", value: true, trace_id: "t", comment: "fine", timestamp: Time.utc(2026))
    client.create_score(name: "kind", value: "good", session_id: "s")
    client.flush

    assert_equal({ "id" => id, "name" => "ok", "value" => 1, "traceId" => "t", "dataType" => "BOOLEAN",
                   "comment" => "fine", "environment" => "test", "timestamp" => "2026-01-01T00:00:00.000000Z" },
                 @sent.first)
    assert_equal %w[CATEGORICAL good], @sent.last.values_at("dataType", "value")
  end

  def test_scores_an_observation_and_its_trace
    client = new_client
    observation = client.observe("a") do |a|
      a.score(name: "one", value: 0.5)
      a.score_trace(name: "all", value: 1)
      a
    end
    client.flush

    assert_equal([[observation.trace_id, observation.id], [observation.trace_id, nil]],
                 @sent.map { |score| score.values_at("traceId", "observationId") })
  end

  def test_leaves_the_type_to_the_score_config
    client = new_client
    client.create_score(name: "a", value: 1, trace_id: "t", config_id: "c")
    client.flush
    assert_false @sent.first.key?("dataType")
  end

  def test_needs_a_target
    assert_raise(ArgumentError) { new_client.create_score(name: "a", value: 1) }
  end

  def test_sends_from_a_thread
    new_client(flush_interval: 0.01).create_score(name: "a", value: 1, trace_id: "t")
    100.times { @sent.empty? ? sleep(0.02) : break }
    assert_equal 1, @sent.size
  end

  def test_sends_in_batches_and_before_shutting_down
    client = new_client
    150.times { client.create_score(name: "a", value: it, trace_id: "t") }
    client.shutdown
    client.create_score(name: "late", value: 1, trace_id: "t")

    assert_equal 150, @sent.map { |score| score["id"] }.uniq.size
    assert_include @log.string, "the client is shut down"
  end

  def test_logs_failures
    stub_request(:post, "#{BASE_URL}/api/public/scores")
      .to_return({ status: 400, body: "bad" },
                 { status: 207, body: '{"accepted":0,"rejected":1,"errors":[{"message":"wrong value"}]}' })
    client = new_client
    2.times do
      client.create_score(name: "a", value: 1, trace_id: "t")
      client.flush
    end
    assert_include @log.string, "1 scores were not sent"
    assert_include @log.string, "wrong value"
  end

  def test_works_in_a_fork
    client = new_client
    client.create_score(name: "parent", value: 1, trace_id: "t")
    reader, writer = IO.pipe
    pid = fork do
      client.create_score(name: "child", value: 1, trace_id: "t")
      client.flush
      writer.write(@sent.map { |score| score["name"] }.join(","))
      writer.close
      exit!(0)
    end
    writer.close
    Process.wait(pid)
    assert_equal "child", reader.read
    client.flush
    assert_equal(["parent"], @sent.map { |score| score["name"] })
  end

  def test_sends_the_whole_batch_when_metadata_has_a_set
    client = new_client
    client.create_score(name: "a", value: 1, trace_id: "t")
    client.create_score(name: "b", value: 1, trace_id: "t", metadata: { ids: Set[1, 2] })
    client.flush

    assert_equal(%w[a b], @sent.map { |score| score["name"] })
    assert_equal({ "ids" => [1, 2] }, @sent.last["metadata"])
  end

  def test_sends_a_big_decimal_as_a_number
    client = new_client
    client.create_score(name: "a", value: BigDecimal("0.9"), trace_id: "t")
    client.flush

    assert_equal [0.9, "NUMERIC"], @sent.first.values_at("value", "dataType")
  end

  def test_sends_the_score_as_it_was_when_it_was_created
    client = new_client
    metadata = { tags: ["a"], note: +"first" }
    client.create_score(name: "a", value: 1, trace_id: "t", metadata:)
    metadata[:tags] << "b"
    metadata[:note] << " changed"
    metadata[:late] = true
    client.flush

    assert_equal({ "tags" => ["a"], "note" => "first" }, @sent.first["metadata"])
  end
end
