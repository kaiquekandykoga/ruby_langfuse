# frozen_string_literal: true

module RubyLangfuse
  # Cuts the attributes of a span that no request can take as it is, as most of it is better than nothing.
  #
  # @api private
  module Truncation
    MAX_LENGTH = 100_000

    module_function

    # @param data [OpenTelemetry::SDK::Trace::SpanData]
    # @return [OpenTelemetry::SDK::Trace::SpanData, nil] a copy with the long attributes cut, as the attributes are
    #   shared with other exporters. nil when none is long.
    def apply(data)
      long = data.attributes.to_h.select { |_, value| value.is_a?(String) && value.length > MAX_LENGTH }
      return if long.empty?

      copy = data.dup
      copy.attributes = data.attributes.merge(long.transform_values { cut(it) }).freeze
      copy
    end

    def cut(value)
      "#{value[0, MAX_LENGTH]}... [truncated by ruby_langfuse, #{value.length} characters]"
    end
    private_class_method :cut
  end
end
