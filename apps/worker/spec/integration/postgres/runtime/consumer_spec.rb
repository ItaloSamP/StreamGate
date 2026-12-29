# frozen_string_literal: true

require "spec_helper"
require "support/postgres_database"

# The relay and the reconciliation may publish the same command again, and the broker may redeliver it.
RSpec.describe "a scan command delivered twice", :postgres do
  include PostgresDatabase

  # Keeps what the consumer publishes, so that the example delivers it.
  exchange_class = Class.new do
    def published = @published ||= []

    def publish(payload, routing_key:, **)
      published << [routing_key, payload]
    end
  end

  let(:csv) { "order_id,amount\n1,10\n" }
  let(:storage) { instance_double(SgWorker::Runtime::StorageClient, read_object: csv, write_object: nil) }
  let(:verdict) { SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil) }
  let(:scanner) { instance_double(SgWorker::Runtime::MalwareScanner, scan_io: verdict) }
  let(:warehouse) { instance_double(SgWorker::Runtime::ClickhouseWarehouseLoader, call: nil) }
  let(:exchange) { exchange_class.new }
  let(:channel) { instance_double(Bunny::Channel, ack: nil) }
  let(:consumer) do
    parts = { config: config, db_client: db_client, storage_client: storage, logger: Logger.new(nil) }
    SgWorker::Runtime::Consumer.new(config: config, logger: Logger.new(nil)).tap do |consumer|
      consumer.instance_variable_set(:@scan_processor, SgWorker::Runtime::UploadScanRequestedProcessor.new(**parts, scanner: scanner))
      consumer.instance_variable_set(
        :@processor,
        SgWorker::Runtime::UploadReceivedProcessor.new(**parts, parser: SgWorker::Processing::CsvZipParser.new, warehouse_loader: warehouse)
      )
    end
  end
  let(:command) do
    {
      event_id: "event_scan_1", event_name: "upload.scan.requested.v1", upload_id: "upload_1", job_id: "job_1", trace_id: "trace_1",
      payload: { storage_key: "uploads/orders_1.csv", checksum_sha256: "x", content_type: "text/csv", byte_size: 1 }
    }.to_json
  end

  before do
    insert_upload_with_job(upload: { checksum_sha256: Digest::SHA256.hexdigest(csv), byte_size: csv.bytesize })
    insert("malware_scans", id: "scan_1", upload_id: "upload_1", job_id: "job_1", status: "pending", trace_id: "trace_1")
  end

  it "processes the file once when both copies are scanned before the file is inspected" do
    2.times { deliver(command) }
    deliver_published

    expect_one_effect
  end

  it "leaves a finished file alone when the second copy arrives late" do
    deliver(command)
    deliver_published
    deliver(command)
    deliver_published

    expect_one_effect
    expect(scanner).to have_received(:scan_io).once
  end

  it "reports an infected file once" do
    allow(scanner).to receive(:scan_io).and_return(SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Test"))

    2.times { deliver(command) }

    expect(count("operational_warnings")).to eq(1)
    expect(count("audit_events")).to eq(1)
    expect(query("SELECT status, error_code FROM jobs")).to eq([{ "status" => "failed", "error_code" => "malware_detected" }])
  end

  it "scans again after a transient failure" do
    allow(consumer).to receive(:sleep)
    answers = [-> { raise SgWorker::TransientProcessingError, "scanner_down" }, -> { verdict }]
    allow(scanner).to receive(:scan_io) { answers.shift.call }

    deliver(command)
    deliver_published

    expect_one_effect
  end

  def deliver(payload)
    delivery = Struct.new(:delivery_tag).new(1)
    consumer.send(:handle_message, channel, exchange, delivery, Struct.new(:headers).new({}), payload)
  end

  def deliver_published
    deliver(exchange.published.shift.last) until exchange.published.empty?
  end

  def expect_one_effect
    expect(count("job_batches")).to eq(1)
    expect(count("processing_attempts")).to eq(1)
    expect(warehouse).to have_received(:call).once
    expect(query("SELECT status FROM jobs")).to eq([{ "status" => "completed" }])
    expect(query("SELECT status FROM malware_scans")).to eq([{ "status" => "clean" }])
  end

  def count(table)
    query("SELECT COUNT(*) AS total FROM #{table}").first["total"].to_i
  end
end
