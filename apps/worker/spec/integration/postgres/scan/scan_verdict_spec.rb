# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::ScanVerdict, :postgres do
  include PostgresDatabase

  let(:ids) { { upload_id: "upload_1", job_id: "job_1", trace_id: "trace_1", request_id: "request_1" } }

  before { insert_upload_with_job }

  it "creates the verdict with the identifiers of the message" do
    record("clean")

    expect(query("SELECT upload_id, job_id, status, trace_id, request_id, scanned_at IS NOT NULL AS dated FROM malware_scans")).to eq(
      [{ "upload_id" => "upload_1", "job_id" => "job_1", "status" => "clean", "trace_id" => "trace_1", "request_id" => "request_1", "dated" => "t" }]
    )
  end

  it "keeps one verdict when the message is repeated" do
    2.times { record("clean") }

    expect(statuses).to eq(%w[clean])
  end

  it "refuses a verdict for a job that does not exist" do
    expect { record("clean", ids.merge(job_id: "job_unknown")) }.to raise_error(PG::ForeignKeyViolation)
    expect(statuses).to be_empty
  end

  it "fails the job and its snapshot when the file is refused" do
    refuse

    expect(statuses).to eq(%w[error])
    expect(query("SELECT status, error_code, error_category FROM jobs"))
      .to eq([{ "status" => "failed", "error_code" => "archive_encrypted", "error_category" => "validation" }])
    expect(query("SELECT status FROM analytics_job_snapshots")).to eq([{ "status" => "failed" }])
  end

  it "leaves the verdict and the job as they were when the transaction of the caller is rolled back" do
    record("clean")

    db_client.with_connection do |connection|
      connection.exec("BEGIN")
      described_class.refuse(connection, ids, "archive_encrypted")
      connection.exec("ROLLBACK")
    end

    expect(statuses).to eq(%w[clean])
    expect(query("SELECT status FROM jobs")).to eq([{ "status" => "pending" }])
  end

  it "keeps the infected verdict that another connection was writing while the file was refused" do
    record("pending")

    run_against_open_transaction(-> { refuse }) { |connection| described_class.record(connection, ids, "infected") }

    expect(statuses).to eq(%w[infected])
  end

  def record(status, verdict_ids = ids)
    db_client.with_connection { |connection| described_class.record(connection, verdict_ids, status) }
  end

  def refuse
    db_client.with_connection { |connection| described_class.refuse(connection, ids, "archive_encrypted") }
  end

  def statuses
    query("SELECT status FROM malware_scans").map { |row| row["status"] }
  end
end
