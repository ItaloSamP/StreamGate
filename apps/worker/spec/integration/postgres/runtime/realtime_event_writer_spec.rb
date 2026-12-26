# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::RealtimeEventWriter, :postgres do
  include PostgresDatabase

  it "stores the event with its expiry and without secrets" do
    emit

    row = query("SELECT *, expires_at - occurred_at AS kept_for FROM realtime_events").first
    expect(row).to include(
      "event_type" => "job.completed", "organization_id" => "org_1", "resource_type" => "Job", "resource_id" => "job_1", "severity" => "info",
      "request_id" => "trace_1", "trace_id" => "trace_1", "kept_for" => "7 days"
    )
    expect(JSON.parse(row["payload"])).to eq("job_id" => "job_1", "nested" => [{ "access_token" => "[masked]" }])
  end

  it "does not interrupt the caller when the database refuses the event" do
    expect { emit(organization_id: nil) }.not_to raise_error
    expect(query("SELECT id FROM realtime_events")).to be_empty
  end

  def emit(organization_id: "org_1")
    db_client.with_connection do |connection|
      described_class.new(retention_days: 7).emit(
        connection: connection, event_type: "job.completed", organization_id: organization_id, resource_type: "Job", resource_id: "job_1",
        severity: "info", payload: { job_id: "job_1", nested: [{ access_token: "secret" }] }, request_id: nil, trace_id: "trace_1"
      )
    end
  end
end
