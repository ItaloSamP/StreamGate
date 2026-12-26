# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::ArtifactWriter, :postgres do
  include PostgresDatabase

  let(:stored) { {} }
  let(:storage) { instance_double(SgWorker::Runtime::StorageClient) }
  let(:writer) { described_class.new(storage_client: storage, logger: Logger.new(nil), retention_days: 7) }
  let(:parse_result) do
    SgWorker::Processing::CsvZipParser::ParseResult.new(input_rows: 2, valid_rows: 1, invalid_rows: 1, invalid_records: [{ row_number: 2, code: "empty_row" }])
  end

  before do
    insert_upload_with_job
    allow(storage).to receive(:write_object) { |storage_key:, body:, **| stored[storage_key] = body }
  end

  it "registers each stored file with its size, checksum and expiry" do
    write

    rows = query("SELECT *, metadata->>'batch_id' AS batch_id, date_trunc('minute', expires_at - created_at) AS kept_for FROM job_artifacts")
    expect(rows.map { |row| row["artifact_type"] }).to match_array(described_class::ARTIFACTS)
    rows.each do |row|
      body = stored.fetch(row["storage_key"])
      expect(row).to include(
        "job_id" => "job_1", "status" => "available", "byte_size" => body.bytesize.to_s, "checksum_sha256" => Digest::SHA256.hexdigest(body),
        "content_type" => "application/json", "trace_id" => "trace_1", "request_id" => "request_1", "batch_id" => "batch_1", "kept_for" => "7 days"
      )
    end
    expect(query("SELECT event_id, job_id, status, error_code FROM worker_processing_metrics")).to match_array(
      described_class::ARTIFACTS.map do |type|
        { "event_id" => "event_1:#{type}", "job_id" => "job_1", "status" => "artifact_generated", "error_code" => type }
      end
    )
  end

  it "raises when the database refuses the file" do
    expect { write(job_id: "job_unknown") }.to raise_error(PG::ForeignKeyViolation)
    expect(artifact_count).to eq(0)
  end

  it "leaves no row when the storage fails halfway and the caller rolls back" do
    calls = 0
    allow(storage).to receive(:write_object) { raise "storage offline" if (calls += 1) == 2 }

    db_client.with_connection do |connection|
      connection.exec("BEGIN")
      expect { write(connection: connection) }.to raise_error("storage offline")
      expect(connection.exec("SELECT id FROM job_artifacts").ntuples).to eq(1)
      connection.exec("ROLLBACK")
    end

    expect(artifact_count).to eq(0)
  end

  def write(job_id: "job_1", connection: nil)
    return db_client.with_connection { |opened| write(job_id: job_id, connection: opened) } if connection.nil?

    ids = { job_id: job_id, upload_id: "upload_1", event_id: "event_1", trace_id: "trace_1", request_id: "request_1", correlation_id: "correlation_1" }
    writer.call(connection: connection, ids: ids, batch_id: "batch_1", status: "completed", parse_result: parse_result)
  end

  def artifact_count
    query("SELECT id FROM job_artifacts").size
  end
end
