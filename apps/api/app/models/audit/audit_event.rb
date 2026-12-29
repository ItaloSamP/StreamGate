class AuditEvent < ApplicationRecord
  include PrefixedId

  prefixed_id_with "audit"

  before_validation :sanitize_metadata

  belongs_to :actor, class_name: "User", optional: true, inverse_of: :audit_events
  belongs_to :auditable, polymorphic: true

  validates :action, :occurred_at, :request_id, :trace_id, presence: true

  # Events without actor come from the worker or a server command and belong to the organization of their record.
  scope :for_organization, lambda { |organization_id|
    members = User.where(organization_id: organization_id).select(:id)
    jobs = Job.for_organization(organization_id).select(:id)
    uploads = Upload.joins(:user).where(users: { organization_id: organization_id }).select(:id)
    actorless = where(actor_id: nil)

    by_job = [ JobBatch, ProcessingAttempt, QuarantineRecord ].map do |model|
      actorless.where(auditable_type: model.name, auditable_id: model.where(job_id: jobs).select(:id))
    end

    by_organization = [ OrganizationMembership, OrganizationInvite ].map do |model|
      actorless.where(auditable_type: model.name, auditable_id: model.where(organization_id: organization_id).select(:id))
    end

    [
      actorless.where(auditable_type: "Job", auditable_id: jobs),
      actorless.where(auditable_type: "Upload", auditable_id: uploads),
      *by_job,
      *by_organization
    ].reduce(where(actor_id: members)) { |scope, events| scope.or(events) }
  }

  private

  def sanitize_metadata
    self.metadata = Audit::MetadataSanitizer.sanitize(metadata)
  end
end
