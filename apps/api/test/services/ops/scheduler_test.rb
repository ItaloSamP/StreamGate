require "test_helper"
require_relative "ops_test_support"

class SchedulerTest < ActiveSupport::TestCase
  include OpsTestSupport

  # Advisory locks belong to a database session, so replicas need their own connections.
  self.use_transactional_tests = false

  setup { ScheduledRun.delete_all }
  teardown { ScheduledRun.delete_all }

  def task(name: "probe", interval: 15, daily_hour: nil, &block)
    Scheduler::Task.new(name: name, interval: interval, daily_hour: daily_hour, run: block || ->(_now) { })
  end

  test "two replicas run each task once per interval" do
    runs = Queue.new
    started = Queue.new
    release = Queue.new
    slow = task { |_now| runs << 1; started << 1; release.pop }
    now = Time.current

    first = Thread.new { Scheduler::Runner.new(tasks: [ slow ]).tick(now: now) }
    started.pop
    Scheduler::Runner.new(tasks: [ slow ]).tick(now: now) # the lock is held
    release << 1
    first.join
    Scheduler::Runner.new(tasks: [ slow ]).tick(now: now + 14) # not due yet
    assert_equal 1, runs.size

    release << 1
    Scheduler::Runner.new(tasks: [ slow ]).tick(now: now + 15)
    assert_equal 2, runs.size
  end

  test "records start, end, error and next run, and a failing task does not stop the others" do
    ran = []
    runner = Scheduler::Runner.new(tasks: [ task(name: "broken") { |_now| raise "boom" }, task(name: "fine") { |_now| ran << 1 } ])
    now = Time.current.change(usec: 0)

    runner.tick(now: now)

    broken = ScheduledRun.find("broken")
    assert_equal "RuntimeError: boom", broken.last_error
    assert_equal now, broken.last_started_at
    assert_not_nil broken.last_finished_at
    assert_equal now + 15, broken.next_run_at
    assert_equal [ 1 ], ran
    assert_nil ScheduledRun.find("fine").last_error
  end

  test "a daily task missed while the machine was off runs once at start" do
    runs = []
    daily = task(name: "daily", interval: 86_400, daily_hour: 3) { |now| runs << now }
    ScheduledRun.create!(task: "daily", interval_seconds: 86_400, next_run_at: Time.utc(2026, 12, 20, 3))
    boot = Time.utc(2026, 12, 24, 14, 30)

    runner = Scheduler::Runner.new(tasks: [ daily ])
    runner.tick(now: boot)
    runner.tick(now: boot + 60)

    assert_equal [ boot ], runs
    assert_equal Time.utc(2026, 12, 25, 3), ScheduledRun.find("daily").next_run_at
  end

  test "health fails on a late task and on a message pending for more than 60 seconds" do
    connection = ActiveRecord::Base.connection.raw_connection
    IntegrationOutboxEvent.delete_all
    assert_match(/no task/, CoreHealth.consumer(connection))

    ScheduledRun.create!(task: "probe", interval_seconds: 15, next_run_at: 40.seconds.ago)
    assert_nil CoreHealth.consumer(connection)
    ScheduledRun.find("probe").update!(next_run_at: 50.seconds.ago)
    assert_match(/probe/, CoreHealth.consumer(connection))

    assert_nil CoreHealth.relay(connection)
    row = outbox_event(created_at: 50.seconds.ago)
    assert_nil CoreHealth.relay(connection)
    row.update!(created_at: 90.seconds.ago)
    assert_match(/pending/, CoreHealth.relay(connection))
  ensure
    IntegrationOutboxEvent.delete_all
  end

  test "registers the tasks of the spec with their intervals" do
    assert_equal({ "file_retries" => 15, "reconciliation" => 60, "daily_cleanup" => 86_400 },
                 Scheduler::Tasks.all.to_h { |entry| [ entry.name, entry.interval ] })
  end

  test "the daily cleanup removes only published outbox rows older than 30 days" do
    old = outbox_event(status: "dispatched", dispatched_at: 31.days.ago)
    recent = outbox_event(status: "dispatched", dispatched_at: 29.days.ago)
    pending = outbox_event(created_at: 40.days.ago)

    Scheduler::Tasks.all.find { |entry| entry.name == "daily_cleanup" }.run.call(Time.current)

    assert_equal [ recent.id, pending.id ].sort, IntegrationOutboxEvent.where(id: [ old.id, recent.id, pending.id ]).ids.sort
  ensure
    IntegrationOutboxEvent.delete_all
  end
end
