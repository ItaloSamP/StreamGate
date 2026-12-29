module Scheduler
  # Owners and intervals of spec 8.3. Tasks of later milestones (webhooks, deliveries, schedules,
  # cadence, demo purge) are added to this list.
  module Tasks
    OUTBOX_RETENTION = 30.days

    def self.all
      [
        Task.new(name: "file_retries", interval: 15, run: ->(_now) { Reconciliation::FileRetries.call }),
        Task.new(name: Reconciliation::StoppedQueues::TASK, interval: 60, run: lambda { |_now|
          Reconciliation::StalledFiles.call
          Reconciliation::StoppedQueues.call(Reconciliation::LostCommands.call)
        }),
        Task.new(name: "daily_cleanup", interval: 1.day.to_i, daily_hour: 3, run: ->(_now) { cleanup })
      ]
    end

    def self.cleanup
      cutoff = OUTBOX_RETENTION.ago
      IntegrationOutboxEvent.dispatched.where(dispatched_at: ...cutoff).in_batches.delete_all
      InboxMessage.where(processed_at: ...cutoff).in_batches.delete_all
      OperationalActionIdempotencyKey.where(expires_at: ...Time.current).in_batches.delete_all
    end
    private_class_method :cleanup
  end
end
