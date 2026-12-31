# frozen_string_literal: true

require "digest"
require "set"
require "spec_helper"

RSpec.describe SgWorker::Runtime::UploadReceivedProcessor do
  let(:config) { SgWorker::Config.new(env: {}) }
  let(:logger) { instance_double(Logger, info: nil, warn: nil, error: nil) }
  let(:storage_client) { instance_double(SgWorker::Runtime::StorageClient) }
  let(:parser) { instance_double(SgWorker::Processing::CsvZipParser) }
  let(:artifact_writer) { instance_double(SgWorker::Runtime::ArtifactWriter) }
  let(:notifier) { instance_double(SgWorker::Runtime::OperationalNotifier) }
  let(:warehouse_loader) { instance_double(SgWorker::Runtime::ClickhouseWarehouseLoader, call: true) }
  let(:db_client) { FakeProcessorDbClient.new }
  let(:processor) do
    described_class.new(
      config: config,
      db_client: db_client,
      storage_client: storage_client,
      parser: parser,
      logger: logger,
      artifact_writer: artifact_writer,
      notifier: notifier,
      warehouse_loader: warehouse_loader
    )
  end
  let(:event) do
    {
      "event_id" => "event_fixture",
      "event_name" => "upload.received.v1",
      "upload_id" => "upload_fixture",
      "job_id" => "job_fixture",
      "trace_id" => "trace_fixture",
      "request_id" => "request_fixture",
      "correlation_id" => "correlation_fixture",
      "payload" => {
        "storage_key" => "uploads/orders.csv",
        "content_type" => "text/csv"
      }
    }
  end
  let(:parse_result) do
    SgWorker::Processing::CsvZipParser::ParseResult.new(
      input_rows: 2,
      valid_rows: 2,
      invalid_rows: 0,
      valid_records: [
        { row_number: 2, payload: { "order_id" => "1001", "amount" => "42" } },
        { row_number: 3, payload: { "order_id" => "1002", "amount" => "84" } }
      ],
      invalid_records: []
    )
  end

  it "returns duplicate without parsing when the event id was already consumed" do
    db_client.connection.mark_duplicate!("event_fixture")
    allow(parser).to receive(:parse)

    result = processor.process(event, retry_count: 0)

    expect(result).to eq(:duplicate)
    expect(parser).not_to have_received(:parse)
  end

  it "records artifact failure as non-blocking and still completes the job transition" do
    allow(storage_client).to receive(:read_object).and_return("order_id,amount\n1001,42\n1002,84\n")
    allow(parser).to receive(:parse).and_return(parse_result)
    allow(artifact_writer).to receive(:call).and_raise(StandardError, "storage down")
    allow(notifier).to receive(:emit_job_transition)

    result = processor.process(event, retry_count: 0)

    expect(result).to eq(:processed)
    expect(db_client.connection.job_status("job_fixture")).to eq("completed")
    expect(db_client.connection.audit_events.map { |audit| audit.fetch(:action) }).to include("worker.job.completed", "worker.artifacts.failed")
    expect(db_client.connection.metrics).to include(include(status: "artifact_failed", job_id: "job_fixture", trace_id: "trace_fixture"))
    expect(notifier).to have_received(:emit_job_transition).with(
      hash_including(
        ids: hash_including(job_id: "job_fixture"),
        status: "completed",
        event_name: "job.completed"
      )
    )
  end

  it "loads ClickHouse after the main job transition without blocking artifacts or notifications" do
    allow(storage_client).to receive(:read_object).and_return("order_id,amount\n1001,42\n1002,84\n")
    allow(parser).to receive(:parse).and_return(parse_result)
    allow(artifact_writer).to receive(:call).and_return([])
    allow(notifier).to receive(:emit_job_transition)

    result = processor.process(event, retry_count: 0)

    expect(result).to eq(:processed)
    expect(warehouse_loader).to have_received(:call).with(
      hash_including(
        connection: db_client.connection,
        ids: hash_including(job_id: "job_fixture"),
        batch_id: /^batch_/,
        parse_result: parse_result
      )
    )
    expect(db_client.connection.job_status("job_fixture")).to eq("completed")
  end

  it "records a warning when ClickHouse load fails and keeps the job completed" do
    allow(storage_client).to receive(:read_object).and_return("order_id,amount\n1001,42\n1002,84\n")
    allow(parser).to receive(:parse).and_return(parse_result)
    allow(artifact_writer).to receive(:call).and_return([])
    allow(notifier).to receive(:emit_job_transition)
    allow(warehouse_loader).to receive(:call).and_raise(SgWorker::Runtime::ClickhouseWarehouseLoader::Error, "clickhouse down")

    result = processor.process(event, retry_count: 0)

    expect(result).to eq(:processed)
    expect(db_client.connection.job_status("job_fixture")).to eq("completed")
    expect(db_client.connection.operational_warnings).to include(
      include(code: "clickhouse_load_failed", status: "open", job_id: "job_fixture", upload_id: "upload_fixture")
    )
  end

  describe "clean verdict guard" do
    before do
      allow(storage_client).to receive(:read_object).and_return("order_id,amount\n1001,42\n1002,84\n")
      allow(parser).to receive(:parse).and_return(parse_result)
      allow(artifact_writer).to receive(:call).and_return([])
      allow(notifier).to receive(:emit_job_transition)
    end

    def expect_refusal(error_code)
      expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::TerminalProcessingError, error_code)

      expect(storage_client).not_to have_received(:read_object)
      expect(parser).not_to have_received(:parse)
      expect(warehouse_loader).not_to have_received(:call)
      expect(db_client.connection.job_status("job_fixture")).to eq("failed")
      expect(db_client.connection.job_error_code("job_fixture")).to eq(error_code)
    end

    it "refuses an infected upload and keeps the malware reason on the job" do
      db_client.connection.scans = [{ job_id: "job_fixture", status: "infected" }]

      expect_refusal("malware_detected")
    end

    it "refuses an upload that was never scanned" do
      db_client.connection.scans = []

      expect_refusal("clean_scan_required")
    end

    %w[pending scanning error].each do |status|
      it "refuses an upload whose scan is #{status}" do
        db_client.connection.scans = [{ job_id: "job_fixture", status: status }]

        expect_refusal("clean_scan_required")
      end
    end

    it "refuses a clean verdict that belongs to another job" do
      db_client.connection.scans = [{ job_id: "job_other", status: "clean" }]

      expect_refusal("clean_scan_required")
    end

    it "refuses an event that points to a file other than the scanned one" do
      event["payload"]["storage_key"] = "uploads/someone-else.csv"

      expect_refusal("storage_key_mismatch")
    end

    { "infected" => "malware_detected", "scanning" => "clean_scan_required" }.each do |status, error_code|
      it "does not complete the job when the verdict becomes #{status} during processing" do
        allow(parser).to receive(:parse) do
          db_client.connection.scans = [{ job_id: "job_fixture", status: status }]
          parse_result
        end

        expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::TerminalProcessingError, error_code)

        expect(artifact_writer).not_to have_received(:call)
        expect(warehouse_loader).not_to have_received(:call)
        expect(db_client.connection.job_status("job_fixture")).to eq("failed")
        expect(db_client.connection.job_error_code("job_fixture")).to eq(error_code)
        expect(db_client.connection.attempt_statuses).to eq(["failed"])
      end
    end

    it "refuses content other than the registered one before parsing it" do
      allow(storage_client).to receive(:read_object).and_return("order_id,amount\n9,9\n")

      expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::TerminalProcessingError, "checksum_mismatch")

      expect(parser).not_to have_received(:parse)
      expect(db_client.connection.job_status("job_fixture")).to eq("failed")
      expect(db_client.connection.job_error_code("job_fixture")).to eq("checksum_mismatch")
      expect(db_client.connection.attempt_statuses).to eq(["failed"])
    end

    it "fails the job with storage_object_not_found when the storage object is missing after the scan" do
      allow(storage_client).to receive(:read_object).and_raise(Aws::S3::Errors::NoSuchKey.new(nil, "missing"))

      expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::FileNotClearedError, "storage_object_not_found")

      expect(parser).not_to have_received(:parse)
      expect(warehouse_loader).not_to have_received(:call)
      expect(db_client.connection.job_status("job_fixture")).to eq("failed")
      expect(db_client.connection.job_error_code("job_fixture")).to eq("storage_object_not_found")
      expect(db_client.connection.attempt_statuses).to eq(["failed"])
    end

    it "parses with the registered content type, not the one in the event" do
      event["payload"]["content_type"] = "application/zip"

      processor.process(event, retry_count: 0)

      expect(parser).to have_received(:parse).with(hash_including(content_type: "text/csv"))
    end

    it "adds a batch and expires the previous artifacts when a job is processed again" do
      processor.process(event, retry_count: 0)
      processor.process(event.merge("event_id" => "event_again"), retry_count: 0)

      expect(db_client.connection.batch_numbers).to eq([1, 2])
      expect(db_client.connection.expired_artifacts_of).to eq(%w[job_fixture job_fixture])
      expect(db_client.connection.job_status("job_fixture")).to eq("completed")
    end

    it "processes a clean upload again after an earlier failure" do
      db_client.connection.fail_job!("job_fixture")

      expect(processor.process(event, retry_count: 0)).to eq(:processed)
      expect(db_client.connection.job_status("job_fixture")).to eq("completed")
    end
  end

  describe "processing limit failures" do
    before do
      allow(storage_client).to receive(:read_object).and_return("order_id,amount\n1001,42\n1002,84\n")
      allow(artifact_writer).to receive(:call).and_return([])
      allow(notifier).to receive(:emit_job_transition)
    end

    %w[row_limit_exceeded cell_limit_exceeded column_limit_exceeded xlsx_cell_reference_out_of_bounds].each do |reason|
      it "ends the job as failed with #{reason} instead of leaving it processing" do
        allow(parser).to receive(:parse).and_raise(SgWorker::ProcessingLimitError, reason)

        expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::ProcessingLimitError, reason)

        expect(db_client.connection.job_status("job_fixture")).to eq("failed")
        expect(db_client.connection.job_error_code("job_fixture")).to eq(reason)
        expect(db_client.connection.job_error_category("job_fixture")).to eq("validation")
        expect(db_client.connection.attempt_statuses).to eq(["failed"])
        expect(artifact_writer).not_to have_received(:call)
        expect(warehouse_loader).not_to have_received(:call)
        expect(notifier).to have_received(:emit_job_transition).with(
          hash_including(ids: hash_including(job_id: "job_fixture"), status: "failed", event_name: "job.failed")
        )
      end
    end
  end

  describe "failure handling paths" do
    before do
      allow(storage_client).to receive(:read_object).and_return("order_id,amount\n1001,42\n1002,84\n")
      allow(artifact_writer).to receive(:call).and_return([])
      allow(notifier).to receive(:emit_job_transition)
    end

    it "releases the event reservation and fails the attempt on transient errors" do
      allow(parser).to receive(:parse).and_raise(SgWorker::TransientProcessingError, "temporary outage")

      expect { processor.process(event, retry_count: 1) }
        .to raise_error(SgWorker::TransientProcessingError, "temporary outage")

      expect(db_client.connection.attempt_statuses).to eq(["failed"])
      expect(db_client.connection.job_status("job_fixture")).to eq("processing")

      allow(parser).to receive(:parse).and_return(parse_result)
      expect(processor.process(event, retry_count: 2)).to eq(:processed)
    end

    it "fails the job and attempt on terminal processing errors" do
      allow(parser).to receive(:parse).and_raise(SgWorker::TerminalProcessingError, "invalid_csv: malformed")

      expect { processor.process(event, retry_count: 0) }
        .to raise_error(SgWorker::TerminalProcessingError, "invalid_csv: malformed")

      expect(db_client.connection.job_status("job_fixture")).to eq("failed")
      expect(db_client.connection.job_error_code("job_fixture")).to eq("terminal_processing_error")
      expect(db_client.connection.job_error_category("job_fixture")).to eq("integration")
      expect(db_client.connection.attempt_statuses).to eq(["failed"])
    end

    it "wraps unexpected errors as transient and releases the event reservation" do
      allow(parser).to receive(:parse).and_raise(RuntimeError, "boom")

      expect { processor.process(event, retry_count: 0) }
        .to raise_error(SgWorker::TransientProcessingError, "unexpected_processing_error: RuntimeError")

      expect(db_client.connection.attempt_statuses).to eq(["failed"])

      allow(parser).to receive(:parse).and_return(parse_result)
      expect(processor.process(event, retry_count: 1)).to eq(:processed)
    end
  end

  it "inserts quarantined records in batches" do
    batch_size = described_class::QUARANTINE_INSERT_BATCH_SIZE
    invalid_records = Array.new(batch_size + 3) do |index|
      {
        row_number: index + 2,
        code: "empty_row",
        message: "Linha vazia no arquivo.",
        payload: { "order_id" => "", "amount" => "" }
      }
    end
    quarantined_result = SgWorker::Processing::CsvZipParser::ParseResult.new(
      input_rows: invalid_records.size,
      valid_rows: 0,
      invalid_rows: invalid_records.size,
      valid_records: [],
      invalid_records: invalid_records
    )

    allow(storage_client).to receive(:read_object).and_return("order_id,amount\n1001,42\n1002,84\n")
    allow(parser).to receive(:parse).and_return(quarantined_result)
    allow(artifact_writer).to receive(:call).and_return([])
    allow(notifier).to receive(:emit_job_transition)

    result = processor.process(event, retry_count: 0)

    expect(result).to eq(:processed)
    expect(db_client.connection.job_status("job_fixture")).to eq("quarantined_with_warnings")
    expect(db_client.connection.quarantine_inserts.size).to eq(2)
    expect(db_client.connection.quarantine_inserts[0][:params].size).to eq(batch_size * 8)
    expect(db_client.connection.quarantine_inserts[1][:params].size).to eq(3 * 8)
    expect(db_client.connection.quarantine_inserts[1][:sql]).to include("$1, $2, $3, $4, $5, $6, 'warning', $7, $8::jsonb")
    expect(db_client.connection.quarantine_inserts[1][:sql]).to include("$17, $18, $19, $20, $21, $22, 'warning', $23, $24::jsonb")
  end
