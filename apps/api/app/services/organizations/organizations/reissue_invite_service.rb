module Organizations
  # Local help while invites are not sent by e-mail. Returns the new token, which is stored only as a digest.
  class ReissueInviteService < ApplicationService
    def initialize(invite_id:)
      @invite_id = invite_id
    end

    def call
      raise CommandRefused, "not available in production" if Rails.env.production?

      ApplicationRecord.transaction do
        invite = OrganizationInvite.lock.find_by(id: @invite_id)
        raise CommandRefused, "pending invite not found" unless invite&.pending?

        raw_token = invite.rotate_token!
        AuditEvent.create!(
          auditable: invite,
          action: "member.invite_reissued",
          metadata: { organization_id: invite.organization_id, source: "system" },
          occurred_at: Time.current,
          request_id: StreamGate::Id.generate("req"),
          trace_id: StreamGate::Id.generate("trace")
        )
        raw_token
      end
    end
  end
end
