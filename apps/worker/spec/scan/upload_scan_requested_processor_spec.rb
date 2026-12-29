# frozen_string_literal: true

require "digest"
require "spec_helper"
require "support/fake_clamd"
require "zip"

RSpec.describe SgWorker::Runtime::UploadScanRequestedProcessor do
  let(:config) { SgWorker::Config.new(env: {}) }
  let(:logger) { instance_double(Logger, info: nil, warn: nil, error: nil) }
  let(:storage_client) { instance_double(SgWorker::Runtime::StorageClient) }
  let(:scanner) { instance_double(SgWorker::Runtime::MalwareScanner) }
  let(:db_client) { FakeScanDbClient.new }
  let(:processor) do
    described_class.new(
      config: config,
      db_client: db_client,
      storage_client: storage_client,
      scanner: scanner,
      logger: logger
    )
  end
  let(:event) do
    {
      "event_id" => "event_scan_fixture",
      "event_name" => "upload.scan.requested.v1",
      "upload_id" => "upload_fixture",
      "job_id" => "job_fixture",
      "trace_id" => "trace_scan_fixture",
      "request_id" => "request_scan_fixture",
      "correlation_id" => "correlation_scan_fixture",
      "payload" => {
        "storage_key" => "uploads/orders.csv",
        "checksum_sha256" => "a" * 64,
        "content_type" => "text/csv",
        "byte_size" => 128
      }
    }
  end

  before { db_client.connection.store("order_id\n1\n") }

  it "marks clean scans and publishes upload.received without leaking scanner internals" do
    allow(storage_client).to receive(:read_object).with(storage_key: "uploads/orders.csv").and_return("order_id\n1\n")
    allow(scanner).to receive(:scan_io).and_return(
      SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil)
    )

    result = processor.process(event, retry_count: 0)

    expect(result.dig(:publish, :routing_key)).to eq("upload.received.v1")
    expect(result.dig(:publish, :payload, :event_name)).to eq("upload.received.v1")
    expect(result.dig(:publish, :payload, :payload)).to include(
      storage_key: "uploads/orders.csv",
      content_type: "text/csv",
      byte_size: 128
    )
    expect(db_client.connection.scan_status("upload_fixture")).to eq("clean")
    expect(db_client.connection.job_status("job_fixture")).to eq("pending")
  end

  it "quarantines infected uploads and does not publish a parse-ready event" do
    allow(storage_client).to receive(:read_object).with(storage_key: "uploads/orders.csv").and_return("EICAR")
    db_client.connection.store("EICAR")
    allow(scanner).to receive(:scan_io).and_return(
      SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Eicar-Test-Signature")
    )

    result = processor.process(event, retry_count: 0)

    expect(result).to eq(:quarantined)
    expect(db_client.connection.scan_status("upload_fixture")).to eq("infected")
    expect(db_client.connection.upload_status("upload_fixture")).to eq("quarantined")
    expect(db_client.connection.job_status("job_fixture")).to eq("failed")
    expect(db_client.connection.warnings).to include(include(code: "malware_detected", upload_id: "upload_fixture"))
    expect(db_client.connection.expired_artifacts_of).to eq(["job_fixture"])
    expect(db_client.connection.statements.first(2)).to match(["BEGIN", /SELECT id FROM jobs .* FOR UPDATE/])
  end

  it "gives the event that follows the same id when the message is repeated, and another one for another message" do
    allow(storage_client).to receive(:read_object).and_return("order_id\n1\n")
    allow(scanner).to receive(:scan_io).and_return(SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil))

    ids = [event, event, event.merge("event_id" => "event_other")].map do |message|
      processor.process(message, retry_count: 0).dig(:publish, :payload, :event_id)
    end

    expect(ids[0]).to eq(ids[1])
    expect(ids[2]).not_to eq(ids[0])
  end

  it "refuses a stored file whose content is not the registered one" do
    allow(storage_client).to receive(:read_object).and_return("order_id\n2\n")
    allow(scanner).to receive(:scan_io)

    expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::FileNotClearedError, "checksum_mismatch")

    expect(scanner).not_to have_received(:scan_io)
    expect_refused_with("checksum_mismatch")
  end

  it "refuses an upload registered over the size limit without reading it" do
    allow(storage_client).to receive(:read_object)
    db_client.connection.store("order_id\n1\n", byte_size: (100 * 1024 * 1024) + 1)

    expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::FileNotClearedError, "file_too_large_to_scan")

    expect(storage_client).not_to have_received(:read_object)
    expect_refused_with("file_too_large_to_scan")
  end

  it "fails the job when the file is not in the storage" do
    allow(storage_client).to receive(:read_object).and_raise(Aws::S3::Errors::NoSuchKey.new(nil, "missing"))

    expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::FileNotClearedError, "storage_object_not_found")

    expect_refused_with("storage_object_not_found")
  end

  {
    "a storage service error" => Aws::S3::Errors::ServiceUnavailable.new(nil, "busy"),
    "a storage network error" => Seahorse::Client::NetworkingError.new(StandardError.new("down"))
  }.each do |situation, error|
    it "retries after #{situation}" do
      allow(storage_client).to receive(:read_object).and_raise(error)

      expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::TransientProcessingError, /storage_transient_error/)
    end
  end

  it "keeps an infected record when a later scan refuses the file" do
    db_client.connection.flag_infected
    allow(storage_client).to receive(:read_object).and_return("order_id\n2\n")

    expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::FileNotClearedError)

    expect(db_client.connection.scan_status("upload_fixture")).to eq("infected")
    expect(db_client.connection.job_error_code).to eq("malware_detected")
  end

  it "keeps an infected record when the scanner is unavailable" do
    db_client.connection.flag_infected
    allow(storage_client).to receive(:read_object).and_return("order_id\n1\n")
    allow(scanner).to receive(:scan_io).and_raise(SgWorker::TransientProcessingError)

    expect { processor.process(event, retry_count: 0) }.to raise_error(SgWorker::TransientProcessingError)

    expect(db_client.connection.scan_status("upload_fixture")).to eq("infected")
  end

  describe "archives" do
    let(:clamd) { FakeClamd.new { |body| body.include?("INFECTED-MARKER") ? "stream: Test.Marker FOUND\0" : "stream: OK\0" } }
    let(:scanner) { SgWorker::Runtime::MalwareScanner.new(config: config) }
    let(:xlsx_type) { SgWorker::Processing::CsvZipParser::XLSX_CONTENT_TYPE }

    before { allow(TCPSocket).to receive(:new) { clamd.connect } }

    def archive(entries, zip64: true, encrypter: nil)
      Zip.write_zip64_support = zip64
      Zip::OutputStream.write_buffer(encrypter: encrypter) do |zip|
        entries.each do |name, content|
          zip.put_next_entry(name)
          zip.write(content)
        end
      end.string
    ensure
      Zip.write_zip64_support = true
    end

    def scan(content, content_type)
      allow(storage_client).to receive(:read_object).and_return(content)
      db_client.connection.store(content, content_type: content_type)
      processor.process(event, retry_count: 0)
    end

    { "with 64-bit sizes" => true, "with 32-bit sizes" => false }.each do |kind, zip64|
      it "scans the parsed entry of a ZIP #{kind}" do
        expect(scan(archive({ "a.csv" => "id\nINFECTED-MARKER\n" }, zip64: zip64), "application/zip")).to eq(:quarantined)
      end

      it "clears a clean ZIP #{kind}" do
        expect(scan(archive({ "a.csv" => "id\n1\n" }, zip64: zip64), "application/zip")).to include(:publish)
        expect(clamd.streams.last).to eq("id\n1\n")
      end

      it "scans every part of an XLSX #{kind}" do
        content = archive({ "xl/workbook.xml" => "<a/>", "xl/worksheets/sheet7.xml" => "INFECTED-MARKER" }, zip64: zip64)

        expect(scan(content, xlsx_type)).to eq(:quarantined)
      end
    end

    it "scans every part of an XLSX inside a ZIP" do
      xlsx = archive({ "xl/sharedStrings.xml" => "INFECTED-MARKER" })

      expect(scan(archive({ "book.xlsx" => xlsx }), "application/zip")).to eq(:quarantined)
    end

    it "refuses encrypted entries" do
      content = archive({ "a.csv" => "id\n1\n" }, encrypter: Zip::TraditionalEncrypter.new("secret"))

      expect { scan(content, "application/zip") }.to raise_error(SgWorker::FileNotClearedError, "archive_encrypted")
      expect_refused_with("archive_encrypted")
    end

    %w[application/zip xlsx].each do |type|
      it "refuses an archive that expands too much (#{type})" do
        content = archive({ "a.csv" => "0" * 5_000_000 })

        expect { scan(content, type == "xlsx" ? xlsx_type : type) }.to raise_error(SgWorker::FileNotClearedError, "zip_bomb_suspected")
      end
    end

    { "one entry" => { "a.csv" => 1_100 }, "all entries together" => { "a.csv" => 600, "b.txt" => 600 } }.each do |what, sizes|
      it "refuses an archive when #{what} expands past the size limit, without extracting it" do
        stub_const("SgWorker::Runtime::MalwareScanner::MAX_BYTES", 1_000)
        content = archive(sizes.transform_values { |size| "0" * size })

        expect { scan(content, "application/zip") }.to raise_error(SgWorker::FileNotClearedError, "file_too_large_to_scan")
        expect(clamd.streams).to eq([content])
        expect_refused_with("file_too_large_to_scan")
      end
    end

    it "refuses an entry larger than it declares" do
      content = archive({ "a.csv" => "7" * 3_000 }, zip64: false)
      directory = content.index("PK\x01\x02".b)
      content[directory + 24, 4] = [10].pack("V")

      expect { scan(content, "application/zip") }.to raise_error(SgWorker::FileNotClearedError, "zip_bomb_suspected")
    end

    it "refuses a file that is not a readable archive" do
      expect { scan("not a zip", "application/zip") }.to raise_error(SgWorker::FileNotClearedError, "invalid_archive")
      expect_refused_with("invalid_archive")
    end
  end

  def expect_refused_with(error_code)
    expect(db_client.connection.scan_status("upload_fixture")).to eq("error")
    expect(db_client.connection.job_status("job_fixture")).to eq("failed")
    expect(db_client.connection.job_error_code).to eq(error_code)
  end
