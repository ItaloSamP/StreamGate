require "test_helper"

class OrganizationMembersAuditTest < ActionDispatch::IntegrationTest
  setup do
    @alpha = organizations(:alpha)
    @beta = organizations(:beta)
    @owner = create_member("owner-audit@example.com", role: :owner)
    @member = create_member("member-audit@example.com", role: :operator)
    @membership = membership_of(@member)
  end

  test "changing the role leaves one event with before and after" do
    event = single_event { update_member(role: "reviewer") }

    assert_event event, "member.role_changed", role: %w[operator reviewer], status: %w[active active]
  end

  test "suspending and reactivating leave one event each" do
    event = single_event { update_member(status: "suspended") }
    assert_event event, "member.suspended", role: %w[operator operator], status: %w[active suspended]

    event = single_event { update_member(status: "active") }
    assert_event event, "member.reactivated", role: %w[operator operator], status: %w[suspended active]
  end

  test "removing leaves one event" do
    event = single_event { remove_member }

    assert_event event, "member.removed", role: %w[operator operator], status: %w[active suspended]
  end

  test "changing role and status together leaves one event with both" do
    event = single_event { update_member(role: "reviewer", status: "suspended") }

    assert_event event, "member.suspended", role: %w[operator reviewer], status: %w[active suspended]
  end

  test "a refused, invalid or empty change leaves no event" do
    assert_no_difference "AuditEvent.count" do
      update_member(role: "operator", status: "active")
      assert_response :ok
      update_member(role: "root")
      assert_response :unprocessable_entity
      patch member_path(membership_of(@owner)), params: { membership: { role: "admin" } }, headers: headers_for(@owner), as: :json
      assert_response :unprocessable_entity
      patch member_path(membership_of(@owner)), params: { membership: { role: "admin" } }, headers: headers_for(users(:admin)), as: :json
      assert_response :forbidden
    end
  end

  test "nothing changes when the event cannot be written" do
    before = [ @membership.reload.attributes, @member.reload.attributes ]
    headers_for(@owner)

    [ -> { update_member(role: "admin") }, -> { update_member(status: "suspended") }, -> { remove_member } ].each do |change|
      with_broken_audit { assert_raises(ActiveRecord::StatementInvalid, &change) }

      assert_equal before, [ @membership.reload.attributes, @member.reload.attributes ]
    end
  end

  test "suspending or removing in one organization leaves the account, its sessions and its role elsewhere as they were" do
    [ @alpha, @beta ].each do |home|
      { suspend: -> { update_member(status: "suspended") }, remove: -> { remove_member } }.each do |name, change|
        @member = create_member("dual-#{name}-#{home.slug}@example.com", role: :operator)
        elsewhere = OrganizationMembership.create!(user: @member, organization: @beta, role: :owner, status: :active, joined_at: Time.current)
        @member.update!(organization_id: home.id, role: home == @beta ? :admin : :operator)
        @membership = membership_of(@member)
        headers_for(@member)
        state = -> { [ @member.reload.attributes, elsewhere.reload.attributes, @member.auth_sessions.order(:id).map(&:attributes) ] }
        before = state.call

        change.call

        assert_response :ok
        assert_equal "suspended", @membership.reload.status
        assert_equal before, state.call, "#{name} with home #{home.slug}"
      end
    end
  end

  private

  def create_member(email, role:)
    user = User.create!(
      email: email, full_name: "Audited Member", password: "StrongPass123!", organization_id: @alpha.id,
      role: OrganizationMembership.legacy_user_role(role), status: :active
    )
    OrganizationMembership.create!(user: user, organization: @alpha, role: role, status: :active, joined_at: Time.current)
    user
  end

  def membership_of(user)
    OrganizationMembership.find_by!(user: user, organization: @alpha)
  end

  def member_path(membership)
    "/api/v1/organization/members/#{membership.id}"
  end

  def update_member(**attributes)
    patch member_path(@membership), params: { membership: attributes }, headers: headers_for(@owner), as: :json
  end

  def remove_member
    delete member_path(@membership), headers: headers_for(@owner), as: :json
  end

  def single_event(&change)
    known = AuditEvent.ids
    assert_difference("AuditEvent.count", 1, &change)
    assert_response :ok
    AuditEvent.where.not(id: known).sole
  end

  def assert_event(event, action, role:, status:)
    assert_equal [ action, @owner, @membership ], [ event.action, event.actor, event.auditable ]
    assert_equal(
      {
        "organization_id" => @alpha.id,
        "previous_role" => role.first, "role" => role.last,
        "previous_status" => status.first, "status" => status.last
      },
      event.metadata
    )
  end

  def with_broken_audit
    AuditEvent.define_singleton_method(:create!) { |*, **| raise ActiveRecord::StatementInvalid, "audit unavailable" }
    yield
  ensure
    AuditEvent.singleton_class.remove_method(:create!)
  end

  def headers_for(user)
    @tokens ||= {}
    @tokens[user.id] ||= Auth::IssueSessionService.call(user: user, request_id: "req_members", trace_id: "trace_members").token
    { "Authorization" => "Bearer #{@tokens[user.id]}" }
  end
end
