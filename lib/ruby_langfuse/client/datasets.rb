# frozen_string_literal: true

require_relative "../serializer"

module RubyLangfuse
  class Client
    # The methods of {Client} for datasets.
    module Datasets
      # @return [Hash] the dataset, as the API returns it
      def get_dataset(name)
        api.get("/api/public/v2/datasets/#{escape(name)}")
      end

      # @return [Hash]
      def create_dataset(name:, description: nil, metadata: nil)
        api.post("/api/public/v2/datasets", { name:, description:, metadata: }.compact)
      end

      # @param version [Time, String, nil] the items as they were at this time; a String is in ISO 8601
      # @return [Enumerator::Lazy<Hash>] the items, each page being loaded when it is needed
      def dataset_items(dataset_name, page_size: 50, version: nil)
        version = Serializer.timestamp(version) if version.is_a?(Time)
        pages = Enumerator.produce(1, &:succ).lazy.map do |page|
          query = { datasetName: dataset_name, page:, limit: page_size, version: }
          api.get("/api/public/dataset-items", **query).fetch("data")
        end
        pages.take_while(&:any?).flat_map(&:itself)
      end

      # The {RubyLangfuse::Media} in input, expected_output and metadata are uploaded before the item is created.
      #
      # @param id [String, nil] an id that exists already replaces the item
      # @raise [Error] when a media cannot be uploaded, so the item is not created
      # @return [Hash]
      def create_dataset_item(dataset_name:, input: nil, expected_output: nil, metadata: nil, id: nil,
                              source_trace_id: nil, source_observation_id: nil, status: nil)
        body = { datasetName: dataset_name, input:, expectedOutput: expected_output, metadata:, id:,
                 sourceTraceId: source_trace_id, sourceObservationId: source_observation_id, status: }
        api.post("/api/public/dataset-items", upload_item_media(body.compact))
      end
    end
  end
end
