# frozen_string_literal: true

require "test_helper"

# The current observation, and the context that code on other threads and fibers runs in.
class CurrentObservationTest < Test::Unit::TestCase
  include ClientHelper

  def test_the_current_observation_is_the_one_whose_block_is_running
    client = new_client

    client.observe("outer") do |outer|
      assert_same(outer, client.current_observation)
    end
  end

  def test_the_current_observation_follows_the_blocks_and_not_the_spans_of_other_libraries
    client = new_client
    tracer = client.tracer_provider.tracer("other")

    assert_nil(client.current_observation)
    client.observe("outer") do |outer|
      outer.observe("inner") { |inner| assert_same(inner, client.current_observation) }
      tracer.in_span("query") { assert_same(outer, client.current_observation) }
      assert_same(outer, client.current_observation)
    end
    assert_nil(client.current_observation)
  end

  def test_the_current_observation_works_with_tracing_off
    client = new_client(tracing_enabled: false)

    client.observe("work") { |work| assert_same(work, client.current_observation) }
  end

  def test_the_block_of_activate_gets_no_arguments
    observation = new_client.start_observation("work")

    observation.activate { |*arguments| assert_empty(arguments) }
  end

  def test_a_bound_block_runs_in_the_context_of_bind_context
    client = new_client
    bound = nil

    client.propagate_attributes(user_id: "u1") do
      client.observe("outer") { bound = client.bind_context { client.create_event(client.current_observation.id) } }
    end
    Thread.new(&bound).join

    sent = spans(client)
    outer = sent.delete("outer")
    child = sent.values.fetch(0)
    assert_equal([outer.hex_trace_id, outer.hex_span_id, "u1"],
                 [child.hex_trace_id, child.hex_parent_span_id, child.attributes["user.id"]])
  end

  def test_a_bound_block_passes_arguments_and_returns_its_result_and_restores_the_context
    client = new_client
    bound = client.observe("outer") do
      client.bind_context { |a, b:| [a, b, client.current_observation&.id] }
    end

    client.observe("elsewhere") do |elsewhere|
      a, b, id = Fiber.new { bound.call(1, b: 2) }.resume
      assert_equal([1, 2], [a, b])
      assert_not_equal(elsewhere.id, id)
      bound.call(1, b: 2)
      assert_same(elsewhere, client.current_observation)
    end
  end

  def test_bind_context_needs_a_block
    assert_raise(ArgumentError) { new_client.bind_context }
  end
end
