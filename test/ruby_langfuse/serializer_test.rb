# frozen_string_literal: true

require "test_helper"
require "bigdecimal"

class SerializerTest < Test::Unit::TestCase
  def dump(value)
    RubyLangfuse::Serializer.dump(value)
  end

  def test_keeps_text
    assert_equal "olá", dump("olá")
  end

  def test_dumps_what_json_does_not_have
    point = Struct.new(:x, :y).new(1, Float::NAN)
    assert_equal '{"at":"2026-01-02T03:04:05.000000Z","point":{"x":1,"y":"NaN"},"kind":"a"}',
                 dump({ at: Time.utc(2026, 1, 2, 3, 4, 5), point:, kind: :a })
  end

  def test_replaces_invalid_text
    assert_equal "a\uFFFD", dump("a\xFF")
    assert_equal '["é"]', dump(["é".b])
    assert_equal '["é"]', dump(["é".encode("ISO-8859-1")])
  end

  def test_stops_at_cycles
    list = [1]
    list.push(list, list)
    assert_equal '[1,"<circular reference>","<circular reference>"]', dump(list)
  end

  def test_repeats_what_is_not_a_cycle
    item = { a: 1 }
    assert_equal '[{"a":1},{"a":1}]', dump([item, item])
  end

  def test_never_raises
    broken = Object.new
    def broken.to_h = raise("no")
    assert_include dump(broken), "not serializable"
  end

  def test_dumps_sets_as_arrays
    assert_equal '{"q":"x","ids":[1,2]}', dump({ q: "x", ids: Set[1, 2] })
  end

  def test_dumps_other_numbers_as_numbers
    assert_equal '[0.9,0.5,"Infinity","NaN","1+2i"]',
                 dump([BigDecimal("0.9"), Rational(1, 2), BigDecimal("Infinity"), BigDecimal("NaN"), Complex(1, 2)])
  end

  def test_does_not_iterate_what_has_the_to_h_of_enumerable
    taken = []
    stream = Enumerator.new { |out| taken << out.yield([:a, 1]) }
    overrides_method = Class.new do
      include Enumerable

      def method = "GET"
      def each = raise("iterated")
      def to_s = "request"
    end
    values = [1..2, stream, stream.lazy, overrides_method.new]

    assert_equal values.map(&:to_s), RubyLangfuse::Serializer.plain(values)
    assert_empty taken
  end

  def test_replaces_only_what_cannot_be_serialized
    Object.const_set(:BrokenValue, Struct.new(:x) { def to_h = raise(TypeError) })
    unnamed = BasicObject.new

    assert_equal '{"a":1,"b":["<not serializable: BrokenValue, TypeError>",2],' \
                 '"c":"<not serializable: BasicObject, NoMethodError>"}',
                 dump({ a: 1, b: [BrokenValue.new(1), 2], c: unnamed })
  ensure
    Object.send(:remove_const, :BrokenValue)
  end

  def test_limits_the_depth
    endless = Class.new do
      def to_h = { next: self.class.new }
    end
    deep = 200.times.reduce(1) { |inner, _| [inner] }

    json = dump({ a: endless.new, b: deep, c: 2 })
    assert_include json, '"next":"<too deep>"'
    assert_include json, '["<too deep>"]'
    assert_equal 2, JSON.parse(json)["c"]
  end

  def test_dumps_what_answers_to_h_with_method_missing
    proxy = Class.new do
      def respond_to?(name, *) = name == :to_h || super
      # No respond_to_missing?, which is the case that is tested.
      def method_missing(name, *) = name == :to_h ? { a: 1 } : super # rubocop:disable Style/MissingRespondToMissing
    end

    assert_equal '{"a":1}', dump(proxy.new)
  end
end
