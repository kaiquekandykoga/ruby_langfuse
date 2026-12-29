# frozen_string_literal: true

require "test_helper"

class ClientMediaTest < Test::Unit::TestCase
  include ClientHelper

  STORAGE = "https://storage.test/bucket/object"
  UPLOAD_URL = "#{STORAGE}?signature=topsecret".freeze

  def setup
    super
    @requested = []
    @uploaded = []
    @patched = []
    stub_request(:post, "#{BASE_URL}/api/public/media").to_return do |request|
      body = JSON.parse(request.body)
      @requested << body
      { status: 201, body: JSON.generate(uploadUrl: UPLOAD_URL, mediaId: id_of(body["sha256Hash"])) }
    end
    stub_request(:put, UPLOAD_URL).to_return do |request|
      @uploaded << request
      { status: 200 }
    end
    stub_request(:patch, %r{\A#{BASE_URL}/api/public/media/}o).to_return do |request|
      @patched << [request.uri.path.split("/").last, JSON.parse(request.body)]
      { status: 204 }
    end
  end

  def teardown
    @release&.close
    super
  end

  def id_of(sha256_hash)
    sha256_hash[0, 22].tr("+/", "-_")
  end

  def media(content = "hello")
    RubyLangfuse::Media.new(content, content_type: "text/plain")
  end

  # Waits for something that a thread does.
  def wait_until(seconds = 5)
    deadline = Time.now + seconds
    sleep(0.01) until yield || Time.now > deadline
    assert yield, "it did not happen in #{seconds} seconds"
  end

  # Makes the uploads wait until the returned queue is closed, so that the next ones wait in line.
  def hold_uploads
    @release = Thread::Queue.new
    stub_request(:put, UPLOAD_URL).to_return do
      @uploaded << :held
      @release.pop
      { status: 200 }
    end
    @release
  end

  def test_uploads_the_media_of_an_input
    client = new_client
    observation = client.observe("a", input: { file: media }) { it }

    assert_equal true, client.flush
    assert_equal({ "file" => media.reference },
                 JSON.parse(spans(client)["a"].attributes["langfuse.observation.input"]))
    assert_equal([{ "traceId" => observation.trace_id, "observationId" => observation.id, "field" => "input",
                    "contentType" => "text/plain", "contentLength" => 5, "sha256Hash" => media.sha256_hash }],
                 @requested)
    assert_equal ["hello"], @uploaded.map(&:body)
    assert_equal [media.id], @patched.map(&:first)
    assert_equal 200, @patched.first.last["uploadHttpStatus"]
    assert_match(/\A\d{4}-\d\d-\d\dT/, @patched.first.last["uploadedAt"])
    assert_kind_of Integer, @patched.first.last["uploadTimeMs"]
    assert_false @patched.first.last.key?("uploadHttpError")
  end

  # @return [OpenTelemetry::Trace::Span]
  def observe_media(client, content = "hello")
    client.observe("a", input: media(content)) { it }
  end

  def test_gives_the_storage_no_credentials_of_langfuse
    client = new_client
    observe_media(client)
    client.flush

    headers = @uploaded.first.headers.transform_keys(&:downcase)
    assert_not_include headers.keys, "authorization"
    assert_empty headers.keys.grep(/langfuse/)
    assert_equal "text/plain", headers["content-type"]
  end

  def test_gives_the_storage_the_checksum
    client = new_client
    observe_media(client)
    client.flush

    headers = @uploaded.first.headers.transform_keys(&:downcase)
    assert_equal "BlockBlob", headers["x-ms-blob-type"]
    assert_equal media.sha256_hash, headers["x-amz-checksum-sha256"]
  end

  # @return [Array<String>] the names of the headers that the storage at the URL got
  def headers_sent_to(url)
    stub_request(:post, "#{BASE_URL}/api/public/media")
      .to_return(body: JSON.generate(uploadUrl: url, mediaId: media.id))
    headers = nil
    stub_request(:put, url).to_return do |request|
      headers = request.headers.keys.map(&:downcase)
      { status: 200 }
    end
    client = new_client
    observe_media(client)
    client.flush
    headers
  end

  data("host" => "storage.googleapis.com", "bucket" => "bucket.storage.googleapis.com",
       "port" => "storage.googleapis.com:8443", "upper case" => "Storage.GoogleAPIs.com")
  def test_gives_google_cloud_storage_only_the_content_type(host)
    headers = headers_sent_to("https://#{host}/bucket/object?signature=x")

    assert_include headers, "content-type"
    assert_empty headers.grep(/\Ax-/)
  end

  data("longer domain" => "storage.googleapis.com.example.org", "longer name" => "evilstorage.googleapis.com")
  def test_gives_a_host_that_only_looks_like_google_cloud_storage_the_checksum(host)
    headers = headers_sent_to("https://#{host}/bucket/object?signature=x")

    assert_include headers, "x-ms-blob-type"
    assert_include headers, "x-amz-checksum-sha256"
  end

  def test_does_not_upload_what_is_there_already
    stub_json(:post, "/api/public/media", { uploadUrl: nil, mediaId: media.id })
    client = new_client
    observe_media(client)

    assert_equal true, client.flush
    assert_empty @uploaded
    assert_empty @patched
  end

  def test_does_not_upload_when_langfuse_gives_another_id
    stub_json(:post, "/api/public/media", { uploadUrl: UPLOAD_URL, mediaId: "another" })
    client = new_client
    observe_media(client)

    assert_equal false, client.flush
    assert_empty @uploaded
    assert_include @log.string, "another"
  end

  def test_tries_the_upload_again
    stub_request(:put, UPLOAD_URL).to_return({ status: 503 }).to_raise(Errno::ECONNRESET).then.to_return(status: 200)
    client = new_client
    observe_media(client)

    assert_equal true, client.flush
    assert_requested :put, UPLOAD_URL, times: 3
    assert_equal([200], @patched.map { |_, body| body["uploadHttpStatus"] })
  end

  def test_tells_langfuse_that_the_storage_refused_the_upload
    stub_request(:put, UPLOAD_URL).to_return(status: 403, body: "<Error>denied</Error>")
    client = new_client
    observe_media(client)

    assert_equal false, client.flush
    assert_requested :put, UPLOAD_URL, times: 1
    assert_equal([[403, "<Error>denied</Error>"]],
                 @patched.map { |_, body| body.values_at("uploadHttpStatus", "uploadHttpError") })
    assert_include @log.string, "403"
    assert_not_include @log.string, "topsecret"
  end

  def test_keeps_the_presigned_url_out_of_the_log_when_the_storage_does_not_answer
    stub_request(:put, UPLOAD_URL).to_timeout
    client = new_client
    observe_media(client)

    assert_equal false, client.flush
    assert_empty @patched
    assert_include @log.string, "storage.test"
    assert_not_include @log.string, "topsecret"
  end

  def test_keeps_an_invalid_presigned_url_out_of_the_log
    stub_json(:post, "/api/public/media", { uploadUrl: "https://bad host/x?signature=topsecret", mediaId: media.id })
    client = new_client
    observe_media(client)

    assert_equal false, client.flush
    assert_include @log.string, "was not uploaded"
    assert_not_include @log.string, "topsecret"
  end

  def test_tries_to_tell_langfuse_again
    stub_request(:patch, "#{BASE_URL}/api/public/media/#{media.id}")
      .to_return({ status: 503 }, { status: 204 })
    client = new_client
    observe_media(client)

    assert_equal true, client.flush
    assert_requested :patch, "#{BASE_URL}/api/public/media/#{media.id}", times: 2
  end

  def test_counts_the_media_as_lost_when_langfuse_cannot_be_told
    stub_request(:patch, "#{BASE_URL}/api/public/media/#{media.id}").to_return(status: 400, body: "no")
    client = new_client
    observe_media(client)

    assert_equal false, client.flush
    assert_include @log.string, "was not uploaded"
    assert_equal true, client.flush
  end

  def test_uploads_before_shutting_down
    client = new_client
    observe_media(client)

    assert_equal true, client.shutdown
    assert_equal ["hello"], @uploaded.map(&:body)
  end

  def test_tells_from_shutdown_that_a_media_was_lost
    stub_request(:put, UPLOAD_URL).to_return(status: 403)
    client = new_client
    observe_media(client)

    assert_equal false, client.shutdown
  end

  def test_uploads_without_waiting_for_the_flush_interval
    observe_media(new_client(flush_interval: 600))
    wait_until { @patched.any? }
  end

  def test_drops_media_after_shutting_down
    client = new_client
    client.shutdown
    observe_media(client)

    assert_include @log.string, "A media was dropped: the client is shut down"
    assert_empty @requested
  end

  def test_stops_waiting_for_the_uploads_after_the_timeout
    hold_uploads
    client = new_client
    observe_media(client)

    assert_equal false, client.flush(timeout: 0.1)

    # In the test, as the stubs are gone at the teardown.
    @release.close
    assert_equal true, client.flush
  end

  def test_drops_media_when_too_many_wait
    hold_uploads
    client = new_client
    observe_media(client, "first")
    wait_until { @uploaded.any? }
    1001.times { observe_media(client, "media #{it}") }

    assert_equal 1, @log.string.scan("A media was dropped: 1000 are waiting already").size
    @release.close
    assert_equal false, client.flush
    assert_equal 1001, @requested.size
  end

  def test_drops_media_when_the_ones_that_wait_are_too_big
    hold_uploads
    client = new_client
    observe_media(client, "first")
    wait_until { @uploaded.any? }
    3.times { observe_media(client, it.to_s * (40 * 1024 * 1024)) }

    assert_equal 1, @log.string.scan("A media was dropped: 100 MB").size
    @release.close
    assert_equal false, client.flush
  end

  def test_uploads_in_a_fork
    client = new_client
    observe_media(client, "parent")
    wait_until { @patched.any? }
    reader, writer = IO.pipe
    pid = fork do
      @uploaded.clear
      observe_media(client, "child")
      writer.write(client.flush, " ", @uploaded.map(&:body).join(","))
      writer.close
      exit!(0)
    end
    writer.close
    Process.wait(pid)
    assert_equal "true child", reader.read
  end

  def test_does_not_upload_the_media_of_a_trace_that_is_not_sampled
    client = new_client(sample_rate: 0.0)
    observation = observe_media(client)

    assert_equal true, client.flush
    assert_false observation.sampled?
    assert_empty @requested
  end

  def test_does_not_upload_media_when_tracing_is_off
    client = new_client(tracing_enabled: false)
    observe_media(client).update(output: media)

    assert_equal true, client.flush
    assert_empty @requested
  end

  def test_uploads_the_media_of_the_output_and_the_metadata_that_are_set_later
    client = new_client
    client.observe("a") { it.update(output: [media("out")], metadata: { file: media("meta") }) }
    client.flush

    assert_equal [%w[metadata meta], %w[output out]],
                 @requested.map { it["field"] }.zip(@uploaded.map(&:body)).sort
  end

  def test_does_not_upload_for_an_observation_that_ended
    client = new_client
    observation = client.observe("a") { it }
    observation.update(output: media)
    client.flush

    assert_empty @requested
  end

  def test_does_not_raise_when_a_media_cannot_be_queued
    client = new_client
    Thread.singleton_class.alias_method(:original_new, :new)
    Thread.singleton_class.remove_method(:new)
    Thread.define_singleton_method(:new) { |*| raise ThreadError, "no more threads" }
    begin
      assert_nothing_raised { client.start_observation("a", input: media) }
    ensure
      Thread.singleton_class.remove_method(:new)
      Thread.singleton_class.alias_method(:new, :original_new)
      Thread.singleton_class.remove_method(:original_new)
    end
    assert_include @log.string, "no more threads"
  end

  DATA_URI = "data:text/plain;base64,aGVsbG8=" # "hello"

  # @return [Object] the input of an observation, as it was sent
  def sent_input(client, value)
    client.observe("a", input: value) { it }
    client.flush
    JSON.parse(@exporter.finished_spans.last.attributes["langfuse.observation.input"])
  end

  def reference(source = "base64_data_uri")
    "@@@langfuseMedia:type=text/plain|id=#{media.id}|source=#{source}@@@"
  end

  def test_replaces_a_data_uri
    client = new_client

    assert_equal({ "messages" => [{ "content" => reference }] },
                 sent_input(client, { messages: [{ content: DATA_URI }] }))
    assert_equal ["hello"], @uploaded.map(&:body)
  end

  def test_replaces_a_data_uri_that_is_the_whole_value
    client = new_client
    client.observe("a", output: DATA_URI) { it }

    assert_equal reference, spans(client)["a"].attributes["langfuse.observation.output"]
    assert_equal ["hello"], @uploaded.map(&:body)
  end

  def test_replaces_the_data_of_the_shapes_of_model_providers
    client = new_client
    data = "aGVsbG8="
    shapes = [{ type: "base64", media_type: "text/plain", data: },
              { type: "media", mime_type: "text/plain", data: },
              { inline_data: { mime_type: "text/plain", data: } },
              { inlineData: { mimeType: "text/plain", data: } }]
    ref = reference

    assert_equal [{ "type" => "base64", "media_type" => "text/plain", "data" => ref },
                  { "type" => "media", "mime_type" => "text/plain", "data" => ref },
                  { "inline_data" => { "mime_type" => "text/plain", "data" => ref } },
                  { "inlineData" => { "mimeType" => "text/plain", "data" => ref } }],
                 sent_input(client, shapes)
    assert_equal ["hello"], @uploaded.map(&:body).uniq
    assert_equal "aGVsbG8=", shapes.first[:data]
  end

  def test_leaves_what_is_not_media_that_can_be_uploaded
    client = new_client
    value = [{ "type" => "base64", "media_type" => "text/plain", "data" => "not base64" },
             { "type" => "base64", "media_type" => "text/nope", "data" => "aGVsbG8=" },
             { "type" => "base64", "media_type" => "text/plain", "data" => reference("bytes") },
             { "type" => "base64", "data" => "aGVsbG8=" },
             { "inline_data" => { "mime_type" => "text/plain", "data" => 1 } },
             "data:text/nope;base64,aGVsbG8=", "data:text/plain;base64,aGVsbG8= and more",
             "look: data:text/plain;base64,aGVsbG8=", "data:text/plain,hello", "data:\xFF"]

    assert_equal value[..-2], sent_input(client, value)[..-2]
    assert_empty @requested
  end

  def test_finds_media_in_objects_that_have_to_h
    client = new_client
    picture = media("picture")
    response = Struct.new(:picture, :text).new(picture, DATA_URI)

    assert_equal({ "picture" => picture.reference, "text" => reference }, sent_input(client, response))
    assert_equal(%w[input input], @requested.map { it["field"] })
  end

  def test_looks_for_data_uris_only_so_deep
    client = new_client
    deep = 10.times.reduce(DATA_URI) { |value, _| [value] }

    assert_equal deep, sent_input(client, deep)
    assert_empty @requested
  end

  def test_masks_before_looking_for_media
    masked = new_client(mask: ->(value) { value.except(:secret) })

    assert_equal({ "kept" => reference }, sent_input(masked, { secret: media("secret"), kept: DATA_URI }))
    assert_equal ["hello"], @uploaded.map(&:body)
  end

  def test_uploads_nothing_of_a_value_that_the_mask_fails_on
    client = new_client(mask: ->(_) { raise "no" })
    client.observe("a", input: media) { it }

    assert_equal "<fully masked due to failed mask function>",
                 spans(client)["a"].attributes["langfuse.observation.input"]
    assert_empty @requested
  end

  def test_leaves_data_uris_as_they_are_when_media_uploads_are_off
    client = new_client(media_upload_enabled: false)

    assert_equal({ "data" => DATA_URI, "media" => reference("bytes") },
                 sent_input(client, { data: DATA_URI, media: }))
    assert_empty @requested
  end

  def test_keeps_a_value_in_which_media_cannot_be_looked_for
    client = new_client
    client.observe("a", input: "hello".encode(Encoding::UTF_16LE)) { it }

    assert_equal "hello", spans(client)["a"].attributes["langfuse.observation.input"]
  end

  # @return [Array<Hash>] the items that are sent
  def stub_dataset
    items = []
    stub_json(:get, "/api/public/v2/datasets/qa%2Fimages", { id: "dataset-1", name: "qa/images" })
    stub_request(:post, "#{BASE_URL}/api/public/dataset-items").to_return do |request|
      items << JSON.parse(request.body)
      { body: request.body }
    end
    items
  end

  def test_uploads_the_media_of_a_dataset_item_before_creating_it
    items = stub_dataset
    stub_request(:patch, %r{\A#{BASE_URL}/api/public/media/}o).to_return do
      @patched << items.size
      { status: 204 }
    end
    new_client.create_dataset_item(dataset_name: "qa/images", input: { file: media("in") },
                                   expected_output: [media("out")], metadata: { plain: DATA_URI })

    item = items.first
    assert_equal [0, 0], @patched
    assert_match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/, item["id"])
    assert_equal({ "file" => media("in").reference }, item["input"])
    assert_equal [media("out").reference], item["expectedOutput"]
    assert_equal({ "plain" => DATA_URI }, item["metadata"])
    assert_equal([["dataset-1", item["id"], "input"], ["dataset-1", item["id"], "expectedOutput"]],
                 @requested.map { it.values_at("datasetId", "datasetItemId", "field") })
    assert_false @requested.first.key?("traceId")
    assert_equal %w[in out], @uploaded.map(&:body)
  end

  def test_keeps_the_id_of_a_dataset_item_with_media
    items = stub_dataset
    new_client.create_dataset_item(dataset_name: "qa/images", input: media, id: "mine")

    assert_equal "mine", items.first["id"]
    assert_equal(["mine"], @requested.map { it["datasetItemId"] })
  end

  def test_does_not_create_a_dataset_item_when_an_upload_fails
    items = stub_dataset
    stub_request(:put, UPLOAD_URL).to_return(status: 403)
    client = new_client

    error = assert_raise(RubyLangfuse::Error) do
      client.create_dataset_item(dataset_name: "qa/images", input: media)
    end
    assert_not_include error.message, "topsecret"
    assert_empty items
  end

  def test_does_not_create_a_dataset_item_with_media_when_media_uploads_are_off
    items = stub_dataset
    client = new_client(media_upload_enabled: false)

    assert_raise(RubyLangfuse::ConfigurationError) do
      client.create_dataset_item(dataset_name: "qa/images", input: [media])
    end
    client.create_dataset_item(dataset_name: "qa/images", input: DATA_URI)
    assert_equal([DATA_URI], items.map { it["input"] })
    assert_empty @requested
  end

  DOWNLOAD_URL = "#{STORAGE}/download?signature=topsecret".freeze

  def stub_download(content = "hello", status: 200)
    stub_json(:get, "/api/public/media/#{media.id}", { url: DOWNLOAD_URL, contentType: "text/plain" })
    @downloads = []
    stub_request(:get, DOWNLOAD_URL).to_return do |request|
      @downloads << request.headers.keys.map(&:downcase)
      { status:, body: content }
    end
  end

  def test_resolves_references_to_data_uris
    stub_download
    ref = reference("bytes")
    value = { "messages" => [{ content: ref }], "text" => "see #{ref} and #{ref}", "other" => [1, nil] }

    assert_equal({ "messages" => [{ content: DATA_URI }], "text" => "see #{DATA_URI} and #{DATA_URI}",
                   "other" => [1, nil] }, new_client.resolve_media(value))
    assert_equal ref, value["messages"].first[:content]
    assert_requested :get, "#{BASE_URL}/api/public/media/#{media.id}", times: 1
    assert_requested :get, DOWNLOAD_URL, times: 1
    assert_not_include @downloads.first, "authorization"
    assert_empty @downloads.first.grep(/langfuse/)
  end

  def test_leaves_a_reference_that_cannot_be_loaded
    stub_download("<Error>#{DOWNLOAD_URL}</Error>", status: 403)

    assert_equal [reference("bytes")], new_client.resolve_media([reference("bytes")])
    assert_include @log.string, "WARN"
    assert_include @log.string, media.id
    assert_not_include @log.string, "topsecret"
  end

  def test_leaves_a_reference_that_langfuse_does_not_know
    stub_json(:get, "/api/public/media/#{media.id}", { message: "not found" }, status: 404)
    value = "#{reference("bytes")} #{reference("bytes")}"

    assert_equal value, new_client.resolve_media(value)
    assert_equal 1, @log.string.scan("could not be loaded").size
  end

  def test_uploads_a_media_that_is_twice_in_a_field_once
    client = new_client

    assert_equal [reference, reference], sent_input(client, [DATA_URI, DATA_URI])
    assert_equal 1, @requested.size
  end
end
