# frozen_string_literal: true

require "digest"

module RubyLangfuse
  # An image, an audio or a file, to put in the input, output or metadata of an observation, or in a dataset item. The
  # trace gets a reference to it, and the content is uploaded on its own.
  #
  #   RubyLangfuse.observe("describe", input: { picture: RubyLangfuse::Media.from_file("cat.png") }) { ... }
  class Media
    # What the API accepts, its MediaContentType.
    CONTENT_TYPES = %w[
      image/png image/jpeg image/jpg image/webp image/gif image/svg+xml image/tiff image/bmp image/avif image/heic
      audio/mpeg audio/mp3 audio/wav audio/ogg audio/oga audio/aac audio/mp4 audio/flac audio/opus audio/webm
      video/mp4 video/webm video/ogg video/mpeg video/quicktime video/x-msvideo video/x-matroska
      text/plain text/html text/css text/csv text/markdown text/x-python text/x-typescript
      application/javascript application/x-yaml application/pdf application/msword application/vnd.ms-excel
      application/vnd.openxmlformats-officedocument.spreadsheetml.sheet
      application/vnd.openxmlformats-officedocument.wordprocessingml.document
      application/vnd.openxmlformats-officedocument.presentationml.presentation
      application/zip application/json application/xml application/octet-stream application/rtf application/x-ndjson
      application/vnd.apache.parquet application/gzip application/x-tar application/x-7z-compressed
    ].freeze
    DATA_URI = /\Adata:(?<type>[^;,]+)(?:;[^;,]+)*;base64,/
    private_constant :DATA_URI
    # The types that {from_file} knows.
    EXTENSIONS = {
      "png" => "image/png", "jpg" => "image/jpeg", "jpeg" => "image/jpeg", "webp" => "image/webp",
      "gif" => "image/gif", "svg" => "image/svg+xml", "tif" => "image/tiff", "tiff" => "image/tiff",
      "bmp" => "image/bmp", "avif" => "image/avif", "heic" => "image/heic", "mp3" => "audio/mpeg",
      "wav" => "audio/wav", "ogg" => "audio/ogg", "oga" => "audio/oga", "aac" => "audio/aac", "m4a" => "audio/mp4",
      "flac" => "audio/flac", "opus" => "audio/opus", "mp4" => "video/mp4", "webm" => "video/webm",
      "ogv" => "video/ogg", "mpeg" => "video/mpeg", "mov" => "video/quicktime", "avi" => "video/x-msvideo",
      "mkv" => "video/x-matroska", "txt" => "text/plain", "html" => "text/html", "css" => "text/css",
      "csv" => "text/csv", "md" => "text/markdown", "py" => "text/x-python", "ts" => "text/x-typescript",
      "js" => "application/javascript", "yaml" => "application/x-yaml", "yml" => "application/x-yaml",
      "pdf" => "application/pdf", "doc" => "application/msword", "xls" => "application/vnd.ms-excel",
      "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
      "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
      "zip" => "application/zip", "json" => "application/json", "xml" => "application/xml",
      "rtf" => "application/rtf", "jsonl" => "application/x-ndjson", "ndjson" => "application/x-ndjson",
      "parquet" => "application/vnd.apache.parquet", "gz" => "application/gzip", "tar" => "application/x-tar",
      "7z" => "application/x-7z-compressed"
    }.freeze

    # @return [String] the bytes, frozen
    attr_reader :content
    # @return [String]
    attr_reader :content_type
    # @api private
    # @return [String] "bytes", "file" or "base64_data_uri"
    attr_reader :source
    # @return [String] the SHA-256 digest of the content, in base64
    attr_reader :sha256_hash
    # @return [String] what Langfuse calls the media, which depends only on the content
    attr_reader :id

    # @param path [String]
    # @param content_type [String, nil] it is guessed from the extension, when it is not given
    # @return [Media]
    # @raise [ArgumentError] when the extension is unknown
    def self.from_file(path, content_type: nil)
      content_type ||= EXTENSIONS.fetch(File.extname(path).delete_prefix(".").downcase) do
        raise ArgumentError, "give the content_type of #{path}"
      end
      new(File.binread(path), content_type:, source: "file")
    end

    # @param uri [String] as "data:image/png;base64,iVBORw0KGgo="
    # @return [Media]
    # @raise [ArgumentError] when it is not a data URI of base64, or its type is not accepted
    def self.from_data_uri(uri)
      header = DATA_URI.match(uri.to_s)
      raise ArgumentError, "not a data URI of base64" unless header

      from_base64(header.post_match, content_type: header[:type])
    end

    # @api private
    # @return [Media] one of the source "base64_data_uri"
    # @raise [ArgumentError] when the data is not base64, or the type is not accepted
    def self.from_base64(data, content_type:)
      # Base64.encode64 breaks the lines, which the strict decoding does not accept.
      data = data.delete("\r\n") if data.include?("\n")
      new(data.unpack1("m0"), content_type:, source: "base64_data_uri")
    end

    # @param content [String] the bytes
    # @param content_type [String] one of {CONTENT_TYPES}, as "image/png"
    # @raise [ArgumentError] when the content is empty or the type is not accepted
    def initialize(content, content_type:, source: "bytes")
      raise ArgumentError, "the media has no content" if content.to_s.empty?
      unless CONTENT_TYPES.include?(content_type)
        raise ArgumentError, "Langfuse does not accept media of the type #{content_type.inspect}"
      end

      @content = content.b.freeze
      @content_type = content_type.dup.freeze
      @source = source
      @sha256_hash = Digest::SHA256.base64digest(@content).freeze
      @id = @sha256_hash[0, 22].tr("+/", "-_").freeze
    end

    # @return [String] what takes the place of the media in a trace
    def reference
      "@@@langfuseMedia:type=#{content_type}|id=#{id}|source=#{source}@@@"
    end
    alias to_s reference

    # Without the content, which is big and may be private.
    def inspect
      "#<#{self.class} content_type=#{content_type} id=#{id} source=#{source} bytes=#{content.bytesize}>"
    end
  end
end
