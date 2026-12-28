# frozen_string_literal: true

require_relative "lib/ruby_langfuse/version"

Gem::Specification.new do |spec|
  spec.name = "ruby_langfuse"
  spec.version = RubyLangfuse::VERSION
  spec.authors = ["Kaíque Kandy Koga"]
  spec.summary = "A Ruby SDK for Langfuse, the open source LLM engineering platform"
  spec.description = "Trace LLM applications with Langfuse from Ruby. Tracing is built on OpenTelemetry, as in the " \
                     "Python and JavaScript SDKs of Langfuse. Prompt management, scores and datasets are included."
  spec.homepage = "https://github.com/kaiquekandykoga/ruby_langfuse"
  spec.license = "BSD-3-Clause"
  spec.required_ruby_version = ">= 3.4"

  spec.files = Dir["lib/**/*.rb", "README.md", "CHANGELOG.md", "LICENSE"]
  spec.require_paths = ["lib"]
  spec.metadata = {
    "rubygems_mfa_required" => "true",
    "source_code_uri" => spec.homepage,
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "changelog_uri" => "#{spec.homepage}/blob/master/CHANGELOG.md"
  }

  # A default gem only until Ruby 4.0.
  spec.add_dependency "logger", "~> 1.6"
  spec.add_dependency "opentelemetry-exporter-otlp", "~> 0.30"
  spec.add_dependency "opentelemetry-sdk", "~> 1.8"
end
