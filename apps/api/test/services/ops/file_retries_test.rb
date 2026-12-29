require "test_helper"
require_relative "ops_test_support"

class FileRetriesTest < ActiveSupport::TestCase
  include OpsTestSupport

  def fail_transiently(job)
    job.update!(status: "failed", error_code: "transient_processing_error", error_category: "transient_infra")
    MalwareScan.where(job_id: job.id).update_all(status: "error")
  end

  test "retries a transient failure after 1, 5 and 15 minutes, always through the scan, then stops" do
    job = build_file
    scan_command_for(job, status: "dispatched")

    freeze_time do
      [ 1, 5, 15 ].each_with_index do |minutes, index|
        fail_transiently(job)
        Reconciliation::FileRetries.call
        assert_equal minutes.minutes.from_now.to_i, job.reload.next_attempt_at.to_i
        assert_equal job.next_attempt_at.iso8601, JobSerializer.new(job).serializable_hash[:next_attempt_at]
        assert_not Job.final_failures.exists?(job.id), "a marked retry is not a failure"

        travel minutes.minutes - 1.second
        Reconciliation::FileRetries.call
        assert job.reload.failed?

        travel 1.second
        Reconciliation::FileRetries.call
        job.reload
        assert job.pending?
        assert_nil job.next_attempt_at
        assert_nil job.error_code
        assert_equal index + 2, job.attempt
        command = commands_for(job).last
        assert_equal Rails.application.config.x.broker_upload_scan_requested_routing_key, command.routing_key
        assert_equal job.attempt, command.payload.dig("payload", "attempt")
        assert_equal "pending", MalwareScan.find_by!(job_id: job.id).status
      end

      fail_transiently(job)
      travel 1.hour
      Reconciliation::FileRetries.call
    end

    assert job.reload.failed?
    assert_nil job.next_attempt_at
    assert_nil JobSerializer.new(job).serializable_hash[:next_attempt_at]
    assert Job.final_failures.exists?(job.id)
    assert_equal 4, commands_for(job).count
  end

  test "never schedules a retry for an infected, non transient or unstored file" do
    infected = build_file(status: "failed", scan: "infected", error_code: "malware_detected", error_category: "transient_infra")
    invalid = build_file(status: "failed", scan: "clean", error_code: "terminal_processing_error", error_category: "integration")
    unstored = build_file(status: "failed", scan: nil, error_code: "fetch_timeout", error_category: "transient_infra")

    Reconciliation::FileRetries.call

    [ infected, invalid, unstored ].each { |job| assert_nil job.reload.next_attempt_at }
  end

  test "does not bring back a failure older than a day" do
    old = build_file(status: "failed", scan: "error", error_code: "scan_timeout", error_category: "transient_infra")
    old.update_columns(updated_at: 25.hours.ago)
    recent = build_file(status: "failed", scan: "error", error_code: "scan_timeout", error_category: "transient_infra")
    recent.update_columns(updated_at: 23.hours.ago)

    Reconciliation::FileRetries.call

    assert old.reload.failed?
    assert_equal 1, old.attempt
    assert recent.reload.pending?
  end

  test "an infected file is a failure even with a retry marked, and the retry leaves no attempt" do
    job = build_file(status: "failed", scan: "infected", error_code: "malware_detected", error_category: "validation",
                     next_attempt_at: 1.minute.from_now)

    assert Job.final_failures.exists?(job.id)
    assert_nil JobSerializer.new(job).serializable_hash[:next_attempt_at]

    travel 2.minutes
    Reconciliation::FileRetries.call

    assert_nil job.reload.next_attempt_at
    assert job.failed?
    assert_empty job.processing_attempts
  end

  test "exposes the next attempt only while the file is failed" do
    job = build_file(status: "completed", scan: "clean", next_attempt_at: 5.minutes.from_now)

    assert_nil JobSerializer.new(job).serializable_hash[:next_attempt_at]
  end

  test "an operator reprocess clears the marked retry" do
    job = build_file(status: "failed", error_category: "transient_infra", next_attempt_at: 5.minutes.from_now,
                     stage_started_at: Time.current, stage_started_stage: "scan")

    ApplicationRecord.transaction { Messaging::ReprocessPublisher.call(job: job, producer: "api.manual_retry") }

    job.reload
    assert_nil job.next_attempt_at
    assert_nil job.stage_started_at
    assert_equal 2, job.attempt
    assert job.pending?, "a retried file is being checked again, not failed"
    second = Jobs::RetryService.call(job: job, actor: users(:operator), reason: "Again.")
    assert_equal :invalid_state, second.reason
  end
end
