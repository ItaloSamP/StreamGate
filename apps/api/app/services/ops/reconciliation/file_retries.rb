module Reconciliation
  # Automatic retries of a transient failure: at most 3 per file, after 1, 5 and 15 minutes,
  # and always through the antivirus again.
  class FileRetries < ApplicationService
    DELAYS = [ 1.minute, 5.minutes, 15.minutes ].freeze
    OPERATION = "automatic_retry".freeze
    BATCH_SIZE = 100
    # An older failure was already final for whoever sent the file: the first start of the
    # scheduler, or one after a long stop, must not bring it back.
    MAX_AGE = 1.day

    # nil when the file has no retry left, or nothing stored to scan.
    def self.next_attempt_at(job, from: Time.current)
      return nil unless MalwareScan.exists?(job_id: job.id)
      return nil if job.malware_detected?

      delay = DELAYS[ProcessingAttempt.where(job_id: job.id, operation: OPERATION).count]
      delay && from + delay
    end

    def call
      mark
      run_due
    end

    private

    # The worker ends a job as failed with its own SQL; the schedule is added here.
    def mark
      used_up = ProcessingAttempt.where(operation: OPERATION).group(:job_id)
                                 .having("COUNT(*) >= ?", DELAYS.size).select(:job_id)
      Job.failed.error_category_transient_infra.where(next_attempt_at: nil, updated_at: MAX_AGE.ago..)
         .where.not(id: used_up)
         .where(id: MalwareScan.select(:job_id))
         .where.not(id: Job.malware_detected.select(:id))
         .order(:updated_at).limit(BATCH_SIZE).each do |job|
        at = self.class.next_attempt_at(job, from: job.updated_at)
        Job.failed.where(id: job.id, next_attempt_at: nil, attempt: job.attempt).update_all(next_attempt_at: at) if at
      end
    end

    def run_due
      Job.failed.where(next_attempt_at: ..Time.current).order(:next_attempt_at).limit(BATCH_SIZE).ids.each do |id|
        retry_job(id)
      rescue StandardError => error
        Rails.logger.error("file_retries.failed job_id=#{id} class=#{error.class}")
      end
    end

    def retry_job(id)
      ApplicationRecord.transaction do
        job = Job.failed.where(next_attempt_at: ..Time.current).lock("FOR UPDATE SKIP LOCKED").find_by(id: id)
        next if job.nil?

        Messaging::ReprocessPublisher.call(job: job, producer: "api.automatic_retry")
        # After the publisher, which refuses an infected file.
        job.processing_attempts.create!(
          attempt_number: job.processing_attempts.maximum(:attempt_number).to_i + 1,
          operation: OPERATION,
          trace_id: job.trace_id,
          request_id: job.request_id
        )
      rescue Messaging::ReprocessPublisher::InfectedUploadError
        job.update!(next_attempt_at: nil)
      end
    end
  end
end
