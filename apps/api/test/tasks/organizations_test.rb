require "test_helper"
require "rake"

class OrganizationsTasksTest < ActiveSupport::TestCase
  setup do
    @rake = Rake.application
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    load Rails.root.join("lib/tasks/organizations.rake")
  end

  teardown { Rake.application = @rake }

  test "reissue_invite prints a token that belongs to the invite" do
    invite, = OrganizationInvite.issue!(organization: organizations(:alpha), email: "task@example.com", role: "operator", invited_by: users(:admin))

    output, = capture_io { run_task("reissue_invite", invite.id) }

    assert_equal invite.reload.token_digest, Auth::TokenService.digest(output[/token=(\S+)/, 1])
  end

  test "assign_owner names the owner and a refusal ends with an error status" do
    output, = capture_io { run_task("assign_owner", organizations(:alpha).id, users(:operator).email) }
    assert_match(/owner assigned/, output)
    assert_equal "owner", users(:operator).role_in(organizations(:alpha))

    _, errors = capture_io do
      error = assert_raises(SystemExit) { run_task("assign_owner", organizations(:alpha).id, users(:admin).email) }
      assert_not error.success?
    end
    assert_match(/refused/, errors)
  end

  private

  def run_task(name, *arguments)
    task = Rake::Task["streamgate:organizations:#{name}"]
    task.reenable
    task.invoke(*arguments)
  end
end
