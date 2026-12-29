module Scheduler
  # An advisory lock per task keeps two replicas from running the same one; scheduled_runs keeps
  # the last start, end, error and the next run.
  class Runner
    LOCK_NAMESPACE = 8_301

    def initialize(tasks: Tasks.all)
      @tasks = tasks
    end

    def tick(now: Time.current)
      # Never cached: a cached answer of the lock would be repeated instead of asked again.
      ActiveRecord::Base.uncached do
        tasks.each { |task| with_lock(task) { run_if_due(task, now) } }
      end
    end

    private

    attr_reader :tasks

    def with_lock(task)
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        key = "#{LOCK_NAMESPACE}, hashtext(#{connection.quote(task.name)})"
        next unless connection.select_value("SELECT pg_try_advisory_lock(#{key})")

        begin
          yield
        ensure
          connection.select_value("SELECT pg_advisory_unlock(#{key})")
        end
      end
    end

    def run_if_due(task, now)
      run = ScheduledRun.find_by(task: task.name) ||
            ScheduledRun.create!(task: task.name, interval_seconds: task.interval, next_run_at: now)
      return if run.next_run_at > now

      late = now - run.next_run_at
      Rails.logger.warn("scheduler.late task=#{task.name} seconds=#{late.round}") if late > 3 * task.interval
      run.update!(interval_seconds: task.interval, last_started_at: now)
      error = execute(task, now)
      # A long task is measured by the real clock, not by the tick that started it.
      finished = [ Time.current, now ].max
      run.update!(last_finished_at: finished, last_error: error, next_run_at: task.next_run_after(now))
    end

    def execute(task, now)
      task.run.call(now)
      nil
    rescue StandardError => error
      Rails.logger.error("scheduler.failed task=#{task.name} class=#{error.class}")
      "#{error.class}: #{error.message}".first(500)
    end
  end
end
