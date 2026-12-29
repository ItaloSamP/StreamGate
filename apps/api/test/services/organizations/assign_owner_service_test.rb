require "test_helper"

class AssignOwnerServiceTest < ActiveSupport::TestCase
  setup do
    @alpha = organizations(:alpha)
    @operator = users(:operator)
  end

  test "names the owner of an organization without one and leaves one system event" do
    assert_difference "AuditEvent.count", 1 do
      assign(@operator)
    end

    membership = membership_of(@operator)
    assert_equal %w[owner active], membership.values_at(:role, :status)
    assert_equal "admin", @operator.reload.role
    event = AuditEvent.find_by!(action: "member.role_changed", auditable: membership)
    assert_nil event.actor
    assert_equal(
      { "organization_id" => @alpha.id, "source" => "system", "previous_role" => "operator", "role" => "owner" },
      event.metadata
    )
    assert_includes AuditEvent.for_organization(@alpha.id), event
    assert_not_includes AuditEvent.for_organization(organizations(:beta).id), event
  end

  test "finds the person by e-mail however it is typed" do
    Organizations::AssignOwnerService.call(organization_id: @alpha.id, email: " Operator@Example.com ")

    assert_equal "owner", membership_of(@operator).role
  end

  test "repeating or naming someone else has no second effect" do
    assign(@operator)

    assert_refused { assign(@operator) }
    assert_refused { assign(users(:admin)) }
  end

  test "an owner that cannot act does not count, so another person may be named" do
    membership_of(@operator).update!(role: :owner, status: :suspended)
    membership_of(users(:peer_operator)).update!(role: :owner)
    users(:peer_operator).update!(status: :suspended)

    assign(users(:admin))

    assert_equal "owner", membership_of(users(:admin)).role
  end

  test "refuses who has no active membership or account in the organization" do
    assert_refused { assign(users(:external_operator)) }
    assert_refused { Organizations::AssignOwnerService.call(organization_id: @alpha.id, email: "nobody@example.com") }
    assert_refused { Organizations::AssignOwnerService.call(organization_id: "org_missing", email: @operator.email) }

    membership_of(@operator).update!(status: :suspended)
    assert_refused { assign(@operator) }

    users(:peer_operator).update!(status: :suspended)
    assert_refused { assign(users(:peer_operator)) }

    users(:admin).update!(organization_id: organizations(:beta).id)
    assert_refused { assign(users(:admin)) }
  end

  test "nothing changes when the event cannot be written" do
    AuditEvent.define_singleton_method(:create!) { |*, **| raise ActiveRecord::StatementInvalid, "audit unavailable" }

    assert_raises(ActiveRecord::StatementInvalid) { assign(@operator) }
    assert_equal "operator", membership_of(@operator).role
    assert_equal "operator", @operator.reload.role
  ensure
    AuditEvent.singleton_class.remove_method(:create!)
  end

  private

  def assign(user)
    Organizations::AssignOwnerService.call(organization_id: @alpha.id, email: user.email)
  end

  def membership_of(user)
    OrganizationMembership.find_by!(user: user, organization: @alpha)
  end

  def assert_refused(&command)
    state = -> { [ OrganizationMembership.order(:id).map(&:attributes), User.order(:id).map(&:attributes), AuditEvent.count ] }
    before = state.call
    assert_raises(Organizations::CommandRefused, &command)
    assert_equal before, state.call
  end
end

class AssignOwnerRaceTest < ActiveSupport::TestCase
  # The lock belongs to a transaction, so each contender needs its own connection.
  self.use_transactional_tests = false

  setup do
    @organization = Organization.create!(name: "Race #{SecureRandom.hex(4)}")
    @users = %w[first second].map do |name|
      user = User.create!(
        email: "#{name}-#{SecureRandom.hex(4)}@example.com", full_name: "Contender", password: "StrongPass123!",
        organization_id: @organization.id, role: :operator, status: :active
      )
      OrganizationMembership.create!(organization: @organization, user: user, role: :operator, status: :active)
      user
    end
  end

  teardown do
    AuditEvent.where(auditable_id: @organization.organization_memberships.ids).delete_all
    OrganizationMembership.where(organization: @organization).delete_all
    @users.each(&:delete)
    @organization.delete
  end

  test "two commands at once name a single owner" do
    contenders = nil
    @organization.with_lock do
      contenders = @users.map do |user|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Organizations::AssignOwnerService.call(organization_id: @organization.id, email: user.email)
            :assigned
          rescue Organizations::CommandRefused
            :refused
          end
        end
      end
      wait_until_blocked(contenders.size)
    end

    assert_equal %i[assigned refused], contenders.map(&:value).sort
    assert_equal 1, @organization.organization_memberships.owner.count
    assert_equal 1, AuditEvent.where(action: "member.role_changed", auditable_id: @organization.organization_memberships.ids).count
  end

  private

  def wait_until_blocked(count)
    Timeout.timeout(10) do
      sleep 0.05 until ActiveRecord::Base.uncached { blocked_connections } >= count
    end
  end

  def blocked_connections
    ActiveRecord::Base.connection.select_value("SELECT count(DISTINCT pid) FROM pg_locks WHERE NOT granted")
  end
end
