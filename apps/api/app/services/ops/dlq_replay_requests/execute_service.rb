module DlqReplayRequests
  class ExecuteService < ApplicationService
    Result = Struct.new(:request, :outbox_event, :reason, keyword_init: true) do
      def success?
        reason.nil?
      end
    end

    def initialize(request:, actor:, reason:)
      @request = request
      @actor = actor
      @reason = reason
    end

    def call
      return Result.new(reason: :invalid_state) unless request.approved?

      job = request.job
      return fail_request(:invalid_payload, "job_not_found") if job.nil?

      ApplicationRecord.transaction do
        outbox = Messaging::ReprocessPublisher.call(
          job: job,
          producer: "api.dlq_replay",
          headers: { "x-replay-request-id" => request.id }
        )
        request.execute!(actor: actor, reason: reason, outbox_event_id: outbox.id)
        AuditEvent.create!(
          actor: actor,
          auditable: request,
          action: "dlq_replay.executed",
          metadata: { reason: reason, outbox_id: outbox.id, message_id: request.message_id },
          occurred_at: Time.current,
          request_id: Current.request_id || request.request_id || request.trace_id,
          trace_id: Current.trace_id || request.trace_id
        )
        Result.new(request: request, outbox_event: outbox)
      end
    rescue Messaging::ReprocessPublisher::InfectedUploadError
      fail_request(:malware_detected, "malware_detected")
    rescue KeyError, ArgumentError => error
      fail_request(:invalid_payload, error.message)
    end

    private

    attr_reader :request, :actor, :reason

    def fail_request(reason, last_error)
      request.update!(status: :failed, last_error: last_error)
      Result.new(reason: reason)
    end
  end
end
