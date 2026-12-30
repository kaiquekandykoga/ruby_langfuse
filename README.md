# ruby_langfuse

A Ruby SDK for [Langfuse](https://langfuse.com), the open source LLM engineering platform: tracing, prompt management,
scores and datasets.

Langfuse has SDKs for Python and JavaScript, and receives data from other languages by OpenTelemetry. This gem is built
on OpenTelemetry in the same way as those SDKs, and uses the same names and environment variables where it can. It is a
community project, not an official one.

## Installation

```sh
bundle add ruby_langfuse
```

It needs Ruby 3.4 or newer.

## Configuration

Set the keys of your project in the environment:

```sh
export LANGFUSE_PUBLIC_KEY="pk-lf-..."
export LANGFUSE_SECRET_KEY="sk-lf-..."
export LANGFUSE_BASE_URL="https://cloud.langfuse.com" # or https://us.cloud.langfuse.com, or your own server
```

Or in Ruby, as in a Rails initializer:

```ruby
RubyLangfuse.configure do |config|
  config.public_key = Rails.application.credentials.langfuse.public_key
  config.secret_key = Rails.application.credentials.langfuse.secret_key
  config.environment = Rails.env
end
```

| Setting | Environment variable | Default |
| --- | --- | --- |
| `public_key` | `LANGFUSE_PUBLIC_KEY` | |
| `secret_key` | `LANGFUSE_SECRET_KEY` | |
| `base_url` | `LANGFUSE_BASE_URL` | `https://cloud.langfuse.com` |
| `environment` | `LANGFUSE_TRACING_ENVIRONMENT` | |
| `release` | `LANGFUSE_RELEASE` | |
| `service_name` | `OTEL_SERVICE_NAME` | |
| `tracing_enabled` | `LANGFUSE_TRACING_ENABLED` | `true` |
| `media_upload_enabled` | `LANGFUSE_MEDIA_UPLOAD_ENABLED` | `true` |
| `sample_rate` | `LANGFUSE_SAMPLE_RATE` | `1.0` |
| `timeout` | `LANGFUSE_TIMEOUT` | `5` seconds |
| `flush_at` | `LANGFUSE_FLUSH_AT` | `512` spans |
| `flush_interval` | `LANGFUSE_FLUSH_INTERVAL` | `5` seconds |
| `prompt_cache_ttl` | `LANGFUSE_PROMPT_CACHE_DEFAULT_TTL_SECONDS` | `60` seconds |
| `capture_output` | | `false`, see [Tracing](#tracing) |
| `mask` | | |
| `logger` | | warnings to standard error |
| `tracer_provider`, `should_export_span` | | see [OpenTelemetry](#opentelemetry) |

Without keys, or with `tracing_enabled = false`, the tracing methods still run your blocks but send nothing, which suits
tests and development.

## Tracing

`observe` runs a block as a step of a trace, and returns the result of the block. Steps inside of it are nested.

```ruby
require "ruby_langfuse"

answer = RubyLangfuse.observe("answer-question", as_type: :agent, input: question) do |agent|
  documents = RubyLangfuse.observe("search", as_type: :retriever, input: question) do |retriever|
    search(question).tap { |found| retriever.update(output: found) }
  end

  text = RubyLangfuse.observe("llm", as_type: :generation, model: "my-model", input: documents) do |generation|
    response = call_the_model(documents)
    generation.update(output: response.text, usage_details: { input: response.input_tokens,
                                                              output: response.output_tokens })
    response.text
  end

  agent.update(output: text)
  text
end
```

The types are `span` (the default), `generation`, `event`, `embedding`, `agent`, `tool`, `chain`, `retriever`,
`guardrail` and `evaluator`. An exception marks the observation as failed, and is raised again. Its type and backtrace,
with the ones of its causes, are in the metadata as `exception_type` and `exception_stacktrace`.

With `capture_output: true`, the result of the block becomes the output, unless it is `nil` or an output was set. Set
`config.capture_output = true` to do it for every `observe`:

```ruby
RubyLangfuse.observe("search", as_type: :retriever, input: question, capture_output: true) { search(question) }
```

Code that is called inside of a block can add to its observation without receiving it:

```ruby
RubyLangfuse.current_observation&.update(metadata: { cache: "miss" })
RubyLangfuse.current_observation&.score(name: "relevance", value: 0.9)
```

When a block does not fit, end the observation by hand:

```ruby
observation = RubyLangfuse.start_observation("job", input: { id: 1 })
observation.start_observation("part").end
observation.update(output: "done", metadata: { attempts: 2 }).end
```

### Users, sessions, tags and metadata

```ruby
RubyLangfuse.propagate_attributes(user_id: user.id, session_id: chat.id, tags: ["beta"], metadata: { plan: "pro" }) do
  RubyLangfuse.observe("chat-turn") { reply }
end
```

Every observation created in the block gets the attributes. Values have at most 200 characters.

### Threads and jobs

The current observation and these attributes belong to the current fiber. `bind_context` takes them to another thread,
also of a pool. Without it, what the thread does is in a trace of its own, without the user and the session:

```ruby
threads = questions.map do |question|
  Thread.new(&RubyLangfuse.bind_context { RubyLangfuse.observe("answer") { answer(question) } })
end
threads.each(&:join)
```

For a background job, pass the Hash of `propagation_headers` as an argument, and use `continue_trace` in the job, as
[between services](#several-services).

### Trace ids

Use an id of your application to find or continue a trace later:

```ruby
trace_id = RubyLangfuse.create_trace_id(seed: "order-42")
RubyLangfuse.observe("process-order", trace_id: trace_id) { process }
RubyLangfuse.trace_url(trace_id)
```

### Several services

To keep one trace across services, send the headers of `propagation_headers` with a request, and run the work of the
other service inside of `continue_trace`:

```ruby
# The caller, inside of an observation
Net::HTTP.post(uri, body, RubyLangfuse.propagation_headers)

# The service that is called, as in a Rails controller
RubyLangfuse.continue_trace(request.headers) do
  RubyLangfuse.observe("answer") { answer }
end
```

Its observations are in the trace of the caller, and get the attributes of `propagate_attributes`. `continue_trace`
also accepts a Hash of headers and a Rack env.

With OpenTelemetry HTTP instrumentation and a baggage propagator, the headers are sent for you; pass
`as_baggage: true` to `propagate_attributes` to include its attributes.

The values are sent in clear, so use this only between services that you trust. `continue_trace` believes what the
caller says, also about the user.

### Private data

`mask` receives each input, output and metadata before it is sent:

```ruby
config.mask = ->(value) { value.is_a?(String) ? value.gsub(/\d{16}/, "[card]") : value }
```

It also receives the backtrace of an exception. It does not see error messages, what is given to `propagate_attributes`,
or the spans that other libraries create, as the anthropic gem and RubyLLM.

### Images, audio and files

Base64 data URIs in the input, output and metadata, also the base64 parts of Anthropic, Vertex AI and Gemini messages,
are uploaded on their own, and the trace refers to them. For bytes or files, use `RubyLangfuse::Media`:

```ruby
picture = RubyLangfuse::Media.from_file("cat.png")
RubyLangfuse.observe("describe", input: { picture: picture }) { describe(picture.content) }

RubyLangfuse::Media.new(bytes, content_type: "audio/wav")
```

`mask` runs before that. With `media_upload_enabled = false`, data URIs stay in the trace as they are. Media in the
spans that other libraries create, as the anthropic gem, is not uploaded.

To get the content of the references in what you read from the API, as data URIs:

```ruby
RubyLangfuse.resolve_media(item["input"])
```

### Sending

Data is sent by a thread, and the rest when the process ends. Where the process may be stopped or frozen before that, as
in serverless functions, call `RubyLangfuse.flush`. It returns whether everything was sent, also what the thread sent
since the last call:

```ruby
warn "Some data was lost" unless RubyLangfuse.flush(timeout: 10)
```

The timeout is in seconds, for traces, scores and media together. `RubyLangfuse.shutdown` does the same and stops the client.

When the server answers that a request is too large (413), its spans are sent again in smaller ones. A span that is too
large on its own is sent again with each text cut to 100,000 characters. This is logged, and `flush` returns `false`. If
that is still too large, the span is lost, and its name and size are logged.

What could not be sent is logged to `logger`. OpenTelemetry also logs its own errors, to standard output by default. That
logger is shared by the whole process, so the gem does not change it:

```ruby
OpenTelemetry.logger = Logger.new($stderr)
```

## Prompts

```ruby
prompt = RubyLangfuse.get_prompt("greeting") # the version with the label "production"
prompt.compile(name: "Ana")                  # "Hello {{name}}" becomes "Hello Ana"

RubyLangfuse.get_prompt("greeting", label: "staging")
RubyLangfuse.get_prompt("greeting", version: 3)
RubyLangfuse.get_prompt("greeting", fallback: "Hi {{name}}") # when Langfuse cannot be reached
```

When a prompt that is not in memory cannot be loaded because of a connection error, a rate limit or a server error, the
calls with a `fallback` return it at once for the next 10 seconds, without a request. `cache_ttl: 0` turns that off too.

A chat prompt compiles to an array of `{ role:, content: }`. The content may also be a list of parts, as text and
images, where variables are replaced in every string. Placeholders receive arrays of messages:

```ruby
prompt.compile(name: "Ana", history: [{ role: "user", content: "Hi" }])
```

Pass the prompt to a generation to link them: `observe("llm", as_type: :generation, prompt: prompt)`.

Prompts are kept in memory for 60 seconds. After that, the old one is still returned while a thread gets the new one.

```ruby
RubyLangfuse.create_prompt(name: "greeting", prompt: "Hello {{name}}", labels: ["production"])
RubyLangfuse.update_prompt(name: "greeting", version: 3, new_labels: ["production"])
```

## Scores

```ruby
RubyLangfuse.observe("answer") do |observation|
  observation.score(name: "relevance", value: 0.9)
  observation.score_trace(name: "helpful", value: true, comment: "The user said thanks")
end

RubyLangfuse.create_score(name: "tone", value: "friendly", trace_id: trace_id)
```

## Datasets

```ruby
RubyLangfuse.create_dataset(name: "questions")
RubyLangfuse.create_dataset_item(dataset_name: "questions", input: "2 + 2?", expected_output: "4")
RubyLangfuse.dataset_items("questions").each { |item| puts item["input"] }
```

`RubyLangfuse::Media` in the input, expected output or metadata of an item is uploaded before the item is created. If an
upload fails, it raises and the item is not created.

## Experiments

Run your application on a dataset, or on data of your own, and compare the runs in Langfuse:

```ruby
exact = ->(output:, expected_output:, **) { { name: "exact", value: output == expected_output } }
accuracy = lambda do |item_results:|
  values = item_results.flat_map { |result| result.evaluations.map(&:value) }
  { name: "accuracy", value: values.count(true).fdiv(values.size) } unless values.empty?
end

result = RubyLangfuse.run_experiment(
  name: "capitals", data: RubyLangfuse.dataset_items("questions"),
  evaluators: [exact], run_evaluators: [accuracy], max_concurrency: 5
) { |item| answer(item.input) }

result.experiment_url
```

The data can also be `[{ input: "France", expected_output: "Paris" }]`. Each item runs in a thread and has its own
trace. An item that fails has its exception in `result.item_results[i].error`, and does not stop the others. With
tracing disabled, the block and the evaluators still run and nothing is sent.

`RubyLangfuse.dataset_items("questions", version: time)` reads a dataset as it was at a time. Give the same
`dataset_version: time` to `run_experiment` to record it.

## Other endpoints

`RubyLangfuse.api` calls any endpoint of the [API](https://api.reference.langfuse.com):

```ruby
RubyLangfuse.api.get("/api/public/v2/observations", traceId: trace_id)
```

Errors are subclasses of `RubyLangfuse::Error`, as `RubyLangfuse::NotFoundError` and `RubyLangfuse::ConnectionError`.

## Integrations

### OpenAI

For the official [openai](https://github.com/openai/openai-ruby) gem:

```ruby
openai = RubyLangfuse.trace_openai(OpenAI::Client.new)
openai.chat.completions.create(model: "my-model", messages: [{ role: "user", content: "Hi" }])
```

`chat.completions`, `responses` and `embeddings` of this client are recorded with their input, output, model and token
usage, also when streamed. A stream is recorded once it was read to its end or closed. OpenAI only tells the usage of a
streamed chat completion with `stream_options: { include_usage: true }`. The metadata has the id of the response, the
finish reason, the response format and the like. An answer that was cut, as by the limit of tokens, has the level
`WARNING`.

`chat.completions.run_tools` is an `agent` observation, with a generation for each round and a `tool` observation for
each call of a tool. Other endpoints, as images, audio and moderations, are not recorded: use `observe` for them. Call
`trace_openai` again after `RubyLangfuse.configure`.

### Anthropic

The [anthropic](https://github.com/anthropics/anthropic-sdk-ruby) gem creates its own spans:

```ruby
anthropic = Anthropic::Client.new(
  open_telemetry: { tracer_provider: RubyLangfuse.tracer_provider, traces: { content_mode: :content } }
)
```

Without `content_mode: :content`, the messages are not recorded. That gem cuts the content of a span at 750,000 bytes,
which `max_content_bytes` in `traces` changes.

### RubyLLM

[RubyLLM](https://rubyllm.com) uses the global tracer provider of OpenTelemetry:

```ruby
OpenTelemetry.tracer_provider = RubyLangfuse.tracer_provider
RubyLLM::OpenTelemetry.enable(content: true)
```

If your application configures OpenTelemetry itself, give its provider to `config.tracer_provider` instead, as below.

## OpenTelemetry

By default, the client has its own `TracerProvider` and does not touch the one of your application. To also send the LLM
spans of other OpenTelemetry libraries, give it yours:

```ruby
OpenTelemetry::SDK.configure
RubyLangfuse.configure { |config| config.tracer_provider = OpenTelemetry.tracer_provider }
```

Only the spans of this gem and of RubyLLM, and the ones with `gen_ai.*` attributes, go to Langfuse.
`should_export_span` changes that:

```ruby
config.should_export_span = ->(span) { span.instrumentation_scope.name.start_with?("my_app") }
```

The spans of this gem also go to the other exporters of that provider. The provider decides the sampling, so
`sample_rate` is not used, and its resource has the name of the service, so `service_name` is not used either.

## What is not here yet

Compared to the official SDKs: skills, the evaluation of traces that exist already in batches, and composite evaluators
in experiments.

## Development

```sh
bundle install
bundle exec rake # tests and lint
```

To release, change `lib/ruby_langfuse/version.rb`, and run `bundle install` to update `Gemfile.lock`.
When the new version reaches `master`, a workflow runs the tests, makes the release on GitHub and publishes the gem.

## License

[BSD-3-Clause](LICENSE)
