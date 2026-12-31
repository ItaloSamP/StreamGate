# frozen_string_literal: true

require "digest"
require "json"
require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::UploadReceivedProcessor, :postgres do
  include PostgresDatabase

  let(:csv) { "order_id,amount\n1,10\n,\n" }
  let(:storage) { instance_double(SgWorker::Runtime::StorageClient, read_object: csv, write_object: nil) }
  let(:notifier) { SgWorker::Runtime::OperationalNotifier.new(retention_days: config.notification_retention_days) }
  let(:warehouse_loader) { instance_double(SgWorker::Runtime::ClickhouseWarehouseLoader, call: true) }
  let(:processor) do
    described_class.new(
      config: config,
      db_client: db_client,
      storage_client: storage,
      parser: SgWorker::Processing::CsvZipParser.new,
      logger: Logger.new(nil),
      notifier: notifier,
      warehouse_loader: warehouse_loader
    )
  end

  before do
    insert_upload_with_job(upload: { byte_size: csv.bytesize, checksum_sha256: Digest::SHA256.hexdigest(csv) })
    insert("malware_scans", id: "scan_1", upload_id: "upload_1", job_id: "job_1", status: "clean", trace_id: "trace_1")
  end

  it "persists the full processing state across all operational tables" do
    expect(process).to eq(:processed)

    expect(consumed_events).to eq(
      [{ "event_id" => "event_1", "event_name" => "upload.received.v1", "job_id" => "job_1", "upload_id" => "upload_1", "trace_id" => "trace_1" }]
    )
    expect(attempts).to eq(
      [
        {
          "job_id" => "job_1", "attempt_number" => "1", "operation" => described_class::OPERATION,
          "status" => "succeeded", "retryable" => "f", "error_code" => nil, "finished" => "t"
        }
      ]
    )
    batches = query("SELECT id, job_id, batch_number, status, input_rows, valid_rows, invalid_rows, trace_id FROM job_batches")
    expect(batches).to match(
      [
        hash_including(
          "job_id" => "job_1", "batch_number" => "1", "status" => "quarantined",
          "input_rows" => "2", "valid_rows" => "1", "invalid_rows" => "1", "trace_id" => "trace_1"
        )
      ]
    )
    batch_id = batches.first.fetch("id")
    expect(query("SELECT job_id, job_batch_id, row_number, code, severity, resolution_status, trace_id FROM quarantine_records")).to eq(
      [
        {
          "job_id" => "job_1", "job_batch_id" => batch_id, "row_number" => "3", "code" => "empty_row",
          "severity" => "warning", "resolution_status" => "open", "trace_id" => "trace_1"
        }
      ]
    )
    artifacts = query("SELECT job_id, artifact_type, status FROM job_artifacts")
    expect(artifacts.map { |row| row.values_at("job_id", "artifact_type", "status") }).to match_array(
      SgWorker::Runtime::ArtifactWriter::ARTIFACTS.map { |type| ["job_1", type, "available"] }
    )
    expect(query("SELECT action, auditable_type, auditable_id, trace_id FROM audit_events")).to match_array(
      [
        { "action" => "worker.job.processing_started", "auditable_type" => "Job", "auditable_id" => "job_1", "trace_id" => "trace_1" },
        { "action" => "worker.job.quarantined", "auditable_type" => "Job", "auditable_id" => "job_1", "trace_id" => "trace_1" }
      ]
    )
    expect(query("SELECT event_type, organization_id, resource_type, resource_id, severity FROM realtime_events")).to match_array(
      [
        {
          "event_type" => "worker.job.processing_started", "organization_id" => "org_1",
          "resource_type" => "Job", "resource_id" => "job_1", "severity" => "info"
        },
        {
          "event_type" => "job.quarantined_with_warnings", "organization_id" => "org_1",
          "resource_type" => "Job", "resource_id" => "job_1", "severity" => "warning"
        }
      ]
    )
    expect(job).to eq("status" => "quarantined_with_warnings", "quarantined_records_count" => "1", "error_code" => nil, "error_category" => nil)
    expect(snapshot).to eq(
      "job_id" => "job_1", "upload_id" => "upload_1", "organization_id" => "org_1",
      "status" => "quarantined_with_warnings", "quarantined_records_count" => "1"
    )
  end

  it "completes a clean file with a loaded batch and no quarantine records" do
    clean_csv = "order_id,amount\n1,10\n"
    allow(storage).to receive(:read_object).and_return(clean_csv)
    query("UPDATE uploads SET byte_size = $1, checksum_sha256 = $2 WHERE id = 'upload_1'", [clean_csv.bytesize, Digest::SHA256.hexdigest(clean_csv)])

    expect(process).to eq(:processed)

    expect(query("SELECT status, input_rows, valid_rows, invalid_rows FROM job_batches")).to eq(
      [{ "status" => "loaded", "input_rows" => "1", "valid_rows" => "1", "invalid_rows" => "0" }]
    )
    expect(query("SELECT id FROM quarantine_records")).to be_empty
    expect(job).to include("status" => "completed", "quarantined_records_count" => "0")
    expect(snapshot).to include("status" => "completed", "quarantined_records_count" => "0")
  end

  it "returns :duplicate on a repeated event_id without duplicating any rows" do
    expect(process).to eq(:processed)
    counts_before = table_counts

    expect(process).to eq(:duplicate)

    expect(table_counts).to eq(counts_before)
    expect(storage).to have_received(:read_object).once
  end

  it "ignores the same event after the worker is killed in the middle of the file, and finishes it under a new event" do
    killed = Class.new(Exception) # rubocop:disable Lint/InheritException
    allow(storage).to receive(:read_object).and_raise(killed)
    expect { process }.to raise_error(killed)
    allow(storage).to receive(:read_object).and_return(csv)

    expect(process).to eq(:duplicate)
    expect(job).to include("status" => "processing")

    expect(process("event_id" => "event_2")).to eq(:processed)
    expect(job).to include("status" => "quarantined_with_warnings")
    expect(attempts.map { |row| [row["attempt_number"], row["status"]] }).to eq([%w[1 started], %w[2 succeeded]])
  end

  it "marks the attempt failed and retryable and releases the event reservation on a transient error" do
    allow(storage).to receive(:read_object).and_raise(SgWorker::TransientProcessingError, "storage timeout")

    expect { process }.to raise_error(SgWorker::TransientProcessingError, "storage timeout")

    expect(consumed_events).to be_empty
    expect(attempts).to eq(
      [
        {
          "job_id" => "job_1", "attempt_number" => "1", "operation" => described_class::OPERATION,
          "status" => "failed", "retryable" => "t", "error_code" => "transient_processing_error", "finished" => "t"
        }
      ]
    )
    expect(query("SELECT metadata->>'error_category' AS error_category FROM processing_attempts")).to eq(
      [{ "error_category" => "transient_infra" }]
    )
    expect(query("SELECT action FROM audit_events")).to include({ "action" => "worker.attempt.failed" })
    expect(job).to include("status" => "processing", "error_code" => nil)

    allow(storage).to receive(:read_object).and_return(csv)
    expect(process).to eq(:processed)
    expect(attempts.map { |row| [row["attempt_number"], row["status"]] }).to eq([%w[1 failed], %w[2 succeeded]])
  end

  it "records an operational warning when ClickHouse loading fails and keeps the job finished" do
    allow(warehouse_loader).to receive(:call).and_raise(SgWorker::Runtime::ClickhouseWarehouseLoader::Error, "clickhouse offline")

    expect(process).to eq(:processed)

    expect(job).to include("status" => "quarantined_with_warnings")
    expect(
      query("SELECT job_id, upload_id, code, message, status, severity, retry_count, trace_id, request_id FROM operational_warnings")
    ).to eq(
      [
        {
          "job_id" => "job_1", "upload_id" => "upload_1", "code" => "clickhouse_load_failed", "message" => "clickhouse offline",
          "status" => "open", "severity" => "warning", "retry_count" => "0", "trace_id" => "trace_1", "request_id" => "request_1"
        }
      ]
    )
  end

  it "records an artifact failure metric and audit event when artifact writing fails" do
    allow(storage).to receive(:write_object).and_raise(RuntimeError, "s3 write failed")

    expect(process).to eq(:processed)

    expect(job).to include("status" => "quarantined_with_warnings")
    expect(query("SELECT id FROM job_artifacts")).to be_empty
    expect(query("SELECT action FROM audit_events")).to include({ "action" => "worker.artifacts.failed" })
    expect(
      query("SELECT event_id, job_id, status, retry_count, moved_to_dlq, error_code, error_class, trace_id FROM worker_processing_metrics")
    ).to eq(
      [
        {
          "event_id" => "event_1:artifact_failed", "job_id" => "job_1", "status" => "artifact_failed", "retry_count" => "0",
          "moved_to_dlq" => "f", "error_code" => "artifact_generation_failed", "error_class" => "RuntimeError", "trace_id" => "trace_1"
        }
      ]
    )
  end

  it "rolls back the finalization transaction cleanly when an error occurs before commit" do
    insert("quarantine_records", id: "quarantine_existing", job_id: "job_1", code: "empty_row", message: "Old", trace_id: "trace_1")
    insert(
      "job_artifacts",
      id: "artifact_existing", job_id: "job_1", artifact_type: "quality_report", status: "available",
      storage_key: "artifacts/existing.json", filename: "existing.json", content_type: "application/json", trace_id: "trace_1"
    )
    allow(notifier).to receive(:emit_job_transition).and_raise(RuntimeError, "notifier offline")

    expect { process }.to raise_error(SgWorker::TransientProcessingError, "unexpected_processing_error: RuntimeError")

    expect(query("SELECT id FROM job_batches")).to be_empty
    expect(query("SELECT id, resolution_status FROM quarantine_records")).to eq(
      [{ "id" => "quarantine_existing", "resolution_status" => "open" }]
    )
    expect(query("SELECT id, status FROM job_artifacts")).to eq(
      [{ "id" => "artifact_existing", "status" => "available" }]
    )
    expect(query("SELECT id FROM worker_processing_metrics")).to be_empty
    expect(consumed_events).to be_empty
    expect(job).to eq("status" => "processing", "quarantined_records_count" => "0", "error_code" => nil, "error_category" => nil)
    expect(snapshot).to include("status" => "processing", "quarantined_records_count" => "0")
    expect(attempts).to match([hash_including("status" => "failed", "retryable" => "t", "error_code" => "unexpected_processing_error")])
    expect(query("SELECT action FROM audit_events").map { |row| row["action"] }).to match_array(
      %w[worker.job.processing_started worker.attempt.failed]
    )
  end

  it "waits on lock_job! when another connection holds a FOR UPDATE lock on the job" do
    query("UPDATE malware_scans SET status = 'pending' WHERE job_id = 'job_1'")

    result = run_against_open_transaction(-> { process }) do |connection|
      connection.exec("SELECT id FROM jobs WHERE id = 'job_1' FOR UPDATE")
      connection.exec("UPDATE malware_scans SET status = 'clean' WHERE job_id = 'job_1'")
    end

    expect(result).to eq(:processed)
    expect(job).to include("status" => "quarantined_with_warnings", "quarantined_records_count" => "1")
  end

  it "raises TerminalProcessingError when the job does not match the upload" do
    expect { process("job_id" => "job_unknown") }.to raise_error(SgWorker::TerminalProcessingError, "job_not_found_or_upload_mismatch")

    expect(consumed_events).to be_empty
    expect(attempts).to be_empty
  end

  def process(changes = {})
    event = {
      "event_id" => "event_1",
      "event_name" => "upload.received.v1",
      "upload_id" => "upload_1",
      "job_id" => "job_1",
      "trace_id" => "trace_1",
      "request_id" => "request_1",
      "correlation_id" => "correlation_1",
      "payload" => { "storage_key" => "uploads/orders_1.csv", "content_type" => "text/csv" }
    }
    processor.process(event.merge(changes), retry_count: 0)
  end

  def consumed_events
    query("SELECT event_id, event_name, job_id, upload_id, trace_id FROM worker_consumed_events")
  end

  def attempts
    query(<<~SQL)
      SELECT job_id, attempt_number, operation, status, retryable, error_code, finished_at IS NOT NULL AS finished
        FROM processing_attempts ORDER BY attempt_number
    SQL
  end

  def job
    query("SELECT status, quarantined_records_count, error_code, error_category FROM jobs WHERE id = 'job_1'").first
  end

  def snapshot
    query("SELECT job_id, upload_id, organization_id, status, quarantined_records_count FROM analytics_job_snapshots WHERE job_id = 'job_1'").first
  end

  def table_counts
    %w[
      worker_consumed_events processing_attempts job_batches quarantine_records
      job_artifacts audit_events realtime_events analytics_job_snapshots
    ].to_h { |table| [table, query("SELECT COUNT(*) AS count FROM #{table}").first.fetch("count").to_i] }
  end
end
