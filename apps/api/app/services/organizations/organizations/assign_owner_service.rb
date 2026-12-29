module Organizations
  # Names the owner of an organization that has none able to act. Runs only from the server.
  class AssignOwnerService < ApplicationService
    def initialize(organization_id:, email:)
      @organization_id = organization_id
      @email = User.normalize_value_for(:email, email)
    end

    def call
      ApplicationRecord.transaction do
        # Same lock as the member routes, so a command and a role change never overlap.
        organization = Organization.lock.find_by(id: @organization_id)
        raise CommandRefused, "organization not found" if organization.nil?
        raise CommandRefused, "organization already has an active owner" if organization.acting_memberships.owner.exists?

        membership = organization.acting_memberships.find_by(users: { email: @email })
        raise CommandRefused, "person has no active membership in the organization" if membership.nil?

        promote(membership)
      end
    end

    private

    def promote(membership)
      membership.update!(role: :owner)
      membership.user.update!(role: membership.legacy_user_role)
      AuditEvent.create!(
        auditable: membership,
        action: "member.role_changed",
        metadata: {
          organization_id: membership.organization_id,
          previous_role: membership.role_before_last_save,
          role: membership.role,
          source: "system"
        },
        occurred_at: Time.current,
        request_id: StreamGate::Id.generate("req"),
        trace_id: StreamGate::Id.generate("trace")
      )
      membership
    end
  end
end
