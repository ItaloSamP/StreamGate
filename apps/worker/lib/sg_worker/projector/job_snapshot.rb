# frozen_string_literal: true

module SgWorker
  module Runtime
    # Copies the state of a job to the table that the analytics endpoints read.
    module JobSnapshot
      SQL = <<~SQL
        INSERT INTO analytics_job_snapshots (
          id,
          job_id,
          upload_id,
          actor_id,
          organization_id,
          source_type,
          status,
          quarantined_records_count,
          job_created_at,
          last_synced_at,
          created_at,
          updated_at
        )
        SELECT
          concat('ajs_', j.id),
          j.id,
          j.upload_id,
          j.requested_by_id,
          u.organization_id,
          j.source_type,
          j.status,
          j.quarantined_records_count,
          j.created_at,
          NOW(),
          NOW(),
          NOW()
        FROM jobs j
        INNER JOIN users u ON u.id = j.requested_by_id
        WHERE j.id = $1
        ON CONFLICT (job_id) DO UPDATE SET
          upload_id = EXCLUDED.upload_id,
          actor_id = EXCLUDED.actor_id,
          organization_id = EXCLUDED.organization_id,
          source_type = EXCLUDED.source_type,
          status = EXCLUDED.status,
          quarantined_records_count = EXCLUDED.quarantined_records_count,
          job_created_at = EXCLUDED.job_created_at,
          last_synced_at = EXCLUDED.last_synced_at,
          updated_at = NOW()
      SQL

      def self.sync(connection, job_id)
        connection.exec_params(SQL, [job_id])
      end
    end
  end
end
