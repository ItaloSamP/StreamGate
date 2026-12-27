# frozen_string_literal: true

require "spec_helper"

RSpec.describe SgWorker::Runtime::ConnectorRequestedProcessor do
  let(:db_client) { FakeConnectorDbClient.new }

  it "claims a connector lease, stores the acquired object, and publishes upload.received" do
    config = SgWorker::Config.new(
      env: {
        "WORKER_INTERNAL_API_URL" => "http://api:3000",
        "WORKER_INTERNAL_TOKEN" => "worker-token",
        "UPLOAD_STORAGE_BUCKET" => "streamgate-uploads"
      }
    )
    storage = Class.new do
      attr_reader :written

      def write_object_stream(storage_key:, io:, content_type:)
        @written = { storage_key: storage_key, body: io.read, content_type: content_type }
      end
    end.new
    lease_client = Class.new do
      def claim(lease_id:)
        raise "bad lease" unless lease_id == "lease_1"

        {
          "connector" => { "kind" => "http", "settings" => { "url" => "https://data.example.test/orders.ndjson" }, "secrets" => {} },
          "ingestion" => { "storage_key" => "uploads/connectors/orders.ndjson", "content_type" => "application/x-ndjson" }
        }
      end
    end.new
    fetcher = Class.new do
      def call(ingestion:, connector: nil)
        raise "bad connector" unless connector.fetch("kind") == "http"

        Struct.new(:io, :content_type, :byte_size, :checksum_sha256, keyword_init: true).new(
          io: StringIO.new(%({"id":1}\n)),
          content_type: ingestion.fetch("content_type"),
          byte_size: 9,
          checksum_sha256: "a" * 64
        )
      end
    end.new
    scanner = instance_double(SgWorker::Runtime::MalwareScanner)
    allow(scanner).to receive(:scan_io).and_return(
      SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil)
    )
    processor = described_class.new(
      config: config,
      db_client: db_client,
      storage_client: storage,
      lease_client: lease_client,
      fetcher: fetcher,
      scanner: scanner,
      logger: Logger.new(nil)
    )

    result = processor.process(connector_event, retry_count: 0)

    expect(storage.written).to include(storage_key: "uploads/connectors/orders.ndjson", content_type: "application/x-ndjson")
    expect(result.dig(:publish, :routing_key)).to eq("upload.received.v1")
    expect(result.dig(:publish, :payload, :payload)).to include(
      storage_key: "uploads/connectors/orders.ndjson",
      content_type: "application/x-ndjson",
      checksum_sha256: "a" * 64,
      byte_size: 9
    )
    expect(db_client.verdicts).to eq([{ upload_id: "upload_connector_1", job_id: "job_connector_1", status: "clean" }])
    expect(db_client.stored_file).to eq(["a" * 64, 9, "upload_connector_1"])
  end

  it "fails the job when the antivirus cannot clear the acquired archive" do
    storage = instance_double(SgWorker::Runtime::StorageClient, write_object_stream: nil)
    scanner = instance_double(SgWorker::Runtime::MalwareScanner)
    allow(scanner).to receive(:scan_io).and_raise(SgWorker::FileNotClearedError, "archive_encrypted")
    processor = described_class.new(
      config: SgWorker::Config.new(env: {}),
      db_client: db_client,
      storage_client: storage,
      lease_client: instance_double(SgWorker::Runtime::ConnectorLeaseClient, claim: { "connector" => {}, "ingestion" => {} }),
      fetcher: instance_double(
        SgWorker::Runtime::ConnectorFetcher,
        call: SgWorker::Runtime::ConnectorFetcher::Result.new(io: StringIO.new("PK"), content_type: "application/zip")
      ),
      scanner: scanner,
      logger: Logger.new(nil)
    )

    expect { processor.process(connector_event, retry_count: 0) }.to raise_error(SgWorker::FileNotClearedError)

    expect(storage).not_to have_received(:write_object_stream)
    expect(db_client.verdicts.last).to include(status: "error")
    expect(db_client.job_failure).to eq(%w[job_connector_1 archive_encrypted])
  end

  it "records an infected verdict and stores nothing when the acquired object carries malware" do
    storage = instance_double(SgWorker::Runtime::StorageClient, write_object_stream: nil)
    lease_client = instance_double(
      SgWorker::Runtime::ConnectorLeaseClient,
      claim: { "connector" => {}, "ingestion" => { "storage_key" => "uploads/connectors/orders.ndjson" } }
    )
    acquired = SgWorker::Runtime::ConnectorFetcher::Result.new(io: StringIO.new("EICAR"), content_type: "text/csv")
    infected = SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Eicar-Test-Signature")
    processor = described_class.new(
      config: SgWorker::Config.new(env: {}),
      db_client: db_client,
      storage_client: storage,
      lease_client: lease_client,
      fetcher: instance_double(SgWorker::Runtime::ConnectorFetcher, call: acquired),
      scanner: instance_double(SgWorker::Runtime::MalwareScanner, scan_io: infected),
      logger: Logger.new(nil)
    )

    expect { processor.process(connector_event, retry_count: 0) }
      .to raise_error(SgWorker::TerminalProcessingError, "connector_malware_detected")

    expect(storage).not_to have_received(:write_object_stream)
    expect(db_client.verdicts).to eq([{ upload_id: "upload_connector_1", job_id: "job_connector_1", status: "infected" }])
    expect(db_client.job_failure).to eq(%w[job_connector_1 malware_detected validation])
  end

  it "fails the job with the reason code when a terminal processing error occurs" do
    storage = instance_double(SgWorker::Runtime::StorageClient, write_object_stream: nil)
    lease_client = instance_double(
      SgWorker::Runtime::ConnectorLeaseClient,
      claim: { "connector" => {}, "ingestion" => { "storage_key" => "uploads/connectors/orders.ndjson" } }
    )
    fetcher = instance_double(SgWorker::Runtime::ConnectorFetcher)
    allow(fetcher).to receive(:call).and_raise(SgWorker::TerminalProcessingError, "connector_http_blocked_host")
    processor = described_class.new(
      config: SgWorker::Config.new(env: {}),
      db_client: db_client,
      storage_client: storage,
      lease_client: lease_client,
      fetcher: fetcher,
      scanner: instance_double(SgWorker::Runtime::MalwareScanner),
      logger: Logger.new(nil)
    )

    expect { processor.process(connector_event, retry_count: 0) }
      .to raise_error(SgWorker::TerminalProcessingError, "connector_http_blocked_host")

    expect(storage).not_to have_received(:write_object_stream)
    expect(db_client.job_failure).to eq(%w[job_connector_1 connector_http_blocked_host integration])
  end

  it "fails the job with the base reason code when a terminal error includes detail text" do
    storage = instance_double(SgWorker::Runtime::StorageClient, write_object_stream: nil)
    lease_client = instance_double(SgWorker::Runtime::ConnectorLeaseClient)
    allow(lease_client).to receive(:claim)
      .and_raise(SgWorker::TerminalProcessingError, 'invalid_connector_lease_response: key not found: "data"')
    processor = described_class.new(
      config: SgWorker::Config.new(env: {}),
      db_client: db_client,
      storage_client: storage,
      lease_client: lease_client,
      fetcher: instance_double(SgWorker::Runtime::ConnectorFetcher),
      scanner: instance_double(SgWorker::Runtime::MalwareScanner),
      logger: Logger.new(nil)
    )

    expect { processor.process(connector_event, retry_count: 0) }
      .to raise_error(SgWorker::TerminalProcessingError, /invalid_connector_lease_response/)

    expect(storage).not_to have_received(:write_object_stream)
    expect(db_client.job_failure).to eq(%w[job_connector_1 invalid_connector_lease_response integration])
  end

  it "fails the job with connector_payload_missing_key when a required payload key is absent" do
    storage = instance_double(SgWorker::Runtime::StorageClient, write_object_stream: nil)
    event = connector_event
    event["payload"] = {}
    processor = described_class.new(
      config: SgWorker::Config.new(env: {}),
      db_client: db_client,
      storage_client: storage,
      lease_client: instance_double(SgWorker::Runtime::ConnectorLeaseClient),
      fetcher: instance_double(SgWorker::Runtime::ConnectorFetcher),
      scanner: instance_double(SgWorker::Runtime::MalwareScanner),
      logger: Logger.new(nil)
    )

    expect { processor.process(event, retry_count: 0) }
      .to raise_error(SgWorker::TerminalProcessingError, /connector_payload_missing_key/)

    expect(storage).not_to have_received(:write_object_stream)
    expect(db_client.job_failure).to eq(%w[job_connector_1 connector_payload_missing_key integration])
  end

  it "raises the database error, so the message is retried, when the job failure cannot be written" do
    lease_client = instance_double(SgWorker::Runtime::ConnectorLeaseClient)
    allow(lease_client).to receive(:claim).and_raise(SgWorker::TerminalProcessingError, "invalid_connector_lease_response")
    allow(db_client).to receive(:exec_params).and_raise(PG::ConnectionBad, "connection lost")

    expect { processor_with(lease_client).process(connector_event, retry_count: 0) }.to raise_error(PG::ConnectionBad)

    expect(db_client).to have_received(:exec_params).with(/UPDATE jobs/, anything)
  end

  {
    "a transient error" => [
      SgWorker::TransientProcessingError.new("connector_lease_status=403"), %w[connector_lease_status transient_infra]
    ],
    "an unexpected error" => [RuntimeError.new("boom"), %w[unexpected_processing_error unexpected]]
  }.each do |situation, (error, failure)|
    it "fails the job when no retry is left after #{situation}" do
      lease_client = instance_double(SgWorker::Runtime::ConnectorLeaseClient)
      allow(lease_client).to receive(:claim).and_raise(error)

      expect { processor_with(lease_client).process(connector_event, retry_count: 3) }.to raise_error(error)

      expect(db_client.job_failure).to eq(["job_connector_1", *failure])
    end

    it "leaves the job pending while retries remain after #{situation}" do
      lease_client = instance_double(SgWorker::Runtime::ConnectorLeaseClient)
      allow(lease_client).to receive(:claim).and_raise(error)

      expect { processor_with(lease_client).process(connector_event, retry_count: 2) }.to raise_error(error)

      expect(db_client.job_failure).to be_nil
    end
  end

  def processor_with(lease_client)
    described_class.new(
      config: SgWorker::Config.new(env: {}),
      db_client: db_client,
      storage_client: instance_double(SgWorker::Runtime::StorageClient),
      lease_client: lease_client,
      fetcher: instance_double(SgWorker::Runtime::ConnectorFetcher),
      scanner: instance_double(SgWorker::Runtime::MalwareScanner),
      logger: Logger.new(nil)
    )
  end

  def connector_event
    {
      "event_id" => "event_connector_1",
      "event_name" => "connector.ingestion.requested.v1",
      "occurred_at" => "2026-04-26T12:00:00Z",
      "producer" => "api",
      "payload_version" => 1,
      "correlation_id" => "req_connector_1",
      "trace_id" => "trace_connector_1",
      "request_id" => "req_connector_1",
      "upload_id" => "upload_connector_1",
      "job_id" => "job_connector_1",
      "payload" => {
        "lease_id" => "lease_1"
      }
    }
  end
end

class FakeConnectorDbClient
  attr_reader :verdicts, :stored_file, :job_failure

  def initialize
    @verdicts = []
  end

  def with_connection
    yield(self)
  end

  def exec_params(sql, params)
    case sql
    when /INSERT INTO malware_scans/ then @verdicts << { upload_id: params[0], job_id: params[1], status: params[2] }
    when /UPDATE uploads SET checksum_sha256/ then @stored_file = params
    when /UPDATE jobs SET status = 'failed'/ then @job_failure = params
    when /INSERT INTO analytics_job_snapshots/ then nil
    else raise "Unhandled SQL: #{sql}"
    end
  end
end
