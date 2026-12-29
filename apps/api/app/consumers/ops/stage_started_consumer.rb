# asset.stage_started: the worker says it took a file off the queue. The message only points at
# the file; the database decides whether it is still the current stage and attempt.
class StageStartedConsumer
  class InvalidMessage < StandardError; end

  EVENT_NAME = "asset.stage_started.v1".freeze
  STAGES = %w[scan inspect fetch].freeze
  ID = /\A[\w-]{1,100}\z/

  def self.call(message)
    new(message).call
  end

  def initialize(message)
    @message = message
  end

  # :applied, :ignored (old or finished) or :duplicate (already processed).
  def call
    validate!

    ApplicationRecord.transaction do
      next :duplicate unless first_delivery?

      job = Job.lock.find_by(id: message["job_id"])
      next :ignored unless current?(job)

      Job.where(id: job.id).update_all([ "stage_started_at = timezone('utc', clock_timestamp()), stage_started_stage = ?", stage ])
      :applied
    end
  end

  private

  attr_reader :message

  def validate!
    valid = message.is_a?(Hash) && message["event_name"] == EVENT_NAME && message["payload"].is_a?(Hash) &&
            message.values_at("event_id", "job_id", "upload_id").all? { |id| id.is_a?(String) && ID.match?(id) } &&
            STAGES.include?(stage) && message["payload"]["attempt"].is_a?(Integer)
    raise InvalidMessage, "message does not match #{EVENT_NAME}" unless valid
  end

  def stage
    message["payload"]["stage"]
  end

  # The inbox row and the effect commit together.
  def first_delivery?
    InboxMessage.insert({ message_id: message["event_id"], message_type: EVENT_NAME }, unique_by: :message_id).rows.any?
  end

  def current?(job)
    job.present? && job.upload_id == message["upload_id"] && job.attempt == message["payload"]["attempt"] &&
      Reconciliation::FileStage.of(job)&.name == stage
  end
end
