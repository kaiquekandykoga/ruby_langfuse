# frozen_string_literal: true

require "test_helper"

class PromptCacheTest < Test::Unit::TestCase
  KEY = ["greet", nil, "production"].freeze

  def setup
    super
    @time = 0
    @log = StringIO.new
    @cache = RubyLangfuse::PromptCache.new(logger: Logger.new(@log), clock: -> { @time })
    @started = Queue.new
    @release = Queue.new
  end

  def fetch(ttl: 60, &load)
    @cache.fetch(KEY, ttl:, &load)
  end

  # A load that waits to be released, and then returns the result of the block.
  def slow_load(&result)
    lambda do
      @started << Thread.current
      @release.pop(timeout: 5)
      result.call
    end
  end

  # Lets the slow load end, and waits for its thread.
  def finish(thread)
    @release << true
    assert_not_nil thread.join(5)
  end

  def test_does_not_keep_a_load_that_began_before_delete
    thread = Thread.new { fetch(&slow_load { :old }) }
    @started.pop(timeout: 5)
    @cache.delete("greet")
    finish(thread)

    assert_equal :old, thread.value
    assert_equal(:new, fetch { :new })
  end

  def test_does_not_keep_a_refresh_that_began_before_delete
    fetch { :v1 }
    @time = 61
    fetch(&slow_load { :stale })
    thread = @started.pop(timeout: 5)
    @cache.delete("greet")
    assert_equal(:v2, fetch { :v2 })
    finish(thread)

    assert_equal(:v2, fetch { :v3 })
  end

  def test_keeps_a_newer_prompt_when_an_older_refresh_does_not_find_it
    fetch { :v1 }
    @time = 61
    fetch(&slow_load { raise RubyLangfuse::NotFoundError.new(404, "") })
    thread = @started.pop(timeout: 5)
    @cache.delete("greet")
    fetch { :v2 }
    finish(thread)

    assert_equal(:v2, fetch { :v3 })
  end

  def test_refreshes_again_after_delete_while_an_older_refresh_runs
    fetch { :v1 }
    @time = 61
    fetch(&slow_load { :stale })
    old = @started.pop(timeout: 5)
    @cache.delete("greet")
    fetch { :v2 }
    @time = 122
    refreshed = Queue.new
    fetch do
      refreshed << Thread.current
      :v3
    end

    thread = refreshed.pop(timeout: 5)
    assert_not_nil thread, "no refresh"
    thread.join(5)
    assert_equal(:v3, fetch { :v4 })
    finish(old)
  end

  def down
    -> { raise RubyLangfuse::ConnectionError, "down" }
  end

  def fetch_fast(ttl: 60, &load)
    @cache.fetch(KEY, ttl:, fail_fast: true, &load)
  end

  def test_tries_again_ten_seconds_after_a_failure
    assert_raise(RubyLangfuse::ConnectionError) { fetch_fast(&down) }
    @time = 9.9
    assert_raise(RubyLangfuse::ConnectionError) { fetch_fast { :early } }
    @time = 10

    assert_equal(:up, fetch_fast { :up })
  end

  def test_remembers_the_statuses_that_are_retried
    [429, 500, 502, 503, 504].each do |status|
      key = [status.to_s]
      error = RubyLangfuse::ApiError.for(status, "")
      assert_raise(error.class) { @cache.fetch(key, ttl: 60, fail_fast: true) { raise error } }

      assert_raise(error.class) { @cache.fetch(key, ttl: 60, fail_fast: true) { :again } }
    end
  end

  def test_does_not_remember_other_errors
    assert_raise(RubyLangfuse::NotFoundError) { fetch_fast { raise RubyLangfuse::NotFoundError.new(404, "") } }

    assert_equal(:up, fetch_fast { :up })
  end

  def test_does_not_remember_failures_without_a_cache
    assert_raise(RubyLangfuse::ConnectionError) { fetch_fast(ttl: 0, &down) }
    assert_equal(:up, fetch_fast { :up })

    @cache.delete("greet")
    assert_raise(RubyLangfuse::ConnectionError) { fetch_fast(&down) }
    assert_equal(:up, fetch_fast(ttl: 0) { :up })
  end

  def test_forgets_a_failure_after_a_successful_load
    assert_raise(RubyLangfuse::ConnectionError) { fetch_fast(&down) }
    fetch(ttl: 0) { :up }

    assert_equal(:again, fetch_fast { :again })
  end

  def test_forgets_a_failure_on_delete
    assert_raise(RubyLangfuse::ConnectionError) { fetch_fast(&down) }
    @cache.delete("greet")

    assert_equal(:up, fetch_fast { :up })
  end

  def test_does_not_remember_the_failure_of_a_load_that_began_before_delete
    thread = Thread.new do
      fetch_fast(&slow_load { down.call })
    rescue RubyLangfuse::ConnectionError => e
      e
    end
    @started.pop(timeout: 5)
    @cache.delete("greet")
    finish(thread)

    assert_equal(:up, fetch_fast { :up })
  end
end
