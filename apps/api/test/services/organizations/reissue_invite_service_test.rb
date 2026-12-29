require "test_helper"

class ReissueInviteServiceTest < ActiveSupport::TestCase
  setup do
    @invite, @old_token = OrganizationInvite.issue!(
      organization: organizations(:alpha), email: "reissue@example.com", role: "operator", invited_by: users(:admin)
    )
  end

  test "replaces the token, renews the deadline and leaves one event without the token" do
    @invite.update!(expires_at: 1.day.ago)
    token = nil

    assert_difference "AuditEvent.count", 1 do
      token = Organizations::ReissueInviteService.call(invite_id: @invite.id)
    end

    assert_nil OrganizationInvite.find_by(token_digest: Auth::TokenService.digest(@old_token))
    assert_equal @invite, OrganizationInvite.find_by(token_digest: Auth::TokenService.digest(token))
    assert_not @invite.reload.expired_for_acceptance?
    event = AuditEvent.find_by!(action: "member.invite_reissued", auditable: @invite)
    assert_nil event.actor
    assert_equal({ "organization_id" => @invite.organization_id, "source" => "system" }, event.metadata)
  end

  test "refuses in production and changes nothing" do
    original = Rails.env
    Rails.env = "production"

    assert_refused { Organizations::ReissueInviteService.call(invite_id: @invite.id) }
  ensure
    Rails.env = original
  end

  test "refuses an invite that is unknown or not pending" do
    assert_refused { Organizations::ReissueInviteService.call(invite_id: "oinv_missing") }

    @invite.update!(status: :accepted)
    assert_refused { Organizations::ReissueInviteService.call(invite_id: @invite.id) }
  end

  private

  def assert_refused(&command)
    digest = @invite.reload.token_digest
    assert_no_difference "AuditEvent.count" do
      assert_raises(Organizations::CommandRefused, &command)
    end
    assert_equal digest, @invite.reload.token_digest
  end
end
