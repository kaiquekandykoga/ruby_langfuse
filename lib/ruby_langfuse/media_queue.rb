# frozen_string_literal: true

require_relative "background_queue"

module RubyLangfuse
  # Uploads media from a thread, as soon as they are there.
  class MediaQueue < BackgroundQueue
    MAX_SIZE = 1000
    # Of the content of the ones that wait.
    MAX_BYTES = 100 * 1024 * 1024

    # A media to upload, and the context that {MediaUploader#upload} wants.
    Job = Data.define(:media, :context)

    def initialize(uploader, interval:, logger:)
      super(interval:, logger:)
      @uploader = uploader
    end

    private

    def noun
      "media"
    end

    def batch_size
      1
    end

    # One that is bigger than the limit is taken when nothing waits, or it could never be uploaded.
    def full_reason(job)
      return "#{MAX_SIZE} are waiting already" if @items.size >= MAX_SIZE
      return if @items.empty?

      bytes = @items.sum(job.media.content.bytesize) { it.media.content.bytesize }
      "#{MAX_BYTES / 1024 / 1024} MB are waiting already" if bytes > MAX_BYTES
    end

    def deliver(batch)
      batch.each { |job| @uploader.upload(job.media, **job.context) }
      true
    rescue StandardError => e
      @logger.error("The media #{batch.first.media.id} was not uploaded: #{e.message}")
      false
    end
  end
end
