require "test_helper"

class StageStartedSubscriptionTest < ActiveSupport::TestCase
  class FakeChannel
    attr_reader :answers

    def initialize
      @answers = []
    end

    def ack(_tag)
      answers << :ack
    end

    def nack(_tag, _multiple, requeue)
      answers << (requeue ? :requeue : :dlq)
    end
  end

  def handle(body, &consumer)
    channel = FakeChannel.new
    subscription = StageStartedSubscription.new
    subscription.define_singleton_method(:sleep) { |_seconds| }
    original = StageStartedConsumer.method(:call)
    StageStartedConsumer.define_singleton_method(:call, &consumer) if consumer
    subscription.send(:handle, channel, 1, body)
    channel.answers
  ensure
    StageStartedConsumer.define_singleton_method(:call, original) if consumer
  end

  test "sends to the DLQ what can never be applied" do
    invalid_utf8 = %({"event_name":"asset.stage_started.v1","event_id":"\xFF","job_id":"j","upload_id":"u","payload":{"stage":"scan","attempt":1}}).b

    assert_equal [ :dlq ], handle(invalid_utf8)
    assert_equal [ :dlq ], handle("{")
    assert_equal [ :dlq ], handle("{}".b)
    assert_equal [ :dlq ], handle("{}") { |_message| raise ArgumentError, "bad value" }
  end

  test "gives back to the queue only what the database could not take" do
    assert_equal [ :requeue ], handle("{}") { |_message| raise ActiveRecord::ConnectionNotEstablished }
    assert_equal [ :ack ], handle("{}") { |_message| :applied }
  end
end
