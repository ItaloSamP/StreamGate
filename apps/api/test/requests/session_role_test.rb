require "test_helper"

class SessionRoleTest < ActionDispatch::IntegrationTest
  PASSWORD = "StrongPass123!".freeze

  setup do
    @alpha = organizations(:alpha)
  end

  test "login and me return the role of the membership" do
    OrganizationMembership::ROLES.each_value do |role|
      user = create_member(role)

      token = login(user)
      assert_equal role, session_role, "login as #{role}"

      get "/api/v1/auth/me", headers: bearer(token)
      assert_response :ok
      assert_equal role, session_role, "me as #{role}"
    end
  end

  test "registration and invite acceptance return the role of the membership" do
    post "/api/v1/auth/register",
         params: { registration: { full_name: "New", email: "new-role@example.com", password: PASSWORD, password_confirmation: PASSWORD } },
         as: :json
    assert_response :created
    assert_equal "operator", session_role

    _, token = OrganizationInvite.issue!(organization: @alpha, email: "invited-role@example.com", role: "reviewer", invited_by: users(:admin))
    post "/api/v1/organization/invites/#{token}/accept",
         params: { acceptance: { full_name: "Invited", password: PASSWORD, password_confirmation: PASSWORD } },
         as: :json
    assert_response :created
    assert_equal "reviewer", session_role
  end

  test "a role change reaches the open session on the next request" do
    user = create_member("operator")
    token = login(user)

    user.organization_memberships.sole.update!(role: :reviewer)
    get "/api/v1/auth/me", headers: bearer(token)

    assert_equal "reviewer", session_role
  end

  test "the role comes from the organization in use, not from another membership" do
    user = create_member("operator")
    OrganizationMembership.create!(user: user, organization: organizations(:beta), role: :owner, status: :active, joined_at: Time.current)

    login(user)

    assert_equal "operator", session_role
  end

  test "the account column never raises the role, and without an active membership the role is the lowest" do
    user = create_member("operator", account_role: :admin)
    token = login(user)
    assert_equal "operator", session_role
    assert_refused_on_admin_routes(token, "operator with the admin column")

    user.organization_memberships.sole.update!(status: :suspended)
    token = login(user)
    assert_equal "operator", session_role
    get "/api/v1/auth/me", headers: bearer(token)
    assert_response :forbidden
  end

  test "reviewer and operator are refused on every owner and admin route" do
    %w[reviewer operator].each do |role|
      assert_refused_on_admin_routes(login(create_member(role)), role)
    end
  end

  test "owner keeps the administrative reads" do
    token = login(create_member("owner"))

    %w[/api/v1/audit /api/v1/saas/readiness /api/v1/connectors/profiles].each do |path|
      get path, headers: bearer(token)
      assert_response :ok, path
    end
  end

  private

  def assert_refused_on_admin_routes(token, label)
    admin_routes.each do |method, path|
      public_send(method, path, headers: bearer(token), as: :json)

      assert_response :forbidden, "#{label}: #{method} #{path}"
      assert_equal "access_denied", parsed_json.dig("error", "code")
    end
  end

  # Every route that context/API.md reserves to owner and admin, plus the matrix permissions only they have.
  # Routes that load the resource before the role get a real one: a missing id would answer 404.
  def admin_routes
    @admin_routes ||= begin
      member = "/api/v1/organization/members/#{organization_memberships(:peer_operator_alpha).id}"
      profile = "/api/v1/connectors/profiles/conn_any"
      replay = "/api/v1/dlq-replay-requests/#{create_replay_request.id}"
      [
        [ :get, "/api/v1/audit" ],
        [ :get, "/api/v1/saas/readiness" ],
        [ :patch, "/api/v1/organization" ],
        [ :post, "/api/v1/organization/invites" ],
        [ :patch, member ],
        [ :delete, member ],
        [ :patch, "/api/v1/auth/oidc/config" ],
        [ :get, "/api/v1/connectors/google-drive/authorize" ],
        [ :get, "/api/v1/connectors/google-drive/callback" ],
        [ :get, "/api/v1/connectors/google-drive/items" ],
        [ :delete, "/api/v1/connectors/google-drive/revoke" ],
        [ :get, "/api/v1/connectors/profiles" ],
        [ :post, "/api/v1/connectors/profiles" ],
        [ :get, profile ],
        [ :patch, profile ],
        [ :put, profile ],
        [ :post, "#{profile}/test" ],
        [ :post, "#{profile}/ingestions" ],
        [ :post, "/api/v1/alerts/#{create_warning.id}/dismiss" ],
        [ :post, "/api/v1/quarantine/#{quarantine_records(:warning_record).id}/resolve" ],
        [ :get, "/api/v1/quarantine/dlq" ],
        [ :post, "/api/v1/quarantine/dlq/evt_any/replay-requests" ],
        [ :post, "#{replay}/approve" ],
        [ :post, "#{replay}/execute" ]
      ]
    end
  end

  def create_replay_request
    job = jobs(:pending_job)
    DlqReplayRequest.create!(
      message_id: "evt_session_role",
      requested_by: users(:admin),
      reason: "Replay for the role test.",
      payload: { "job_id" => job.id, "upload_id" => job.upload_id, "organization_id" => @alpha.id },
      trace_id: job.trace_id,
      status: :requested
    )
  end

  def create_warning
    job = jobs(:pending_job)
    OperationalWarning.create!(
      job: job,
      upload: job.upload,
      code: "session_role",
      message: "Warning for the role test.",
      status: "open",
      severity: "warning",
      trace_id: job.trace_id
    )
  end

  def create_member(role, account_role: OrganizationMembership.legacy_user_role(role))
    user = User.create!(
      email: "session-#{role}@example.com",
      full_name: "Session #{role}",
      password: PASSWORD,
      organization_id: @alpha.id,
      role: account_role,
      status: :active
    )
    OrganizationMembership.create!(user: user, organization: @alpha, role: role, status: :active, joined_at: Time.current)
    user
  end

  def login(user)
    post "/api/v1/auth/login", params: { session: { email: user.email, password: PASSWORD } }, as: :json
    assert_response :ok
    parsed_json.dig("data", "session", "access_token")
  end

  def session_role
    parsed_json.dig("data", "user", "role")
  end

  def bearer(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def parsed_json
    JSON.parse(response.body)
  end
end
