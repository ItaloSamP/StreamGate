require "test_helper"
require Rails.root.join("db/migrate/20260507000100_promote_oldest_admin_to_owner").to_s

class PromoteOldestAdminToOwnerTest < ActiveSupport::TestCase
  setup do
    @organization = Organization.create!(name: "Ownerless", slug: "ownerless-org")
    add_member("suspended-user", role: :admin, joined_at: 9.days.ago).user.update!(status: :suspended)
    add_member("suspended-membership", role: :admin, joined_at: 8.days.ago, status: :suspended)
    add_member("operator", role: :operator, joined_at: 7.days.ago)
    @oldest = add_member("oldest", role: :admin, joined_at: 6.days.ago)
    @newest = add_member("newest", role: :admin, joined_at: 1.day.ago)
  end

  test "promotes only the oldest active admin of an organization without owner" do
    other = Organization.create!(name: "Owned", slug: "owned-org")
    owned_admin = add_member("owned-admin", role: :admin, joined_at: 9.days.ago, organization: other)
    add_member("owned-owner", role: :owner, joined_at: 1.day.ago, organization: other)

    run_migration(:up)

    assert_equal [ @oldest.id ], @organization.organization_memberships.owner.pluck(:id)
    assert_equal "admin", owned_admin.reload.role
  end

  test "down restores exactly what up promoted" do
    run_migration(:up)
    later_owner = add_member("later-owner", role: :owner, joined_at: Time.current)
    events = AuditEvent.where(auditable: @oldest)
    assert_equal 1, events.count

    run_migration(:down)

    assert_equal "admin", @oldest.reload.role
    assert_equal "owner", later_owner.reload.role
    assert_equal 0, events.count
  end

  test "running up twice changes nothing the second time" do
    run_migration(:up)

    assert_no_difference "AuditEvent.count" do
      run_migration(:up)
    end
    assert_equal "admin", @newest.reload.role
  end

  private

  def run_migration(direction)
    ActiveRecord::Migration.suppress_messages { PromoteOldestAdminToOwner.new.public_send(direction) }
  end

  def add_member(name, role:, joined_at:, status: :active, organization: @organization)
    user = User.create!(
      email: "#{name}@migration.example.com",
      full_name: name,
      password: "StrongPass123!",
      organization_id: organization.id,
      role: OrganizationMembership.legacy_user_role(role),
      status: :active
    )
    OrganizationMembership.create!(user: user, organization: organization, role: role, status: status, joined_at: joined_at)
  end
end
