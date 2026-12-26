# frozen_string_literal: true

require "time"

module SgWorker
  module Runtime
    class ConnectorRequestedProcessor
      def initialize(config:, db_client:, storage_client:, logger:, lease_client: nil, fetcher: nil, scanner: nil)
        @config = config
        @db_client = db_client
        @storage_client = storage_client
        @logger = logger
        @lease_client = lease_client || ConnectorLeaseClient.new(config: config)
        @fetcher = fetcher || ConnectorFetcher.new
        @scanner = scanner || MalwareScanner.new(config: config)
      end

      def process(event, retry_count:)
        logger.debug("connector ingestion retry_count=#{retry_count}") if retry_count.to_i.positive?
        validate_event!(event)
        ids = event_identifiers(event)
        payload = event.fetch("payload")
        lease_data = lease_client.claim(lease_id: payload.fetch("lease_id"))
        result = fetcher.call(connector: lease_data.fetch("connector"), ingestion: lease_data.fetch("ingestion"))
        scan_result = scanner.scan_io(result.io, content_type: result.content_type)
        raise MalwareDetectedError, "connector_malware_detected" if scan_result.infected?

        storage_key = lease_data.fetch("ingestion").fetch("storage_key")
        storage_client.write_object_stream(storage_key: storage_key, io: result.io, content_type: result.content_type)
        register_file(ids, result)
        record_verdict(ids, scan_result.status)

        {
          publish: {
            routing_key: config.routing_key,
            payload: upload_received_event(ids, storage_key, result)
          }
        }
      rescue MalwareDetectedError
        record_verdict(ids, "infected")
        fail_job(ids, error_code: "malware_detected", error_category: "validation")
        raise
      rescue FileNotClearedError => e
        db_client.with_connection { |connection| ScanVerdict.refuse(connection, ids, e.message) }
        raise
      rescue TerminalProcessingError => e
        fail_job(ids, error_code: reason_code(e), error_category: "integration")
        raise
      rescue KeyError => e
        fail_job(ids, error_code: "connector_payload_missing_key", error_category: "integration")
        raise TerminalProcessingError, "connector_payload_missing_key: #{e.message}"
      rescue StandardError => e
        # With no retry left the consumer sends the message to the DLQ, so the job has to end here.
        fail_exhausted_job(ids, e) if retry_count.to_i >= config.max_retries
        raise
      ensure
        close_result_io(result&.io)
      end

      private

      attr_reader :config, :db_client, :storage_client, :logger, :lease_client, :fetcher, :scanner

      def validate_event!(event)
        required = %w[event_id event_name payload upload_id job_id trace_id]
        missing = required.reject { |key| event.key?(key) }
        raise TerminalProcessingError, "missing_required_fields=#{missing.join(",")}" if missing.any?
        raise TerminalProcessingError, "invalid_event_name=#{event["event_name"]}" unless event["event_name"] == "connector.ingestion.requested.v1"
      end

      def event_identifiers(event)
        {
          event_id: event["event_id"],
          event_name: event["event_name"],
          job_id: event["job_id"],
          upload_id: event["upload_id"],
          trace_id: event["trace_id"],
          request_id: event["request_id"] || event["trace_id"],
          correlation_id: event["correlation_id"] || event["request_id"] || event["trace_id"]
        }
      end

      # The API registers the upload before the file is known; later scans compare against this checksum.
      def register_file(ids, result)
        db_client.with_connection do |connection|
          connection.exec_params(
            "UPDATE uploads SET checksum_sha256 = $1, byte_size = GREATEST($2::bigint, 1), updated_at = NOW() WHERE id = $3",
            [result.checksum_sha256, result.byte_size, ids[:upload_id]]
          )
        end
      end

      def record_verdict(ids, status)
        db_client.with_connection { |connection| ScanVerdict.record(connection, ids, status) }
      end

      def fail_job(ids, error_code:, error_category:)
        return if ids.nil? || ids[:job_id].to_s.empty?

        db_client.with_connection do |connection|
          connection.exec_params(
            <<~SQL,
              UPDATE jobs SET status = 'failed', error_code = $2, error_category = $3, updated_at = NOW()
               WHERE id = $1 AND status = 'pending' AND error_code IS DISTINCT FROM 'malware_detected'
            SQL
            [ids[:job_id], error_code, error_category]
          )
          JobSnapshot.sync(connection, ids[:job_id])
        end
      end

      def fail_exhausted_job(ids, error)
        if error.is_a?(TransientProcessingError)
          fail_job(ids, error_code: reason_code(error), error_category: "transient_infra")
        else
          fail_job(ids, error_code: "unexpected_processing_error", error_category: "unexpected")
        end
      end

      def reason_code(error)
        code = error.message.to_s.split(/[:=]/, 2).first.to_s.strip
        code.empty? ? "terminal_processing_error" : code[0, 100]
      end

      def upload_received_event(ids, storage_key, result)
        {
          event_id: SgWorker::Id.generate("event"),
          event_name: "upload.received.v1",
          occurred_at: Time.now.utc.iso8601,
          producer: "worker.connector",
          payload_version: 1,
          correlation_id: ids[:correlation_id],
          trace_id: ids[:trace_id],
          request_id: ids[:request_id],
          upload_id: ids[:upload_id],
          job_id: ids[:job_id],
          payload: {
            storage_key: storage_key,
            checksum_sha256: result.checksum_sha256,
            content_type: result.content_type,
            byte_size: result.byte_size
          }
        }
      end

      def close_result_io(io)
        return if io.nil?

        if io.respond_to?(:close!)
          io.close!
        elsif io.respond_to?(:close)
          io.close
        end
      end
    end
  end
end
