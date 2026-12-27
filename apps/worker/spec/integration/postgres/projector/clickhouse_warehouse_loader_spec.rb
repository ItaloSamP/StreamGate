# frozen_string_literal: true

require "time"
require "spec_helper"
require "support/postgres_database"

# ClickHouse is a double here: only the Postgres side is real.
RSpec.describe SgWorker::Runtime::ClickhouseWarehouseLoader, :postgres do
  include PostgresDatabase

  let(:client) { instance_double(SgWorker::Runtime::ClickhouseClient, execute: "", insert_json_each_row: "") }
  let(:loader) { described_class.new(config: config, client: client) }
  let(:parse_result) do
    SgWorker::Processing::CsvZipParser::ParseResult.new(
      input_rows: 1, valid_rows: 1, invalid_rows: 0, invalid_records: [], valid_records: [{ row_number: 1, payload: { "order_id" => "1" } }]
    )
  end

  it "describes the job with what Postgres has registered" do
    created_at = "2026-01-02 03:04:05"
    insert_upload_with_job(
      upload: { content_type: "application/zip" },
      job: { status: "completed", quarantined_records_count: 3, created_at: created_at }
    )

    load("job_1")

    registered = { job_id: "job_1", upload_id: "upload_1", organization_id: "org_1", source_type: "upload", content_type: "application/zip" }
    expected_created_at = Time.parse(created_at).utc.strftime("%Y-%m-%d %H:%M:%S")
    expect(client).to have_received(:insert_json_each_row).with(
      "streamgate_jobs",
      [hash_including(registered.merge(status: "completed", quarantined_records_count: 3, job_created_at: expected_created_at))]
    )
    expect(client).to have_received(:insert_json_each_row).with("streamgate_records", [hash_including(registered.merge(batch_id: "batch_1", row_number: 1))])
  end

  it "sends nothing for a job that is not in Postgres" do
    expect { load("job_unknown") }.to raise_error(described_class::Error, "job_context_not_found")
    expect(client).not_to have_received(:insert_json_each_row)
  end

  def load(job_id)
    ids = { job_id: job_id, upload_id: "upload_1", trace_id: "trace_1", request_id: "request_1" }
    db_client.with_connection { |connection| loader.call(connection: connection, ids: ids, batch_id: "batch_1", parse_result: parse_result) }
  end
end
