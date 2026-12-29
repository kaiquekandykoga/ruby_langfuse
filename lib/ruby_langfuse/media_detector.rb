# frozen_string_literal: true

require_relative "serializer"

module RubyLangfuse
  # Finds the media in what an observation gets, and puts their references in their place.
  module MediaDetector
    # How deep in Hashes and Arrays media is looked for, without the ones that are {Media}, which are always found.
    MAX_LEVELS = 10

    module_function

    # Like {Serializer.dump}, for a value that may have media.
    #
    # @yieldparam media [Media] each one that was replaced by its reference
    # @return [String]
    def dump(value, &)
      return Serializer.dump(replace(value, &)) if value.is_a?(String)

      JSON.generate(walk(Serializer.plain(value, &), &))
    end

    # @param value [Object] what {Serializer.plain} returns
    def walk(value, level = 1, &)
      return value if level > MAX_LEVELS

      case value
      when String then replace(value, &)
      when Array then value.map { walk(it, level + 1, &) }
      when Hash then walk_hash(value, level, &)
      else value
      end
    end
    private_class_method :walk

    # Anthropic, Vertex AI and Gemini have the base64 data in one key, and its type in another.
    def walk_hash(hash, level, &)
      case hash["type"]
      when "base64" then hash = with_reference(hash, hash["media_type"], &)
      when "media" then hash = with_reference(hash, hash["mime_type"], &)
      end
      hash.to_h do |key, item|
        if %w[inline_data inlineData].include?(key) && item.is_a?(Hash)
          item = with_reference(item, item["mime_type"] || item["mimeType"], &)
        end
        [key, walk(item, level + 1, &)]
      end
    end
    private_class_method :walk_hash

    # @return [Hash] with the reference of the media in the place of "data", when it is one
    def with_reference(hash, content_type)
      data = hash["data"]
      return hash unless data.is_a?(String)

      media = Media.from_base64(data, content_type:)
      yield media
      hash.merge("data" => media.reference)
    rescue ArgumentError
      hash
    end
    private_class_method :with_reference

    # @return [String] the reference of the media, when the string is a data URI of one
    def replace(string)
      return string unless string.start_with?("data:")

      media = Media.from_data_uri(string)
      yield media
      media.reference
    rescue ArgumentError
      string
    end
    private_class_method :replace
  end
end
