# Shared builders for the relay, scheduler and reconciliation tests.
module OpsTestSupport
  class FakePublisher
    attr_reader :published

    def initialize(fail_on: [])
      @published = []
      @fail_on = Array(fail_on)
    end

    def publish!(routing_key:, payload:, headers: {}, message_id: nil)
      raise Messaging::PublishError, "broker down" if @fail_on.include?(message_id) || @fail_on.include?(:all)

      @published << { routing_key: routing_key, message_id: message_id, payload: payload }
    end

    def open
      yield self
    end

    def close; end
  end

  def build_file(status: "pending", scan: "pending", **job_attributes)
    token = SecureRandom.hex(6)
    user = users(:operator)
    upload = user.uploads.create!(
      filename: "#{token}.csv", content_type: "text/csv", byte_size: 10, checksum_sha256: "a" * 64,
      storage_key: "uploads/#{token}.csv", request_id: "req_#{token}", trace_id: "trace_#{token}"
    )
    job = upload.jobs.create!(
      requested_by: user, source_type: "upload", status: status,
      request_id: upload.request_id, trace_id: upload.trace_id, **job_attributes
    )
    if scan
      MalwareScan.create!(upload: upload, job: job, status: scan, trace_id: job.trace_id, request_id: job.request_id)
    end
    job
  end

  def scan_command_for(job, **attributes)
    scan = MalwareScan.find_by!(job_id: job.id)
    event = Messaging::UploadScanRequestedEventBuilder.call(upload: job.upload, job: job, scan: scan)
    row = OutboxEnqueueEventService.call(
      event_name: event[:event_name],
      routing_key: Rails.application.config.x.broker_upload_scan_requested_routing_key,
      payload: event, trace_id: job.trace_id, request_id: job.request_id
    )
    row.update!(attributes) if attributes.any?
    row
  end

  def outbox_event(name = "test.event.v1", **attributes)
    row = OutboxEnqueueEventService.call(
      event_name: name, routing_key: name,
      payload: { event_id: "event_#{SecureRandom.hex(6)}" }, trace_id: "trace_outbox", request_id: "req_outbox"
    )
    row.update!(attributes) if attributes.any?
    row
  end

  def commands_for(job)
    IntegrationOutboxEvent.where("payload->>'job_id' = ?", job.id).order(:created_at)
  end
end
