# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class MediaTest < Test::Unit::TestCase
  # "hello", of which the digest has a "/" and a "+" to replace.
  HASH = "LPJNul+wow4m6DsqxbninhsWHlwfp0JecwQzYpOLmCQ="

  def media(content = "hello", content_type: "text/plain")
    RubyLangfuse::Media.new(content, content_type:)
  end

  def test_has_a_reference_made_of_the_digest
    assert_equal HASH, media.sha256_hash
    assert_equal "LPJNul-wow4m6DsqxbninhsW"[0, 22], media.id
    assert_equal "@@@langfuseMedia:type=text/plain|id=#{media.id}|source=bytes@@@", media.reference
    assert_equal media.reference, media.to_s
  end

  def test_refuses_a_type_that_the_api_does_not_accept
    assert_raise(ArgumentError) { media(content_type: "text/nope") }
    assert_raise(ArgumentError) { media(content_type: nil) }
  end

  def test_refuses_empty_content
    assert_raise(ArgumentError) { media("") }
    assert_raise(ArgumentError) { media(nil) }
  end

  def test_reads_a_file_and_guesses_the_type_from_its_extension
    Dir.mktmpdir do |dir|
      path = File.join(dir, "photo.JPG")
      File.binwrite(path, "\xFF\xD8".b)
      photo = RubyLangfuse::Media.from_file(path)

      assert_equal ["\xFF\xD8".b, "image/jpeg", "file"], [photo.content, photo.content_type, photo.source]
      assert_equal "image/png", RubyLangfuse::Media.from_file(path, content_type: "image/png").content_type
    end
  end

  def test_needs_a_type_for_a_file_with_an_unknown_extension
    Dir.mktmpdir do |dir|
      path = File.join(dir, "data.unknown")
      File.write(path, "x")
      assert_raise(ArgumentError) { RubyLangfuse::Media.from_file(path) }
    end
  end

  def test_reads_a_data_uri
    found = RubyLangfuse::Media.from_data_uri("data:text/plain;charset=utf-8;base64,aGVsbG8=")

    assert_equal %w[hello text/plain base64_data_uri], [found.content, found.content_type, found.source]
    assert_equal "hello", RubyLangfuse::Media.from_data_uri("data:text/plain;base64,aGVs\r\nbG8=\n").content
  end

  def test_refuses_an_invalid_data_uri
    ["hello", "data:text/plain,hello", "data:text/plain;base64,not base64", "data:;base64,aGVsbG8=",
     "data:text/nope;base64,aGVsbG8=", "data:text/plain;base64,", nil].each do |uri|
      assert_raise(ArgumentError, uri.inspect) { RubyLangfuse::Media.from_data_uri(uri) }
    end
  end

  def test_does_not_show_the_content_when_inspected
    secret = media("top secret")

    assert_not_include secret.inspect, "top secret"
    assert_include secret.inspect, secret.id
  end

  def test_keeps_a_copy_of_the_content
    content = +"hello"
    copy = media(content)
    content << " world"

    assert_equal "hello", copy.content
    assert_predicate copy.content, :frozen?
  end

  def test_is_serialized_as_its_reference
    assert_equal media.reference, RubyLangfuse::Serializer.plain(media)
    assert_equal({ "a" => [media.reference] }, RubyLangfuse::Serializer.plain({ a: [media] }))
  end
end
