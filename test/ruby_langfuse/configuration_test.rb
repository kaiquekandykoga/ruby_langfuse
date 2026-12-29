# frozen_string_literal: true

require "test_helper"

class ConfigurationTest < Test::Unit::TestCase
  def config(**env)
    RubyLangfuse::Configuration.new(env: env.transform_keys(&:to_s))
  end

  def test_reads_the_environment
    config = config(LANGFUSE_PUBLIC_KEY: "pk", LANGFUSE_SECRET_KEY: "sk", LANGFUSE_BASE_URL: "http://localhost:3000",
                    LANGFUSE_SAMPLE_RATE: "0.5", LANGFUSE_FLUSH_AT: "10", LANGFUSE_TRACING_ENVIRONMENT: "staging")

    assert_equal ["pk", "sk", "http://localhost:3000"], [config.public_key, config.secret_key, config.base_url]
    assert_equal [0.5, 10, "staging"], [config.sample_rate, config.flush_at, config.environment]
    assert_true config.tracing?
  end

  def test_reads_the_service_name_of_opentelemetry
    assert_equal "shop", config(OTEL_SERVICE_NAME: "shop").service_name
    assert_nil config.service_name
  end

  def test_has_defaults
    assert_equal "https://cloud.langfuse.com", config.base_url
    assert_false config.tracing?
  end

  def test_can_disable_tracing
    assert_false config(LANGFUSE_PUBLIC_KEY: "pk", LANGFUSE_SECRET_KEY: "sk",
                        LANGFUSE_TRACING_ENABLED: "False").tracing?
  end

  def test_can_turn_media_uploads_off
    assert_true config.media_upload_enabled
    assert_false config(LANGFUSE_MEDIA_UPLOAD_ENABLED: "False").media_upload_enabled
    assert_false config(LANGFUSE_MEDIA_UPLOAD_ENABLED: "0").media_upload_enabled
  end

  def test_rejects_what_is_not_a_number
    assert_raise(RubyLangfuse::ConfigurationError) { config(LANGFUSE_TIMEOUT: "soon") }
  end

  data("sample_rate" => [:sample_rate, 2], "environment" => [:environment, "langfuse-x"],
       "base_url" => [:base_url, "cloud.langfuse.com"], "flush_at" => [:flush_at, 0])
  def test_validates((name, value))
    config = self.config
    config.public_send(:"#{name}=", value)
    assert_raise(RubyLangfuse::ConfigurationError) { config.validate! }
  end

  def test_does_not_show_the_secret_key
    assert_not_include config(LANGFUSE_SECRET_KEY: "sk-secret").inspect, "sk-secret"
  end
end
