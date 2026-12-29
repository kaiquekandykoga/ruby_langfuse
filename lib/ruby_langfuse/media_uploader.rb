# frozen_string_literal: true

require_relative "errors"

module RubyLangfuse
  # Uploads one media: Langfuse gives a presigned URL of its storage, the content is put there, and Langfuse is told
  # how it went.
  class MediaUploader
    PATH = "/api/public/media"

    def initialize(api)
      @api = api
    end

    # @param context [Hash] the traceId, observationId and field, or the datasetId, datasetItemId and field
    def upload(media, **context)
      body = context.merge(contentType: media.content_type, contentLength: media.content.bytesize,
                           sha256Hash: media.sha256_hash)
      upload = @api.post(PATH, body, retries: true)
      url = upload["uploadUrl"] or return
      unless upload["mediaId"] == media.id
        raise Error, "Langfuse gave the media the id #{upload["mediaId"].inspect}, and not #{media.id.inspect}"
      end

      status, error, seconds = put(media, url)
      report(media, status, error, seconds)
      raise Error, "the storage answered with status #{status}" if error
    end

    private

    # @return [Array] the status, the body of a refusal, and how long it took
    def put(media, url)
      started = now
      response = @api.presigned(:put, url, body: media.content, headers: headers(media, url))
      [response.code.to_i, nil, now - started]
    rescue ApiError => e
      [e.status, e.body.to_s, now - started]
    end

    def headers(media, url)
      headers = { "Content-Type" => media.content_type }
      # Google Cloud Storage, of self-hosted servers, refuses them.
      # Not parsed with URI, as its error messages have the whole URL, of which the query is a secret.
      return headers if google_cloud_storage?(url)

      headers.merge!("x-ms-blob-type" => "BlockBlob", "x-amz-checksum-sha256" => media.sha256_hash)
    end

    def google_cloud_storage?(url)
      host = url[%r{\A\w+://(?:[^/?#]*@)?([^/?#:]*)}, 1].to_s.downcase
      host == "storage.googleapis.com" || host.end_with?(".storage.googleapis.com")
    end

    def report(media, status, error, seconds)
      body = { uploadedAt: Time.now, uploadHttpStatus: status, uploadHttpError: error,
               uploadTimeMs: (seconds * 1000).round }.compact
      @api.patch("#{PATH}/#{media.id}", body, retries: true)
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
