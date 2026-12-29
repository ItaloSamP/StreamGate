module Reconciliation
  # A queue found stopped in two checks in a row is an unhealthy service, not a failure of the
  # files in it. The scheduler records the error in scheduled_runs, where the next check and the
  # health check (CoreHealth) read it.
  class StoppedQueues < ApplicationService
    class Suspected < StandardError; end
    class Confirmed < StandardError; end

    TASK = "reconciliation".freeze
    RECORDED = /\A#{name}::(?:Suspected|Confirmed): (.*)\z/

    def initialize(queues)
      @queues = queues
    end

    def call
      return if queues.empty?

      confirmed = queues & seen_before
      raise Suspected, queues.join(", ") if confirmed.empty?

      Rails.logger.error("reconciliation.queue_stopped queues=#{confirmed.join(',')}")
      raise Confirmed, confirmed.join(", ")
    end

    private

    attr_reader :queues

    def seen_before
      ScheduledRun.find_by(task: TASK)&.last_error.to_s[RECORDED, 1].to_s.split(", ")
    end
  end
end
