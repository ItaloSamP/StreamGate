class OutboxDispatchEventService < ApplicationService
  DEFAULT_BACKOFF_SECONDS = 5
  MAX_BACKOFF_SECONDS = 300
  # Ten failures in a row are no longer a blip.
  WARN_AFTER_ATTEMPTS = 10
  STUCK_CODE = "outbox_message_stuck".freeze

  Result = Struct.new(:event, :dispatched, :error, keyword_init: true)

  def initialize(event_id:, publisher: Messaging::RabbitPublisher.new)
    @event_id = event_id
    @publisher = publisher
  end

  def call
    IntegrationOutboxEvent.transaction do
      # A row the relay already holds is skipped, not published twice.
      event = IntegrationOutboxEvent.lock("FOR UPDATE SKIP LOCKED").find_by(id: event_id)
      next Result.new(event: nil, dispatched: false, error: nil) if event.nil?
      next Result.new(event: event, dispatched: true, error: nil) if event.dispatched?

      self.class.deliver(event, publisher)
    end
  end

  # The row must be locked by the caller. It is marked only after the broker confirmed.
  # Each row has its own savepoint: whatever goes wrong with one never undoes the others of the batch.
  def self.deliver(event, publisher)
    IntegrationOutboxEvent.transaction(requires_new: true) do
      publisher.publish!(
        routing_key: event.routing_key,
        payload: event.payload.deep_symbolize_keys,
        headers: event.headers,
        message_id: event.event_id
      )

      event.update!(
        status: :dispatched,
        attempts_count: event.attempts_count + 1,
        dispatched_at: Time.current,
        available_at: Time.current,
        last_error: nil
      )
    end

    Result.new(event: event, dispatched: true, error: nil)
  rescue StandardError => error
    postpone(event, error)
    Result.new(event: event, dispatched: false, error: error)
  end

  def self.postpone(event, error)
    event.reload
    attempts = event.attempts_count + 1
    # Without validations: a row that does not pass them must be postponed too.
    event.update_columns(
      status: "pending",
      attempts_count: attempts,
      last_error: error.message.to_s.first(500),
      available_at: Time.current + next_backoff(attempts),
      updated_at: Time.current
    )
    Rails.logger.warn("outbox.stuck id=#{event.id} attempts=#{attempts}") if attempts >= WARN_AFTER_ATTEMPTS
    alert(event, attempts) if attempts == WARN_AFTER_ATTEMPTS
  end
  private_class_method :postpone

  # Shown to the organization of the file; a message without one stays in the log and in the health check.
  def self.alert(event, attempts)
    IntegrationOutboxEvent.transaction(requires_new: true) do
      job = Job.find_by(id: event.payload["job_id"])
      next if job.nil?

      OperationalWarning.create!(
        job: job, upload: job.upload, code: STUCK_CODE, severity: :error, retry_count: attempts,
        message: "O comando deste arquivo falhou #{attempts} vezes ao ser publicado. As tentativas continuam.",
        metadata: { event_id: event.event_id }, trace_id: event.trace_id, request_id: event.request_id
      )
    end
  rescue StandardError => error
    Rails.logger.error("outbox.alert_failed id=#{event.id} class=#{error.class}")
  end
  private_class_method :alert

  def self.next_backoff(attempts)
    # The exponent is capped so that a message stuck for days does not build a huge number.
    [ DEFAULT_BACKOFF_SECONDS * (2**(attempts - 1).clamp(0, 10)), MAX_BACKOFF_SECONDS ].min
  end

  private

  attr_reader :event_id, :publisher
end

module Outbox
  DispatchEventService = OutboxDispatchEventService
end
