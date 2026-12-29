# frozen_string_literal: true

require "digest"
require "stringio"
require "time"

module SgWorker
  module Runtime
    class UploadScanRequestedProcessor
      # Derived, not random: a message delivered twice is followed by one event.
      def self.followup_event_id(event_id)
        "event_#{Digest::SHA256.hexdigest("upload.received.v1:#{event_id}")[0, 32]}"
      end

      def initialize(config:, db_client:, storage_client:, scanner:, logger:)
        @config = config
        @db_client = db_client
        @storage_client = storage_client
        @scanner = scanner
        @logger = logger
      end

      def process(event, retry_count:)
        logger.debug("upload scan retry_count=#{retry_count}") if retry_count.to_i.positive?
        validate_event!(event)
        ids = event_identifiers(event)
        payload = event.fetch("payload")

        mark_scanning(ids)
        registered = registered_file(ids)
        MalwareScanner.check_size!(registered["byte_size"].to_i)
        raw_content = read_stored_file(payload.fetch("storage_key"))
        raise FileNotClearedError, "checksum_mismatch" unless Digest::SHA256.hexdigest(raw_content) == registered["checksum_sha256"]

        result = scanner.scan_io(StringIO.new(raw_content), content_type: registered["content_type"])

        if result.infected?
          quarantine!(ids, result)
          return :quarantined
        end

        mark_clean(ids, result)
        {
          publish: {
            routing_key: config.routing_key,
            payload: upload_received_event(ids, payload)
          }
        }
      rescue TransientProcessingError
        mark_error(ids, "scanner_unavailable") if defined?(ids) && ids
        raise
      rescue FileNotClearedError => e
        refuse!(ids, e.message)
        raise
      rescue KeyError => e
        raise TerminalProcessingError, "scan_payload_missing_key: #{e.message}"
      end

      private

      attr_reader :config, :db_client, :storage_client, :scanner, :logger

      def validate_event!(event)
        required = %w[event_id event_name payload upload_id job_id trace_id]
        missing = required.reject { |key| event.key?(key) }
        raise TerminalProcessingError, "missing_required_fields=#{missing.join(",")}" if missing.any?
        raise TerminalProcessingError, "invalid_event_name=#{event["event_name"]}" unless event["event_name"] == "upload.scan.requested.v1"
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

      def registered_file(ids)
        db_client.with_connection do |connection|
          result = connection.exec_params("SELECT checksum_sha256, content_type, byte_size FROM uploads WHERE id = $1", [ids[:upload_id]])
          raise TerminalProcessingError, "upload_not_found" if result.ntuples.zero?

          result[0]
        end
      end

      def read_stored_file(storage_key)
        storage_client.read_object(storage_key: storage_key).to_s.b
      rescue Aws::S3::Errors::NoSuchKey
        raise FileNotClearedError, "storage_object_not_found"
      rescue Aws::S3::Errors::ServiceError, Seahorse::Client::NetworkingError => e
        raise TransientProcessingError, "storage_transient_error: #{e.class.name}"
      end

      def refuse!(ids, error_code)
        close_file(ids) do |connection|
          next unless reserve_event(connection, ids)

          ScanVerdict.refuse(connection, ids, error_code)
          insert_audit_event(connection, ids, "upload.scan.refused", error_code: error_code)
        end
      end

      # The end of the file and the record of its event commit together. See reserve_event.
      def close_file(ids)
        db_client.with_connection do |connection|
          connection.exec("BEGIN")
          # Waits for a job that is being finished, so that the artifacts it just wrote are expired too.
          connection.exec_params("SELECT id FROM jobs WHERE id = $1 FOR UPDATE", [ids[:job_id]])
          yield(connection)
          connection.exec("COMMIT")
        rescue StandardError
          connection.exec("ROLLBACK")
          raise
        end
      end

      # False when this same event already closed the file.
      def reserve_event(connection, ids)
        connection.exec_params(
          <<~SQL,
            INSERT INTO worker_consumed_events
              (id, event_id, event_name, job_id, upload_id, request_id, trace_id, processed_at, created_at, updated_at)
            VALUES
              ($1, $2, $3, $4, $5, $6, $7, NOW(), NOW(), NOW())
            ON CONFLICT (event_id) DO NOTHING
            RETURNING id
          SQL
          [SgWorker::Id.generate("consumed"), *ids.values_at(:event_id, :event_name, :job_id, :upload_id, :request_id, :trace_id)]
        ).ntuples.positive?
      end

      def mark_scanning(ids)
        db_client.with_connection do |connection|
          connection.exec_params(
            "UPDATE malware_scans SET status = 'scanning', updated_at = NOW() WHERE upload_id = $1 AND job_id = $2 AND status <> 'infected'",
            [ids[:upload_id], ids[:job_id]]
          )
        end
      end

      def mark_clean(ids, result)
        update_scan(ids, status: "clean", signature: result.signature)
      end

      def mark_error(ids, signature)
        update_scan(ids, status: "error", signature: signature)
      rescue StandardError
        logger.warn("failed to persist malware scan error upload_id=#{ids[:upload_id]}")
      end

      def update_scan(ids, status:, signature:)
        db_client.with_connection do |connection|
          connection.exec_params(
            <<~SQL,
              UPDATE malware_scans SET status = $1, signature = $2, scanned_at = NOW(), updated_at = NOW()
               WHERE upload_id = $3 AND job_id = $4 AND status <> 'infected'
            SQL
            [status, signature, ids[:upload_id], ids[:job_id]]
          )
        end
      end

      def quarantine!(ids, result)
        close_file(ids) do |connection|
          update_scan_sql(connection, ids, "infected", result.signature)
          connection.exec_params("UPDATE uploads SET status = 'quarantined', updated_at = NOW() WHERE id = $1", [ids[:upload_id]])
          connection.exec_params(
            "UPDATE jobs SET status = 'failed', error_code = 'malware_detected', error_category = 'validation', updated_at = NOW() WHERE id = $1",
            [ids[:job_id]]
          )
          JobSnapshot.sync(connection, ids[:job_id])
          connection.exec_params(
            "UPDATE job_artifacts SET status = 'expired', updated_at = NOW() WHERE job_id = $1 AND status = 'available'",
            [ids[:job_id]]
          )
          # The infected state is always written; what is told about it, once.
          next unless reserve_event(connection, ids)

          insert_operational_warning(connection, ids, result)
          insert_audit_event(connection, ids, "upload.scan.infected", signature: "[REDACTED]")
          insert_realtime_event(connection, ids)
        end
      end

      def update_scan_sql(connection, ids, status, signature)
        connection.exec_params(
          "UPDATE malware_scans SET status = $1, signature = $2, scanned_at = NOW(), updated_at = NOW() WHERE upload_id = $3 AND job_id = $4",
          [status, signature, ids[:upload_id], ids[:job_id]]
        )
      end

      def insert_operational_warning(connection, ids, result)
        connection.exec_params(
          <<~SQL,
            INSERT INTO operational_warnings
              (id, job_id, upload_id, code, message, status, severity, retry_count, expires_at, trace_id, request_id, created_at, updated_at)
            VALUES
              ($1, $2, $3, $4, $5, 'open', 'error', 0, NOW() + INTERVAL '30 days', $6, $7, NOW(), NOW())
          SQL
          [
            SgWorker::Id.generate("warn"),
            ids[:job_id],
            ids[:upload_id],
            "malware_detected",
            "Malware detectado pelo scanner #{result.signature}",
            ids[:trace_id],
            ids[:request_id]
          ]
        )
      end

      def insert_audit_event(connection, ids, action, details)
        connection.exec_params(
          <<~SQL,
            INSERT INTO audit_events
              (id, action, actor_id, auditable_type, auditable_id, request_id, trace_id, occurred_at, metadata, created_at, updated_at)
            VALUES
              ($1, $6, NULL, 'Upload', $2, $3, $4, NOW(), $5::jsonb, NOW(), NOW())
          SQL
          [
            SgWorker::Id.generate("audit"),
            ids[:upload_id],
            ids[:request_id],
            ids[:trace_id],
            { upload_id: ids[:upload_id], job_id: ids[:job_id] }.merge(details).to_json,
            action
          ]
        )
      end

      def insert_realtime_event(connection, ids)
        connection.exec_params(
          <<~SQL,
            INSERT INTO realtime_events
              (id, event_type, organization_id, actor_id, resource_type, resource_id, severity, payload, occurred_at, expires_at, trace_id, request_id, created_at, updated_at)
            SELECT
              $1, 'upload.scan.infected', users.organization_id, NULL, 'Upload', uploads.id, 'error', $3::jsonb, NOW(), NOW() + INTERVAL '7 days', $4, $5, NOW(), NOW()
            FROM uploads
            INNER JOIN users ON users.id = uploads.user_id
            WHERE uploads.id = $2
          SQL
          [
            SgWorker::Id.generate("rt"),
            ids[:upload_id],
            { upload_id: ids[:upload_id], job_id: ids[:job_id], status: "quarantined", signature: "[REDACTED]" }.to_json,
            ids[:trace_id],
            ids[:request_id]
          ]
        )
      end

      def upload_received_event(ids, payload)
        {
          event_id: self.class.followup_event_id(ids[:event_id]),
          event_name: "upload.received.v1",
          occurred_at: Time.now.utc.iso8601,
          producer: "worker.malware_scan",
          payload_version: 1,
          correlation_id: ids[:correlation_id],
          trace_id: ids[:trace_id],
          request_id: ids[:request_id],
          upload_id: ids[:upload_id],
          job_id: ids[:job_id],
          payload: {
            storage_key: payload.fetch("storage_key"),
            checksum_sha256: payload.fetch("checksum_sha256"),
            content_type: payload.fetch("content_type"),
            byte_size: payload.fetch("byte_size")
          }
        }
      end
    end
  end
end
