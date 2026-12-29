module Messaging
  # Single path for retry and replay: the stored file is always scanned again.
  class ReprocessPublisher < ApplicationService
    class InfectedUploadError < StandardError; end

    def initialize(job:, producer:, headers: {})
      @job = job
      @producer = producer
      @headers = headers
    end

    # Must run inside a transaction: the scans stay locked until the event is recorded.
    def call
      scans = MalwareScan.where(upload_id: job.upload_id, job_id: job.id).order(:id).lock.to_a
      job.reload
      raise InfectedUploadError if job.malware_detected?

      start_new_attempt
      event = scan_requested_event(scans)
      OutboxEnqueueEventService.call(
        event_name: event[:event_name],
        routing_key: Rails.application.config.x.broker_upload_scan_requested_routing_key,
        payload: event,
        headers: {
          "x-event-name" => event[:event_name],
          "x-payload-version" => event[:payload_version]
        }.merge(headers),
        trace_id: event[:trace_id],
        request_id: event[:request_id]
      )
    end

    private

    attr_reader :job, :producer, :headers

    # A new attempt is waiting its turn again; a failed file goes back to pending.
    def start_new_attempt
      job.assign_attributes(status: :pending, error_code: nil, error_category: nil) if job.failed?
      job.update!(attempt: job.attempt + 1, next_attempt_at: nil, stage_started_at: nil, stage_started_stage: nil)
      AnalyticsSyncJobSnapshotService.call(job: job)
    end

    def scan_requested_event(scans)
      scans.each { |scan| scan.update!(status: :pending, signature: nil, scanned_at: nil) }
      scan = scans.first || MalwareScan.create!(upload: job.upload, job: job, request_id: job.request_id, trace_id: job.trace_id)

      UploadScanRequestedEventBuilder.call(upload: job.upload, job: job, scan: scan, producer: producer)
    end
  end
end
