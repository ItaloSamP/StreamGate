# frozen_string_literal: true

require "timeout"

# Real Postgres with the schema loaded by Rails. Every example starts with empty tables.
module PostgresDatabase
  KEPT_TABLES = %w[schema_migrations ar_internal_metadata].freeze

  def self.included(group)
    group.before { truncate_tables }
  end

  def config
    @config ||= SgWorker::Config.new(env: ENV.to_h)
  end

  def db_client
    @db_client ||= SgWorker::Runtime::DbClient.new(config: config)
  end

  def query(sql, params = [])
    db_client.with_connection { |connection| connection.exec_params(sql, params).to_a }
  end

  def insert(table, attributes)
    row = { created_at: Time.now.utc, updated_at: Time.now.utc }.merge(attributes)
    query("INSERT INTO #{table} (#{row.keys.join(", ")}) VALUES (#{(1..row.size).map { |index| "$#{index}" }.join(", ")})", row.values)
  end

  # A user of org_1 with one upload and its job, all named with the same suffix.
  def insert_upload_with_job(suffix = "1", upload: {}, job: {})
    insert("users", id: "user_#{suffix}", email: "user_#{suffix}@example.com", full_name: "Operator", organization_id: "org_1")
    insert(
      "uploads",
      {
        id: "upload_#{suffix}", user_id: "user_#{suffix}", filename: "orders.csv", content_type: "text/csv", byte_size: 10,
        checksum_sha256: "registered", storage_key: "uploads/orders_#{suffix}.csv", trace_id: "trace_1"
      }.merge(upload)
    )
    insert("jobs", { id: "job_#{suffix}", upload_id: "upload_#{suffix}", requested_by_id: "user_#{suffix}", trace_id: "trace_1" }.merge(job))
  end

  # The block changes rows in an open transaction. It commits only when the action, on its own connection, is waiting for those rows.
  def run_against_open_transaction(action)
    blocked = nil
    db_client.with_connection do |connection|
      connection.exec("BEGIN")
      yield(connection)
      blocked = Thread.new(&action)
      blocked.report_on_exception = false
      wait_for_blocked_connection(connection.backend_pid, blocked)
      connection.exec("COMMIT")
      blocked.value
    ensure
      connection.exec("ROLLBACK") if connection.transaction_status == PG::PQTRANS_INTRANS
    end
  ensure
    join_thread(blocked)
  end

  private

  def wait_for_blocked_connection(blocker_pid, thread)
    waiting = <<~SQL
      SELECT 1 FROM pg_stat_activity
      WHERE datname = current_database() AND wait_event_type = 'Lock' AND $1 = ANY(pg_blocking_pids(pid))
    SQL
    Timeout.timeout(10, nil, "the action never waited for the open transaction") do
      loop do
        return unless query(waiting, [blocker_pid]).empty?

        unless thread.alive?
          thread.value
          raise "the action finished without waiting for the open transaction"
        end

        sleep(0.02)
      end
    end
  end

  def join_thread(thread)
    thread&.join(5)
  rescue StandardError
    nil
  end

  def truncate_tables
    raise "the postgres specs erase the database: its name must end in _test" unless config.postgres_db.end_with?("_test")

    tables = query("SELECT tablename FROM pg_tables WHERE schemaname = 'public'").map { |row| row.fetch("tablename") } - KEPT_TABLES
    raise "the Rails schema is not loaded" if tables.empty?

    query("TRUNCATE #{tables.join(", ")} CASCADE")
  end
end
