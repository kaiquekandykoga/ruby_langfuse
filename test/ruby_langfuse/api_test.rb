# frozen_string_literal: true

require "test_helper"

class ApiTest < Test::Unit::TestCase
  include ClientHelper

  def test_authenticates
    request = stub_json(:get, "/api/public/projects", { data: [{ id: "p1" }] }, basic_auth: %w[pk sk])
    client = new_client
    assert_true client.auth_check
    assert_equal "#{BASE_URL}/project/p1/traces/t", client.trace_url("t")
    assert_requested request, times: 2
  end

  def test_tells_that_the_keys_are_wrong
    stub_json(:get, "/api/public/projects", {}, status: 401)
    assert_false new_client.auth_check
  end

  def test_retries_only_what_can_be_repeated
    get = stub_request(:get, "#{BASE_URL}/x").to_return({ status: 503 }, { status: 200, body: "[1]" })
    post = stub_request(:post, "#{BASE_URL}/x").to_return(status: 503)
    api = new_client.api

    assert_equal [1], api.get("/x")
    assert_raise(RubyLangfuse::ApiError) { api.post("/x", {}) }
    assert_requested get, times: 2
    assert_requested post, times: 1
  end

  def test_raises_the_error_of_the_status
    stub_request(:get, "#{BASE_URL}/x").to_return(status: 404, body: "no such thing")
    error = assert_raise(RubyLangfuse::NotFoundError) { new_client.api.get("/x") }
    assert_equal [404, "no such thing"], [error.status, error.body]
  end

  def test_needs_keys
    assert_raise(RubyLangfuse::ConfigurationError) { new_client(secret_key: "").api.get("/x") }
  end

  def test_datasets
    path = "/api/public/dataset-items"
    stub_json(:get, path, { data: [{ id: 1 }, { id: 2 }] }, query: { datasetName: "a b", page: 1, limit: 2 })
    last = stub_json(:get, path, { data: [{ id: 3 }] }, query: { datasetName: "a b", page: 2, limit: 2 })
    stub_json(:get, path, { data: [] }, query: { datasetName: "a b", page: 3, limit: 2 })
    stub_json(:get, "/api/public/v2/datasets/a%20b", { name: "a b" })
    stub_json(:post, path, { id: "i" }, body: { datasetName: "a b", input: 1, expectedOutput: 2 })
    client = new_client

    items = client.dataset_items("a b", page_size: 2)
    assert_equal([1, 2], items.first(2).map { |item| item["id"] })
    assert_not_requested last
    assert_equal [1, 2, 3], items.map { |item| item["id"] }.to_a
    assert_equal "a b", client.get_dataset("a b")["name"]
    assert_equal "i", client.create_dataset_item(dataset_name: "a b", input: 1, expected_output: 2)["id"]
  end
end
