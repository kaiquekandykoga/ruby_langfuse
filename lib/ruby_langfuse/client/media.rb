# frozen_string_literal: true

require "securerandom"

require_relative "../media_detector"
require_relative "../media_resolver"

module RubyLangfuse
  class Client
    # The methods of {Client} for media. It is not called Media, which would hide {RubyLangfuse::Media} in Client.
    module MediaSupport
      # Uploads the media that {build_attributes} found, now that the observation has ids.
      #
      # @api private
      # @param found [Array<Array(Media, String)>] each media with its field
      def queue_media(found, span)
        # An observation that is not sent has no use for its media.
        return unless config.tracing? && span.recording? && span.context.trace_flags.sampled?

        found.uniq { |media, field| [media.id, field] }.each do |media, field|
          context = { traceId: span.context.hex_trace_id, observationId: span.context.hex_span_id, field: }
          @media_queue.push(MediaQueue::Job.new(media, context))
        end
      rescue StandardError => e
        config.logger.error("The media of an observation were not queued: #{e.message}")
      end

      # Gets the content of the media that a value refers to, as in the input of an observation that was read from the
      # API.
      #
      # @param value [String, Array, Hash, Object] references are looked for in strings, also in the ones of Arrays and
      #   of the values of Hashes
      # @return [Object] a copy, with a base64 data URI in the place of each reference. A reference to a media that
      #   cannot be loaded stays, and there is a warning.
      def resolve_media(value)
        MediaResolver.new(api, logger: config.logger).resolve(value)
      end

      private

      # Uploads the media of a dataset item that is about to be created, and waits, as an item must not refer to what
      # is not there. Data URIs are left as they are.
      #
      # @param item [Hash] the body of the request
      # @return [Hash] the item with references in the place of the media
      def upload_item_media(item)
        found = {}
        replaced = item.slice(:input, :expectedOutput, :metadata).to_h do |field, value|
          [field, Serializer.plain(value) { |media| found[[media.id, field]] = media }]
        end
        return item if found.empty?
        raise ConfigurationError, "media_upload_enabled is false" unless config.media_upload_enabled

        dataset_id = get_dataset(item[:datasetName]).fetch("id")
        item = { **item, **replaced, id: item[:id] || SecureRandom.uuid }
        found.each do |(_, field), media|
          @uploader.upload(media, datasetId: dataset_id, datasetItemId: item[:id], field:)
        end
        item
      end

      # @return [Proc] what {Attributes.build} calls for each input, output and metadata
      def media_replacer(found)
        return unless config.media_upload_enabled

        lambda do |value, field|
          MediaDetector.dump(value) { |media| found << [media, field] }
        rescue StandardError => e
          config.logger.error("Media could not be looked for in the #{field}: #{e.message}")
          Serializer.dump(value)
        end
      end
    end
  end
end
