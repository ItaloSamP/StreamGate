require "test_helper"
require "net/http"

class Auth05TenantScopeTest < ActionDispatch::IntegrationTest
  EXEMPT_ROUTES = [
    # Public unauthenticated authentication routes
    [ "POST", "/api/v1/auth/register" ],
    [ "POST", "/api/v1/auth/login" ],
    [ "GET", "/api/v1/auth/oidc/google/start" ],
    [ "GET", "/api/v1/auth/oidc/google/callback" ],
    [ "POST", "/api/v1/auth/password/reset/request" ],
    [ "POST", "/api/v1/auth/password/reset/confirm" ],
    # Public invite acceptance scoped by single-use invite token
    [ "POST", "/api/v1/organization/invites/:token/accept" ],
    # Internal worker-token routes authenticated via X-Worker-Token
    [ "POST", "/api/v1/internal/connectors/leases/:id/claim" ],
    [ "POST", "/api/v1/internal/connectors/google-drive/oauth-connections/:id/access-token" ],
    # Strictly self-scoped user routes (bound exclusively to current_actor / current_session)
    [ "GET", "/api/v1/auth/me" ],
    [ "POST", "/api/v1/auth/logout" ],
    [ "POST", "/api/v1/auth/session/refresh" ],
    [ "POST", "/api/v1/auth/mfa/setup" ],
    [ "POST", "/api/v1/auth/mfa/verify" ],
    [ "POST", "/api/v1/auth/mfa/recovery-codes/regenerate" ],
    [ "GET", "/api/v1/notifications" ],
    [ "PATCH", "/api/v1/notifications/mark-all-read" ],
    [ "PATCH", "/api/v1/notifications/bulk-archive" ],
    [ "PATCH", "/api/v1/notifications/:id/read" ],
    [ "PATCH", "/api/v1/notifications/:id/archive" ],
    [ "PATCH", "/api/v1/notifications/:id/unarchive" ],
    [ "DELETE", "/api/v1/notifications/:id" ],
    [ "GET", "/api/v1/notification-settings" ],
    [ "PATCH", "/api/v1/notification-settings" ],
    [ "POST", "/api/v1/notification-settings/webhook/test" ]
  ].freeze

  setup do
    @alpha = organizations(:alpha)
    @beta = organizations(:beta)

    @alpha_owner = create_member(email: "owner-alpha@example.com", organization: @alpha, membership_role: :owner, user_role: :admin)
    @alpha_admin = users(:admin)
    @alpha_admin_peer = create_member(email: "admin-peer-alpha@example.com", organization: @alpha, membership_role: :admin, user_role: :admin)
    @alpha_reviewer = create_member(email: "reviewer-alpha@example.com", organization: @alpha, membership_role: :reviewer, user_role: :operator)
    @alpha_operator = users(:operator)

    @beta_owner = create_member(email: "owner-beta@example.com", organization: @beta, membership_role: :owner, user_role: :admin)
    @beta_admin = create_member(email: "admin-beta@example.com", organization: @beta, membership_role: :admin, user_role: :admin)

    @alpha_failed_job = create_job(user: @alpha_operator, status: :failed, filename: "alpha-failed.csv")
    @beta_failed_job = jobs(:external_failed_job)

    @alpha_artifact = create_artifact(job: jobs(:pending_job), filename: "alpha-report.json")
    @alpha_peer_artifact = create_artifact(job: jobs(:peer_completed_job), filename: "alpha-peer-report.json")
    @beta_artifact = create_artifact(job: @beta_failed_job, filename: "beta-secret-report.json")

    @alpha_quarantine = quarantine_records(:warning_record)
    @beta_quarantine = QuarantineRecord.create!(
      job: @beta_failed_job,
      row_number: 2,
      code: "beta_error",
      message: "Erro exclusivo da organizacao beta.",
      severity: :error,
      trace_id: @beta_failed_job.trace_id,
      payload: {}
    )
  end

  test "GET /api/v1/jobs scopes results and counts to the actor organization for all roles" do
    all_alpha_roles.each do |actor|
      token = login_as(actor.email)

      get "/api/v1/jobs",
          params: { organization_id: @beta.id, search: "external-orders.csv", per_page: 100 },
          headers: auth_header(token)

      assert_response :ok, "expected 200 for #{actor.email}"
      assert_equal 0, parsed_json.dig("meta", "pagination", "total_count"), "search leaked beta job for #{actor.email}"
      assert_empty parsed_json.fetch("data")

      get "/api/v1/jobs",
          params: { organization_id: @beta.id, per_page: 100 },
          headers: auth_header(token)

      assert_response :ok
      ids = parsed_json.fetch("data").map { |entry| entry.fetch("id") }
      assert_includes ids, jobs(:pending_job).id
      assert_includes ids, @alpha_failed_job.id
      refute_includes ids, @beta_failed_job.id
      assert_equal ids.size, parsed_json.dig("meta", "pagination", "total_count")
    end
  end

  test "POST /api/v1/jobs/:job_id/retry returns identical 404 cross-org and enforces role matrix in own org" do
    all_alpha_roles.each_with_index do |actor, idx|
      token = login_as(actor.email)
      missing_response = perform_retry(token, "job_does_not_exist", key: "retry-missing-#{idx}")

      assert_no_difference [ "ProcessingAttempt.count", "AuditEvent.count", "IntegrationOutboxEvent.count", "Notification.count" ] do
        cross_org_response = perform_retry(token, @beta_failed_job.id, key: "retry-cross-#{idx}")
        assert_equal 404, cross_org_response[:status], "expected 404 cross-org for #{actor.email}"
        assert_equal missing_response[:status], cross_org_response[:status]
        assert_equal missing_response[:error], cross_org_response[:error]
        refute_includes cross_org_response[:error]["keys"], "details"
      end
    end

    all_alpha_roles.each_with_index do |actor, idx|
      token = login_as(actor.email)
      # An accepted retry takes the file out of "failed"; each role starts from a failed one.
      @alpha_failed_job.reload.update!(status: "failed")
      res = perform_retry(token, @alpha_failed_job.id, key: "retry-own-allow-#{idx}")
      assert_equal 202, res[:status], "expected 202 in own org for #{actor.email}"
    end

    # Service-level defense-in-depth
    direct = Jobs::RetryService.call(job: @beta_failed_job, actor: @alpha_owner, reason: "Direct cross-org.")
    assert_equal :access_denied, direct.reason
  end

  test "GET /api/v1/jobs/:job_id/artifacts returns identical 404 cross-org without leaking metadata for all roles" do
    all_alpha_roles.each do |actor|
      token = login_as(actor.email)

      get "/api/v1/jobs/job_does_not_exist/artifacts", headers: auth_header(token)
      missing_status = response.status
      missing_error = comparable_error(parsed_json)

      get "/api/v1/jobs/#{@beta_failed_job.id}/artifacts", headers: auth_header(token)
      assert_equal 404, response.status, "expected 404 cross-org for #{actor.email}"
      assert_equal missing_status, response.status
      assert_equal missing_error, comparable_error(parsed_json)
      refute_includes comparable_error(parsed_json)["keys"], "details"
      refute_includes response.body, @beta_artifact.filename
      refute_includes response.body, @beta_artifact.artifact_type
      refute_includes response.body, @beta_artifact.id

      get "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts", headers: auth_header(token)
      assert_response :ok, "expected 200 in own org for #{actor.email}"
      assert_includes parsed_json.fetch("data").map { |entry| entry.fetch("id") }, @alpha_artifact.id
    end
  end

  test "POST /api/v1/jobs/:job_id/artifacts/:artifact_id/download-url enforces cross-org 404 and dados_reais across all roles" do
    processed_artifact = create_artifact(
      job: jobs(:pending_job),
      filename: "alpha-dataset.csv",
      artifact_type: :processed_dataset,
      content_type: "text/csv"
    )
    restricted_job = create_job(
      user: @alpha_operator,
      status: :completed,
      filename: "alpha-restricted.csv",
      sensitivity_level: :restricted
    )
    restricted_quality_artifact = create_artifact(
      job: restricted_job,
      filename: "alpha-restricted-report.json",
      artifact_type: :quality_report
    )

    all_alpha_roles.each do |actor|
      token = login_as(actor.email)

      post "/api/v1/jobs/job_does_not_exist/artifacts/artifact_does_not_exist/download-url",
           headers: auth_header(token),
           as: :json
      missing_status = response.status
      missing_error = comparable_error(parsed_json)

      assert_no_difference "AuditEvent.count" do
        post "/api/v1/jobs/#{@beta_failed_job.id}/artifacts/#{@beta_artifact.id}/download-url",
             headers: auth_header(token),
             as: :json
      end
      assert_equal 404, response.status, "expected 404 cross-org for #{actor.email}"
      assert_equal missing_status, response.status
      assert_equal missing_error, comparable_error(parsed_json)
      refute_includes comparable_error(parsed_json)["keys"], "details"
      assert_nil parsed_json.dig("data", "download_url")

      assert_no_difference "AuditEvent.count" do
        post "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts/#{@alpha_peer_artifact.id}/download-url",
             headers: auth_header(token),
             as: :json
      end
      assert_equal 404, response.status, "expected 404 mismatched job for #{actor.email}"
      assert_equal missing_status, response.status
      assert_equal missing_error, comparable_error(parsed_json)
      assert_nil parsed_json.dig("data", "download_url")

      # Non-restricted quality_report remains downloadable by all own-org members
      assert_difference "AuditEvent.where(action: 'artifact.download_url_created').count", 1 do
        post "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts/#{@alpha_artifact.id}/download-url",
             headers: auth_header(token),
             as: :json
      end
      assert_response :ok, "expected 200 on non-restricted quality_report for #{actor.email}"
      assert parsed_json.dig("data", "download_url").present?
    end

    # Real-data artifacts (processed_dataset and any artifact of a restricted upload):
    # denied with 403 for admin/reviewer/operator without dados_reais, allowed with 200 for owner.
    [ @alpha_admin, @alpha_reviewer, @alpha_operator ].each do |actor|
      token = login_as(actor.email)

      [ [ jobs(:pending_job), processed_artifact ], [ restricted_job, restricted_quality_artifact ] ].each do |job, artifact|
        assert_no_difference "AuditEvent.count" do
          post "/api/v1/jobs/#{job.id}/artifacts/#{artifact.id}/download-url",
               headers: auth_header(token),
               as: :json
        end
        assert_response :forbidden, "expected 403 on real_data artifact #{artifact.artifact_type} for #{actor.email}"
        assert_equal "access_denied", parsed_json.dig("error", "code")
        assert_nil parsed_json.dig("data", "download_url")
      end
    end

    owner_token = login_as(@alpha_owner.email)
    [ [ jobs(:pending_job), processed_artifact ], [ restricted_job, restricted_quality_artifact ] ].each do |job, artifact|
      assert_difference "AuditEvent.where(action: 'artifact.download_url_created').count", 1 do
        post "/api/v1/jobs/#{job.id}/artifacts/#{artifact.id}/download-url",
             headers: auth_header(owner_token),
             as: :json
      end
      assert_response :ok, "expected 200 on real_data artifact #{artifact.artifact_type} for owner"
      assert parsed_json.dig("data", "download_url").present?
    end

    # Service-level defense-in-depth
    admin_direct = Artifacts::DownloadUrlService.call(artifact: processed_artifact, actor: @alpha_admin, organization: @alpha)
    assert_not admin_direct.success?
    assert_equal :access_denied, admin_direct.reason

    cross_direct = Artifacts::DownloadUrlService.call(artifact: @beta_artifact, actor: @alpha_owner, organization: @alpha)
    assert_not cross_direct.success?
    assert_equal :access_denied, cross_direct.reason
  end

  test "GET /api/v1/quarantine and POST /api/v1/quarantine/:id/resolve enforce organization isolation and role matrix for all roles" do
    all_alpha_roles.each_with_index do |actor, idx|
      token = login_as(actor.email)

      get "/api/v1/quarantine",
          params: { preset: "last_30d", job_id: @beta_failed_job.id },
          headers: auth_header(token)
      assert_response :ok, "expected 200 on quarantine index for #{actor.email}"
      assert_empty parsed_json.fetch("data")
      assert_equal 0, parsed_json.dig("meta", "pagination", "total_count")

      post "/api/v1/quarantine/quarantine_does_not_exist/resolve",
           params: { operation: { reason: "Revisao inexistente." } },
           headers: auth_header(token).merge("Idempotency-Key" => "q-missing-#{idx}"),
           as: :json
      missing_status = response.status
      missing_error = comparable_error(parsed_json)

      assert_no_difference "AuditEvent.count" do
        post "/api/v1/quarantine/#{@beta_quarantine.id}/resolve",
             params: { operation: { reason: "Tentativa cross-org." } },
             headers: auth_header(token).merge("Idempotency-Key" => "q-cross-#{idx}"),
             as: :json
      end
      assert_equal 404, response.status, "expected 404 cross-org resolve for #{actor.email}"
      assert_equal missing_status, response.status
      assert_equal missing_error, comparable_error(parsed_json)
      refute_includes comparable_error(parsed_json)["keys"], "details"
      assert_equal "open", @beta_quarantine.reload.resolution_status
    end

    [ @alpha_reviewer, @alpha_operator ].each_with_index do |actor, idx|
      token = login_as(actor.email)
      assert_no_difference "AuditEvent.count" do
        post "/api/v1/quarantine/#{@alpha_quarantine.id}/resolve",
             params: { operation: { reason: "Sem permissao na propria org." } },
             headers: auth_header(token).merge("Idempotency-Key" => "q-own-deny-#{idx}"),
             as: :json
      end
      assert_response :forbidden, "expected 403 on own-org resolve for #{actor.email}"
    end

    [ @alpha_owner, @alpha_admin ].each_with_index do |actor, idx|
      record = QuarantineRecord.create!(
        job: jobs(:pending_job),
        row_number: 10 + idx,
        code: "alpha_open_#{idx}",
        message: "Registro aberto da organizacao alpha.",
        severity: :warning,
        trace_id: jobs(:pending_job).trace_id,
        payload: {}
      )
      token = login_as(actor.email)
      post "/api/v1/quarantine/#{record.id}/resolve",
           params: { operation: { reason: "Resolvido por #{actor.email}." } },
           headers: auth_header(token).merge("Idempotency-Key" => "q-own-allow-#{idx}"),
           as: :json
      assert_response :ok, "expected 200 on own-org resolve for #{actor.email}"
      assert_equal "resolved", record.reload.resolution_status
    end

    # Service-level defense-in-depth on Quarantine::ResolveService
    direct_denied = Quarantine::ResolveService.call(record: @beta_quarantine, actor: @alpha_admin, reason: "Direct cross-org.")
    assert_not direct_denied.success?
    assert_equal :access_denied, direct_denied.reason
  end

  test "GET /api/v1/quarantine/dlq shows only own org messages, scopes queue_depth, hides unidentified ones, and blocks reviewer/operator" do
    sample = Messaging::DlqInspector::Result.new(
      queue_depth: 3,
      messages: [
        {
          payload: { "event_id" => "evt_alpha", "event_name" => "upload.received.v1", "job_id" => jobs(:pending_job).id, "upload_id" => uploads(:registered_upload).id, "trace_id" => "trace_a" },
          exchange: "streamgate.events",
          routing_key: "upload.received.v1.dlq",
          redelivered: true,
          retry_count: 3,
          dead_letter_reason: "max_retries_exceeded",
          headers: {}
        },
        {
          payload: { "event_id" => "evt_beta", "event_name" => "upload.received.v1", "job_id" => @beta_failed_job.id, "upload_id" => uploads(:external_upload).id, "trace_id" => "trace_b" },
          exchange: "streamgate.events",
          routing_key: "upload.received.v1.dlq",
          redelivered: true,
          retry_count: 3,
          dead_letter_reason: "max_retries_exceeded",
          headers: {}
        },
        {
          payload: { "event_id" => "evt_unknown", "event_name" => "upload.received.v1", "job_id" => "job_unknown_org", "trace_id" => "trace_u" },
          exchange: "streamgate.events",
          routing_key: "upload.received.v1.dlq",
          redelivered: true,
          retry_count: 3,
          dead_letter_reason: "max_retries_exceeded",
          headers: {}
        }
      ]
    )

    [ @alpha_owner, @alpha_admin ].each do |actor|
      token = login_as(actor.email)
      with_singleton_stub(Messaging::DlqInspector, :call, sample) do
        get "/api/v1/quarantine/dlq", headers: auth_header(token)
      end

      assert_response :ok
      event_ids = parsed_json.fetch("data").map { |msg| msg.dig("payload", "event_id") }
      assert_equal [ "evt_alpha" ], event_ids
      assert_equal 1, parsed_json.dig("meta", "pagination", "total_count")
      assert_equal 1, parsed_json.dig("meta", "queue", "queue_depth")
    end

    [ @alpha_reviewer, @alpha_operator ].each do |actor|
      token = login_as(actor.email)
      get "/api/v1/quarantine/dlq", headers: auth_header(token)
      assert_response :forbidden
    end
  end

  test "POST /api/v1/quarantine/dlq/:message_id/replay-requests enforces org isolation, role matrix, and sanitizes payload organization_id" do
    own = replay_payload_for(job_id: jobs(:pending_job).id, upload_id: uploads(:registered_upload).id, org_id: @beta.id)
    foreign = replay_payload_for(job_id: @beta_failed_job.id, upload_id: uploads(:external_upload).id, org_id: @alpha.id)
    orphan = replay_payload_for(job_id: "job_does_not_exist", upload_id: "upload_missing", org_id: @alpha.id)

    [ @alpha_owner, @alpha_admin ].each_with_index do |actor, idx|
      token = login_as(actor.email)
      missing_error = nil

      # The body claims an own job every time; only the message in the queue counts
      { "msg-missing" => 0, foreign[:event_id] => 1, orphan[:event_id] => 2 }.each do |message_id, step|
        assert_no_difference [ "DlqReplayRequest.count", "AuditEvent.count" ] do
          request_replay(token, message_id, key: "replay-404-#{idx}-#{step}", queue: [ own, foreign, orphan ], body: own)
        end
        assert_equal 404, response.status, "expected 404 for #{message_id} and #{actor.email}"
        missing_error ||= comparable_error(parsed_json)
        assert_equal missing_error, comparable_error(parsed_json)
        refute_includes comparable_error(parsed_json)["keys"], "details"
      end

      # The body cannot redirect the replay, and the organization comes from the job in the database
      request_replay(token, own[:event_id], key: "replay-own-#{idx}", queue: [ foreign, own ], body: foreign)
      assert_response :created, "expected 201 for #{actor.email}"
      created = DlqReplayRequest.find(parsed_json.dig("data", "id"))
      assert_equal [ @alpha.id, jobs(:pending_job).id, own[:event_id] ], created.payload.values_at("organization_id", "job_id", "event_id")
    end

    [ @alpha_reviewer, @alpha_operator ].each_with_index do |actor, idx|
      assert_no_difference [ "DlqReplayRequest.count", "AuditEvent.count" ] do
        request_replay(login_as(actor.email), own[:event_id], key: "replay-deny-#{idx}", queue: [ own ], body: own)
      end
      assert_response :forbidden, "expected 403 for #{actor.email}"
    end
  end

  test "replay request answers 503 and stores nothing when the queue cannot be read" do
    unreachable = ->(*) { raise Errno::ECONNREFUSED }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start, &unreachable)

    assert_no_difference [ "DlqReplayRequest.count", "OperationalActionIdempotencyKey.count" ] do
      post "/api/v1/quarantine/dlq/msg-any/replay-requests",
           params: { operation: { reason: "Fila fora do ar." } },
           headers: auth_header(login_as(@alpha_owner.email)).merge("Idempotency-Key" => "replay-unavailable"),
           as: :json
    end
    assert_response :service_unavailable
    assert_equal "dependency_unavailable", parsed_json.dig("error", "code")
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  test "POST /api/v1/dlq-replay-requests/:id/approve enforces org scoping and role rules" do
    replay = create_replay_request(requested_by: @alpha_admin, job: jobs(:pending_job))

    [ @beta_owner, @beta_admin ].each_with_index do |actor, idx|
      token = login_as(actor.email)

      post "/api/v1/dlq-replay-requests/dlqreplay_missing/approve",
           params: { operation: { reason: "Inexistente." } },
           headers: auth_header(token).merge("Idempotency-Key" => "approve-missing-#{idx}"),
           as: :json
      missing_status = response.status
      missing_error = comparable_error(parsed_json)

      post "/api/v1/dlq-replay-requests/#{replay.id}/approve",
           params: { operation: { reason: "Cross-org." } },
           headers: auth_header(token).merge("Idempotency-Key" => "approve-cross-#{idx}"),
           as: :json
      assert_equal 404, response.status
      assert_equal missing_status, response.status
      assert_equal missing_error, comparable_error(parsed_json)
      refute_includes comparable_error(parsed_json)["keys"], "details"
    end

    [ @alpha_reviewer, @alpha_operator, @alpha_admin ].each_with_index do |actor, idx|
      token = login_as(actor.email)
      post "/api/v1/dlq-replay-requests/#{replay.id}/approve",
           params: { operation: { reason: "Nao permitido." } },
           headers: auth_header(token).merge("Idempotency-Key" => "approve-deny-#{idx}"),
           as: :json
      assert_response :forbidden, "expected 403 for #{actor.email}"
    end

    owner_token = login_as(@alpha_owner.email)
    post "/api/v1/dlq-replay-requests/#{replay.id}/approve",
         params: { operation: { reason: "Aprovado pelo owner da organizacao." } },
         headers: auth_header(owner_token).merge("Idempotency-Key" => "approve-ok-1"),
         as: :json
    assert_response :ok
    assert_equal "approved", parsed_json.dig("data", "status")
  end

  test "POST /api/v1/dlq-replay-requests/:id/execute returns 404 cross-org and re-checks requester and approver memberships and user status" do
    # Cross-org 404
    replay_cross = create_approved_replay(requested_by: @alpha_admin, approved_by: @alpha_owner, job: jobs(:pending_job))
    beta_token = login_as(@beta_admin.email)

    post "/api/v1/dlq-replay-requests/dlqreplay_missing/execute",
         params: { operation: { reason: "Inexistente." } },
         headers: auth_header(beta_token).merge("Idempotency-Key" => "exec-missing-1"),
         as: :json
    missing_status = response.status
    missing_error = comparable_error(parsed_json)

    assert_no_difference "IntegrationOutboxEvent.count" do
      post "/api/v1/dlq-replay-requests/#{replay_cross.id}/execute",
           params: { operation: { reason: "Cross-org." } },
           headers: auth_header(beta_token).merge("Idempotency-Key" => "exec-cross-1"),
           as: :json
    end
    assert_equal 404, response.status
    assert_equal missing_status, response.status
    assert_equal missing_error, comparable_error(parsed_json)
    refute_includes comparable_error(parsed_json)["keys"], "details"

    # Requester suspended / demoted / removed / globally suspended user
    [ :suspend, :demote, :destroy, :suspend_user ].each_with_index do |mutation, idx|
      requester = create_member(email: "req-mut-#{idx}@example.com", organization: @alpha, membership_role: :admin, user_role: :admin)
      replay = create_approved_replay(requested_by: requester, approved_by: @alpha_owner, job: jobs(:pending_job))
      mutate_participant!(requester, @alpha, mutation)

      executor_token = login_as(@alpha_admin_peer.email)
      assert_no_difference "IntegrationOutboxEvent.count" do
        post "/api/v1/dlq-replay-requests/#{replay.id}/execute",
             params: { operation: { reason: "Requester perdeu vinculo." } },
             headers: auth_header(executor_token).merge("Idempotency-Key" => "exec-req-mut-#{idx}"),
             as: :json
      end
      assert_response :forbidden, "expected 403 when requester #{mutation}"
    end

    # Approver suspended / demoted / removed / globally suspended user
    [ :suspend, :demote, :destroy, :suspend_user ].each_with_index do |mutation, idx|
      approver = create_member(email: "app-mut-#{idx}@example.com", organization: @alpha, membership_role: :admin, user_role: :admin)
      replay = create_approved_replay(requested_by: @alpha_admin, approved_by: approver, job: jobs(:pending_job))
      mutate_participant!(approver, @alpha, mutation)

      executor_token = login_as(@alpha_admin_peer.email)
      assert_no_difference "IntegrationOutboxEvent.count" do
        post "/api/v1/dlq-replay-requests/#{replay.id}/execute",
             params: { operation: { reason: "Approver perdeu vinculo." } },
             headers: auth_header(executor_token).merge("Idempotency-Key" => "exec-app-mut-#{idx}"),
             as: :json
      end
      assert_response :forbidden, "expected 403 when approver #{mutation}"
    end
  end

  test "suspended or removed membership and suspended organization lose access immediately on all guarded routes" do
    replay_to_approve = create_replay_request(requested_by: @alpha_admin_peer, job: jobs(:pending_job))
    replay_to_execute = create_approved_replay(requested_by: @alpha_admin_peer, approved_by: @alpha_owner, job: jobs(:pending_job))

    [ :suspend, :destroy ].each_with_index do |mutation, idx|
      user = create_member(email: "revoked-#{mutation}-#{idx}@example.com", organization: @alpha, membership_role: :admin, user_role: :admin)
      token = login_as(user.email)

      mutate_participant!(user, @alpha, mutation)

      requests = [
        -> { get "/api/v1/jobs", headers: auth_header(token) },
        -> { post "/api/v1/jobs/#{@alpha_failed_job.id}/retry", params: { operation: { reason: "Revogado." } }, headers: auth_header(token).merge("Idempotency-Key" => "rev-retry-#{idx}"), as: :json },
        -> { get "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts", headers: auth_header(token) },
        -> { post "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts/#{@alpha_artifact.id}/download-url", headers: auth_header(token), as: :json },
        -> { get "/api/v1/quarantine", headers: auth_header(token) },
        -> { post "/api/v1/quarantine/#{@alpha_quarantine.id}/resolve", params: { operation: { reason: "Revogado." } }, headers: auth_header(token).merge("Idempotency-Key" => "rev-q-#{idx}"), as: :json },
        -> { get "/api/v1/quarantine/dlq", headers: auth_header(token) },
        -> { post "/api/v1/quarantine/dlq/msg-rev-#{idx}/replay-requests", params: { operation: { reason: "Revogado.", payload: replay_payload_for(job_id: jobs(:pending_job).id, upload_id: uploads(:registered_upload).id, org_id: @alpha.id) } }, headers: auth_header(token).merge("Idempotency-Key" => "rev-rr-#{idx}"), as: :json },
        -> { post "/api/v1/dlq-replay-requests/#{replay_to_approve.id}/approve", params: { operation: { reason: "Revogado." } }, headers: auth_header(token).merge("Idempotency-Key" => "rev-app-#{idx}"), as: :json },
        -> { post "/api/v1/dlq-replay-requests/#{replay_to_execute.id}/execute", params: { operation: { reason: "Revogado." } }, headers: auth_header(token).merge("Idempotency-Key" => "rev-exec-#{idx}"), as: :json }
      ]

      requests.each_with_index do |req, req_idx|
        req.call
        assert_response :forbidden, "expected 403 for #{mutation} on request ##{req_idx}"
      end

      if mutation == :destroy
        assert_not OrganizationMembership.exists?(user_id: user.id, organization_id: @alpha.id), "removed membership must not be recreated"
      end
    end

    # Suspended organization denies active session immediately
    suspended_org = Organization.create!(name: "Suspended Org", slug: "suspended-org-test", status: :active)
    suspended_org_admin = create_member(email: "admin-susp-org@example.com", organization: suspended_org, membership_role: :admin, user_role: :admin)
    token = login_as(suspended_org_admin.email)
    suspended_org.update!(status: :suspended)

    get "/api/v1/jobs", headers: auth_header(token)
    assert_response :forbidden
    assert_equal "access_denied", parsed_json.dig("error", "code")
  end

  test "user with memberships in two organizations uses only the role of each organization" do
    dual_user = create_member(email: "dual-org@example.com", organization: @alpha, membership_role: :admin, user_role: :admin)
    OrganizationMembership.create!(
      user: dual_user,
      organization: @beta,
      role: :operator,
      status: :active,
      joined_at: Time.current
    )

    token = login_as(dual_user.email)

    # Active in alpha: admin in alpha, 404 in beta
    empty_dlq = Messaging::DlqInspector::Result.new(queue_depth: 0, messages: [])
    with_singleton_stub(Messaging::DlqInspector, :call, empty_dlq) do
      get "/api/v1/quarantine/dlq", headers: auth_header(token)
    end
    assert_response :ok

    post "/api/v1/jobs/#{@beta_failed_job.id}/retry",
         params: { operation: { reason: "Dual user tentando beta estando em alpha." } },
         headers: auth_header(token).merge("Idempotency-Key" => "dual-beta-from-alpha"),
         as: :json
    assert_response :not_found

    # Active in beta: operator in beta, 404 in alpha
    dual_user.update!(organization_id: @beta.id)

    get "/api/v1/jobs", headers: auth_header(token)
    assert_response :ok
    beta_job_ids = parsed_json.fetch("data").map { |j| j.fetch("id") }
    assert_includes beta_job_ids, @beta_failed_job.id
    refute_includes beta_job_ids, jobs(:pending_job).id

    get "/api/v1/quarantine/dlq", headers: auth_header(token)
    assert_response :forbidden

    post "/api/v1/quarantine/#{@beta_quarantine.id}/resolve",
         params: { operation: { reason: "Dual user eh operator em beta." } },
         headers: auth_header(token).merge("Idempotency-Key" => "dual-resolve-beta"),
         as: :json
    assert_response :forbidden

    post "/api/v1/jobs/#{@alpha_failed_job.id}/retry",
         params: { operation: { reason: "Dual user tentando alpha estando em beta." } },
         headers: auth_header(token).merge("Idempotency-Key" => "dual-alpha-from-beta"),
         as: :json
    assert_response :not_found
  end

  test "organization member updates and invites map owner and reviewer roles without triggering User::ROLES 422" do
    admin_token = login_as(@alpha_admin.email)
    owner_token = login_as(@alpha_owner.email)
    member_user = create_member(email: "role-sync-member@example.com", organization: @alpha, membership_role: :operator, user_role: :operator)
    membership = OrganizationMembership.find_by!(user: member_user, organization: @alpha)

    patch "/api/v1/organization/members/#{membership.id}",
          params: { membership: { role: "reviewer" } },
          headers: auth_header(admin_token),
          as: :json
    assert_response :ok
    assert_equal "reviewer", parsed_json.dig("data", "role")
    assert_equal "reviewer", membership.reload.role
    assert_equal "operator", member_user.reload.role

    patch "/api/v1/organization/members/#{membership.id}",
          params: { membership: { role: "owner" } },
          headers: auth_header(admin_token),
          as: :json
    assert_response :forbidden
    assert_equal "reviewer", membership.reload.role

    patch "/api/v1/organization/members/#{membership.id}",
          params: { membership: { role: "owner" } },
          headers: auth_header(owner_token),
          as: :json
    assert_response :ok
    assert_equal "owner", parsed_json.dig("data", "role")
    assert_equal "owner", membership.reload.role
    assert_equal "admin", member_user.reload.role

    post "/api/v1/organization/invites",
         params: { invite: { email: "invited-reviewer@example.com", role: "reviewer" } },
         headers: auth_header(admin_token),
         as: :json
    assert_response :created
    invite_token = OrganizationInvite.find(parsed_json.dig("data", "id")).rotate_token!

    post "/api/v1/organization/invites/#{invite_token}/accept",
         params: {
           acceptance: {
             full_name: "Invited Reviewer",
             password: "StrongPass123!",
             password_confirmation: "StrongPass123!"
           }
         },
         as: :json
    assert_response :created
    assert_equal "reviewer", parsed_json.dig("data", "membership", "role")
    assert_equal "operator", User.find_by!(email: "invited-reviewer@example.com").role
  end

  test "ApplicationPolicy has no organization-less role shortcuts and subclasses do not define 0-arity ones" do
    forbidden_shortcuts = %i[admin? owner? reviewer? operator?]

    forbidden_shortcuts.each do |method_name|
      refute ApplicationPolicy.public_method_defined?(method_name), "ApplicationPolicy must not define public #{method_name}"
      refute ApplicationPolicy.protected_method_defined?(method_name), "ApplicationPolicy must not define protected #{method_name}"
      refute ApplicationPolicy.private_method_defined?(method_name), "ApplicationPolicy must not define private #{method_name}"
    end

    Rails.autoloaders.main.eager_load if defined?(Rails.autoloaders)
    ApplicationPolicy.descendants.each do |policy_class|
      defined_methods = policy_class.public_instance_methods(false) +
                        policy_class.protected_instance_methods(false) +
                        policy_class.private_instance_methods(false)

      (defined_methods & forbidden_shortcuts).each do |method_name|
        method = policy_class.instance_method(method_name)
        assert_operator method.arity, :!=, 0, "#{policy_class} must not define 0-arity #{method_name}"
      end
    end
  end

  test "route guard matrix covers EVERY /api/v1/* route outside EXEMPT_ROUTES with real cross-org admin isolation checks" do
    api_routes = Rails.application.routes.routes.filter_map do |route|
      path = route.path.spec.to_s.sub("(.:format)", "")
      next unless path.start_with?("/api/v1/")

      verb = route.verb.to_s.gsub(/[^A-Z]/, "")
      next if verb.blank?

      [ verb, path ]
    end.uniq.sort

    # Prepare cross-org (alpha) fixtures that beta_admin must NEVER read or mutate
    alpha_oidc = OidcProvider.create!(
      organization: @alpha,
      provider: "google_workspace",
      issuer: "https://accounts.google.com",
      client_id: "alpha-client-id",
      client_secret_ciphertext: "alpha-secret",
      hosted_domain: "alpha.example.com",
      scopes: OidcProvider::GOOGLE_SCOPES,
      status: "active"
    )
    alpha_membership = OrganizationMembership.find_by!(user: @alpha_operator, organization: @alpha)
    alpha_warning = OperationalWarning.create!(
      job: jobs(:pending_job),
      upload: uploads(:registered_upload),
      code: "alpha_only_warning",
      message: "Alerta exclusivo de alpha.",
      status: "open",
      severity: "warning",
      trace_id: jobs(:pending_job).trace_id
    )
    alpha_realtime_event = RealtimeEvent.create!(
      event_type: "job.completed",
      organization_id: @alpha.id,
      resource_type: "Job",
      resource_id: jobs(:pending_job).id,
      severity: "info",
      payload: { job_id: jobs(:pending_job).id },
      occurred_at: Time.current,
      expires_at: 1.day.from_now,
      trace_id: "trace_alpha_rte"
    )
    alpha_audit = AuditEvent.create!(
      actor: @alpha_admin,
      auditable: jobs(:pending_job),
      action: "alpha.secret.action",
      metadata: { job_id: jobs(:pending_job).id },
      occurred_at: Time.current,
      request_id: "req_alpha_audit",
      trace_id: "trace_alpha_audit"
    )
    null_actor_audit = AuditEvent.create!(
      actor: nil,
      auditable: jobs(:pending_job),
      action: "worker.null_actor.secret",
      metadata: { job_id: jobs(:pending_job).id },
      occurred_at: Time.current,
      request_id: "req_null_audit",
      trace_id: "trace_null_audit"
    )
    alpha_profile = ConnectorProfile.create!(
      organization_id: @alpha.id,
      name: "alpha-connector-guard",
      kind: "s3",
      settings: { region: "us-east-1", bucket: "alpha-bucket", endpoint: "https://s3.alpha.example.com" },
      created_by: @alpha_admin,
      trace_id: "trace_alpha_profile"
    )
    alpha_oauth_state, alpha_raw_state = OauthAuthorizationState.issue!(
      organization: @alpha,
      user: @alpha_admin,
      provider: "google_drive",
      scopes: OauthConnection::DRIVE_SCOPES
    )
    alpha_oauth_connection = OauthConnection.create!(
      organization: @alpha,
      user: @alpha_admin,
      provider: "google_drive",
      status: "active",
      scopes: OauthConnection::DRIVE_SCOPES,
      refresh_token_ciphertext: "alpha-refresh-secret",
      token_expires_at: 1.hour.from_now
    )
    alpha_approved_replay = create_approved_replay(requested_by: @alpha_admin, approved_by: @alpha_owner, job: jobs(:pending_job))
    alpha_pending_replay = create_replay_request(requested_by: @alpha_admin, job: jobs(:pending_job))

    beta_token = login_as(@beta_admin.email)
    alpha_original_name = @alpha.name
    alpha_original_retention = @alpha.retention_days

    guard_matrix = {
      [ "PATCH", "/api/v1/auth/oidc/config" ] => lambda {
        patch "/api/v1/auth/oidc/config",
              params: {
                oidc_provider: {
                  issuer: "https://accounts.google.com",
                  client_id: "beta-client-id",
                  client_credential: "beta-secret",
                  hosted_domain: "beta.example.com"
                }
              },
              headers: auth_header(login_as(@beta_owner.email)),
              as: :json
        assert_response :ok
        assert_equal "alpha-client-id", alpha_oidc.reload.client_id
      },
      [ "GET", "/api/v1/organization" ] => lambda {
        get "/api/v1/organization", headers: auth_header(beta_token)
        assert_response :ok
        assert_equal @beta.id, parsed_json.dig("data", "organization", "id")
        member_ids = parsed_json.dig("data", "members").map { |m| m.fetch("id") }
        refute_includes member_ids, alpha_membership.id
      },
      [ "PATCH", "/api/v1/organization" ] => lambda {
        patch "/api/v1/organization",
              params: { organization: { name: "Beta Updated Patch" } },
              headers: auth_header(beta_token),
              as: :json
        assert_response :ok
        assert_equal @beta.id, parsed_json.dig("data", "organization", "id")
        assert_equal alpha_original_name, @alpha.reload.name
      },
      [ "PUT", "/api/v1/organization" ] => lambda {
        put "/api/v1/organization",
            params: { organization: { retention_days: 45 } },
            headers: auth_header(beta_token),
            as: :json
        assert_response :ok
        assert_equal @beta.id, parsed_json.dig("data", "organization", "id")
        assert_equal alpha_original_retention, @alpha.reload.retention_days
      },
      [ "GET", "/api/v1/organization/members" ] => lambda {
        get "/api/v1/organization/members", headers: auth_header(beta_token)
        assert_response :ok
        member_ids = parsed_json.fetch("data").map { |m| m.fetch("id") }
        refute_includes member_ids, alpha_membership.id
      },
      [ "PATCH", "/api/v1/organization/members/:id" ] => lambda {
        patch "/api/v1/organization/members/#{alpha_membership.id}",
              params: { membership: { role: "admin" } },
              headers: auth_header(beta_token),
              as: :json
        assert_response :not_found
        assert_equal "operator", alpha_membership.reload.role
      },
      [ "DELETE", "/api/v1/organization/members/:id" ] => lambda {
        delete "/api/v1/organization/members/#{alpha_membership.id}",
               headers: auth_header(beta_token),
               as: :json
        assert_response :not_found
        assert_equal "active", alpha_membership.reload.status
      },
      [ "POST", "/api/v1/organization/invites" ] => lambda {
        post "/api/v1/organization/invites",
             params: { invite: { email: "guard-beta-invite@example.com", role: "operator", organization_id: @alpha.id } },
             headers: auth_header(beta_token),
             as: :json
        assert_response :created
        invite = OrganizationInvite.find(parsed_json.dig("data", "id"))
        assert_equal @beta.id, invite.organization_id
      },
      [ "POST", "/api/v1/uploads" ] => lambda {
        alpha_upload = uploads(:registered_upload)
        post "/api/v1/uploads",
             params: {
               upload: {
                 filename: alpha_upload.filename,
                 content_type: alpha_upload.content_type,
                 byte_size: alpha_upload.byte_size,
                 checksum_sha256: alpha_upload.checksum_sha256,
                 storage_key: alpha_upload.storage_key
               }
             },
             headers: auth_header(beta_token),
             as: :json
        assert_response :forbidden
        assert_equal "access_denied", parsed_json.dig("error", "code")
      },
      [ "GET", "/api/v1/uploads" ] => lambda {
        get "/api/v1/uploads", headers: auth_header(beta_token)
        assert_response :ok
        upload_ids = parsed_json.fetch("data").map { |u| u.fetch("id") }
        refute_includes upload_ids, uploads(:registered_upload).id
      },
      [ "POST", "/api/v1/uploads/signed-url" ] => lambda {
        post "/api/v1/uploads/signed-url",
             params: {
               upload: {
                 filename: "beta-guard.csv",
                 content_type: "text/csv",
                 byte_size: 128,
                 checksum_sha256: "a" * 64
               }
             },
             headers: auth_header(beta_token),
             as: :json
        assert_response :created
        assert_includes parsed_json.dig("data", "storage_key"), @beta_admin.id
      },
      [ "POST", "/api/v1/uploads/public-link" ] => lambda {
        post "/api/v1/uploads/public-link",
             params: {
               public_link: {
                 url: "https://data.example.com/beta-guard.csv",
                 filename: "beta-guard.csv",
                 content_type: "text/csv",
                 byte_size: 256
               }
             },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-public-link"),
             as: :json
        assert_response :created
        created_upload = Upload.find(parsed_json.dig("data", "upload", "id"))
        assert_equal @beta.id, created_upload.user.organization_id
      },
      [ "GET", "/api/v1/jobs" ] => lambda {
        get "/api/v1/jobs", params: { search: "orders.csv" }, headers: auth_header(beta_token)
        assert_response :ok
        ids = parsed_json.fetch("data").map { |j| j.fetch("id") }
        refute_includes ids, jobs(:pending_job).id
      },
      [ "POST", "/api/v1/jobs/:job_id/retry" ] => lambda {
        post "/api/v1/jobs/#{@alpha_failed_job.id}/retry",
             params: { operation: { reason: "Cross-org guard." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-retry"),
             as: :json
        assert_response :not_found
      },
      [ "GET", "/api/v1/jobs/:job_id/artifacts" ] => lambda {
        get "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts", headers: auth_header(beta_token)
        assert_response :not_found
      },
      [ "POST", "/api/v1/jobs/:job_id/artifacts/:artifact_id/download-url" ] => lambda {
        post "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts/#{@alpha_artifact.id}/download-url",
             headers: auth_header(beta_token),
             as: :json
        assert_response :not_found
      },
      [ "GET", "/api/v1/analytics" ] => lambda {
        get "/api/v1/analytics",
            params: { from: "2026-04-01T00:00:00Z", to: "2026-04-30T23:59:59Z", timezone: "UTC" },
            headers: auth_header(beta_token)
        assert_response :ok
        assert_equal 1, parsed_json.dig("data", "kpis", "jobs_total")
      },
      [ "GET", "/api/v1/analytics/dashboard" ] => lambda {
        get "/api/v1/analytics/dashboard",
            params: { from: "2026-04-01T00:00:00Z", to: "2026-04-30T23:59:59Z", timezone: "UTC" },
            headers: auth_header(beta_token)
        assert_response :ok
        board_ids = parsed_json.dig("data", "sections", "jobs_board", "data").map { |entry| entry.fetch("id") }
        refute_includes board_ids, jobs(:pending_job).id
      },
      [ "POST", "/api/v1/analytics/dashboard/exports" ] => lambda {
        post "/api/v1/analytics/dashboard/exports",
             params: { export: { kind: "event_log", format: "json", preset: "last_30d" } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-export-events"),
             as: :json
        assert_response :created
        refute_includes parsed_json.dig("data", "content"), jobs(:pending_job).id
        refute_includes parsed_json.dig("data", "content"), alpha_audit.action

        post "/api/v1/analytics/dashboard/exports",
             params: { export: { kind: "snapshot", format: "json", from: "2026-04-01T00:00:00Z", to: "2026-04-30T23:59:59Z", timezone: "UTC" } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-export-snapshot"),
             as: :json
        assert_response :created
        snapshot_rows = JSON.parse(parsed_json.dig("data", "content"))
        jobs_total_row = snapshot_rows.find { |row| row["label"] == "jobs_total" }
        assert_equal 1, jobs_total_row.fetch("value")
      },
      [ "GET", "/api/v1/analytics/warehouse" ] => lambda {
        get "/api/v1/analytics/warehouse",
            params: { from: "2026-04-01T00:00:00Z", to: "2026-04-30T23:59:59Z", timezone: "UTC" },
            headers: auth_header(beta_token)
        assert_response :ok
        assert_equal 1, parsed_json.dig("data", "aggregates", "jobs_total")
      },
      [ "GET", "/api/v1/analytics/lineage" ] => lambda {
        get "/api/v1/analytics/lineage", params: { job_id: "job_does_not_exist" }, headers: auth_header(beta_token)
        missing_error = comparable_error(parsed_json)

        get "/api/v1/analytics/lineage", params: { job_id: jobs(:pending_job).id }, headers: auth_header(beta_token)
        assert_response :not_found
        assert_equal missing_error, comparable_error(parsed_json)
      },
      [ "POST", "/api/v1/realtime/tickets" ] => lambda {
        post "/api/v1/realtime/tickets",
             params: { organization_id: @alpha.id },
             headers: auth_header(beta_token),
             as: :json
        assert_response :created
        assert_equal @beta.id, parsed_json.dig("data", "organization_id")
      },
      [ "GET", "/api/v1/realtime/events" ] => lambda {
        get "/api/v1/realtime/events", headers: auth_header(beta_token)
        assert_response :ok
        event_ids = parsed_json.fetch("data").map { |e| e.fetch("id") }
        refute_includes event_ids, alpha_realtime_event.id
      },
      [ "POST", "/api/v1/alerts/:id/review" ] => lambda {
        post "/api/v1/alerts/warn_does_not_exist/review",
             params: { operation: { reason: "Inexistente." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-alert-review-missing"),
             as: :json
        missing_error = comparable_error(parsed_json)

        post "/api/v1/alerts/#{alpha_warning.id}/review",
             params: { operation: { reason: "Cross-org guard." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-alert-review"),
             as: :json
        assert_response :not_found
        assert_equal missing_error, comparable_error(parsed_json)
        assert_nil alpha_warning.reload.reviewed_at
      },
      [ "POST", "/api/v1/alerts/:id/dismiss" ] => lambda {
        post "/api/v1/alerts/warn_does_not_exist/dismiss",
             params: { operation: { reason: "Inexistente." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-alert-dismiss-missing"),
             as: :json
        missing_error = comparable_error(parsed_json)

        post "/api/v1/alerts/#{alpha_warning.id}/dismiss",
             params: { operation: { reason: "Cross-org guard." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-alert-dismiss"),
             as: :json
        assert_response :not_found
        assert_equal missing_error, comparable_error(parsed_json)
        assert_nil alpha_warning.reload.dismissed_at
      },
      [ "GET", "/api/v1/saas/readiness" ] => lambda {
        get "/api/v1/saas/readiness", headers: auth_header(beta_token)
        assert_response :ok
        assert_equal @beta.id, parsed_json.dig("data", "organization", "id")
        assert_equal "admin", parsed_json.dig("data", "access", "role")
      },
      [ "GET", "/api/v1/connectors/google-drive/authorize" ] => lambda {
        get "/api/v1/connectors/google-drive/authorize", headers: auth_header(beta_token)
        assert_response :ok
        state = OauthAuthorizationState.find_by!(state_digest: ::Auth::TokenService.digest(parsed_json.dig("data", "state")))
        assert_equal @beta.id, state.organization_id
      },
      [ "GET", "/api/v1/connectors/google-drive/callback" ] => lambda {
        get "/api/v1/connectors/google-drive/callback",
            params: { state: alpha_raw_state, code: "cross-org-code" },
            headers: auth_header(beta_token)
        assert_response :forbidden
        assert_nil alpha_oauth_state.reload.consumed_at
      },
      [ "DELETE", "/api/v1/connectors/google-drive/revoke" ] => lambda {
        delete "/api/v1/connectors/google-drive/revoke", headers: auth_header(beta_token)
        assert_response :not_found
        assert_equal "active", alpha_oauth_connection.reload.status
      },
      [ "GET", "/api/v1/connectors/google-drive/items" ] => lambda {
        get "/api/v1/connectors/google-drive/items", headers: auth_header(beta_token)
        assert_response :not_found
      },
      [ "GET", "/api/v1/connectors/profiles" ] => lambda {
        get "/api/v1/connectors/profiles", headers: auth_header(beta_token)
        assert_response :ok
        profile_ids = parsed_json.fetch("data").map { |p| p.fetch("id") }
        refute_includes profile_ids, alpha_profile.id
      },
      [ "POST", "/api/v1/connectors/profiles" ] => lambda {
        post "/api/v1/connectors/profiles",
             params: {
               connector_profile: {
                 name: "beta-guard-s3",
                 kind: "s3",
                 settings: { region: "us-east-1", bucket: "beta-bucket", endpoint: "https://s3.beta.example.com" },
                 secrets: { access_key_id: "AKIABETA", secret_access_key: "beta-secret" }
               }
             },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-profile-create"),
             as: :json
        assert_response :created
        created = ConnectorProfile.find(parsed_json.dig("data", "id"))
        assert_equal @beta.id, created.organization_id
      },
      [ "GET", "/api/v1/connectors/profiles/:id" ] => lambda {
        get "/api/v1/connectors/profiles/#{alpha_profile.id}", headers: auth_header(beta_token)
        assert_response :not_found
      },
      [ "PATCH", "/api/v1/connectors/profiles/:id" ] => lambda {
        patch "/api/v1/connectors/profiles/#{alpha_profile.id}",
              params: { connector_profile: { name: "hijacked" } },
              headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-profile-patch"),
              as: :json
        assert_response :not_found
        assert_equal "alpha-connector-guard", alpha_profile.reload.name
      },
      [ "PUT", "/api/v1/connectors/profiles/:id" ] => lambda {
        put "/api/v1/connectors/profiles/#{alpha_profile.id}",
            params: { connector_profile: { name: "hijacked-put" } },
            headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-profile-put"),
            as: :json
        assert_response :not_found
        assert_equal "alpha-connector-guard", alpha_profile.reload.name
      },
      [ "POST", "/api/v1/connectors/profiles/:id/test" ] => lambda {
        post "/api/v1/connectors/profiles/#{alpha_profile.id}/test",
             headers: auth_header(beta_token),
             as: :json
        assert_response :not_found
      },
      [ "POST", "/api/v1/connectors/profiles/:profile_id/ingestions" ] => lambda {
        post "/api/v1/connectors/profiles/#{alpha_profile.id}/ingestions",
             params: { ingestion: { object_key: "incoming/file.csv", filename: "file.csv", content_type: "text/csv" } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-profile-ingest"),
             as: :json
        assert_response :not_found
      },
      [ "GET", "/api/v1/quarantine" ] => lambda {
        get "/api/v1/quarantine", params: { preset: "last_30d", job_id: jobs(:pending_job).id }, headers: auth_header(beta_token)
        assert_response :ok
        assert_empty parsed_json.fetch("data")
      },
      [ "POST", "/api/v1/quarantine/:id/resolve" ] => lambda {
        post "/api/v1/quarantine/#{@alpha_quarantine.id}/resolve",
             params: { operation: { reason: "Cross-org guard." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-quarantine"),
             as: :json
        assert_response :not_found
      },
      [ "GET", "/api/v1/quarantine/dlq" ] => lambda {
        sample = Messaging::DlqInspector::Result.new(
          queue_depth: 5,
          messages: [
            {
              payload: { "event_id" => "evt_alpha_guard", "event_name" => "upload.received.v1", "job_id" => jobs(:pending_job).id, "upload_id" => uploads(:registered_upload).id, "trace_id" => "trace_g" },
              exchange: "streamgate.events",
              routing_key: "upload.received.v1.dlq",
              redelivered: false,
              retry_count: 1,
              dead_letter_reason: "error",
              headers: {}
            }
          ]
        )
        with_singleton_stub(Messaging::DlqInspector, :call, sample) do
          get "/api/v1/quarantine/dlq", headers: auth_header(beta_token)
        end
        assert_response :ok
        assert_empty parsed_json.fetch("data")
        assert_equal 0, parsed_json.dig("meta", "queue", "queue_depth")
      },
      [ "POST", "/api/v1/quarantine/dlq/:message_id/replay-requests" ] => lambda {
        alpha_message = replay_payload_for(job_id: jobs(:pending_job).id, upload_id: uploads(:registered_upload).id, org_id: @beta.id)
        request_replay(beta_token, alpha_message[:event_id], key: "guard-dlq-create", queue: [ alpha_message ], body: alpha_message)
        assert_response :not_found
      },
      [ "POST", "/api/v1/dlq-replay-requests/:id/approve" ] => lambda {
        post "/api/v1/dlq-replay-requests/#{alpha_pending_replay.id}/approve",
             params: { operation: { reason: "Cross-org guard." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-dlq-approve"),
             as: :json
        assert_response :not_found
      },
      [ "POST", "/api/v1/dlq-replay-requests/:id/execute" ] => lambda {
        post "/api/v1/dlq-replay-requests/#{alpha_approved_replay.id}/execute",
             params: { operation: { reason: "Cross-org guard." } },
             headers: auth_header(beta_token).merge("Idempotency-Key" => "guard-dlq-execute"),
             as: :json
        assert_response :not_found
      },
      [ "GET", "/api/v1/audit" ] => lambda {
        get "/api/v1/audit", params: { preset: "last_30d", per_page: 100 }, headers: auth_header(beta_token)
        assert_response :ok
        audit_ids = parsed_json.fetch("data").map { |e| e.fetch("id") }
        refute_includes audit_ids, alpha_audit.id
        refute_includes audit_ids, null_actor_audit.id
      }
    }

    uncovered = api_routes - EXEMPT_ROUTES - guard_matrix.keys
    assert_empty uncovered, "API routes missing cross-org admin guard case or EXEMPT_ROUTES entry: #{uncovered.inspect}"

    overlapping = EXEMPT_ROUTES & guard_matrix.keys
    assert_empty overlapping, "Routes cannot be both exempt and guarded: #{overlapping.inspect}"

    stale_guards = guard_matrix.keys - api_routes
    assert_empty stale_guards, "Stale guard_matrix entries not found in routes: #{stale_guards.inspect}"

    guard_matrix.each do |_route_key, check|
      check.call
    end
  end

  private

  def all_alpha_roles
    [ @alpha_owner, @alpha_admin, @alpha_reviewer, @alpha_operator ]
  end

  def perform_retry(token, job_id, key:)
    post "/api/v1/jobs/#{job_id}/retry",
         params: { operation: { reason: "Reprocessar job operacional." } },
         headers: auth_header(token).merge("Idempotency-Key" => key),
         as: :json
    { status: response.status, error: comparable_error(parsed_json) }
  end

  def comparable_error(body)
    err = body["error"]
    return nil unless err

    {
      "keys" => err.keys.sort,
      "code" => err["code"],
      "message" => err["message"]
    }
  end

  def create_member(email:, organization:, membership_role:, user_role:)
    user = User.create!(
      email: email,
      full_name: email.split("@").first.titleize,
      password: "StrongPass123!",
      organization_id: organization.id,
      role: user_role,
      status: :active
    )
    OrganizationMembership.create!(
      user: user,
      organization: organization,
      role: membership_role,
      status: :active,
      joined_at: Time.current
    )
    user
  end

  def create_job(user:, status:, filename:, sensitivity_level: :internal)
    upload = Upload.create!(
      user: user,
      filename: filename,
      content_type: "text/csv",
      byte_size: 512,
      checksum_sha256: Digest::SHA256.hexdigest("#{filename}-#{SecureRandom.hex(4)}"),
      storage_key: "uploads/#{user.id}/#{SecureRandom.hex(6)}-#{filename}",
      status: :registered,
      sensitivity_level: sensitivity_level,
      request_id: "req_#{SecureRandom.hex(4)}",
      trace_id: "trace_#{SecureRandom.hex(4)}",
      metadata: {}
    )
    Job.create!(
      upload: upload,
      requested_by: user,
      source_type: "upload",
      status: status,
      error_code: status.to_s == "failed" ? "terminal_processing_error" : nil,
      error_category: status.to_s == "failed" ? :integration : nil,
      request_id: upload.request_id,
      trace_id: upload.trace_id
    )
  end

  def create_artifact(job:, filename:, artifact_type: :quality_report, content_type: "application/json")
    JobArtifact.create!(
      job: job,
      artifact_type: artifact_type,
      status: :available,
      storage_key: "artifacts/#{job.id}/#{filename}",
      filename: filename,
      content_type: content_type,
      byte_size: 256,
      checksum_sha256: "f" * 64,
      trace_id: job.trace_id,
      request_id: job.request_id
    )
  end

  def request_replay(token, message_id, key:, queue:, body:)
    messages = queue.map { |payload| { payload: payload.deep_stringify_keys, headers: {} } }
    stored = Messaging::DlqInspector::Result.new(queue_depth: messages.size, messages: messages)
    with_singleton_stub(Messaging::DlqInspector, :call, stored) do
      post "/api/v1/quarantine/dlq/#{message_id}/replay-requests",
           params: { operation: { reason: "Replay da fila.", payload: body } },
           headers: auth_header(token).merge("Idempotency-Key" => key),
           as: :json
    end
  end

  def replay_payload_for(job_id:, upload_id:, org_id:)
    {
      event_id: "event_#{SecureRandom.hex(4)}",
      event_name: "upload.received.v1",
      occurred_at: Time.current.iso8601,
      producer: "worker",
      payload_version: 1,
      correlation_id: "req_#{SecureRandom.hex(4)}",
      trace_id: "trace_#{SecureRandom.hex(4)}",
      request_id: "req_#{SecureRandom.hex(4)}",
      organization_id: org_id,
      upload_id: upload_id,
      job_id: job_id,
      payload: {
        storage_key: "uploads/orders.csv",
        checksum_sha256: "a" * 64,
        content_type: "text/csv",
        byte_size: 1024
      }
    }
  end

  def create_replay_request(requested_by:, job:)
    DlqReplayRequest.create!(
      message_id: "msg_#{SecureRandom.hex(4)}",
      requested_by: requested_by,
      reason: "Replay para teste AUTH-05.",
      payload: replay_payload_for(job_id: job.id, upload_id: job.upload_id, org_id: requested_by.organization_id),
      trace_id: job.trace_id,
      status: :requested
    )
  end

  def create_approved_replay(requested_by:, approved_by:, job:)
    create_replay_request(requested_by: requested_by, job: job).tap do |replay|
      replay.approve!(actor: approved_by, reason: "Aprovado para teste.")
    end
  end

  def mutate_participant!(user, organization, mutation)
    membership = OrganizationMembership.find_by!(user: user, organization: organization)
    case mutation
    when :suspend
      membership.update!(status: :suspended)
    when :demote
      membership.update!(role: :operator)
    when :destroy
      membership.destroy!
    when :suspend_user
      user.update!(status: :suspended)
    end
  end

  def parsed_json
    JSON.parse(response.body)
  end

  def auth_header(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def login_as(email, password = "StrongPass123!")
    post "/api/v1/auth/login",
         params: { session: { email: email, password: password } },
         as: :json
    assert_response :ok, "login failed for #{email}: #{response.body}"
    parsed_json.dig("data", "session", "access_token")
  end

  def with_singleton_stub(klass, method_name, return_value)
    singleton = klass.singleton_class
    original = klass.method(method_name)

    singleton.define_method(method_name) do |*_, **_|
      return_value
    end

    yield
  ensure
    singleton.define_method(method_name, original)
  end
end
