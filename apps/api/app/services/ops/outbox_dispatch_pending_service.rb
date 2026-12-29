# One relay batch. Rows stay locked until the commit, so two relays never take the same ones;
# a relay that dies before it leaves them pending, and they are published again.
class OutboxDispatchPendingService < ApplicationService
  Result = Struct.new(:dispatched, :failed, keyword_init: true)

  def initialize(limit: 100, publisher: Messaging::RabbitPublisher.new)
    @limit = limit
    @publisher = publisher
  end

  def call
    results = []
    IntegrationOutboxEvent.transaction do
      IntegrationOutboxEvent.ready.limit(limit).lock("FOR UPDATE SKIP LOCKED").to_a.each do |event|
        results << OutboxDispatchEventService.deliver(event, publisher)
        # With the broker away, waiting for a timeout per row would hold the locks for minutes.
        break if results.last.error.is_a?(Messaging::BrokerUnavailableError)
      end
    end

    dispatched = results.count(&:dispatched)
    Result.new(dispatched: dispatched, failed: results.size - dispatched)
  end

  private

  attr_reader :limit, :publisher
end

module Outbox
  DispatchPendingService = OutboxDispatchPendingService
end
