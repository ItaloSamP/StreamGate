# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

# ClickHouse is a double here: only the Postgres side is real.
RSpec.describe SgWorker::Runtime::ClickhouseBackfill, :postgres do
  include PostgresDatabase

  let(:sent) { [] }
  let(:client) { instance_double(SgWorker::Runtime::ClickhouseClient, execute: "") }
  let(:loader) { SgWorker::Runtime::ClickhouseWarehouseLoader.new(config: config, client: client) }
  let(:backfill) { described_class.new(config: config, db_client: db_client, loader: loader) }

  before do
    allow(client).to receive(:insert_json_each_row) { |table, rows| sent << [table, rows] }
    insert_upload_with_job("1", job: { status: "completed", request_id: "request_1" })
    insert_upload_with_job("2")
    db_client.with_connection { |connection| SgWorker::Runtime::JobSnapshot.sync(connection, "job_1") }
    insert_batch("batch_b", "job_1", 2, valid_rows: 1, invalid_rows: 1)
    insert_batch("batch_a", "job_1", 1, valid_rows: 1, invalid_rows: 0)
    insert_batch("batch_c", "job_2", 1, valid_rows: 1, invalid_rows: 0)
  end

  it "sends every batch of the jobs that have a snapshot, in batch order" do
    expect(backfill.call).to eq(2)

    expect(rows("streamgate_jobs")).to match(
      [1, 2].map do |input_rows|
        hash_including(job_id: "job_1", organization_id: "org_1", status: "completed", input_rows: input_rows, trace_id: "trace_1", request_id: "request_1")
      end
    )
    expect(rows("streamgate_records").map { |row| row.values_at(:batch_id, :record_status) })
      .to eq([%w[batch_a valid], %w[batch_b valid], %w[batch_b invalid]])
  end

  it "sends the same rows when it runs again" do
    backfill.call
    first_run = sent.dup
    sent.clear
    backfill.call

    expect(sent).to eq(first_run)
  end

  def insert_batch(id, job_id, number, valid_rows:, invalid_rows:)
    insert(
      "job_batches",
      id: id, job_id: job_id, batch_number: number, input_rows: valid_rows + invalid_rows,
      valid_rows: valid_rows, invalid_rows: invalid_rows, trace_id: "trace_1"
    )
  end

  def rows(table)
    sent.select { |name, _| name == table }.flat_map(&:last)
  end
end
