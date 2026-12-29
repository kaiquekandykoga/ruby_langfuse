# frozen_string_literal: true

require "test_helper"

class RubyLangfuseTest < Test::Unit::TestCase
  def teardown
    RubyLangfuse.shutdown
  end

  def test_has_a_version
    assert_match(/\A\d+\.\d+\.\d+\z/, RubyLangfuse::VERSION)
  end

  def test_shares_a_client
    exporter = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
    RubyLangfuse.configure do |config|
      config.public_key = "pk"
      config.secret_key = "sk"
      config.span_exporter = exporter
    end

    assert_same RubyLangfuse.client, RubyLangfuse.client
    assert_equal 1, RubyLangfuse.observe("a") { 1 }
    RubyLangfuse.flush
    assert_equal ["a"], exporter.finished_spans.map(&:name)
  end

  def test_shutdown_tells_whether_everything_was_sent
    assert_true RubyLangfuse.shutdown
    RubyLangfuse.configure { |config| config.tracing_enabled = false }
    assert_true RubyLangfuse.shutdown(timeout: 1)
  end

  def test_configuring_again_stops_the_previous_client
    RubyLangfuse.configure { |config| config.tracing_enabled = false }
    previous = RubyLangfuse.client
    RubyLangfuse.configure { |config| config.tracing_enabled = false }
    assert_not_same previous, RubyLangfuse.client
  end
end
