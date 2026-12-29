# Health checks of core-relay and core-consumer. Plain pg, without booting Rails: a container
# health check must not add a second application to its memory limit. Returns nil when healthy.
module CoreHealth
  PENDING_LIMIT_SECONDS = 60
  LATE_INTERVALS = 3
  # Recorded by Reconciliation::StoppedQueues on the second check in a row.
  STOPPED_QUEUES = /\AReconciliation::StoppedQueues::Confirmed: /

  def self.relay(connection)
    age = connection.exec(<<~SQL)[0]["age"]
      SELECT EXTRACT(EPOCH FROM timezone('utc', now()) - MIN(created_at))::int AS age
        FROM integration_outbox_events WHERE status = 'pending'
    SQL
    "oldest pending message: #{age.to_i}s" if age.to_i > PENDING_LIMIT_SECONDS
  end

  def self.consumer(connection)
    rows = connection.exec(<<~SQL).to_a
      SELECT task, last_error, next_run_at < timezone('utc', now()) - make_interval(secs => interval_seconds * #{LATE_INTERVALS}) AS late
        FROM scheduled_runs
    SQL
    return "no task has run yet" if rows.empty?

    late = rows.select { |row| [ true, "t" ].include?(row["late"]) }.map { |row| row["task"] }
    return "late tasks: #{late.join(', ')}" if late.any?

    stopped = rows.filter_map { |row| row["last_error"].to_s[STOPPED_QUEUES] && row["last_error"].sub(STOPPED_QUEUES, "") }
    "stopped queues: #{stopped.join(', ')}" if stopped.any?
  end
end
