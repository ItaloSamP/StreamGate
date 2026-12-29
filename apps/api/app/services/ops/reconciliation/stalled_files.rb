module Reconciliation
  # A file that the worker started and did not finish within the deadline fails as transient,
  # which marks its next attempt. A file that is only waiting is left alone.
  class StalledFiles < ApplicationService
    DEADLINES = { "scan" => 15.minutes, "inspect" => 15.minutes, "fetch" => 60.minutes }.freeze

    # The row of the job must be locked by the caller.
    def self.fail_file(job, stage, code)
      stage.scan.update!(status: :error) if stage.name == "scan" && stage.scan && !stage.scan.error?
      job.processing_attempts.started.find_each { |attempt| attempt.finish_failure!(error_code: code, retryable: true) }
      job.update!(
        status: :failed,
        error_code: code,
        error_category: :transient_infra,
        next_attempt_at: (FileRetries.next_attempt_at(job) unless stage.name == "fetch"),
        stage_started_at: nil,
        stage_started_stage: nil
      )
      AuditEvent.create!(
        auditable: job,
        action: "job.stalled",
        metadata: { job_id: job.id, error_code: code },
        occurred_at: Time.current,
        request_id: job.request_id || job.trace_id,
        trace_id: job.trace_id
      )
      AnalyticsSyncJobSnapshotService.call(job: job)
    end

    def call
      Job.where(status: FileStage::ACTIVE_STATUSES).find_each do |job|
        fail_if_stalled(job.id) if stalled?(FileStage.of(job))
      rescue StandardError => error
        Rails.logger.error("reconciliation.failed job_id=#{job.id} class=#{error.class}")
      end
    end

    private

    def stalled?(stage)
      stage&.started_at.present? && stage.started_at < DEADLINES.fetch(stage.name).ago
    end

    def fail_if_stalled(id)
      ApplicationRecord.transaction do
        job = Job.lock("FOR UPDATE SKIP LOCKED").find_by(id: id)
        next if job.nil?

        stage = FileStage.of(job)
        next unless stalled?(stage)

        self.class.fail_file(job, stage, "#{stage.name}_timeout")
      end
    end
  end
end
