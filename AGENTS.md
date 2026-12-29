# AGENTS.md

Instructions for coding agents. `CLAUDE.md` is a symbolic link to this file: edit only `AGENTS.md`.

`ruby_langfuse` is a Ruby SDK for Langfuse, built on OpenTelemetry. `README.md` describes what it does for its users.

## Workflow

The main agent plans, and then hands off the plan to the respective sub-agent in `.claude/agents/`.

## Commands

```sh
bundle install
bundle exec rake      # tests and lint, which have to pass before a pull request
bundle exec rake test
bundle exec rake lint
bundle exec ruby -Ilib -Itest test/ruby_langfuse/scores_test.rb                      # one file
bundle exec ruby -Ilib -Itest test/ruby_langfuse/scores_test.rb -n test_sends_scores # one test
```

The tests log `OpenTelemetry error: Unable to export` lines on purpose. Only the summary tells whether they passed.

## Architecture

- `lib/ruby_langfuse.rb`: the shared client. The public methods of `Client` are delegated to it automatically, except
  the ones listed there, so a new public method of `Client` is also a method of `RubyLangfuse`.
- `client.rb`: the public API. `api.rb`: requests to the REST API, with retries.
- `observation.rb`, `attributes.rb`, `serializer.rb`: the steps of a trace, and how they become attributes of spans.
- `propagation.rb`: attributes given to every nested span, kept in the context of OpenTelemetry.
- `span_processor.rb`, `delivery.rb`: send the spans in batches, and count which ones were sent or lost.
- `score_queue.rb`, `prompt_cache.rb`: scores sent from a thread, and prompts kept in memory.

## Constraints

- Ruby 3.4 is the oldest supported version, and the CI also runs 4.0 and 4.1.
- Tracing must not break the application: serialization and sending in the background log failures and do not raise.
- The code is used from many threads and after `fork`. Protect shared state, and keep both cases working.
- Use the names and environment variables of the official SDKs where possible.
- Use only the public API of OpenTelemetry, and do not add a dependency without asking the user.

## Conventions

- RuboCop decides the style: double quotes, and lines of at most 120 characters. Fix the code rather than
  disabling a cop.
- Comments say why, not what. Public methods have YARD tags (`@param`, `@return`, `@raise`).
- Tests follow `.claude/rules/testing.md`.
- A change that users notice also goes in `CHANGELOG.md`, and in `README.md` when it changes how the gem is used.

## Releases

Merging a new version in `lib/ruby_langfuse/version.rb` into `master` **publishes the gem**. Change the version only
when the user asks for a release, and say in the pull request that merging it publishes. `README.md` has the steps.