end

class FakeScanDbClient
  attr_reader :connection

  def initialize
    @connection = FakeScanConnection.new
  end

  def with_connection
    yield(connection)
  end
end

class FakeScanConnection
  attr_reader :warnings, :job_error_code, :expired_artifacts_of, :statements

  def initialize
    @uploads = { "upload_fixture" => "registered" }
    @jobs = { "job_fixture" => "pending" }
    @scans = { "upload_fixture" => "pending" }
    @warnings = []
    @expired_artifacts_of = []
    @statements = []
    @consumed_events = []
  end

  def store(content, content_type: "text/csv", byte_size: content.bytesize)
    @stored = { "checksum_sha256" => Digest::SHA256.hexdigest(content), "content_type" => content_type, "byte_size" => byte_size.to_s }
  end

  def flag_infected
    @scans["upload_fixture"] = "infected"
    @jobs["job_fixture"] = "failed"
    @job_error_code = "malware_detected"
  end

  def scan_status(upload_id)
    @scans.fetch(upload_id)
  end

  def upload_status(upload_id)
    @uploads.fetch(upload_id)
  end

  def job_status(job_id)
    @jobs.fetch(job_id)
  end

  def exec(sql)
    @statements << sql if sql == "BEGIN"
    true
  end

  def exec_params(sql, params)
    @statements << sql if @statements.any?
    rows = rows_for(sql, params)
    return FakeScanResult.new(rows) if rows

    case sql
    when /UPDATE job_artifacts/, /WITH updated AS/, /SET status = 'failed', error_code = \$2/
      close_job(sql, params)
    when /UPDATE malware_scans SET status = 'scanning'/
      write_scan(sql, params[0], "scanning")
    when /UPDATE malware_scans SET status = \$1/
      write_scan(sql, params[2], params[0])
    when /UPDATE uploads SET status = 'quarantined'/
      @uploads[params[0]] = "quarantined"
    when /UPDATE jobs SET status = 'failed'/
      @jobs[params[0]] = "failed"
    when /INSERT INTO operational_warnings/
      @warnings << { id: params[0], job_id: params[1], upload_id: params[2], code: params[3], message: params[4] }
    when /INSERT INTO audit_events/, /INSERT INTO analytics_job_snapshots/, /SELECT id FROM jobs .* FOR UPDATE/
      nil
    when /INSERT INTO realtime_events/
      # Postgres refuses this INSERT ... SELECT when the upload id is both a selected value and a filter.
      raise "inconsistent types deduced for parameter $2" if sql.scan("$2").size > 1
    else
      raise "Unhandled SQL in FakeScanConnection: #{sql.lines.first.to_s.strip}"
    end

    FakeScanResult.new([])
  end

  private

  def rows_for(sql, params)
    return [@stored] if sql.match?(/SELECT checksum_sha256, content_type.* FROM uploads/)
    return unless sql.include?("INSERT INTO worker_consumed_events")
    return [] if @consumed_events.include?(params[1])

    @consumed_events << params[1]
    [{ "id" => params[0] }]
  end

  def close_job(sql, params)
    return @expired_artifacts_of << params[0] if sql.include?("job_artifacts")
    return write_scan(sql, params[0], params[2]) if sql.include?("malware_scans")
    return if @job_error_code == "malware_detected" && sql.include?("error_code IS DISTINCT FROM 'malware_detected'")

    @jobs[params[0]] = "failed"
    @job_error_code = params[1]
  end

  def write_scan(sql, upload_id, status)
    return if @scans[upload_id] == "infected" && sql.include?("status <> 'infected'")

    @scans[upload_id] = status
  end
end

class FakeScanResult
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
