require "test_helper"

class OperationalActionsTest < ActionDispatch::IntegrationTest
  test "operator can retry a job of its own organization" do
    token = login_as("operator@example.com", "StrongPass123!")

    post "/api/v1/jobs/#{failed_alpha_job.id}/retry",
         params: { operation: { reason: "Reprocessar apos ajuste operacional." } },
         headers: auth_header(token).merge("Idempotency-Key" => "retry-operator-1"),
         as: :json

    assert_response :accepted
  end

  test "admin retry requires idempotency key" do
    token = login_as("admin@example.com", "StrongPass123!")

    post "/api/v1/jobs/#{failed_alpha_job.id}/retry",
         params: { operation: { reason: "Reprocessar apos ajuste operacional." } },
         headers: auth_header(token),
         as: :json

    assert_response :unprocessable_entity
    assert_equal "idempotency_key_required", parsed_json.dig("error", "code")
  end

  test "retry rejects jobs outside the allowed status matrix" do
    token = login_as("admin@example.com", "StrongPass123!")

    post "/api/v1/jobs/#{jobs(:pending_job).id}/retry",
         params: { operation: { reason: "Nao deveria aceitar retry em job pendente." } },
         headers: auth_header(token).merge("Idempotency-Key" => "retry-invalid-state-1"),
         as: :json

    assert_response :unprocessable_entity
    assert_equal "invalid_state", parsed_json.dig("error", "code")
  end

  test "admin retry creates attempt audit and outbox event idempotently" do
    token = login_as("admin@example.com", "StrongPass123!")
    job = failed_alpha_job

    assert_difference "ProcessingAttempt.count", 1 do
      assert_difference "AuditEvent.where(action: 'job.retry_requested').count", 1 do
        assert_difference "IntegrationOutboxEvent.count", 1 do
          post "/api/v1/jobs/#{job.id}/retry",
               params: { operation: { reason: "Reprocessar apos ajuste operacional." } },
               headers: auth_header(token).merge("Idempotency-Key" => "retry-once-1"),
               as: :json
        end
      end
    end

    assert_response :accepted
    first_body = response.body
    assert_equal "retry_requested", parsed_json.dig("data", "status")

    assert_no_difference "ProcessingAttempt.count" do
      post "/api/v1/jobs/#{job.id}/retry",
           params: { operation: { reason: "Reprocessar apos ajuste operacional." } },
           headers: auth_header(token).merge("Idempotency-Key" => "retry-once-1"),
           as: :json
    end

    assert_response :accepted
    assert_equal JSON.parse(first_body), parsed_json
  end

  test "admin retry of an infected job is refused with its own reason" do
    job = failed_alpha_job
    job.update!(error_code: "malware_detected", error_category: "validation")
    create_scan(job, "infected")

    assert_no_difference [ "ProcessingAttempt.count", "IntegrationOutboxEvent.count" ] do
      request_retry(job, key: "retry-infected-1")
    end

    assert_response :unprocessable_entity
    assert_equal "malware_detected", parsed_json.dig("error", "code")
  end

  test "retry is refused when the upload has an infected verdict" do
    job = failed_alpha_job
    create_scan(job, "infected")

    assert_no_difference "IntegrationOutboxEvent.count" do
      request_retry(job, key: "retry-infected-2")
    end

    assert_response :unprocessable_entity
    assert_equal "malware_detected", parsed_json.dig("error", "code")
  end

  test "retry of a never scanned upload goes back to the antivirus" do
    job = failed_alpha_job

    assert_difference "MalwareScan.count", 1 do
      request_retry(job, key: "retry-unscanned-1")
    end

    assert_response :accepted
    assert_sent_to_antivirus(IntegrationOutboxEvent.find(parsed_json.dig("data", "outbox_id")), job)
  end

  test "retry of an upload whose scan failed goes back to the antivirus" do
    job = failed_alpha_job
    scan = create_scan(job, "error")

    assert_no_difference "MalwareScan.count" do
      request_retry(job, key: "retry-scan-error-1")
    end

    assert_response :accepted
    assert_sent_to_antivirus(IntegrationOutboxEvent.find(parsed_json.dig("data", "outbox_id")), job)
    assert_equal "pending", scan.reload.status
  end

  test "retry of a clean upload is accepted and scans the stored file again" do
    job = failed_alpha_job
    scan = create_scan(job, "clean")

    request_retry(job, key: "retry-clean-1")

    assert_response :accepted
    assert_sent_to_antivirus(IntegrationOutboxEvent.find(parsed_json.dig("data", "outbox_id")), job)
    assert_equal "pending", scan.reload.status
  end

  test "idempotency key cannot be reused with different payload" do
    token = login_as("admin@example.com", "StrongPass123!")
    job = failed_alpha_job

    post "/api/v1/jobs/#{job.id}/retry",
         params: { operation: { reason: "Primeiro motivo operacional." } },
         headers: auth_header(token).merge("Idempotency-Key" => "retry-conflict-1"),
         as: :json
    assert_response :accepted

    post "/api/v1/jobs/#{job.id}/retry",
         params: { operation: { reason: "Segundo motivo divergente." } },
         headers: auth_header(token).merge("Idempotency-Key" => "retry-conflict-1"),
         as: :json

    assert_response :conflict
    assert_equal "idempotency_key_conflict", parsed_json.dig("error", "code")
  end

  test "resolve quarantine marks record once and audits" do
    token = login_as("admin@example.com", "StrongPass123!")
    record = quarantine_records(:warning_record)

    assert_difference "AuditEvent.where(action: 'quarantine.resolve').count", 1 do
      post "/api/v1/quarantine/#{record.id}/resolve",
           params: { operation: { reason: "Linha revisada manualmente." } },
           headers: auth_header(token).merge("Idempotency-Key" => "resolve-once-1"),
           as: :json
    end

    assert_response :ok
    assert_equal "resolved", parsed_json.dig("data", "resolution_status")
    assert_equal "Linha revisada manualmente.", record.reload.resolution_reason

    post "/api/v1/quarantine/#{record.id}/resolve",
         params: { operation: { reason: "Tentativa duplicada." } },
         headers: auth_header(token).merge("Idempotency-Key" => "resolve-second-1"),
         as: :json

    assert_response :unprocessable_entity
    assert_equal "invalid_state", parsed_json.dig("error", "code")
  end

  test "resolve quarantine is admin-only and requires idempotency key" do
    record = quarantine_records(:warning_record)
    operator_token = login_as("operator@example.com", "StrongPass123!")
    admin_token = login_as("admin@example.com", "StrongPass123!")

    post "/api/v1/quarantine/#{record.id}/resolve",
         params: { operation: { reason: "Tentativa sem permissao." } },
         headers: auth_header(operator_token).merge("Idempotency-Key" => "resolve-denied-1"),
         as: :json

    assert_response :forbidden

    post "/api/v1/quarantine/#{record.id}/resolve",
         params: { operation: { reason: "Tentativa sem chave." } },
         headers: auth_header(admin_token),
         as: :json

    assert_response :unprocessable_entity
    assert_equal "idempotency_key_required", parsed_json.dig("error", "code")
  end

  test "dlq replay request approval and execution require separate admin" do
    creator_token = login_as("admin@example.com", "StrongPass123!")
    approver = User.create!(
      email: "second-admin@example.com",
      full_name: "Second Admin",
      password: "StrongPass123!",
      organization_id: "org_fixture_alpha",
      role: :admin,
      status: :active
    )
    approver.ensure_default_organization_membership!
    approver_token = login_as(approver.email, "StrongPass123!")

    assert_difference "DlqReplayRequest.count", 1 do
      with_dlq(dlq_payload) do
        post "/api/v1/quarantine/dlq/event_fixture_replay/replay-requests",
             params: { operation: { reason: "Replay controlado apos inspecao." } },
             headers: auth_header(creator_token).merge("Idempotency-Key" => "replay-request-1"),
             as: :json
      end
    end
    assert_response :created
    request_id = parsed_json.dig("data", "id")

    external_admin = User.create!(
      email: "external-admin@example.com",
      full_name: "External Admin",
      password: "StrongPass123!",
      organization_id: "org_fixture_beta",
      role: :admin,
      status: :active
    )
    external_admin.ensure_default_organization_membership!
    external_admin_token = login_as(external_admin.email, "StrongPass123!")

    post "/api/v1/dlq-replay-requests/#{request_id}/approve",
         params: { operation: { reason: "Tentativa de aprovacao cross-org." } },
         headers: auth_header(external_admin_token).merge("Idempotency-Key" => "replay-approve-cross-org-1"),
         as: :json
    assert_response :not_found

    post "/api/v1/dlq-replay-requests/#{request_id}/approve",
         params: { operation: { reason: "Tentativa de auto-aprovacao." } },
         headers: auth_header(creator_token).merge("Idempotency-Key" => "replay-approve-self-1"),
         as: :json
    assert_response :forbidden

    post "/api/v1/dlq-replay-requests/#{request_id}/execute",
         params: { operation: { reason: "Executar antes da aprovacao." } },
         headers: auth_header(creator_token).merge("Idempotency-Key" => "replay-execute-early-1"),
         as: :json
    assert_response :unprocessable_entity

    post "/api/v1/dlq-replay-requests/#{request_id}/approve",
         params: { operation: { reason: "Aprovado por segundo admin." } },
         headers: auth_header(approver_token).merge("Idempotency-Key" => "replay-approve-1"),
         as: :json
    assert_response :ok
    assert_equal "approved", parsed_json.dig("data", "status")

    assert_difference "IntegrationOutboxEvent.count", 1 do
      post "/api/v1/dlq-replay-requests/#{request_id}/execute",
           params: { operation: { reason: "Executar replay aprovado." } },
           headers: auth_header(creator_token).merge("Idempotency-Key" => "replay-execute-1"),
           as: :json
    end
    assert_response :accepted
    assert_equal "executed", parsed_json.dig("data", "status")
  end

  test "dlq replay request for an infected job is refused" do
    create_scan(jobs(:pending_job), "infected")
    token = login_as("admin@example.com", "StrongPass123!")

    assert_no_difference "DlqReplayRequest.count" do
      with_dlq(dlq_payload) do
        post "/api/v1/quarantine/dlq/event_fixture_replay/replay-requests",
             params: { operation: { reason: "Replay de arquivo infectado." } },
             headers: auth_header(token).merge("Idempotency-Key" => "replay-infected-1"),
             as: :json
      end
    end

    assert_response :unprocessable_entity
    assert_equal "malware_detected", parsed_json.dig("error", "code")
  end

  test "dlq replay request for a job and upload that do not match is refused" do
    token = login_as("admin@example.com", "StrongPass123!")

    assert_no_difference "DlqReplayRequest.count" do
      with_dlq(dlq_payload.merge(upload_id: uploads(:peer_upload).id)) do
        post "/api/v1/quarantine/dlq/event_fixture_replay/replay-requests",
             params: { operation: { reason: "Replay com envio trocado." } },
             headers: auth_header(token).merge("Idempotency-Key" => "replay-mismatch-1"),
             as: :json
      end
    end

    assert_response :unprocessable_entity
    assert_equal "invalid_payload", parsed_json.dig("error", "code")
  end

  test "dlq replay execution checks the verdict again" do
    replay = approved_replay
    create_scan(jobs(:pending_job), "infected")

    assert_no_difference "IntegrationOutboxEvent.count" do
      execute_replay(replay, key: "replay-late-infection-1")
    end

    assert_response :unprocessable_entity
    assert_equal "malware_detected", parsed_json.dig("error", "code")
    assert_equal "failed", replay.reload.status
  end

  test "dlq replay of an upload without a clean verdict goes back to the antivirus" do
    replay = approved_replay

    execute_replay(replay, key: "replay-unscanned-1")

    assert_response :accepted
    event = IntegrationOutboxEvent.find(replay.reload.outbox_event_id)
    assert_sent_to_antivirus(event, jobs(:pending_job))
    assert_equal replay.id, event.headers["x-replay-request-id"]
  end

  test "dlq replay takes the file from the database and ignores the requested content" do
    scan = create_scan(jobs(:pending_job), "clean")
    divergent = dlq_payload.deep_merge(
      trace_id: "trace_divergent",
      payload: { storage_key: "uploads/external-orders.csv", checksum_sha256: "f" * 64, content_type: "application/zip" }
    )
    replay = approved_replay(payload: divergent)

    execute_replay(replay, key: "replay-divergent-1")

    assert_response :accepted
    event = IntegrationOutboxEvent.find(replay.reload.outbox_event_id)
    upload = uploads(:registered_upload)
    assert_sent_to_antivirus(event, jobs(:pending_job))
    assert_equal upload.id, event.payload["upload_id"]
    assert_equal jobs(:pending_job).id, event.payload["job_id"]
    assert_equal jobs(:pending_job).trace_id, event.payload["trace_id"]
    assert_equal(
      { "scan_id" => scan.id, "storage_key" => upload.storage_key, "checksum_sha256" => upload.checksum_sha256, "content_type" => upload.content_type, "byte_size" => upload.byte_size, "attempt" => 2 },
      event.payload["payload"]
    )
  end

  test "dlq replay request validates idempotency and payload contract" do
    token = login_as("admin@example.com", "StrongPass123!")

    post "/api/v1/quarantine/dlq/message-invalid/replay-requests",
         params: {
           operation: {
             reason: "Tentativa sem chave.",
             payload: dlq_payload
           }
         },
         headers: auth_header(token),
         as: :json

    assert_response :unprocessable_entity
    assert_equal "idempotency_key_required", parsed_json.dig("error", "code")

    with_dlq(dlq_payload.except(:trace_id)) do
      post "/api/v1/quarantine/dlq/event_fixture_replay/replay-requests",
           params: { operation: { reason: "Payload invalido." } },
           headers: auth_header(token).merge("Idempotency-Key" => "replay-invalid-payload-1"),
           as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "invalid_payload", parsed_json.dig("error", "code")
  end

  test "artifact list and download url are scoped and audited" do
    token = login_as("operator@example.com", "StrongPass123!")
    external_token = login_as("external@example.com", "StrongPass123!")
    artifact = JobArtifact.create!(
      job: jobs(:pending_job),
      artifact_type: :quality_report,
      status: :available,
      storage_key: "artifacts/job_fixture_pending/quality-report.json",
      filename: "quality-report.json",
      content_type: "application/json",
      byte_size: 512,
      checksum_sha256: "f" * 64,
      trace_id: "trace_fixture_1",
      request_id: "req_fixture_1"
    )

    get "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts", headers: auth_header(token)
    assert_response :ok
    assert_equal artifact.id, parsed_json.dig("data", 0, "id")

    post "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts/#{artifact.id}/download-url",
         headers: auth_header(external_token),
         as: :json
    assert_response :not_found

    assert_difference "AuditEvent.where(action: 'artifact.download_url_created').count", 1 do
      post "/api/v1/jobs/#{jobs(:pending_job).id}/artifacts/#{artifact.id}/download-url",
           headers: auth_header(token),
           as: :json
    end
    assert_response :ok
    assert_includes parsed_json.dig("data", "download_url"), "X-Amz-Signature="
    assert parsed_json.dig("data", "expires_at").present?
  end

  test "content derived from a file flagged as malware is not handed out" do
    token = login_as("operator@example.com", "StrongPass123!")
    job = jobs(:pending_job)
    artifact = JobArtifact.create!(
      job: job, artifact_type: :quality_report, status: :available, storage_key: "artifacts/flagged.json",
      filename: "quality-report.json", content_type: "application/json", trace_id: job.trace_id
    )
    quarantine_ids = lambda do
      get "/api/v1/quarantine", headers: auth_header(token)
      assert_response :ok
      parsed_json.fetch("data").pluck("id")
    end
    assert_includes quarantine_ids.call, quarantine_records(:warning_record).id
    create_scan(job, "infected")

    assert_no_difference "AuditEvent.where(action: 'artifact.download_url_created').count" do
      post "/api/v1/jobs/#{job.id}/artifacts/#{artifact.id}/download-url", headers: auth_header(token), as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "malware_detected", parsed_json.dig("error", "code")
    assert_equal [ quarantine_records(:peer_warning_record).id ], quarantine_ids.call
  end

  test "notification settings and webhook test create pending delivery" do
    token = login_as("operator@example.com", "StrongPass123!")

    patch "/api/v1/notification-settings",
          params: {
            notification_setting: {
              in_app_enabled: true,
              email_enabled: true,
              webhook_enabled: true,
              webhook_url: "https://hooks.example.test/streamgate"
            }
          },
          headers: auth_header(token),
          as: :json

    assert_response :ok
    assert_equal true, parsed_json.dig("data", "webhook_enabled")
    assert_nil parsed_json.dig("data", "webhook_secret")

    assert_difference "WebhookDelivery.count", 1 do
      post "/api/v1/notification-settings/webhook/test",
           params: { operation: { reason: "Validar canal de webhook." } },
           headers: auth_header(token).merge("Idempotency-Key" => "webhook-test-1"),
           as: :json
    end

    assert_response :accepted
    assert_equal "pending", parsed_json.dig("data", "status")
    assert_nil parsed_json.dig("data", "webhook_secret")
  end

  test "webhook test requires idempotency key and enabled webhook channel" do
    token = login_as("operator@example.com", "StrongPass123!")

    patch "/api/v1/notification-settings",
          params: {
            notification_setting: {
              in_app_enabled: true,
              email_enabled: false,
              webhook_enabled: false,
              webhook_url: nil
            }
          },
          headers: auth_header(token),
          as: :json
    assert_response :ok

    post "/api/v1/notification-settings/webhook/test",
         params: { operation: { reason: "Sem webhook habilitado." } },
         headers: auth_header(token).merge("Idempotency-Key" => "webhook-disabled-1"),
         as: :json
    assert_response :unprocessable_entity
    assert_equal "validation_failed", parsed_json.dig("error", "code")

    patch "/api/v1/notification-settings",
          params: {
            notification_setting: {
              in_app_enabled: true,
              email_enabled: true,
              webhook_enabled: true,
              webhook_url: "https://hooks.example.test/streamgate"
            }
          },
          headers: auth_header(token),
          as: :json
    assert_response :ok

    post "/api/v1/notification-settings/webhook/test",
         params: { operation: { reason: "Tentativa sem chave." } },
         headers: auth_header(token),
         as: :json

    assert_response :unprocessable_entity
    assert_equal "idempotency_key_required", parsed_json.dig("error", "code")
  end

  test "notifications can be read archived restored and deleted only by owner" do
    token = login_as("operator@example.com", "StrongPass123!")
    external_token = login_as("external@example.com", "StrongPass123!")
    notification = Notification.create!(
      recipient: users(:operator),
      event_name: "job.completed",
      title: "Job concluido",
      body: "O job terminou com artefatos disponiveis.",
      metadata: { job_id: jobs(:pending_job).id },
      trace_id: "trace_notification_fixture",
      request_id: "req_notification_fixture"
    )

    get "/api/v1/notifications", headers: auth_header(token)
    assert_response :ok
    assert_equal notification.id, parsed_json.dig("data", 0, "id")

    patch "/api/v1/notifications/#{notification.id}/read", headers: auth_header(external_token), as: :json
    assert_response :not_found

    patch "/api/v1/notifications/#{notification.id}/read", headers: auth_header(token), as: :json
    assert_response :ok
    assert_equal "read", parsed_json.dig("data", "status")
    assert parsed_json.dig("data", "read_at").present?

    patch "/api/v1/notifications/#{notification.id}/archive", headers: auth_header(token), as: :json
    assert_response :ok
    assert_equal "archived", parsed_json.dig("data", "status")

    get "/api/v1/notifications", headers: auth_header(token)
    assert_response :ok
    assert_empty parsed_json.fetch("data")

    get "/api/v1/notifications", params: { status: "archived" }, headers: auth_header(token)
    assert_response :ok
    assert_equal notification.id, parsed_json.dig("data", 0, "id")

    patch "/api/v1/notifications/#{notification.id}/unarchive", headers: auth_header(token), as: :json
    assert_response :ok
    assert_equal "read", parsed_json.dig("data", "status")

    delete "/api/v1/notifications/#{notification.id}", headers: auth_header(token), as: :json
    assert_response :ok
    assert_equal true, parsed_json.dig("data", "deleted")
    assert_not Notification.exists?(notification.id)
  end

  test "notification bulk actions are scoped to current actor" do
    token = login_as("operator@example.com", "StrongPass123!")
    mine = Notification.create!(
      recipient: users(:operator),
      event_name: "job.failed",
      title: "Job falhou",
      body: "Falha operacional.",
      trace_id: "trace_bulk_1"
    )
    other = Notification.create!(
      recipient: users(:external_operator),
      event_name: "job.failed",
      title: "Job externo",
      body: "Falha externa.",
      trace_id: "trace_bulk_2"
    )

    patch "/api/v1/notifications/mark-all-read", headers: auth_header(token), as: :json
    assert_response :ok
    assert_equal 1, parsed_json.dig("data", "updated_count")
    assert_equal "read", mine.reload.status
    assert_equal "unread", other.reload.status

    patch "/api/v1/notifications/bulk-archive",
          params: { notifications: { ids: [ mine.id, other.id ] } },
          headers: auth_header(token),
          as: :json
    assert_response :ok
    assert_equal 1, parsed_json.dig("data", "archived_count")
    assert_equal "archived", mine.reload.status
    assert_equal "unread", other.reload.status
  end

  private

  def failed_alpha_job
    @failed_alpha_job ||= begin
      upload = Upload.create!(
        user: users(:operator),
        filename: "alpha-failed.csv",
        content_type: "text/csv",
        byte_size: 1024,
        checksum_sha256: "d" * 64,
        storage_key: "uploads/alpha-failed.csv",
        status: :registered,
        sensitivity_level: :internal,
        request_id: "req_alpha_failed",
        trace_id: "trace_alpha_failed",
        metadata: {}
      )
      Job.create!(
        upload: upload,
        requested_by: users(:operator),
        source_type: "upload",
        status: :failed,
        error_code: "terminal_processing_error",
        error_category: :integration,
        request_id: "req_alpha_failed",
        trace_id: "trace_alpha_failed"
      )
    end
  end

  def create_scan(job, status)
    MalwareScan.create!(upload: job.upload, job: job, status: status, trace_id: job.trace_id)
  end

  def request_retry(job, key:)
    token = login_as("admin@example.com", "StrongPass123!")
    post "/api/v1/jobs/#{job.id}/retry",
         params: { operation: { reason: "Reprocessar apos ajuste operacional." } },
         headers: auth_header(token).merge("Idempotency-Key" => key),
         as: :json
  end

  def approved_replay(payload: dlq_payload)
    approver = User.find_or_create_by!(email: "replay-approver@example.com") do |user|
      user.full_name = "Replay Approver"
      user.password = "StrongPass123!"
      user.organization_id = "org_fixture_alpha"
      user.role = :admin
      user.status = :active
    end
    approver.ensure_default_organization_membership!

    DlqReplayRequest.create!(
      message_id: "message-approved",
      requested_by: users(:admin),
      approved_by: approver,
      approval_reason: "Aprovado por segundo admin.",
      approved_at: Time.current,
      reason: "Replay controlado apos inspecao.",
      payload: payload,
      trace_id: "trace_fixture_1",
      status: :approved
    )
  end

  def execute_replay(replay, key:)
    token = login_as("admin@example.com", "StrongPass123!")
    post "/api/v1/dlq-replay-requests/#{replay.id}/execute",
         params: { operation: { reason: "Executar replay aprovado." } },
         headers: auth_header(token).merge("Idempotency-Key" => key),
         as: :json
  end

  def assert_sent_to_antivirus(event, job)
    assert_equal "upload.scan.requested.v1", event.event_name
    assert_equal "upload.scan.requested.v1", event.routing_key
    assert_equal "upload.scan.requested.v1", event.payload["event_name"]
    assert_equal job.id, event.payload["job_id"]
    assert_equal job.upload.storage_key, event.payload.dig("payload", "storage_key")
    scan = MalwareScan.find(event.payload.dig("payload", "scan_id"))
    assert_equal [ "pending", job.id, job.upload_id ], [ scan.status, scan.job_id, scan.upload_id ]
  end

  def with_dlq(*payloads)
    messages = payloads.map { |payload| { payload: payload.deep_stringify_keys, headers: {} } }
    result = Messaging::DlqInspector::Result.new(queue_depth: messages.size, messages: messages)
    singleton = Messaging::DlqInspector.singleton_class
    original = Messaging::DlqInspector.method(:call)
    singleton.define_method(:call) { |*_, **_| result }
    yield
  ensure
    singleton.define_method(:call, original)
  end

  def dlq_payload
    {
      event_id: "event_fixture_replay",
      event_name: "upload.received.v1",
      occurred_at: Time.current.iso8601,
      producer: "worker",
      payload_version: 1,
      correlation_id: "req_fixture_1",
      trace_id: "trace_fixture_1",
      request_id: "req_fixture_1",
      upload_id: "upload_fixture_registered",
      job_id: "job_fixture_pending",
      payload: {
        storage_key: "uploads/orders.csv",
        checksum_sha256: "a" * 64,
        content_type: "text/csv",
        byte_size: 1024
      }
    }
  end

  def parsed_json
    JSON.parse(response.body)
  end

  def auth_header(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def login_as(email, password)
    post "/api/v1/auth/login",
         params: { session: { email: email, password: password } },
         as: :json

    assert_response :ok
    parsed_json.dig("data", "session", "access_token")
  end
end
