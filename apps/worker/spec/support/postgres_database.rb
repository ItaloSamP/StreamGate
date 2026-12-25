# frozen_string_literal: true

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

  private

  def truncate_tables
    raise "the postgres specs erase the database: its name must end in _test" unless config.postgres_db.end_with?("_test")

    tables = query("SELECT tablename FROM pg_tables WHERE schemaname = 'public'").map { |row| row.fetch("tablename") } - KEPT_TABLES
    raise "the Rails schema is not loaded" if tables.empty?

    query("TRUNCATE #{tables.join(", ")} CASCADE")
  end
end
