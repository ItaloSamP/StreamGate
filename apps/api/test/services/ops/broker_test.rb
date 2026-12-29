require "test_helper"
require_relative "ops_test_support"

# Against a real RabbitMQ: BROKER_TESTS=required with BROKER_HOST pointing at it.
class BrokerTest < ActiveSupport::TestCase
  include OpsTestSupport

  setup do
    skip "set BROKER_TESTS=required to run against RabbitMQ" unless ENV["BROKER_TESTS"] == "required"

    @session = Bunny.new(
      hostname: Rails.application.config.x.broker_host, username: Rails.application.config.x.broker_username,
      password: Rails.application.config.x.broker_password
    )
    @session.start
    @channel = @session.create_channel
    exchange = @channel.topic(Rails.application.config.x.broker_exchange, durable: true)
    @queue = @channel.queue("sg.test.#{SecureRandom.hex(6)}")
    @queue.bind(exchange, routing_key: "test.bound.v1")
  end

  teardown do
    @queue&.delete
    @session&.close
  end

  def received
    messages = []
    deadline = Time.now + 5
    loop do
      _delivery, properties, _payload = @queue.pop
      if properties
        messages << properties[:message_id]
      else
        break if messages.any? || Time.now > deadline

        sleep 0.05
      end
    end
    messages
  end

  test "marks a message only after the broker confirms it" do
    row = outbox_event("test.bound.v1")

    Messaging::RabbitPublisher.new.open do |publisher|
      OutboxDispatchPendingService.call(publisher: publisher)
    end

    assert row.reload.dispatched?
    assert_equal [ row.event_id ], received
  end

  test "keeps a message that no queue receives, and publishes the next ones" do
    lost = outbox_event("test.unbound.v1", created_at: 1.minute.ago)
    bound = outbox_event("test.bound.v1")

    Messaging::RabbitPublisher.new.open { |publisher| OutboxDispatchPendingService.call(publisher: publisher) }

    assert lost.reload.pending?
    assert_includes lost.last_error, "unroutable"
    assert bound.reload.dispatched?
  end

  test "keeps everything pending while the broker is unreachable" do
    rows = [ outbox_event("test.bound.v1", created_at: 1.minute.ago), outbox_event("test.bound.v1") ]

    result = OutboxDispatchPendingService.call(publisher: Messaging::RabbitPublisher.new(port: 1))

    assert_equal 1, result.failed
    assert rows.all? { |row| row.reload.pending? }
    assert_equal [ 1, 0 ], rows.map(&:attempts_count), "only the message that was tried is postponed"
  end

  test "reads the depth of a queue and reports an absent one as unknown" do
    publisher = Messaging::RabbitPublisher.new
    publisher.publish!(routing_key: "test.bound.v1", payload: { event_id: "e" }, message_id: "e")

    assert_equal 1, publisher.message_count(@queue.name)
    assert_nil publisher.message_count("sg.test.absent.#{SecureRandom.hex(4)}")
  end
end
