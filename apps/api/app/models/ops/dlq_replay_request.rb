class DlqReplayRequest < ApplicationRecord
  include PrefixedId

  prefixed_id_with "dlqreplay"

  STATUSES = {
    requested: "requested",
    approved: "approved",
    executing: "executing",
    executed: "executed",
    rejected: "rejected",
    failed: "failed"
  }.freeze

  enum :status, STATUSES, default: :requested, validate: true

  belongs_to :requested_by, class_name: "User"
  belongs_to :approved_by, class_name: "User", optional: true
  belongs_to :executed_by, class_name: "User", optional: true

  has_many :audit_events, as: :auditable, dependent: :restrict_with_exception

  before_validation :apply_default_expiration, on: :create

  validates :message_id, :reason, :payload, :trace_id, presence: true

  scope :for_organization, lambda { |organization_id|
    joins("INNER JOIN jobs ON jobs.id = dlq_replay_requests.payload->>'job_id' AND jobs.upload_id = dlq_replay_requests.payload->>'upload_id'")
      .joins("INNER JOIN users AS job_requesters ON job_requesters.id = jobs.requested_by_id")
      .where(job_requesters: { organization_id: organization_id })
  }

  # The payload only says which job to replay; the file itself always comes from the database.
  def job
    return nil unless payload.is_a?(Hash)

    job_id = payload["job_id"].to_s.strip
    upload_id = payload["upload_id"].to_s.strip
    return nil if job_id.blank? || upload_id.blank?

    Job.find_by(id: job_id, upload_id: upload_id)
  end

  def organization_id
    job&.organization_id
  end

  def approve!(actor:, reason:)
    raise ArgumentError, "invalid transition from #{status} to approved" unless requested?
    raise ArgumentError, "requester cannot approve replay" if requested_by_id == actor.id

    update!(status: :approved, approved_by: actor, approval_reason: reason, approved_at: Time.current)
  end

  def execute!(actor:, reason:, outbox_event_id:)
    raise ArgumentError, "invalid transition from #{status} to executed" unless approved?

    update!(
      status: :executed,
      executed_by: actor,
      execution_reason: reason,
      executed_at: Time.current,
      outbox_event_id: outbox_event_id
    )
  end

  private

  def apply_default_expiration
    self.expires_at ||= Rails.application.config.x.dlq_replay_request_retention_days.days.from_now
  end
end
