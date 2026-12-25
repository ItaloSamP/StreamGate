# frozen_string_literal: true

module SgWorker
  module Runtime
    # Records the antivirus verdict of files that the worker fetches and scans by itself.
    module ScanVerdict
      SQL = <<~SQL
        WITH updated AS (
          UPDATE malware_scans
             SET status = $3::varchar, scanned_at = NOW(), updated_at = NOW()
           WHERE upload_id = $1::varchar AND job_id = $2::varchar
             AND ($3::varchar <> 'error' OR status <> 'infected')
        )
        INSERT INTO malware_scans
          (id, upload_id, job_id, status, trace_id, request_id, scanned_at, created_at, updated_at)
        SELECT $4::varchar, $1::varchar, $2::varchar, $3::varchar, $5::varchar, $6::varchar, NOW(), NOW(), NOW()
         WHERE NOT EXISTS (SELECT 1 FROM malware_scans WHERE upload_id = $1::varchar AND job_id = $2::varchar)
      SQL

      def self.record(connection, ids, status)
        connection.exec_params(
          SQL,
          [ids[:upload_id], ids[:job_id], status, SgWorker::Id.generate("scan"), ids[:trace_id], ids[:request_id]]
        )
      end

      # The antivirus could not clear the file: no clean verdict, and the job fails with the reason.
      # A file already found infected keeps that record.
      def self.refuse(connection, ids, error_code)
        record(connection, ids, "error")
        connection.exec_params(
          <<~SQL,
            UPDATE jobs SET status = 'failed', error_code = $2, error_category = 'validation', updated_at = NOW()
             WHERE id = $1 AND error_code IS DISTINCT FROM 'malware_detected'
          SQL
          [ids[:job_id], error_code]
        )
        JobSnapshot.sync(connection, ids[:job_id])
      end
    end
  end
end
