# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::UploadScanRequestedProcessor, :postgres do
  include PostgresDatabase

  let(:csv) { "order_id,amount\n1,10\n" }
  let(:verdict) { SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Test") }
  let(:scanner) { instance_double(SgWorker::Runtime::MalwareScanner, scan_io: verdict) }
  let(:storage) { instance_double(SgWorker::Runtime::StorageClient, read_object: csv) }
  let(:processor) { described_class.new(config: config, db_client: db_client, storage_client: storage, scanner: scanner, logger: Logger.new(nil)) }

  before do
    insert_upload_with_job(upload: { byte_size: csv.bytesize, checksum_sha256: Digest::SHA256.hexdigest(csv) })
    insert("malware_scans", id: "scan_1", upload_id: "upload_1", job_id: "job_1", status: "pending", trace_id: "trace_1")
    insert_artifact { |sql, values| query(sql, values) }
  end

  it "blocks an infected file and leaves the trail of the decision" do
    expect(process).to eq(:quarantined)

    expect(state).to eq(scan: "infected", upload: "quarantined", job: "failed", artifacts: %w[expired])
    expect(query("SELECT signature FROM malware_scans")).to eq([{ "signature" => "Test" }])
    expect(query("SELECT job_id, upload_id, code, severity, status FROM operational_warnings"))
      .to eq([{ "job_id" => "job_1", "upload_id" => "upload_1", "code" => "malware_detected", "severity" => "error", "status" => "open" }])
    expect(query("SELECT action, auditable_type, auditable_id, metadata->>'signature' AS signature FROM audit_events"))
      .to eq([{ "action" => "upload.scan.infected", "auditable_type" => "Upload", "auditable_id" => "upload_1", "signature" => "[REDACTED]" }])
    expect(query("SELECT event_type, organization_id, resource_id FROM realtime_events"))
      .to eq([{ "event_type" => "upload.scan.infected", "organization_id" => "org_1", "resource_id" => "upload_1" }])
  end

  it "keeps the file blocked when the message is repeated and the antivirus no longer finds the malware" do
    process
    allow(scanner).to receive(:scan_io).and_return(SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil))
    process

    expect(state).to eq(scan: "infected", upload: "quarantined", job: "failed", artifacts: %w[expired])
  end

  it "undoes the whole quarantine when the database refuses one of its rows" do
    # The record of the event is the first row that needs the trace: the verdict, the upload, the job and the artifacts were already changed.
    expect { process("trace_id" => nil) }.to raise_error(PG::NotNullViolation, /worker_consumed_events/)

    expect(state).to eq(scan: "scanning", upload: "registered", job: "pending", artifacts: %w[available])
    expect(query("SELECT id FROM analytics_job_snapshots")).to be_empty
  end

  it "expires the artifacts of a job that another connection was finishing" do
    run_against_open_transaction(-> { process }) do |connection|
      connection.exec("SELECT id FROM jobs WHERE id = 'job_1' FOR UPDATE")
      insert_artifact("artifact_2") { |sql, values| connection.exec_params(sql, values) }
      connection.exec("UPDATE jobs SET status = 'completed' WHERE id = 'job_1'")
    end

    expect(state).to eq(scan: "infected", upload: "quarantined", job: "failed", artifacts: %w[expired expired])
  end

  it "records the refusal of a file that was replaced" do
    allow(storage).to receive(:read_object).and_return("replaced")

    expect { process }.to raise_error(SgWorker::FileNotClearedError, "checksum_mismatch")

    expect(state).to include(scan: "error", job: "failed")
    expect(query("SELECT action, metadata->>'error_code' AS error_code FROM audit_events"))
      .to eq([{ "action" => "upload.scan.refused", "error_code" => "checksum_mismatch" }])
  end

  it "records why the scan stopped and leaves the job open when the antivirus is unavailable" do
    allow(scanner).to receive(:scan_io).and_raise(SgWorker::TransientProcessingError, "timeout")

    expect { process }.to raise_error(SgWorker::TransientProcessingError)

    expect(query("SELECT status, signature FROM malware_scans")).to eq([{ "status" => "error", "signature" => "scanner_unavailable" }])
    expect(state).to include(job: "pending")
  end

  it "refuses a message about an unknown upload" do
    expect { process("upload_id" => "upload_unknown") }.to raise_error(SgWorker::TerminalProcessingError, "upload_not_found")
    expect(state).to include(scan: "pending")
  end

  def process(changes = {})
    event = {
      "event_id" => "event_1", "event_name" => "upload.scan.requested.v1", "upload_id" => "upload_1", "job_id" => "job_1", "trace_id" => "trace_1",
      "payload" => { "storage_key" => "uploads/orders_1.csv", "checksum_sha256" => "x", "content_type" => "text/csv", "byte_size" => 1 }
    }
    processor.process(event.merge(changes), retry_count: 0)
  end

  def insert_artifact(id = "artifact_1")
    yield(<<~SQL, [id])
      INSERT INTO job_artifacts (id, job_id, artifact_type, status, storage_key, filename, content_type, trace_id, created_at, updated_at)
      VALUES ($1, 'job_1', 'quality_report', 'available', 'artifacts/report.json', 'report.json', 'application/json', 'trace_1', NOW(), NOW())
    SQL
  end

  def state
    {
      scan: query("SELECT status FROM malware_scans").first["status"],
      upload: query("SELECT status FROM uploads").first["status"],
      job: query("SELECT status FROM jobs").first["status"],
      artifacts: query("SELECT status FROM job_artifacts").map { |row| row["status"] }
    }
  end
end
