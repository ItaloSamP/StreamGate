# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

RSpec.describe "file clearance", :postgres do
  include PostgresDatabase

  let(:csv) { "order_id,amount\n1,10\n" }
  let(:storage) { instance_double(SgWorker::Runtime::StorageClient, read_object: csv, write_object: nil) }
  let(:verdict) { SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil) }
  let(:scanner) { instance_double(SgWorker::Runtime::MalwareScanner, scan_io: verdict) }
  let(:logger) { Logger.new(nil) }
  let(:scan_processor) do
    SgWorker::Runtime::UploadScanRequestedProcessor.new(config: config, db_client: db_client, storage_client: storage, scanner: scanner, logger: logger)
  end
  let(:received_processor) do
    SgWorker::Runtime::UploadReceivedProcessor.new(
      config: config,
      db_client: db_client,
      storage_client: storage,
      parser: SgWorker::Processing::CsvZipParser.new,
      logger: logger,
      warehouse_loader: instance_double(SgWorker::Runtime::ClickhouseWarehouseLoader, call: nil)
    )
  end

  before do
    insert("users", id: "user_1", email: "operator@example.com", full_name: "Operator", organization_id: "org_1")
    insert(
      "uploads",
      id: "upload_1", user_id: "user_1", filename: "orders.csv", content_type: "text/csv", byte_size: csv.bytesize,
      checksum_sha256: Digest::SHA256.hexdigest(csv), storage_key: "uploads/orders.csv", trace_id: "trace_1"
    )
    insert_job("job_1")
    insert_job("job_2")
  end

  describe "the received step" do
    it "processes a file with a clean verdict for its job" do
      insert_scan("job_1", "clean")

      expect(run_received).to eq(:processed)
      expect(job).to include("status" => "completed", "error_code" => nil)
    end

    { "no scan" => [], "a pending scan" => [%w[job_1 pending]], "a clean verdict from another job only" => [%w[job_2 clean]],
      "one of its scans not clean" => [%w[job_1 clean], %w[job_1 error]] }.each do |situation, scans|
      it "refuses a file with #{situation}" do
        scans.each { |job_id, status| insert_scan(job_id, status) }

        expect { run_received }.to raise_error(SgWorker::FileNotClearedError, "clean_scan_required")
        expect(job).to include("status" => "failed", "error_code" => "clean_scan_required")
        expect(storage).not_to have_received(:read_object)
      end
    end

    it "refuses a file that any job found infected" do
      insert_scan("job_1", "clean")
      insert_scan("job_2", "infected")

      expect { run_received }.to raise_error(SgWorker::FileNotClearedError, "malware_detected")
      expect(job).to include("status" => "failed", "error_code" => "malware_detected")
    end

    it "refuses a quarantined upload" do
      insert_scan("job_1", "clean")
      query("UPDATE uploads SET status = 'quarantined'")

      expect { run_received }.to raise_error(SgWorker::FileNotClearedError, "malware_detected")
    end

    it "fails the job with storage_object_not_found when the storage object is missing after the scan" do
      insert_scan("job_1", "clean")
      allow(storage).to receive(:read_object).and_raise(Aws::S3::Errors::NoSuchKey.new(nil, "missing"))

      expect { run_received }.to raise_error(SgWorker::FileNotClearedError, "storage_object_not_found")
      expect(job).to include("status" => "failed", "error_code" => "storage_object_not_found")
      expect(snapshot_status).to eq("failed")
      expect(query("SELECT status, error_code FROM processing_attempts WHERE job_id = 'job_1'"))
        .to eq([{ "status" => "failed", "error_code" => "storage_object_not_found" }])
    end

    it "closes the quarantine rows of the previous run when a job is reprocessed" do
      insert_scan("job_1", "clean")
      insert_quarantine_record("quarantine_old", "job_1")
      insert_quarantine_record("quarantine_other", "job_2")
      allow(storage).to receive(:read_object).and_return(csv_with_empty_row)
      query("UPDATE uploads SET checksum_sha256 = $1", [Digest::SHA256.hexdigest(csv_with_empty_row)])

      run_received

      open_rows = query("SELECT job_id, id FROM quarantine_records WHERE resolution_status = 'open' ORDER BY job_id")
      expect(open_rows.map { |row| row["job_id"] }).to eq(%w[job_1 job_2])
      expect(query("SELECT resolution_status, resolution_reason, resolved_at IS NOT NULL AS dated FROM quarantine_records WHERE id = 'quarantine_old'"))
        .to eq([{ "resolution_status" => "resolved", "resolution_reason" => "superseded_by_reprocessing", "dated" => "t" }])
    end
  end

  describe "the scan step" do
    it "records a clean verdict for its job only, and the received step accepts it" do
      insert_scan("job_1", "pending")
      insert_scan("job_2", "pending")

      publication = run_scan.fetch(:publish)

      expect(scans).to eq("job_1" => "clean", "job_2" => "pending")
      expect(run_received(publication.fetch(:payload))).to eq(:processed)
    end

    it "quarantines an infected file" do
      insert_scan("job_1", "pending")
      allow(scanner).to receive(:scan_io).and_return(SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Test"))

      expect(run_scan).to eq(:quarantined)
      expect(scans).to eq("job_1" => "infected")
      expect(query("SELECT status FROM uploads")).to eq([{ "status" => "quarantined" }])
      expect(job).to include("status" => "failed", "error_code" => "malware_detected")
      expect(snapshot_status).to eq("failed")
    end

    it "fails the job of a refused file" do
      insert_scan("job_1", "pending")
      allow(storage).to receive(:read_object).and_return("replaced")

      expect { run_scan }.to raise_error(SgWorker::FileNotClearedError, "checksum_mismatch")
      expect(scans).to eq("job_1" => "error")
      expect(job).to include("status" => "failed", "error_code" => "checksum_mismatch")
      expect(snapshot_status).to eq("failed")
    end

    it "keeps an infected record when the file is refused later" do
      insert_scan("job_1", "infected")
      query("UPDATE jobs SET status = 'failed', error_code = 'malware_detected' WHERE id = 'job_1'")
      allow(storage).to receive(:read_object).and_return("replaced")

      expect { run_scan }.to raise_error(SgWorker::FileNotClearedError)
      expect(scans).to eq("job_1" => "infected")
      expect(job).to include("error_code" => "malware_detected")
    end

    it "keeps an infected record when update_scan runs for a clean or error verdict" do
      insert_scan("job_1", "infected")

      run_scan
      expect(scans).to eq("job_1" => "infected")
      expect { run_received }.to raise_error(SgWorker::FileNotClearedError, "malware_detected")

      allow(scanner).to receive(:scan_io).and_raise(SgWorker::TransientProcessingError, "clamd_down")
      expect { run_scan }.to raise_error(SgWorker::TransientProcessingError)
      expect(scans).to eq("job_1" => "infected")
    end
  end

  it "records an infected file from a public link and fails its job" do
    processor = SgWorker::Runtime::PublicLinkRequestedProcessor.new(
      config: config, db_client: db_client, storage_client: storage, logger: logger, scanner: scanner,
      fetcher: instance_double(SgWorker::Runtime::PublicLinkFetcher).tap do |fetcher|
        allow(fetcher).to receive(:call).and_raise(SgWorker::MalwareDetectedError, "public_link_malware_detected")
      end
    )
    link_event = event("upload.public_link.requested.v1")
    link_event["payload"].merge!("acquisition_id" => "acquisition_1", "source_url" => "https://example.com/orders.csv")

    expect { processor.process(link_event, retry_count: 0) }.to raise_error(SgWorker::MalwareDetectedError)
    expect(scans).to eq("job_1" => "infected")
    expect(job).to include("status" => "failed")
    expect(snapshot_status).to eq("failed")
  end

  it "records an infected file from a connector and fails its job" do
    allow(storage).to receive(:write_object_stream)
    allow(scanner).to receive(:scan_io).and_return(SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Test"))
    processor = SgWorker::Runtime::ConnectorRequestedProcessor.new(
      config: config, db_client: db_client, storage_client: storage, logger: logger, scanner: scanner,
      lease_client: instance_double(
        SgWorker::Runtime::ConnectorLeaseClient,
        claim: { "connector" => {}, "ingestion" => { "storage_key" => "uploads/orders.csv" } }
      ),
      fetcher: instance_double(
        SgWorker::Runtime::ConnectorFetcher,
        call: SgWorker::Runtime::ConnectorFetcher::Result.new(io: StringIO.new(csv), content_type: "text/csv")
      )
    )
    connector_event = event("connector.ingestion.requested.v1")
    connector_event["payload"].merge!("lease_id" => "lease_1")

    expect { processor.process(connector_event, retry_count: 0) }.to raise_error(SgWorker::MalwareDetectedError)
    expect(scans).to eq("job_1" => "infected")
    expect(job).to include("status" => "failed", "error_code" => "malware_detected")
    expect(snapshot_status).to eq("failed")
  end

  it "fails the job with the reason code when a connector hits a terminal error" do
    allow(storage).to receive(:write_object_stream)
    processor = SgWorker::Runtime::ConnectorRequestedProcessor.new(
      config: config, db_client: db_client, storage_client: storage, logger: logger, scanner: scanner,
      lease_client: instance_double(
        SgWorker::Runtime::ConnectorLeaseClient,
        claim: { "connector" => {}, "ingestion" => { "storage_key" => "uploads/orders.csv" } }
      ),
      fetcher: instance_double(SgWorker::Runtime::ConnectorFetcher).tap do |fetcher|
        allow(fetcher).to receive(:call).and_raise(SgWorker::TerminalProcessingError, "connector_http_blocked_host")
      end
    )
    connector_event = event("connector.ingestion.requested.v1")
    connector_event["payload"].merge!("lease_id" => "lease_1")

    expect { processor.process(connector_event, retry_count: 0) }
      .to raise_error(SgWorker::TerminalProcessingError, "connector_http_blocked_host")
    expect(job).to include("status" => "failed", "error_code" => "connector_http_blocked_host")
    expect(snapshot_status).to eq("failed")
  end

  it "fails the job of a connector when the last retry ends in a transient error" do
    error = SgWorker::TransientProcessingError.new("connector_lease_status=403")

    expect { run_connector(error, retry_count: config.max_retries) }.to raise_error(error)
    expect(job).to include("status" => "failed", "error_code" => "connector_lease_status")
    expect(snapshot_status).to eq("failed")
  end

  it "does not fail a finished job when its connector message is delivered again" do
    query("UPDATE jobs SET status = 'completed' WHERE id = 'job_1'")

    [SgWorker::TransientProcessingError, SgWorker::TerminalProcessingError].each do |error_class|
      expect { run_connector(error_class.new("connector_lease_status=403"), retry_count: config.max_retries) }
        .to raise_error(error_class)
    end
    expect(job).to include("status" => "completed", "error_code" => nil)
  end

  describe SgWorker::Runtime::ScanVerdict do
    let(:ids) { { upload_id: "upload_1", job_id: "job_1", trace_id: "trace_1", request_id: "request_1" } }

    it "creates the record once and then updates it" do
      record("clean")
      record("infected")

      expect(query("SELECT job_id, status FROM malware_scans")).to eq([{ "job_id" => "job_1", "status" => "infected" }])
    end

    it "does not replace or duplicate an infected record when refusing" do
      record("infected")
      db_client.with_connection { |connection| described_class.refuse(connection, ids, "archive_encrypted") }

      expect(query("SELECT job_id, status FROM malware_scans")).to eq([{ "job_id" => "job_1", "status" => "infected" }])
    end

    def record(status)
      db_client.with_connection { |connection| described_class.record(connection, ids, status) }
    end
  end

  def run_connector(claim_error, retry_count:)
    lease_client = instance_double(SgWorker::Runtime::ConnectorLeaseClient)
    allow(lease_client).to receive(:claim).and_raise(claim_error)
    processor = SgWorker::Runtime::ConnectorRequestedProcessor.new(
      config: config, db_client: db_client, storage_client: storage, logger: logger, scanner: scanner, lease_client: lease_client
    )
    connector_event = event("connector.ingestion.requested.v1")
    connector_event["payload"].merge!("lease_id" => "lease_1")
    processor.process(connector_event, retry_count: retry_count)
  end

  def csv_with_empty_row
    "order_id,amount\n1,10\n,\n"
  end

  def insert_job(id)
    insert("jobs", id: id, upload_id: "upload_1", requested_by_id: "user_1", trace_id: "trace_1")
  end

  def insert_scan(job_id, status)
    insert("malware_scans", id: SgWorker::Id.generate("scan"), upload_id: "upload_1", job_id: job_id, status: status, trace_id: "trace_1")
  end

  def insert_quarantine_record(id, job_id)
    insert("quarantine_records", id: id, job_id: job_id, code: "empty_row", message: "Linha vazia", trace_id: "trace_1")
  end

  def job
    query("SELECT status, error_code FROM jobs WHERE id = 'job_1'").first
  end

  def scans
    query("SELECT job_id, status FROM malware_scans").to_h { |row| [row["job_id"], row["status"]] }
  end

  def snapshot_status
    query("SELECT status FROM analytics_job_snapshots WHERE job_id = 'job_1'").first&.fetch("status")
  end

  def event(name)
    {
      "event_id" => SgWorker::Id.generate("event"), "event_name" => name, "upload_id" => "upload_1", "job_id" => "job_1", "trace_id" => "trace_1",
      "payload" => { "storage_key" => "uploads/orders.csv", "checksum_sha256" => "x", "content_type" => "text/csv", "byte_size" => 1 }
    }
  end

  def run_scan
    scan_processor.process(event("upload.scan.requested.v1"), retry_count: 0)
  end

  def run_received(published = event("upload.received.v1"))
    received_processor.process(JSON.parse(published.to_json), retry_count: 0)
  end
end
