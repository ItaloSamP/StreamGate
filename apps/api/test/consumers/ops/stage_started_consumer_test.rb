require "test_helper"
require_relative "../../services/ops/ops_test_support"

class StageStartedConsumerTest < ActiveSupport::TestCase
  include OpsTestSupport

  def notice(job, stage: "scan", attempt: job.attempt, id: "event_#{SecureRandom.hex(6)}")
    {
      "event_id" => id, "event_name" => "asset.stage_started.v1", "payload_version" => 1,
      "occurred_at" => 3.days.ago.iso8601, "correlation_id" => job.trace_id,
      "job_id" => job.id, "upload_id" => job.upload_id,
      "payload" => { "stage" => stage, "attempt" => attempt }
    }
  end

  test "records the database time for the current file, stage and attempt" do
    job = build_file

    assert_equal :applied, StageStartedConsumer.call(notice(job))

    job.reload
    assert_equal "scan", job.stage_started_stage
    assert_in_delta Time.current, job.stage_started_at, 60, "must not use the message time"
    assert job.pending?, "the notice does not change the state"
  end

  test "a repeated notice changes nothing" do
    job = build_file
    message = notice(job)
    StageStartedConsumer.call(message)
    job.update_columns(stage_started_at: 10.minutes.ago)
    before = job.reload.stage_started_at

    assert_equal :duplicate, StageStartedConsumer.call(message)
    assert_equal before, job.reload.stage_started_at
  end

  test "ignores an old attempt, another stage, another upload and a finished file" do
    retried = build_file(attempt: 2)
    scanned = build_file(scan: "clean")
    done = build_file(status: "completed", scan: "clean")
    other = notice(build_file).merge("upload_id" => "upload_other")

    [ notice(retried, attempt: 1), notice(scanned, stage: "scan"), notice(done, stage: "inspect"), other ].each do |message|
      assert_equal :ignored, StageStartedConsumer.call(message)
    end

    [ retried, scanned, done ].each { |job| assert_nil job.reload.stage_started_at }
    assert_equal :applied, StageStartedConsumer.call(notice(scanned, stage: "inspect"))
  end

  test "rejects a message outside the contract" do
    job = build_file
    [ {}, notice(job, stage: "purge"), notice(job, attempt: "1"), notice(job).merge("event_name" => "other.v1") ].each do |message|
      assert_raises(StageStartedConsumer::InvalidMessage) { StageStartedConsumer.call(message) }
    end
    assert_nil job.reload.stage_started_at
  end
end
