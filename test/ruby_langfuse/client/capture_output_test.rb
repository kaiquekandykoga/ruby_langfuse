# frozen_string_literal: true

require "test_helper"

# The result of a block as the output of its observation.
class CaptureOutputTest < Test::Unit::TestCase
  include ClientHelper

  OUTPUT = "langfuse.observation.output"

  def test_the_result_of_the_block_is_the_output
    client = new_client

    result = client.observe("work", capture_output: true) { "done" }

    assert_equal("done", result)
    assert_equal("done", spans(client).fetch("work").attributes[OUTPUT])
  end

  def test_an_output_that_was_set_stays
    client = new_client

    client.observe("given", capture_output: true, output: "mine") { "result" }
    client.observe("updated", capture_output: true) do |observation|
      observation.update(output: false)
      "result"
    end

    sent = spans(client)
    assert_equal("mine", sent.fetch("given").attributes[OUTPUT])
    assert_equal("false", sent.fetch("updated").attributes[OUTPUT])
  end

  def test_the_setting_captures_the_output_of_every_block_unless_it_says_otherwise
    client = new_client(capture_output: true)

    client.observe("outer") do |outer|
      outer.observe("inner") { "nested" }
      outer.observe("off", capture_output: false) { "secret" }
      "done"
    end

    sent = spans(client)
    assert_equal(%w[done nested], [sent.fetch("outer").attributes[OUTPUT], sent.fetch("inner").attributes[OUTPUT]])
    assert_nil(sent.fetch("off").attributes[OUTPUT])
  end

  def test_the_output_is_not_captured_by_default
    assert_false RubyLangfuse::Configuration.new(env: {}).capture_output
  end

  def test_what_has_no_value_is_not_captured
    client = new_client(capture_output: true)

    client.observe("nothing") { nil }
    client.observe("itself") { |observation| observation.update(model: "m") }

    spans(client).each_value { assert_nil(it.attributes[OUTPUT]) }
  end

  def test_the_captured_output_goes_through_the_mask
    client = new_client(mask: ->(value) { value.sub("hunter2", "***") })

    client.observe("work", capture_output: true) { "hunter2" }

    assert_equal("***", spans(client).fetch("work").attributes[OUTPUT])
  end

  # A BasicObject has no methods such as nil? or is_a?.
  def test_an_output_that_is_a_basic_object_given_to_update_does_not_break_the_block
    result = new_client.observe("work") do |observation|
      observation.update(output: BasicObject.new)
      1
    end

    assert_equal(1, result)
  end

  def test_an_output_that_is_a_basic_object_given_to_observe_does_not_break_the_block
    assert_equal(1, new_client.observe("work", output: BasicObject.new) { 1 })
  end

  def test_a_basic_object_can_be_the_captured_result
    object = BasicObject.new

    result = new_client.observe("work", capture_output: true) { object }

    assert_true(object.equal?(result))
  end
end
