# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::JobSnapshot, :postgres do
  include PostgresDatabase

  before { insert_upload_with_job(job: { status: "processing", source_type: "connector", quarantined_records_count: 2, created_at: "2026-01-02 03:04:05" }) }

  it "copies the job and the organization of who requested it" do
    sync

    expect(snapshots).to eq(
      [
        {
          "id" => "ajs_job_1", "job_id" => "job_1", "upload_id" => "upload_1", "actor_id" => "user_1", "organization_id" => "org_1",
          "source_type" => "connector", "status" => "processing", "quarantined_records_count" => "2", "job_created_at" => "2026-01-02 03:04:05"
        }
      ]
    )
  end

  it "updates the same row when the job is synced again" do
    sync
    query("UPDATE jobs SET status = 'completed', quarantined_records_count = 0")
    sync

    expect(snapshots).to match([hash_including("id" => "ajs_job_1", "status" => "completed", "quarantined_records_count" => "0")])
  end

  it "writes nothing for an unknown job" do
    sync("job_unknown")

    expect(snapshots).to be_empty
  end

  it "leaves no row when the transaction of the caller is rolled back" do
    db_client.with_connection do |connection|
      connection.exec("BEGIN")
      described_class.sync(connection, "job_1")
      connection.exec("ROLLBACK")
    end

    expect(snapshots).to be_empty
  end

  it "keeps one row when two connections create it at the same time" do
    run_against_open_transaction(-> { sync }) { |connection| described_class.sync(connection, "job_1") }

    expect(snapshots.size).to eq(1)
  end

  def sync(job_id = "job_1")
    db_client.with_connection { |connection| described_class.sync(connection, job_id) }
  end

  def snapshots
    query(<<~SQL)
      SELECT id, job_id, upload_id, actor_id, organization_id, source_type, status, quarantined_records_count, job_created_at FROM analytics_job_snapshots
    SQL
  end
end
