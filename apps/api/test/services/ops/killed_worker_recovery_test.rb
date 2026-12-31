require "test_helper"
require_relative "ops_test_support"

# A worker killed in the middle of a file leaves the job in processing and its attempt started, and the
# broker delivers the same event again only for the worker to ignore it. The recovery has to come from here.
class KilledWorkerRecoveryTest < ActiveSupport::TestCase
  include OpsTestSupport

  test "a file whose worker was killed fails, then goes back to the worker under a new event" do
    job = build_file(status: "processing", scan: "clean")
    first_command = scan_command_for(job, status: "dispatched")
    attempt = job.processing_attempts.create!(attempt_number: 1, operation: "worker.upload_received.consume", trace_id: job.trace_id)
    job.update_columns(updated_at: 16.minutes.ago)

    Reconciliation::StalledFiles.call

    assert job.reload.failed?
    assert_equal "inspect_timeout", job.error_code
    assert attempt.reload.failed?

    travel_to job.next_attempt_at + 1.second
    Reconciliation::FileRetries.call

    assert job.reload.pending?
    retried = commands_for(job).where.not(id: first_command.id).sole
    assert_not_equal first_command.payload["event_id"], retried.payload["event_id"]
  end

  test "a file that kills the worker every time ends as failed" do
    job = build_file

    4.times do
      job.reload.update_columns(status: "processing", updated_at: 16.minutes.ago)
      Reconciliation::StalledFiles.call
      travel 16.minutes
      Reconciliation::FileRetries.call
    end

    assert job.reload.failed?
    assert_nil job.next_attempt_at
    assert Job.final_failures.exists?(job.id)
  end
end
