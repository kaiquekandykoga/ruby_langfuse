# frozen_string_literal: true

require "test_helper"

# What flush and shutdown say about the data, and how long they take.
class DeliveryTest < Test::Unit::TestCase
  include ClientHelper

  TRACES_URL = "#{BASE_URL}/api/public/otel/v1/traces".freeze
  SCORES_URL = "#{BASE_URL}/api/public/scores".freeze

  # Calls the block for each export, which returns whether it worked.
  class Exporter
    attr_reader :calls

    def initialize(&export)
      @export = export
      @calls = 0
    end

    def export(_spans, timeout: nil) # rubocop:disable Lint/UnusedMethodArgument
      @calls += 1
      @export.call(@calls) ? 0 : 1
    end

    def force_flush(timeout: nil) = 0 # rubocop:disable Lint/UnusedMethodArgument
    def shutdown(timeout: nil) = 0 # rubocop:disable Lint/UnusedMethodArgument
  end

  def wait_until
    200.times { yield ? return : sleep(0.01) }
    flunk "it did not happen"
  end

  def assert_quick(limit = 3)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, limit
  end

  def score(client)
    client.create_score(name: "a", value: 1, trace_id: "t")
  end

  def test_flush_tells_once_that_a_batch_failed
    client = new_client(span_exporter: Exporter.new { |call| call > 1 })
    client.create_event("a")
    assert_false client.flush
    client.create_event("b")
    assert_true client.flush
  end

  def test_flush_tells_that_an_earlier_batch_failed_in_the_background
    client = new_client(span_exporter: Exporter.new { false }, flush_interval: 0.01)
    client.create_event("a")
    wait_until { @log.string.include?("1 spans were not sent") }

    assert_false client.flush
    assert_true client.flush
  end

  def test_flush_waits_for_the_batch_that_the_background_is_sending
    go_on = Queue.new
    exporter = Exporter.new { go_on.pop }
    client = new_client(span_exporter: exporter, flush_interval: 0.01)
    client.create_event("a")
    wait_until { exporter.calls == 1 }

    flush = Thread.new { client.flush }
    assert_nil flush.join(0.1)
    go_on << false
    assert_false flush.value
  end

  def test_shutdown_tells_whether_everything_was_sent
    client = new_client
    client.create_event("a")
    assert_true client.shutdown
    assert_true client.shutdown

    client = new_client(span_exporter: Exporter.new { false })
    client.create_event("a")
    assert_false client.shutdown
    assert_false client.shutdown
  end

  def test_shutdown_tells_that_the_background_failed
    client = new_client(span_exporter: Exporter.new { false }, flush_interval: 0.01)
    client.create_event("a")
    wait_until { @log.string.include?("1 spans were not sent") }
    assert_false client.shutdown
  end

  def test_the_timeout_includes_the_pauses_between_retries
    stub_request(:post, TRACES_URL).to_return(status: 503, headers: { "Retry-After" => "30" })
    client = new_client(span_exporter: nil)
    client.create_event("a")

    assert_quick { assert_false client.flush(timeout: 0.2) }
    assert_quick { assert_false client.shutdown(timeout: 0.2) }
    assert_include @log.string, "not everything was sent in 0.2 seconds"
  end

  def test_the_timeout_includes_the_scores
    go_on = Queue.new
    stub_request(:post, SCORES_URL).to_return do
      go_on.pop
      { status: 202, body: "{}" }
    end
    client = new_client
    client.create_event("a")
    score(client)

    assert_quick { assert_false client.flush(timeout: 0.2) }
    assert_equal ["a"], @exporter.finished_spans.map(&:name)
    # It goes on after the timeout, and nothing is lost.
    go_on << true
    assert_true client.flush(timeout: 3)
    assert_requested :post, SCORES_URL, times: 1
  end

  def test_flush_tells_once_that_scores_failed
    stub_request(:post, SCORES_URL).to_return({ status: 400 }, { status: 202, body: "{}" })
    client = new_client
    score(client)
    assert_false client.flush
    score(client)
    assert_true client.flush
  end

  def test_flush_tells_that_scores_failed_in_the_background
    stub_request(:post, SCORES_URL).to_return(status: 400)
    client = new_client(flush_interval: 0.01)
    score(client)
    wait_until { @log.string.include?("1 scores were not sent") }
    assert_false client.flush
  end

  def test_flush_tells_that_langfuse_rejected_a_score
    stub_request(:post, SCORES_URL).to_return(status: 207, body: '{"errors":[{"message":"wrong value"}]}')
    client = new_client
    score(client)
    assert_false client.flush
  end

  def test_logs_why_spans_were_not_sent
    stub_request(:post, TRACES_URL).to_return(status: 401)
    client = new_client(span_exporter: nil)
    client.create_event("a")
    assert_false client.flush
    assert_include @log.string, "1 spans were not sent: export-failure (401)"
  end

  def test_does_not_wait_in_a_fork_for_the_spans_of_the_parent
    go_on = Queue.new
    exporter = Exporter.new { |call| call > 1 || go_on.pop }
    client = new_client(span_exporter: exporter, flush_interval: 0.01)
    client.create_event("parent")
    wait_until { exporter.calls == 1 }
    pid = fork do
      client.create_event("child")
      exit!(client.flush(timeout: 3) ? 0 : 1)
    end
    assert_true Process.wait2(pid).last.success?
    go_on << true
    assert_true client.flush
  end
end
