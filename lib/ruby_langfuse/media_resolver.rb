# frozen_string_literal: true

require "erb"

require_relative "errors"
require_relative "media_uploader"

module RubyLangfuse
  # Puts the content of media in the place of their references. Each call of {Client#resolve_media} has one, which
  # loads each media once.
  class MediaResolver
    REFERENCE = /@@@langfuseMedia:type=[^|@]+\|id=(?<id>[^|@]+)\|source=[^|@]+@@@/

    def initialize(api, logger:)
      @api = api
      @logger = logger
      @data_uris = {}
    end

    def resolve(value)
      case value
      when String then resolve_string(value)
      when Array then value.map { resolve(it) }
      when Hash then value.transform_values { resolve(it) }
      else value
      end
    end

    private

    def resolve_string(string)
      return string unless string.include?("@@@langfuseMedia:")

      string.gsub(REFERENCE) { data_uri(Regexp.last_match[:id]) || Regexp.last_match[0] }
    end

    # @return [String, nil] nil when it cannot be loaded
    def data_uri(id)
      @data_uris.fetch(id) { @data_uris[id] = load(id) }
    end

    def load(id)
      media = @api.get("#{MediaUploader::PATH}/#{ERB::Util.url_encode(id)}")
      content = @api.presigned(:get, media.fetch("url")).body.to_s
      "data:#{media.fetch("contentType")};base64,#{[content].pack("m0")}"
    rescue StandardError => e
      # The body of the answer of a storage may have the presigned URL, so only its status is told.
      reason = e.is_a?(ApiError) ? "status #{e.status}" : e.message
      @logger.warn("The media #{id} could not be loaded: #{reason}")
      nil
    end
  end
end
