# frozen_string_literal: true

require "test_helper"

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
end
