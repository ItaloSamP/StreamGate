# frozen_string_literal: true

require "aws-sdk-s3"
require "tempfile"

module SgWorker
  module Runtime
    class StorageClient
      def initialize(config:)
        @config = config
        @client = Aws::S3::Client.new(
          endpoint: config.storage_endpoint,
          region: config.storage_region,
          access_key_id: config.storage_access_key,
          secret_access_key: config.storage_secret_key,
          force_path_style: true
        )
      end

      def read_object(storage_key:)
        # One byte past the limit is enough to refuse the object, whatever size was registered for it.
        content = client.get_object(bucket: config.storage_bucket, key: storage_key, range: "bytes=0-#{MalwareScanner::MAX_BYTES}").body.read
        MalwareScanner.check_size!(content.bytesize)
        content
      rescue Aws::S3::Errors::InvalidRange # empty object
        ""
      end

      def download_object_to_tempfile(storage_key:)
        tempfile = Tempfile.new(["streamgate-upload-", ".bin"], binmode: true)
        client.get_object({ bucket: config.storage_bucket, key: storage_key }, target: tempfile.path)
        tempfile.rewind
        tempfile
      rescue StandardError
        tempfile&.close!
        raise
      end

      def write_object(storage_key:, body:, content_type:)
        client.put_object(
          bucket: config.storage_bucket,
          key: storage_key,
          body: body,
          content_type: content_type
        )
      end

      def write_object_stream(storage_key:, io:, content_type:)
        io.rewind if io.respond_to?(:rewind)
        write_object(storage_key: storage_key, body: io, content_type: content_type)
      end

      private

      attr_reader :config, :client
    end
  end
end
