# frozen_string_literal: true

require "test/unit"
require "webmock/test_unit"
require "ruby_langfuse"

module ClientHelper
  BASE_URL = "https://langfuse.test"

  def setup
    super
    @exporter = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
    @log = StringIO.new
    @clients = []
  end

  def teardown
    @clients.each(&:shutdown)
    super
  end

  def new_client(**settings)
    config = RubyLangfuse::Configuration.new(env: {})
    defaults = { public_key: "pk", secret_key: "sk", base_url: BASE_URL, logger: Logger.new(@log),
                 span_exporter: @exporter }
    defaults.merge(settings).each { |name, value| config.public_send(:"#{name}=", value) }
    RubyLangfuse::Client.new(config).tap { |client| @clients << client }
  end

  # @return [Hash{String => OpenTelemetry::SDK::Trace::SpanData}] the spans that were sent, by name
  def spans(client)
    client.flush
    @exporter.finished_spans.to_h { |span| [span.name, span] }
  end

  def stub_json(verb, path, body, status: 200, **conditions)
    stub = stub_request(verb, "#{BASE_URL}#{path}")
    stub = stub.with(**conditions) unless conditions.empty?
    stub.to_return(status:, body: JSON.generate(body))
  end
end
