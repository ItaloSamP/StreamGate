# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::DbClient, :postgres do
  include PostgresDatabase

  before { insert_upload_with_job }

  it "records the metric of a message" do
    record_metric

    expect(metrics).to eq(
      [
        {
          "event_id" => "event_1", "job_id" => "job_1", "status" => "dlq", "retry_count" => "3", "moved_to_dlq" => "t",
          "processing_latency_ms" => "25", "error_code" => "max_retries_exceeded", "error_class" => "RuntimeError", "trace_id" => "trace_1"
        }
      ]
    )
  end

  it "records one metric for each delivery of the same message" do
    2.times { record_metric }

    expect(metrics.map { |row| row["event_id"] }).to eq(%w[event_1 event_1])
  end

  it "does not interrupt the message when the database refuses the metric" do
    expect { record_metric(job_id: "job_unknown") }.not_to raise_error
    expect(metrics).to be_empty
  end

  it "closes the connection and discards the open transaction when the block fails" do
    used = nil

    expect do
      db_client.with_connection do |connection|
        used = connection
        connection.exec("BEGIN")
        connection.exec("UPDATE jobs SET status = 'failed'")
        raise "interrupted"
      end
    end.to raise_error("interrupted")

    expect(used).to be_finished
    expect(query("SELECT status FROM jobs")).to eq([{ "status" => "pending" }])
  end

  def record_metric(job_id: "job_1")
    db_client.record_processing_metric(
      event_id: "event_1", job_id: job_id, status: "dlq", retry_count: 3, moved_to_dlq: true, processing_latency_ms: 25,
      trace_id: "trace_1", error_code: "max_retries_exceeded", error_class: "RuntimeError"
    )
  end

  def metrics
    query(<<~SQL)
      SELECT event_id, job_id, status, retry_count, moved_to_dlq, processing_latency_ms, error_code, error_class, trace_id FROM worker_processing_metrics
    SQL
  end
end
