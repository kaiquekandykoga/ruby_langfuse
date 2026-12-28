# frozen_string_literal: true

require "json"
require "time"

module RubyLangfuse
  # Turns any object into text for a span attribute. It never raises: tracing must not break what it traces.
  module Serializer
    module_function

    # @return [String] strings as they are, and anything else as JSON
    def dump(value)
      value.is_a?(String) ? text(value) : JSON.generate(plain(value))
    rescue StandardError => e
      "<not serializable: #{value.class}, #{e.class}>"
    end

    # @return [Object] the value made only of what JSON has
    def plain(value, parents = {}.compare_by_identity)
      case value
      when nil, true, false, Integer then value
      when String, Symbol then text(value.to_s)
      when Float then value.finite? ? value : value.to_s
      when Time then timestamp(value)
      else
        # Structs, Data and the responses of most API clients have to_h.
        value.respond_to?(:to_h) ? nested(value, parents) : text(value.to_s)
      end
    end

    # @return [String] valid UTF-8, the only text that OTLP and JSON accept
    def text(string)
      string = string.dup.force_encoding(Encoding::UTF_8) if string.encoding == Encoding::BINARY
      string.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub
    end

    def timestamp(time)
      time.getutc.iso8601(6)
    end

    # @param parents [Hash] the objects that contain the value, to stop at a cycle
    def nested(value, parents)
      return "<circular reference>" if parents.key?(value)

      parents[value] = true
      begin
        case value
        when Hash then value.to_h { |key, item| [text(key.to_s), plain(item, parents)] }
        when Array then value.map { |item| plain(item, parents) }
        else plain(value.to_h, parents)
        end
      ensure
        parents.delete(value)
      end
    end
    private_class_method :nested
  end
end
