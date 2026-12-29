module Reconciliation
  # A file that waits for more than 15 minutes while its queue is empty and the worker is idle lost
  # its command: the same outbox row is published again, and no attempt is spent.
  # A command consumed again and again without effect (rejected, or never recorded) fails the file.
  # Returns the queues that hold such files without being empty: nobody is consuming them.
  class LostCommands < ApplicationService
    WAIT = 15.minutes
    MAX_REPUBLISHES = 3
    REPUBLISHED_HEADER = "x-republished".freeze

    def initialize(queue_depth: nil)
      @queue_depth = queue_depth
    end

    def call
      waiting, running = active_files.partition { |_job, stage| stage.started_at.nil? }
      # One worker thread serves every queue, and each queue may have handed it one message in
      # advance, which the broker no longer counts: while any stage runs, all the others wait.
      return [] if running.any?

      by_queue = waiting.filter_map { |job, stage| overdue_command(job, stage) }.group_by { |_job, _command, queue| queue }
      return [] if by_queue.empty?

      with_depth { |depth| stopped_queues(by_queue, depth) }
    end

    private

    def active_files
      Job.where(status: FileStage::ACTIVE_STATUSES).find_each.map { |job| [ job, FileStage.of(job) ] }
    end

    def overdue_command(job, stage)
      command = command_for(job)
      [ job, command, queue_for(stage, command) ] if command && old_enough?(command, stage)
    end

    def stopped_queues(by_queue, depth)
      by_queue.filter_map do |queue, files|
        # An absent queue (nil) has no consumer either.
        next queue unless depth.call(queue)&.zero?

        files.each { |job, _command, _queue| republish(job.id) }
        nil
      end
    end

    # Read again under the lock: the worker may have started the file since the first look.
    def republish(job_id)
      ApplicationRecord.transaction do
        job = Job.lock("FOR UPDATE SKIP LOCKED").find_by(id: job_id)
        stage = job && FileStage.of(job)
        next unless stage && stage.started_at.nil?

        _job, command = overdue_command(job, stage)
        next if command.nil?

        times = command.headers.fetch(REPUBLISHED_HEADER, 0).to_i
        next StalledFiles.fail_file(job, stage, "#{stage.name}_command_unprocessed") if times >= MAX_REPUBLISHES

        # created_at restarts so the health check does not count the old age of the row.
        count = IntegrationOutboxEvent.dispatched.where(id: command.id).update_all(
          status: "pending", headers: command.headers.merge(REPUBLISHED_HEADER => times + 1), dispatched_at: nil, available_at: Time.current, created_at: Time.current,
          attempts_count: 0, last_error: nil, updated_at: Time.current
        )
        Rails.logger.warn("reconciliation.command_republished job_id=#{job.id} stage=#{stage.name}") if count.positive?
      end
    end

    def command_for(job)
      IntegrationOutboxEvent.where(routing_key: command_queues.keys)
                            .where("payload->>'job_id' = ?", job.id)
                            .order(:created_at, :id).last
    end

    def old_enough?(command, stage)
      return false unless command.dispatched?

      [ command.dispatched_at, stage.scan&.scanned_at ].compact.max < WAIT.ago
    end

    # A scanned file waits for inspection, whose command the worker publishes itself: the scan
    # command is sent again, so the file goes through the antivirus once more.
    def queue_for(stage, command)
      return Rails.application.config.x.broker_upload_received_queue if stage.name == "inspect"

      command_queues.fetch(command.routing_key)
    end

    def command_queues
      config = Rails.application.config.x
      {
        config.broker_upload_scan_requested_routing_key => config.broker_upload_scan_requested_queue,
        config.broker_public_link_requested_routing_key => config.broker_public_link_requested_queue,
        config.broker_connector_requested_routing_key => ENV.fetch(
          "BROKER_CONNECTOR_REQUESTED_QUEUE", "streamgate.worker.connector.ingestion.requested.v1"
        )
      }
    end

    def with_depth
      return yield(@queue_depth) if @queue_depth

      Messaging::RabbitPublisher.new.open { |publisher| yield publisher.method(:message_count) }
    end
  end
end
