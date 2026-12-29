require "test_helper"
require_relative "ops_test_support"

class OutboxRelayTest < ActiveSupport::TestCase
  include OpsTestSupport

  class Killed < Exception; end # rubocop:disable Lint/InheritException -- stands for the process dying

  test "publishes the pending batch in creation order and marks it after the publish" do
    second = outbox_event(created_at: 1.minute.ago)
    first = outbox_event(created_at: 2.minutes.ago)
    publisher = FakePublisher.new

    result = OutboxDispatchPendingService.call(publisher: publisher)

    assert_equal [ first.event_id, second.event_id ], publisher.published.pluck(:message_id)
    assert_equal 2, result.dispatched
    assert first.reload.dispatched?
    assert_not_nil first.dispatched_at
  end

  test "a failure postpones only that message, 5s doubling up to 5 minutes, and never drops it" do
    bad = good = publisher = nil
    delays = []
    freeze_time do
      bad = outbox_event(created_at: 2.minutes.ago)
      good = outbox_event
      publisher = FakePublisher.new(fail_on: bad.event_id)

      OutboxDispatchPendingService.call(publisher: publisher)
      assert good.reload.dispatched?

      12.times do
        delays << (bad.reload.available_at - Time.current).round
        travel delays.last - 1
        OutboxDispatchPendingService.call(publisher: publisher)
        assert_equal delays.size, bad.reload.attempts_count, "published before its time"
        travel 1
        OutboxDispatchPendingService.call(publisher: publisher)
      end
    end

    assert_equal [ 5, 10, 20, 40, 80, 160, 300, 300, 300, 300, 300, 300 ], delays
    assert bad.reload.pending?
    assert_includes bad.last_error, "broker down"
  end

  test "an unexpected error postpones only its row and does not undo the others" do
    before = outbox_event(created_at: 3.minutes.ago)
    broken = outbox_event(created_at: 2.minutes.ago)
    # Passes no validation: the row must be postponed even so.
    invalid = outbox_event(created_at: 1.minute.ago)
    invalid.update_columns(request_id: "")
    after = outbox_event
    publisher = FakePublisher.new
    publisher.define_singleton_method(:publish!) do |**message|
      raise "unexpected" if message[:message_id] == broken.event_id

      super(**message)
    end

    result = OutboxDispatchPendingService.call(publisher: publisher)

    assert_equal [ 2, 2 ], [ result.dispatched, result.failed ]
    assert [ before, after ].all? { |row| row.reload.dispatched? }
    [ broken, invalid ].each do |row|
      assert row.reload.pending?
      assert_equal 1, row.attempts_count
      assert row.available_at > Time.current
    end
  end

  test "the tenth failure in a row opens one alert for the organization of the file" do
    job = build_file
    stuck = scan_command_for(job, attempts_count: 8)
    orphan = outbox_event(attempts_count: 9)
    publisher = FakePublisher.new(fail_on: :all)

    counts = 3.times.map do
      [ stuck, orphan ].each { |row| row.update_columns(available_at: 1.second.ago) }
      OutboxDispatchPendingService.call(publisher: publisher)
      OperationalWarning.where(code: "outbox_message_stuck").count
    end

    assert_equal [ 0, 1, 1 ], counts
    warning = OperationalWarning.find_by!(code: "outbox_message_stuck")
    assert_equal [ job.id, job.organization_id, "error" ], [ warning.job_id, warning.organization_id, warning.severity ]
    assert stuck.reload.pending?
  end

  test "without a broker the batch ends at the first message instead of timing out on each" do
    rows = [ outbox_event(created_at: 1.minute.ago), outbox_event ]
    publisher = FakePublisher.new
    publisher.define_singleton_method(:publish!) { |**| raise Messaging::BrokerUnavailableError, "no route to broker" }

    result = OutboxDispatchPendingService.call(publisher: publisher)

    assert_equal 1, result.failed
    assert_equal [ 1, 0 ], rows.map { |row| row.reload.attempts_count }
    assert rows.all?(&:pending?)
  end

  test "dying between the publish and the mark repeats the message with the same id" do
    row = outbox_event
    publisher = FakePublisher.new
    dying = FakePublisher.new
    dying.define_singleton_method(:publish!) do |**message|
      publisher.publish!(**message)
      raise Killed
    end

    assert_raises(Killed) { OutboxDispatchPendingService.call(publisher: dying) }
    assert row.reload.pending?

    OutboxDispatchPendingService.call(publisher: publisher)

    assert_equal [ row.event_id, row.event_id ], publisher.published.pluck(:message_id)
    assert row.reload.dispatched?
  end
end
