# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Uploads of media. `RubyLangfuse::Media`, from bytes, a file or a data URI, base64 data URIs, and the base64 parts of
  Anthropic, Vertex AI and Gemini messages are uploaded in the background, and references take their place in the trace.
  `LANGFUSE_MEDIA_UPLOAD_ENABLED=false` turns it off.
- `create_dataset_item` uploads the `Media` of an item before creating it.
- `resolve_media`, to get the content of references as data URIs.
- `trace_openai`, which records the chat completions, responses and embeddings of the official openai gem, also the
  streamed ones.
- `tracer_provider`, to send the spans of the anthropic and ruby_llm gems, and of other OpenTelemetry libraries.
- `run_experiment`, which runs a task over a dataset or local data, traces each item, scores it with evaluators and
  groups the traces as an experiment in Langfuse.
- `dataset_items` accepts `version:`, to read the items as they were at a time.
- `propagation_headers` and `continue_trace`, to keep one trace across services with the W3C trace context and baggage
  headers, with the same baggage names as the Python and JavaScript SDKs.
- `propagate_attributes(as_baggage: true)`, to send the attributes with OpenTelemetry HTTP instrumentation.
- Spans get the Langfuse attributes of the OpenTelemetry baggage, and are not marked as the root of a trace that an
  upstream service says it sent.

### Fixed

- A `Set` is sent as an array, and a `BigDecimal` or a `Rational` as a number. A `Range`, an `Enumerator` or a stream is
  sent as text, without being iterated, where it lost the whole value or could be consumed.
- What cannot be serialized, or is nested too deeply, is replaced by a marker, and the rest of the value is kept.
- One score that could not be serialized no longer drops its whole batch. A score is sent as it was when it was created,
  also when its metadata is changed afterwards.
- A prompt that was loading when it was deleted from the cache, as by `update_prompt`, no longer replaces the newer one.
- While Langfuse cannot be reached, `get_prompt` with a `fallback` no longer waits for every attempt on each call: a
  failure to load is remembered for 10 seconds.
- Chat prompts with messages whose content is nil or a list of parts can be compiled.
- A client that was shut down no longer keeps the spans of a `tracer_provider` that it shared, nor logs that they were
  not sent.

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

[Unreleased]: https://github.com/kaiquekandykoga/ruby_langfuse/compare/v0.2.1...HEAD
[0.2.1]: https://github.com/kaiquekandykoga/ruby_langfuse/releases/tag/v0.2.1
[0.2.0]: https://github.com/kaiquekandykoga/ruby_langfuse/releases/tag/v0.2.0
[0.1.0]: https://github.com/kaiquekandykoga/ruby_langfuse/releases/tag/v0.1.0