end

class FakeProcessorDbClient
  attr_reader :connection

  def initialize
    @connection = FakeProcessorConnection.new
  end

  def with_connection
    yield(connection)
  end
end

class FakeProcessorConnection
  attr_reader :audit_events, :metrics, :operational_warnings, :batch_numbers, :expired_artifacts_of, :quarantine_inserts
  attr_writer :scans

  def initialize
    @consumed_event_ids = Set.new
    @attempts = []
    @jobs = {
      "job_fixture" => {
        "id" => "job_fixture",
        "upload_id" => "upload_fixture",
        "status" => "pending"
      }
    }
    @scans = [{ job_id: "job_fixture", status: "clean" }]
    @audit_events = []
    @metrics = []
    @operational_warnings = []
    @batch_numbers = []
    @expired_artifacts_of = []
    @quarantine_inserts = []
  end

  def mark_duplicate!(event_id)
    @consumed_event_ids << event_id
  end

  def job_status(job_id)
    @jobs.fetch(job_id).fetch("status")
  end

  def job_error_code(job_id)
    @jobs.fetch(job_id)["error_code"]
  end

  def job_error_category(job_id)
    @jobs.fetch(job_id)["error_category"]
  end

  def attempt_statuses
    @attempts.map { |attempt| attempt.fetch(:status) }
  end

  def fail_job!(job_id)
    @jobs.fetch(job_id)["status"] = "failed"
  end

  def exec(_sql)
    true
  end

  def exec_params(sql, params)
    return insert_quarantine_records(sql, params) if sql.match?(/INSERT INTO quarantine_records/)

    handler = sql_handlers.find { |matcher, _method_name| sql.match?(matcher) }
    if handler
      _matcher, method_name = handler
      return send(method_name, params)
    end

    raise "Unhandled SQL in FakeProcessorConnection: #{sql.lines.first.to_s.strip}"
  end

  private

  def sql_handlers
    [
      [/SELECT id FROM jobs .* FOR UPDATE/m, :select_job_for_update],
      [/FROM uploads/, :select_clearance],
      [/UPDATE jobs SET status = 'failed'/, :update_job_failed],
      [/INSERT INTO worker_consumed_events/, :insert_consumed_event],
      [/DELETE FROM worker_consumed_events/, :delete_consumed_event],
      [/UPDATE jobs SET status = 'processing'/, :update_job_processing],
      [/SELECT COALESCE\(MAX\(attempt_number\), 0\) AS max_attempt FROM processing_attempts/, :select_max_attempt],
      [/INSERT INTO processing_attempts/, :insert_processing_attempt],
      [/SELECT COALESCE\(MAX\(batch_number\), 0\) AS max_batch FROM job_batches/, :select_max_batch],
      [/INSERT INTO job_batches/, :insert_batch],
      [/UPDATE job_artifacts SET status = 'expired'/, :expire_artifacts],
      [/UPDATE quarantine_records/, :return_empty_result],
      [/UPDATE jobs SET status = \$1, quarantined_records_count = \$2, updated_at = NOW\(\) WHERE id = \$3/, :update_job_status],
      [/UPDATE processing_attempts SET status = 'succeeded'/, :mark_attempt_succeeded],
      [/UPDATE processing_attempts\s+SET status = 'failed'/, :mark_attempt_failed],
      [/INSERT INTO analytics_job_snapshots/, :return_empty_result],
      [/INSERT INTO operational_warnings/, :insert_operational_warning],
      [/INSERT INTO audit_events/, :insert_audit_event],
      [/INSERT INTO worker_processing_metrics/, :insert_processing_metric]
    ]
  end

  def select_job_for_update(params)
    job = @jobs[params[0]]
    return result_rows([]) if job.nil? || job.fetch("upload_id") != params[1]

    result_rows([{ "id" => params[0] }])
  end

  def select_clearance(params)
    statuses = @scans.select { |scan| scan[:job_id] == params[1] }.map { |scan| scan[:status] }
    result_rows(
      [
        {
          "storage_key" => "uploads/orders.csv",
          "content_type" => "text/csv",
          "checksum_sha256" => Digest::SHA256.hexdigest("order_id,amount\n1001,42\n1002,84\n"),
          "infected" => @scans.any? { |scan| scan[:status] == "infected" } ? "t" : "f",
          "clean" => statuses.any? && statuses.all?("clean") ? "t" : "f"
        }
      ]
    )
  end

  def update_job_failed(params)
    @jobs.fetch(params[2]).merge!("status" => "failed", "error_code" => params[0], "error_category" => params[1])
    result_rows([])
  end

  def insert_quarantine_records(sql, params)
    @quarantine_inserts << { sql: sql, params: params }
    result_rows([])
  end

  def insert_consumed_event(params)
    return result_rows([]) if @consumed_event_ids.include?(params[1])

    @consumed_event_ids << params[1]
    result_rows([{ "id" => params[0] }])
  end

  def delete_consumed_event(params)
    @consumed_event_ids.delete(params[0])
    result_rows([])
  end

  def update_job_processing(params)
    @jobs.fetch(params[0])["status"] = "processing"
    result_rows([])
  end

  def select_max_attempt(_params)
    result_rows([{ "max_attempt" => @attempts.size.to_s }])
  end

  def select_max_batch(_params)
    result_rows([{ "max_batch" => @batch_numbers.max.to_i.to_s }])
  end

  def insert_batch(params)
    @batch_numbers << params[2]
    result_rows([])
  end

  def expire_artifacts(params)
    @expired_artifacts_of << params[0]
    result_rows([])
  end

  def return_empty_result(_params)
    result_rows([])
  end

  def insert_processing_attempt(params)
    @attempts << { id: params[0], job_id: params[1], attempt_number: params[2], status: "started" }
    result_rows([])
  end

  def update_job_status(params)
    @jobs.fetch(params[2])["status"] = params[0]
    result_rows([])
  end

  def mark_attempt_succeeded(params)
    attempt = @attempts.find { |entry| entry[:id] == params[0] }
    attempt[:status] = "succeeded" if attempt
    result_rows([])
  end

  def mark_attempt_failed(params)
    @attempts.find { |entry| entry[:id] == params[3] }[:status] = "failed"
    result_rows([])
  end

  def insert_audit_event(params)
    @audit_events << {
      id: params[0],
      action: params[1],
      auditable_type: params[3],
      auditable_id: params[4],
      request_id: params[5],
      trace_id: params[6],
      metadata: JSON.parse(params[7])
    }
    result_rows([])
  end

  def insert_processing_metric(params)
    @metrics << {
      id: params[0],
      event_id: params[1],
      job_id: params[2],
      status: "artifact_failed",
      error_class: params[3],
      trace_id: params[4]
    }
    result_rows([])
  end

  def insert_operational_warning(params)
    @operational_warnings << {
      id: params[0],
      job_id: params[1],
      upload_id: params[2],
      code: "clickhouse_load_failed",
      message: params[3],
      status: "open",
      retry_count: 0,
      trace_id: params[4],
      request_id: params[5]
    }
    result_rows([])
  end

  def result_rows(rows)
    FakeProcessorResult.new(rows)
  end
end

class FakeProcessorResult
  def initialize(rows)
    @rows = rows
  end

  def ntuples
    @rows.length
  end

  def [](index)
    @rows.fetch(index)
  end
end
