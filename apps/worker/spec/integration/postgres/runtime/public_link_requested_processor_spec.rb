# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::PublicLinkRequestedProcessor, :postgres do
  include PostgresDatabase

  let(:fetched) do
    SgWorker::Runtime::PublicLinkFetcher::Result.new(
      content_type: "text/csv", byte_size: 42, checksum_sha256: "fetched", final_url: "https://example.com/orders.csv", scan_status: "clean"
    )
  end
  let(:fetcher) { instance_double(SgWorker::Runtime::PublicLinkFetcher, call: fetched) }
  let(:processor) do
    described_class.new(
      config: config, db_client: db_client, logger: Logger.new(nil), fetcher: fetcher,
      storage_client: instance_double(SgWorker::Runtime::StorageClient), scanner: instance_double(SgWorker::Runtime::MalwareScanner)
    )
  end

  before do
    insert_upload_with_job(upload: { source_type: "public_link", metadata: { "link_mode" => "direct" }.to_json })
    insert(
      "upload_acquisitions",
      id: "acquisition_1", upload_id: "upload_1", job_id: "job_1", link_mode: "direct", source_type: "public_link", source_host: "example.com",
      url_hash: "hash", url_masked: "https://example.com/***", requested_at: Time.now.utc, trace_id: "trace_1", last_error: "previous attempt"
    )
  end

  it "registers the fetched file and its clean verdict" do
    result = process

    expect(result.dig(:publish, :payload, :payload)).to include(checksum_sha256: "fetched", byte_size: 42)
    expect(upload).to include("status" => "stored", "content_type" => "text/csv", "byte_size" => "42", "checksum_sha256" => "fetched")
    expect(JSON.parse(upload["metadata"])).to eq(
      "link_mode" => "direct", "acquisition_status" => "stored", "final_url_masked" => "https://example.com/***", "public_link_content_type" => "text/csv"
    )
    expect(acquisition).to eq("status" => "stored", "content_type" => "text/csv", "byte_size" => "42", "last_error" => nil, "completed" => "t")
    expect(verdicts).to eq([{ "job_id" => "job_1", "status" => "clean" }])
  end

  it "keeps one verdict and one stored file when the message is repeated" do
    2.times { process }

    expect(verdicts).to eq([{ "job_id" => "job_1", "status" => "clean" }])
    expect(acquisition).to include("status" => "stored")
    expect(warnings).to be_empty
  end

  it "fails the acquisition and the job when the link is refused" do
    allow(fetcher).to receive(:call).and_raise(SgWorker::TerminalProcessingError, "public_link_too_large")

    expect { process }.to raise_error(SgWorker::TerminalProcessingError)

    expect(acquisition).to include("status" => "failed", "last_error" => "public_link_too_large")
    expect(job).to eq("status" => "failed", "error_code" => "public_link_fetch_failed", "error_category" => "integration")
    expect(query("SELECT status FROM analytics_job_snapshots")).to eq([{ "status" => "failed" }])
    expect(warnings).to eq([{ "code" => "public_link_fetch_failed", "status" => "failed", "message" => "public_link_too_large", "retry_count" => "2" }])
  end

  it "records the limit the link exceeded as the error of the job" do
    allow(fetcher).to receive(:call).and_raise(SgWorker::ProcessingLimitError, "public_link_too_large")

    expect { process }.to raise_error(SgWorker::ProcessingLimitError)

    expect(job).to eq("status" => "failed", "error_code" => "public_link_too_large", "error_category" => "validation")
    expect(query("SELECT status FROM analytics_job_snapshots")).to eq([{ "status" => "failed" }])
  end

  it "keeps the job open and leaves a warning when the fetch will be retried" do
    allow(fetcher).to receive(:call).and_raise(SgWorker::TransientProcessingError, "timeout")

    expect { process }.to raise_error(SgWorker::TransientProcessingError)

    expect(acquisition).to include("status" => "fetching")
    expect(job).to include("status" => "pending", "error_code" => nil)
    expect(warnings).to eq([{ "code" => "public_link_fetch_retrying", "status" => "retrying", "message" => "timeout", "retry_count" => "2" }])
  end

  it "registers no verdict when the database refuses the file" do
    fetched.byte_size = 0

    expect { process }.to raise_error(PG::CheckViolation, /uploads_byte_size_positive/)

    expect(upload).to include("status" => "registered", "checksum_sha256" => "registered")
    expect(acquisition).to include("status" => "fetching")
    expect(verdicts).to be_empty
  end

  it "keeps what another connection was writing to the same upload" do
    run_against_open_transaction(-> { process }) do |connection|
      connection.exec(%q(UPDATE uploads SET metadata = metadata || '{"label": "invoices"}'))
    end

    expect(JSON.parse(upload["metadata"])).to include("label" => "invoices", "acquisition_status" => "stored")
  end

  def process
    processor.process(
      {
        "event_id" => "event_1", "event_name" => "upload.public_link.requested.v1", "upload_id" => "upload_1", "job_id" => "job_1", "trace_id" => "trace_1",
        "payload" => {
          "acquisition_id" => "acquisition_1", "source_url" => "https://example.com/orders.csv", "storage_key" => "uploads/orders_1.csv",
          "url_masked" => "https://example.com/***"
        }
      },
      retry_count: 2
    )
  end

  def upload
    query("SELECT status, content_type, byte_size, checksum_sha256, metadata FROM uploads").first
  end

  def acquisition
    query("SELECT status, content_type, byte_size, last_error, completed_at IS NOT NULL AS completed FROM upload_acquisitions").first
  end

  def job
    query("SELECT status, error_code, error_category FROM jobs").first
  end

  def verdicts
    query("SELECT job_id, status FROM malware_scans")
  end

  def warnings
    query("SELECT code, status, message, retry_count FROM operational_warnings")
  end
end
