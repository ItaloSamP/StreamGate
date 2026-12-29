module Relay
  # core-relay: publishes without pause while there are batches, and looks again every second when idle.
  class Loop
    BATCH_SIZE = 100
    IDLE_SECONDS = 1

    def initialize(publisher: Messaging::RabbitPublisher.new)
      @publisher = publisher
      @stopping = false
    end

    def stop
      @stopping = true
    end

    def run
      publisher.open do
        until @stopping
          sleep IDLE_SECONDS if drain.zero? && !@stopping
        end
      end
    end

    private

    attr_reader :publisher

    def drain
      result = Rails.application.executor.wrap do
        OutboxDispatchPendingService.call(limit: BATCH_SIZE, publisher: publisher)
      end
      Rails.logger.info("relay.batch dispatched=#{result.dispatched} failed=#{result.failed}") if (result.dispatched + result.failed).positive?
      # A batch that published nothing is not followed at once by another.
      result.dispatched
    rescue StandardError => error
      # The relay outlives a database restart or a bad row: the rows are still pending.
      Rails.logger.error("relay.batch_failed class=#{error.class} message=#{error.message.to_s.lines.first.to_s.strip.first(200)}")
      0
    end
  end
end
