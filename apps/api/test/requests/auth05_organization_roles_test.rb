require "test_helper"

class Auth05OrganizationRolesTest < ActionDispatch::IntegrationTest
  setup do
    @alpha = organizations(:alpha)
    @beta = organizations(:beta)
    @admin = users(:admin)
    @operator = users(:operator)
    @owner = create_member(email: "owner-roles@example.com", role: :owner)
    @peer_admin = create_member(email: "peer-admin-roles@example.com", role: :admin)
  end

  test "admin cannot grant owner or admin to itself or to another member" do
    [ @admin, @operator, @peer_admin ].each do |target|
      %w[owner admin].each do |role|
        original = membership_of(target).role

        update_member(@admin, target, role: role)

        assert_response :forbidden, "admin set #{role} on #{target.email}"
        assert_equal "access_denied", parsed_json.dig("error", "code")
        assert_equal original, membership_of(target).role
      end
    end
  end

  test "admin that tries to promote itself still cannot download real data" do
    artifact = create_dataset_artifact
    url = "/api/v1/jobs/#{artifact.job_id}/artifacts/#{artifact.id}/download-url"

    post url, headers: auth_header(@admin), as: :json
    assert_response :forbidden

    update_member(@admin, @admin, role: "owner")
    post url, headers: auth_header(@admin), as: :json

    assert_response :forbidden
  end

  test "admin cannot demote, suspend, reactivate or remove an owner or an admin" do
    create_member(email: "second-owner-roles@example.com", role: :owner)

    [ @owner, @peer_admin ].each do |target|
      original = membership_of(target).role

      update_member(@admin, target, role: "operator")
      assert_response :forbidden
      update_member(@admin, target, status: "suspended")
      assert_response :forbidden
      remove_member(@admin, target)
      assert_response :forbidden

      assert_equal [ original, "active" ], membership_of(target).values_at(:role, :status)
      assert_predicate target.reload, :active?
    end

    membership_of(@peer_admin).update!(status: :suspended)
    update_member(@admin, @peer_admin, status: "active")
    assert_response :forbidden
    assert_equal "suspended", membership_of(@peer_admin).status
  end

  test "admin still manages operators and reviewers" do
    update_member(@admin, @operator, role: "reviewer")
    assert_response :ok
    assert_equal "reviewer", membership_of(@operator).role

    remove_member(@admin, @operator)
    assert_response :ok
    assert_equal "suspended", membership_of(@operator).status
  end

  test "owner grants and removes owner and admin" do
    update_member(@owner, @operator, role: "admin")
    assert_response :ok
    assert_equal [ "admin", "admin" ], [ membership_of(@operator).role, @operator.reload.role ]

    update_member(@owner, @operator, role: "owner")
    assert_response :ok
    assert_equal "owner", membership_of(@operator).role

    update_member(@owner, @operator, role: "operator")
    assert_response :ok
    assert_equal [ "operator", "operator" ], [ membership_of(@operator).role, @operator.reload.role ]

    remove_member(@owner, @peer_admin)
    assert_response :ok
    assert_equal "suspended", membership_of(@peer_admin).status
  end

  test "last active owner cannot be demoted, suspended or removed" do
    suspended = create_member(email: "suspended-owner@example.com", role: :owner)
    membership_of(suspended).update!(status: :suspended)
    blocked = create_member(email: "blocked-owner@example.com", role: :owner)
    blocked.update!(status: :suspended)

    [
      -> { update_member(@owner, @owner, role: "admin") },
      -> { update_member(@owner, @owner, status: "suspended") },
      -> { update_member(@owner, @owner, status: "invited") },
      -> { remove_member(@owner, @owner) }
    ].each do |attempt|
      attempt.call
      assert_response :unprocessable_entity
      assert_equal "last_owner_required", parsed_json.dig("error", "code")
      assert_equal %w[owner active], membership_of(@owner).values_at(:role, :status)
      assert_predicate @owner.reload, :active?
    end

    create_member(email: "other-owner@example.com", role: :owner)
    update_member(@owner, @owner, role: "admin")
    assert_response :ok
    assert_equal "admin", membership_of(@owner).role
  end

  test "unknown role is a validation error and changes nothing" do
    update_member(@owner, @operator, role: "root")

    assert_response :unprocessable_entity
    assert_equal "validation_failed", parsed_json.dig("error", "code")
    assert_equal "operator", membership_of(@operator).role
  end

  test "only an owner invites owner and admin" do
    %w[owner admin].each do |role|
      assert_no_difference [ "OrganizationInvite.count", "AuditEvent.count" ] do
        invite(@admin, email: "by-admin-#{role}@example.com", role: role)
      end
      assert_response :forbidden, "admin invited #{role}"

      invite(@owner, email: "by-owner-#{role}@example.com", role: role)
      assert_response :created
      accept(invite_token)
      assert_response :created
      assert_equal role, parsed_json.dig("data", "membership", "role")
    end

    %w[reviewer operator].each do |role|
      invite(@admin, email: "by-admin-#{role}@example.com", role: role)
      assert_response :created
    end
  end

  test "privileged invite is refused when who invited is not an active owner anymore" do
    _, by_admin = OrganizationInvite.issue!(organization: @alpha, email: "old-invite@example.com", role: "owner", invited_by: @admin)
    second_owner = create_member(email: "leaving-owner@example.com", role: :owner)
    _, by_former_owner = OrganizationInvite.issue!(organization: @alpha, email: "former-invite@example.com", role: "admin", invited_by: second_owner)
    membership_of(second_owner).update!(role: :admin)

    [ by_admin, by_former_owner ].each do |token|
      assert_no_difference [ "User.count", "OrganizationMembership.count" ] do
        accept(token)
      end
      assert_response :unprocessable_entity
      assert_equal "invite_expired", parsed_json.dig("error", "code")
    end
  end

  test "public registration never grants owner, not even to the first account of the default organization" do
    organization_id = ENV.fetch("DEFAULT_ORGANIZATION_ID", "org_default")
    assert_not Organization.exists?(organization_id)

    %w[first second].each do |name|
      user = register("#{name}-registered@example.com")

      assert_equal "operator", user.role_in(organization_id)
      assert_equal "operator", user.role
    end
  end

  test "seeds make the admin the owner and keep the operator" do
    2.times { load Rails.root.join("db/seeds.rb") }

    roles = %w[admin operator].map { |name| User.find_by!(email: "#{name}@streamgate.local").role_in("org_streamgate") }
    assert_equal %w[owner operator], roles
  end

  test "invite for an existing account is refused and leaves the account and its organization untouched" do
    target = create_member(email: "beta-only-owner@example.com", role: :owner, organization: @beta)
    job = jobs(:external_failed_job)
    job.update!(requested_by: target)
    before = target.reload.attributes
    invite(@admin, email: target.email, role: "operator")
    assert_response :created
    token = invite_token

    assert_no_difference [ "OrganizationMembership.count", "AuthSession.count" ] do
      accept(token, password: "Another-Pass456!")
    end

    assert_response :unprocessable_entity
    assert_equal "account_already_exists", parsed_json.dig("error", "code")
    assert_equal before, target.reload.attributes
    assert target.authenticate("StrongPass123!")
    assert_includes Job.for_organization(@beta.id).ids, job.id
    assert_empty Job.for_organization(@alpha.id).ids & [ job.id ]
  end

  test "suspending a member keeps the account active for its other organization" do
    dual = create_member(email: "dual-roles@example.com", role: :operator)
    OrganizationMembership.create!(user: dual, organization: @beta, role: :owner, status: :active, joined_at: Time.current)

    update_member(@admin, dual, status: "suspended")

    assert_response :ok
    assert_equal "suspended", membership_of(dual).status
    assert_predicate dual.reload, :active?
  end

  test "an owner that works in another organization does not count as remaining owner" do
    away = create_member(email: "away-owner@example.com", role: :owner)
    away.update!(organization_id: @beta.id)

    update_member(@owner, @owner, role: "admin")

    assert_response :unprocessable_entity
    assert_equal "last_owner_required", parsed_json.dig("error", "code")
  end

  test "invite is refused when who sent it was removed or demoted" do
    %w[suspended demoted].each do |change|
      issuer = create_member(email: "issuer-#{change}@example.com", role: :admin)
      invite(issuer, email: "alternate-#{change}@example.com", role: "reviewer")
      assert_response :created
      token = invite_token
      membership_of(issuer).update!(change == "suspended" ? { status: :suspended } : { role: :operator })

      assert_no_difference("User.count") { accept(token) }
      assert_response :unprocessable_entity
      assert_equal "invite_expired", parsed_json.dig("error", "code")
    end
  end

  test "only an owner configures single sign-on" do
    config = { oidc_provider: { issuer: "https://accounts.google.com", client_id: "id", client_credential: "value", hosted_domain: "example.com" } }

    assert_no_difference "OidcProvider.count" do
      patch "/api/v1/auth/oidc/config", params: config, headers: auth_header(@admin), as: :json
    end
    assert_response :forbidden

    patch "/api/v1/auth/oidc/config", params: config, headers: auth_header(@owner), as: :json
    assert_response :ok
  end

  test "role and status that are not text are validation errors" do
    [ { role: [ "admin" ] }, { role: { name: "admin" } }, { status: [ "active" ] } ].each do |attributes|
      update_member(@owner, @operator, **attributes)
      assert_response :unprocessable_entity, attributes.inspect
    end
    invite(@owner, email: "array-role@example.com", role: [ "admin" ])
    assert_response :unprocessable_entity
    assert_equal %w[operator active], membership_of(@operator).values_at(:role, :status)
  end

  test "default membership in an existing organization never grants owner" do
    joiner = User.create!(email: "joiner@example.com", full_name: "Joiner", password: "StrongPass123!", organization_id: @beta.id, role: :admin, status: :active)

    joiner.ensure_default_organization_membership!

    assert_equal "admin", joiner.role_in(@beta)
  end

  test "audit shows actorless worker events of the own organization and only those" do
    own_job = jobs(:pending_job)
    other_job = jobs(:external_failed_job)
    records = lambda do |job|
      [
        job,
        job.upload,
        job.processing_attempts.first || job.processing_attempts.create!(attempt_number: 1, operation: "worker.process_upload", trace_id: job.trace_id),
        QuarantineRecord.create!(job: job, row_number: 7, code: "scope", message: "Escopo.", severity: :warning, trace_id: job.trace_id, payload: {})
      ]
    end
    own = records.call(own_job).map { |record| worker_event(record).id }
    foreign = records.call(other_job).map { |record| worker_event(record).id }
    unscoped = worker_event(@beta).id

    alpha_ids = audit_ids(@owner)
    assert_empty own - alpha_ids
    assert_empty alpha_ids & (foreign + [ unscoped ])

    beta_ids = audit_ids(create_member(email: "beta-audit@example.com", role: :owner, organization: @beta))
    assert_empty foreign - beta_ids
    assert_empty beta_ids & (own + [ unscoped ])
  end

  test "event log export of an owner or admin carries only events of the own organization" do
    [ jobs(:pending_job), jobs(:external_failed_job) ].each do |job|
      job.analytics_job_snapshot.update!(job_created_at: 1.hour.ago)
      worker_event(job)
    end

    [ @owner, @admin ].each do |actor|
      post "/api/v1/analytics/dashboard/exports",
           params: { export: { kind: "event_log", format: "json", preset: "last_24h" } },
           headers: auth_header(actor).merge("Idempotency-Key" => "roles-export-#{actor.id}"),
           as: :json

      assert_response :created
      job_ids = JSON.parse(parsed_json.dig("data", "content")).map { |row| row["job_id"] }
      assert_includes job_ids, jobs(:pending_job).id
      refute_includes job_ids, jobs(:external_failed_job).id
    end
  end

  test "job policy denies every read of another organization to owner and admin" do
    [ @owner, @admin ].each do |actor|
      own = JobPolicy.new(actor, jobs(:pending_job), organization: @alpha)
      foreign = JobPolicy.new(actor, jobs(:external_failed_job), organization: @alpha)

      %i[show? read_job_artifacts? download_job_artifact? retry_job?].each do |rule|
        assert own.public_send(rule), "own #{rule}"
        assert_not foreign.public_send(rule), "foreign #{rule}"
      end
    end
  end

  private

  def create_member(email:, role:, organization: @alpha)
    user = User.create!(
      email: email,
      full_name: "Role Member",
      password: "StrongPass123!",
      organization_id: organization.id,
      role: OrganizationMembership.legacy_user_role(role),
      status: :active
    )
    OrganizationMembership.create!(user: user, organization: organization, role: role, status: :active, joined_at: Time.current)
    user
  end

  def create_dataset_artifact
    job = jobs(:pending_job)
    JobArtifact.create!(
      job: job,
      artifact_type: :processed_dataset,
      status: :available,
      storage_key: "artifacts/#{job.id}/roles.csv",
      filename: "roles.csv",
      content_type: "text/csv",
      byte_size: 256,
      checksum_sha256: "f" * 64,
      trace_id: job.trace_id,
      request_id: job.request_id
    )
  end

  def worker_event(auditable)
    AuditEvent.create!(
      actor: nil,
      auditable: auditable,
      action: "worker.scope.checked",
      metadata: {},
      occurred_at: Time.current,
      request_id: "req_scope",
      trace_id: "trace_scope"
    )
  end

  def audit_ids(actor)
    get "/api/v1/audit", params: { preset: "last_24h", per_page: 100 }, headers: auth_header(actor)
    assert_response :ok
    ids = parsed_json.fetch("data").map { |entry| entry.fetch("id") }
    assert_equal ids.size, parsed_json.dig("meta", "pagination", "total_count")
    ids
  end

  def membership_of(user, organization = @alpha)
    OrganizationMembership.find_by!(user: user, organization: organization)
  end

  def update_member(actor, target, **attributes)
    patch "/api/v1/organization/members/#{membership_of(target).id}",
          params: { membership: attributes },
          headers: auth_header(actor),
          as: :json
  end

  def remove_member(actor, target)
    delete "/api/v1/organization/members/#{membership_of(target).id}", headers: auth_header(actor), as: :json
  end

  def invite(actor, email:, role:)
    post "/api/v1/organization/invites", params: { invite: { email: email, role: role } }, headers: auth_header(actor), as: :json
  end

  # The response never carries the token, so the test issues another one for the invite just created.
  def invite_token
    OrganizationInvite.find(parsed_json.dig("data", "id")).rotate_token!
  end

  def accept(token, password: "StrongPass123!")
    post "/api/v1/organization/invites/#{token}/accept",
         params: { acceptance: { full_name: "Invited", password: password, password_confirmation: password } },
         as: :json
  end

  def register(email)
    post "/api/v1/auth/register",
         params: { registration: { full_name: "Registered", email: email, password: "StrongPass123!", password_confirmation: "StrongPass123!" } },
         as: :json
    assert_response :created
    User.find_by!(email: email)
  end

  def parsed_json
    JSON.parse(response.body)
  end

  def auth_header(user)
    @tokens ||= {}
    @tokens[user.id] ||= Auth::IssueSessionService.call(user: user, request_id: "req_roles", trace_id: "trace_roles").token
    { "Authorization" => "Bearer #{@tokens[user.id]}" }
  end
end
