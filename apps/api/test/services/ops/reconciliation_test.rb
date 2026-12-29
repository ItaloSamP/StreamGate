require "test_helper"
require_relative "ops_test_support"

class ReconciliationTest < ActiveSupport::TestCase
  include OpsTestSupport

  EMPTY_QUEUES = ->(_queue) { 0 }

  test "fails a file whose stage passed its deadline and marks the next attempt" do
    scanning = build_file(stage_started_at: 16.minutes.ago, stage_started_stage: "scan")
    inspecting = build_file(status: "processing", scan: "clean")
    inspecting.update_columns(updated_at: 16.minutes.ago)
    scanner_gave_up = build_file(scan: "error")
    MalwareScan.where(job_id: scanner_gave_up.id).update_all(updated_at: 16.minutes.ago)
    fresh = build_file(stage_started_at: 14.minutes.ago, stage_started_stage: "scan")

    Reconciliation::StalledFiles.call

    { scanning => "scan_timeout", inspecting => "inspect_timeout", scanner_gave_up => "scan_timeout" }.each do |job, code|
      job.reload
      assert job.failed?, "#{code} did not fail"
      assert_equal code, job.error_code
      assert_equal "transient_infra", job.error_category
      assert_not_nil job.next_attempt_at
    end
    assert_equal "error", MalwareScan.find_by!(job_id: scanning.id).status
    assert fresh.reload.pending?
  end

  test "a fetch without progress for an hour ends as failed, with no retry to schedule" do
    job = build_file(scan: nil, source_type: "public_link")
    acquisition = UploadAcquisition.create!(
      upload: job.upload, job: job, status: "fetching", url_hash: "h", url_masked: "https://x.test/***",
      source_host: "x.test", requested_at: Time.current, trace_id: job.trace_id
    )

    travel 59.minutes
    Reconciliation::StalledFiles.call
    assert job.reload.pending?

    acquisition.update_columns(updated_at: 61.minutes.ago)
    Reconciliation::StalledFiles.call
    assert_equal "fetch_timeout", job.reload.error_code
    assert_nil job.next_attempt_at
  end

  test "a file waiting its turn keeps waiting and spends no attempt" do
    job = build_file
    scan_command_for(job, status: "dispatched", dispatched_at: 20.minutes.ago)
    busy = build_file(scan: "scanning", stage_started_at: 1.minute.ago, stage_started_stage: "scan")

    Reconciliation::StalledFiles.call
    Reconciliation::LostCommands.call(queue_depth: EMPTY_QUEUES)

    assert job.reload.pending?
    assert_equal 1, job.attempt
    assert_nil job.next_attempt_at
    assert commands_for(job).sole.dispatched?, "republished while the stage was busy"
    assert busy.reload.pending?
  end

  # The worker has one thread for every queue, and the broker may have handed it the waiting command already.
  test "a file waiting for the scan is not lost while the worker inspects or fetches another" do
    job = build_file
    row = scan_command_for(job, status: "dispatched", dispatched_at: 20.minutes.ago)
    inspecting = build_file(status: "processing", scan: "clean")

    5.times { Reconciliation::LostCommands.call(queue_depth: EMPTY_QUEUES) }
    assert row.reload.dispatched?, "republished while another stage was running"

    inspecting.update!(status: "completed")
    fetching = build_file(scan: nil, source_type: "public_link", stage_started_at: 50.minutes.ago, stage_started_stage: "fetch")
    UploadAcquisition.create!(
      upload: fetching.upload, job: fetching, status: "fetching", url_hash: "h", url_masked: "https://x.test/***",
      source_host: "x.test", requested_at: Time.current, trace_id: fetching.trace_id
    )

    Reconciliation::LostCommands.call(queue_depth: EMPTY_QUEUES)
    assert row.reload.dispatched?, "republished during a fetch"
    assert job.reload.pending?
  end

  test "a file that starts while the queue is being read is not republished" do
    job = build_file
    row = scan_command_for(job, status: "dispatched", dispatched_at: 16.minutes.ago)
    starts_now = lambda do |_queue|
      MalwareScan.where(job_id: job.id).update_all(status: "scanning")
      0
    end

    Reconciliation::LostCommands.call(queue_depth: starts_now)

    assert row.reload.dispatched?
  end

  test "a queue with waiting files that nobody consumes is reported on the second check in a row" do
    queue = Rails.application.config.x.broker_upload_scan_requested_queue
    job = build_file
    row = scan_command_for(job, status: "dispatched", dispatched_at: 16.minutes.ago)

    [ 2, nil ].each do |depth|
      assert_equal [ queue ], Reconciliation::LostCommands.call(queue_depth: ->(_queue) { depth })
    end
    assert row.reload.dispatched?
    assert job.reload.pending?, "the file did not fail"

    run = ScheduledRun.create!(task: "reconciliation", interval_seconds: 60, next_run_at: Time.current)
    check = lambda do |queues|
      Reconciliation::StoppedQueues.call(queues)
      run.update!(last_error: nil)
    rescue StandardError => error
      run.update!(last_error: "#{error.class}: #{error.message}")
    end
    health = -> { CoreHealth.consumer(ActiveRecord::Base.connection.raw_connection) }

    check.call([ queue ])
    assert_nil health.call
    check.call([])
    check.call([ queue ])
    assert_nil health.call, "the checks were not in a row"
    2.times do
      check.call([ queue ])
      assert_equal "stopped queues: #{queue}", health.call
    end
    check.call([])
    assert_nil health.call
  end

  test "publishes a lost command again, without spending an attempt" do
    job = build_file
    row = scan_command_for(job, status: "dispatched", dispatched_at: 16.minutes.ago)

    Reconciliation::LostCommands.call(queue_depth: ->(_queue) { 3 })
    assert row.reload.dispatched?, "the queue still holds commands"

    Reconciliation::LostCommands.call(queue_depth: EMPTY_QUEUES)

    assert row.reload.pending?
    assert_equal row.event_id, commands_for(job).sole.event_id
    assert_equal 1, job.reload.attempt
    publisher = OpsTestSupport::FakePublisher.new
    OutboxDispatchPendingService.call(publisher: publisher)
    assert_includes publisher.published.pluck(:message_id), row.event_id
  end

  test "fails a file whose command keeps being consumed and never processed" do
    job = build_file
    row = scan_command_for(job, status: "dispatched", dispatched_at: 16.minutes.ago)

    3.times do
      Reconciliation::LostCommands.call(queue_depth: EMPTY_QUEUES)
      assert row.reload.pending?
      row.update!(status: "dispatched", dispatched_at: 16.minutes.ago)
    end
    Reconciliation::LostCommands.call(queue_depth: EMPTY_QUEUES)

    assert row.reload.dispatched?, "published a fourth time"
    job.reload
    assert job.failed?
    assert_equal "scan_command_unprocessed", job.error_code
    assert_not_nil job.next_attempt_at
  end

  test "leaves a command published less than 15 minutes ago alone" do
    job = build_file
    row = scan_command_for(job, status: "dispatched", dispatched_at: 14.minutes.ago)

    Reconciliation::LostCommands.call(queue_depth: EMPTY_QUEUES)

    assert row.reload.dispatched?
  end
end
