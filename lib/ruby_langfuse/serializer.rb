# frozen_string_literal: true

require "json"
require "time"

require_relative "media"

module RubyLangfuse
  # Turns any object into text for a span attribute. It never raises: tracing must not break what it traces.
  module Serializer
    # JSON.generate accepts no more nesting than this.
    MAX_DEPTH = 100

    module_function

    # @return [String] strings as they are, and anything else as JSON
    def dump(value)
      value.is_a?(String) ? text(value) : JSON.generate(plain(value))
    rescue StandardError => e
      "<not serializable: #{value.class}, #{e.class}>"
    end

    # @yieldparam media [Media] each one in the value, to upload it, as only its reference stays
    # @return [Object] the value made only of what JSON has
    def plain(value, parents = {}.compare_by_identity, &)
      case value
      when nil, true, false, Integer then value
      when String, Symbol then text(value.to_s)
      when Numeric then number(value)
      when Time then timestamp(value)
      when Media
        yield value if block_given?
        value.reference
      else
        # Structs, Data and the responses of most API clients have to_h.
        value.is_a?(Set) || own_to_h?(value) ? nested(value, parents, &) : text(value.to_s)
      end
    rescue StandardError => e
      # Only this value is lost. A BasicObject has no method "class".
      "<not serializable: #{Object.instance_method(:class).bind_call(value)}, #{e.class}>"
    end

    # @return [Float, String] text for what JSON has no number for
    def number(value)
      return text(value.to_s) unless value.real?

      float = value.to_f
      float.finite? ? float : float.to_s
    end
    private_class_method :number

    # Whether to_h can be called. The one that Enumerable gives to all of its classes is not wanted: it raises for most,
    # and it would consume a stream or never end.
    def own_to_h?(value)
      return false unless value.respond_to?(:to_h)

      # Not value.method, as some classes have a method of their own with this name.
      Object.instance_method(:method).bind_call(value, :to_h).owner != Enumerable
    rescue NameError
      # respond_to? was redefined, and to_h is answered by method_missing.
      true
    end
    private_class_method :own_to_h?

    # @return [String] valid UTF-8, the only text that OTLP and JSON accept
    def text(string)
      string = string.dup.force_encoding(Encoding::UTF_8) if string.encoding == Encoding::BINARY
      string.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub
    end

    def timestamp(time)
      time.getutc.iso8601(6)
    end

    # @param parents [Hash] the objects that contain the value, to stop at a cycle
    def nested(value, parents, &)
      return "<circular reference>" if parents.key?(value)
      return "<too deep>" if parents.size >= MAX_DEPTH

      parents[value] = true
      begin
        case value
        when Hash then value.to_h { |key, item| [text(key.to_s), plain(item, parents, &)] }
        when Array, Set then value.map { |item| plain(item, parents, &) }
        else plain(value.to_h, parents, &)
        end
      ensure
        parents.delete(value)
      end
    end
    private_class_method :nested
  end
end
