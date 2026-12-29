# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.1]

### Changed

- The variables of prompts are found with a scanner that is linear for any text, in place of a regex. The undocumented
  constant `Prompt::VARIABLE` is gone.
- The client and the prompts are split into files by feature. The public methods are the same.

## [0.2.0]

### Added

- `service_name`, which is also read from `OTEL_SERVICE_NAME`.
- `shutdown` returns whether everything was sent, and `RubyLangfuse.shutdown` accepts a timeout.
- Spans that could not be sent are logged to `logger`, with the reason.

### Changed

- `flush` also returns false when scores were not sent.
- The timeout of `flush` and `shutdown` is for traces and scores together, with the pauses between retries.

### Fixed

- `flush` waits for the spans that the thread is sending, and tells when some that it sent before were lost.

## [0.1.0]

### Added

- Tracing with every observation type of Langfuse, built on OpenTelemetry.
- Propagation of the user, the session, tags, metadata and other attributes to nested observations.
- Prompt management, with a cache and fallbacks.
- Scores, sent in the background.
- Datasets and their items.

[0.2.1]: https://github.com/kaiquekandykoga/ruby_langfuse/releases/tag/v0.2.1
[0.2.0]: https://github.com/kaiquekandykoga/ruby_langfuse/releases/tag/v0.2.0
[0.1.0]: https://github.com/kaiquekandykoga/ruby_langfuse/releases/tag/v0.1.0
