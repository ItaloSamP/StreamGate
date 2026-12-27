# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::OperationalNotifier, :postgres do
  include PostgresDatabase

  let(:ids) { { job_id: "job_1", upload_id: "upload_1", event_id: "event_1", trace_id: "trace_1", request_id: "request_1" } }

  before { insert_upload_with_job }

  it "stores the notification and one delivery for each enabled channel" do
    insert_setting(in_app_enabled: true, email_enabled: true, webhook_enabled: true)

    emit

    notification = query("SELECT *, metadata->>'status' AS job_status, expires_at - created_at AS kept_for FROM notifications").first
    expect(notification).to include(
      "recipient_id" => "user_1", "event_name" => "job.completed", "title" => "Job concluido", "body" => "Pronto", "job_status" => "completed",
      "trace_id" => "trace_1", "request_id" => "request_1", "status" => "unread", "kept_for" => "7 days"
    )
    expect(deliveries).to eq(
      %w[email webhook].map do |channel|
        {
          "channel" => channel, "notification_id" => notification["id"], "notification_setting_id" => "setting_1",
          "status" => "pending", "event_name" => "job.completed", "job_id" => "job_1"
        }
      end
    )
  end

  it "stores a delivery without a notification when the user turned the in-app channel off" do
    insert_setting(in_app_enabled: false, webhook_enabled: true)

    emit

    expect(query("SELECT id FROM notifications")).to be_empty
    expect(deliveries).to match([hash_including("channel" => "webhook", "notification_id" => nil)])
  end

  it "stores nothing for a user without settings" do
    emit

    expect(query("SELECT id FROM notifications")).to be_empty
    expect(deliveries).to be_empty
  end

  it "raises when the database refuses the notification, and the rollback of the caller leaves nothing" do
    insert_setting(webhook_enabled: true)

    db_client.with_connection do |connection|
      connection.exec("BEGIN")
      emit(connection)
      expect { emit(connection, ids.merge(trace_id: nil)) }.to raise_error(PG::NotNullViolation)
      connection.exec("ROLLBACK")
    end

    expect(query("SELECT id FROM notifications")).to be_empty
    expect(deliveries).to be_empty
  end

  def insert_setting(channels)
    insert("notification_settings", { id: "setting_1", user_id: "user_1" }.merge(channels))
  end

  def emit(connection = nil, event_ids = ids)
    return db_client.with_connection { |opened| emit(opened, event_ids) } if connection.nil?

    described_class.new(retention_days: 7).emit_job_transition(
      connection: connection, ids: event_ids, status: "completed", event_name: "job.completed", title: "Job concluido", body: "Pronto"
    )
  end

  def deliveries
    query(<<~SQL)
      SELECT channel, notification_id, notification_setting_id, status, event_name, payload->'metadata'->>'job_id' AS job_id
        FROM webhook_deliveries ORDER BY channel
    SQL
  end
end
