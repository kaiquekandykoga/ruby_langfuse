# frozen_string_literal: true

require "test_helper"

class DatasetsTest < Test::Unit::TestCase
  include ClientHelper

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
