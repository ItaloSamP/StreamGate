# frozen_string_literal: true

require "digest"
require "stringio"
require "spec_helper"
require "support/postgres_database"

RSpec.describe SgWorker::Runtime::ConnectorRequestedProcessor, :postgres do
  include PostgresDatabase

  let(:csv) { "order_id,amount\n1,10\n" }
  let(:checksum) { Digest::SHA256.hexdigest(csv) }
  let(:storage) { instance_double(SgWorker::Runtime::StorageClient, write_object_stream: nil) }
  let(:lease_data) do
    {
      "connector" => { "kind" => "http", "settings" => { "url" => "https://data.example.test/orders.csv" }, "secrets" => {} },
      "ingestion" => { "storage_key" => "uploads/orders_1.csv", "content_type" => "text/csv" }
    }
  end
  let(:lease_client) { instance_double(SgWorker::Runtime::ConnectorLeaseClient, claim: lease_data) }
  let(:fetcher) { instance_double(SgWorker::Runtime::ConnectorFetcher) }
  let(:verdict) { SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil) }
  let(:scanner) { instance_double(SgWorker::Runtime::MalwareScanner, scan_io: verdict) }
  let(:processor) do
    described_class.new(
      config: config,
      db_client: db_client,
      storage_client: storage,
      logger: Logger.new(nil),
      lease_client: lease_client,
      fetcher: fetcher,
      scanner: scanner
    )
  end

  before do
    insert_upload_with_job(upload: { source_type: "connector" })
    allow(fetcher).to receive(:call) { fetched_result(body: csv, byte_size: csv.bytesize, checksum_sha256: checksum) }
  end

  it "registers the acquired file checksum, size and clean verdict in Postgres" do
    result = process

    expect(storage).to have_received(:write_object_stream).with(
      storage_key: "uploads/orders_1.csv",
      io: an_instance_of(StringIO),
      content_type: "text/csv"
    )
    expect(result.dig(:publish, :routing_key)).to eq(config.routing_key)
    expect(result.dig(:publish, :payload, :payload)).to include(
      storage_key: "uploads/orders_1.csv",
      checksum_sha256: checksum,
      content_type: "text/csv",
      byte_size: csv.bytesize
    )
    expect(upload).to eq("checksum_sha256" => checksum, "byte_size" => csv.bytesize.to_s)
    expect(verdicts).to eq(
      [{ "upload_id" => "upload_1", "job_id" => "job_1", "status" => "clean", "trace_id" => "trace_1", "request_id" => "request_1" }]
    )
  end

  it "stores byte_size as 1 via GREATEST when the acquired file is 0 bytes" do
    empty_checksum = Digest::SHA256.hexdigest("")
    allow(fetcher).to receive(:call) { fetched_result(body: "", byte_size: 0, checksum_sha256: empty_checksum) }

    result = process

    expect(result.dig(:publish, :payload, :payload)).to include(checksum_sha256: empty_checksum, byte_size: 0)
    expect(upload).to eq("checksum_sha256" => empty_checksum, "byte_size" => "1")
    expect(verdicts).to match([hash_including("upload_id" => "upload_1", "job_id" => "job_1", "status" => "clean")])
  end

  it "keeps a single clean verdict when the message is processed twice" do
    2.times { process }

    expect(upload).to eq("checksum_sha256" => checksum, "byte_size" => csv.bytesize.to_s)
    expect(verdicts.map { |row| row["status"] }).to eq(%w[clean])
  end

  it "records an infected verdict, writes nothing to storage and publishes nothing when malware is detected" do
    allow(scanner).to receive(:scan_io).and_return(
      SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Eicar-Test-Signature")
    )

    expect { process }.to raise_error(SgWorker::MalwareDetectedError, "connector_malware_detected")

    expect(storage).not_to have_received(:write_object_stream)
    expect(upload).to eq("checksum_sha256" => "registered", "byte_size" => "10")
    expect(verdicts).to eq(
      [{ "upload_id" => "upload_1", "job_id" => "job_1", "status" => "infected", "trace_id" => "trace_1", "request_id" => "request_1" }]
    )
  end

  it "records the refusal and fails the job and its snapshot when the file is not cleared" do
    allow(scanner).to receive(:scan_io).and_raise(SgWorker::FileNotClearedError, "archive_encrypted")

    expect { process }.to raise_error(SgWorker::FileNotClearedError, "archive_encrypted")

    expect(storage).not_to have_received(:write_object_stream)
    expect(upload).to eq("checksum_sha256" => "registered", "byte_size" => "10")
    expect(verdicts).to match([hash_including("upload_id" => "upload_1", "job_id" => "job_1", "status" => "error")])
    expect(job).to eq("status" => "failed", "error_code" => "archive_encrypted", "error_category" => "validation")
    expect(query("SELECT status FROM analytics_job_snapshots WHERE job_id = 'job_1'")).to eq([{ "status" => "failed" }])
  end

  it "raises PG::ForeignKeyViolation when the upload does not exist in Postgres" do
    expect { process("upload_id" => "upload_unknown") }.to raise_error(PG::ForeignKeyViolation, /malware_scans/)

    expect(verdicts).to be_empty
    expect(upload).to eq("checksum_sha256" => "registered", "byte_size" => "10")
  end

  def fetched_result(body:, byte_size:, checksum_sha256:)
    SgWorker::Runtime::ConnectorFetcher::Result.new(
      io: StringIO.new(body),
      content_type: "text/csv",
      byte_size: byte_size,
      checksum_sha256: checksum_sha256
    )
  end

  def process(changes = {})
    event = {
      "event_id" => "event_1",
      "event_name" => "connector.ingestion.requested.v1",
      "upload_id" => "upload_1",
      "job_id" => "job_1",
      "trace_id" => "trace_1",
      "request_id" => "request_1",
      "correlation_id" => "correlation_1",
      "payload" => { "lease_id" => "lease_1" }
    }
    processor.process(event.merge(changes), retry_count: 0)
  end

  def upload
    query("SELECT checksum_sha256, byte_size FROM uploads WHERE id = 'upload_1'").first
  end

  def verdicts
    query("SELECT upload_id, job_id, status, trace_id, request_id FROM malware_scans")
  end

  def job
    query("SELECT status, error_code, error_category FROM jobs WHERE id = 'job_1'").first
  end
end
