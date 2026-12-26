module DlqReplayRequests
  class CreateService < ApplicationService
    EVENT_NAME = "upload.received.v1".freeze
    # Same reach as the largest page of the DLQ list.
    INSPECTION_LIMIT = 500
    REQUIRED_FIELDS = %w[event_id event_name upload_id job_id trace_id payload].freeze

    Result = Struct.new(:request, :reason, keyword_init: true) do
      def success?
        reason.nil?
      end
    end

    def initialize(actor:, message_id:, reason:, organization: Current.organization)
      @actor = actor
      @organization = organization
      @message_id = message_id.to_s
      @reason = reason
    end

    def call
      organization_id = resolved_organization_id
      return Result.new(reason: :access_denied) unless actor&.has_role_in?(organization_id, :owner, :admin)

      @payload = stored_payload
      return Result.new(reason: :not_found) if payload.nil?

      job = Job.for_organization(organization_id).find_by(id: payload["job_id"].to_s)
      return Result.new(reason: :not_found) if job.nil?
      return Result.new(reason: :invalid_payload) unless valid_payload?
      return Result.new(reason: :invalid_payload) unless job.upload_id == payload["upload_id"].to_s
      return Result.new(reason: :malware_detected) if job.malware_detected?

      sanitized = OperationalPayloadSanitizer.sanitize(payload)
      sanitized["organization_id"] = job.organization_id

      request = DlqReplayRequest.new(
        message_id: message_id,
        requested_by: actor,
        reason: reason,
        payload: sanitized,
        trace_id: payload.fetch("trace_id"),
        request_id: Current.request_id || payload["request_id"]
      )
      request.save!
      AuditEvent.create!(
        actor: actor,
        auditable: request,
        action: "dlq_replay.requested",
        metadata: { reason: reason, message_id: message_id, event_id: payload["event_id"] },
        occurred_at: Time.current,
        request_id: Current.request_id || payload["request_id"] || payload["trace_id"],
        trace_id: Current.trace_id || payload["trace_id"]
      )

      Result.new(request: request)
    end

    private

    attr_reader :actor, :organization, :message_id, :reason, :payload

    def resolved_organization_id
      if organization.is_a?(Organization)
        organization.id
      elsif organization.present?
        organization.to_s
      else
        actor&.organization_id
      end
    end

    # The replay comes from the message in the queue, identified by its event, never from the request body.
    def stored_payload
      messages = Messaging::DlqInspector.upload_received(limit: INSPECTION_LIMIT).messages
      messages.filter_map { |message| message[:payload] if message[:payload].is_a?(Hash) }
        .find { |stored| stored["event_id"].to_s == message_id }
    end

    def valid_payload?
      REQUIRED_FIELDS.all? { |field| payload[field].present? } &&
        payload["event_name"] == EVENT_NAME
    end
  end
end
