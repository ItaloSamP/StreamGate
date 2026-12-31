# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe SgWorker::Runtime::PublicLinkFetcher do
  let(:storage_client) do
    Class.new do
      attr_reader :written

      def write_object_stream(storage_key:, io:, content_type:)
        @written = { storage_key: storage_key, body: io.read, content_type: content_type }
      end
    end.new
  end

  let(:fetcher) do
    described_class.new(
      storage_client: storage_client,
      max_bytes: 10 * 1024,
      resolver: ->(host) { host == "data.example.com" ? ["93.184.216.34"] : ["127.0.0.1"] },
      http_client: fake_http_client
    )
  end

  it "downloads a public CSV URL to storage by stream and returns checksum metadata" do
    response = SgWorker::Runtime::PublicLinkFetcher::HttpResponse.new(
      status: 200,
      headers: { "content-type" => "text/csv", "content-length" => "18" },
      body: StringIO.new("name,cpf\nAlice,123\n"),
      final_url: "https://data.example.com/export.csv"
    )

    fake_http_client = Class.new do
      define_method(:head) { |_| response }
      define_method(:get) { |_| response }
    end.new

    fetcher = described_class.new(
      storage_client: storage_client,
      max_bytes: 10 * 1024,
      resolver: ->(_) { ["93.184.216.34"] },
      http_client: fake_http_client
    )

    result = fetcher.call(url: "https://data.example.com/export.csv", storage_key: "uploads/external/export.csv")

    expect(result.content_type).to eq("text/csv")
    expect(result.byte_size).to eq(19)
    expect(result.checksum_sha256).to match(/\A[a-f0-9]{64}\z/)
    expect(storage_client.written[:body]).to include("Alice")
  end

  it "treats text/plain csv links as CSV when the final URL has a csv extension" do
    response = SgWorker::Runtime::PublicLinkFetcher::HttpResponse.new(
      status: 200,
      headers: { "content-type" => "text/plain; charset=utf-8", "content-length" => "18" },
      body: StringIO.new("name,cpf\nAlice,123\n"),
      final_url: "https://data.example.com/export.csv"
    )

    fake_http_client = Class.new do
      define_method(:head) { |_| response }
      define_method(:get) { |_| response }
    end.new

    fetcher = described_class.new(
      storage_client: storage_client,
      max_bytes: 10 * 1024,
      resolver: ->(_) { ["93.184.216.34"] },
      http_client: fake_http_client
    )

    result = fetcher.call(url: "https://data.example.com/export.csv", storage_key: "uploads/external/export.csv")

    expect(result.content_type).to eq("text/csv")
    expect(storage_client.written[:content_type]).to eq("text/csv")
  end

  it "blocks private destinations before issuing HTTP requests" do
    expect do
      fetcher.call(url: "http://localhost/private.csv", storage_key: "uploads/external/private.csv")
    end.to raise_error(SgWorker::TerminalProcessingError, /public_link_url_not_public/)
  end

  it "scans the downloaded tempfile before writing it to storage" do
    response = SgWorker::Runtime::PublicLinkFetcher::HttpResponse.new(
      status: 200,
      headers: { "content-type" => "text/csv", "content-length" => "18" },
      body: StringIO.new("name,cpf\nAlice,123\n"),
      final_url: "https://data.example.com/export.csv"
    )
    fake_http_client = Class.new do
      define_method(:head) { |_| response }
      define_method(:get) { |_| response }
    end.new
    scanner = instance_double(SgWorker::Runtime::MalwareScanner)
    allow(scanner).to receive(:scan_io).and_return(SgWorker::Runtime::MalwareScanner::Result.new(status: "clean", signature: nil))

    result = described_class.new(
      storage_client: storage_client,
      max_bytes: 10 * 1024,
      resolver: ->(_) { ["93.184.216.34"] },
      http_client: fake_http_client,
      scanner: scanner
    ).call(url: "https://data.example.com/export.csv", storage_key: "uploads/external/export.csv")

    expect(scanner).to have_received(:scan_io)
    expect(result.scan_status).to eq("clean")
    expect(storage_client.written[:body]).to include("Alice")
  end

  it "does not write infected public links to storage" do
    response = SgWorker::Runtime::PublicLinkFetcher::HttpResponse.new(
      status: 200,
      headers: { "content-type" => "text/csv", "content-length" => "68" },
      body: StringIO.new('X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*'),
      final_url: "https://data.example.com/eicar.csv"
    )
    fake_http_client = Class.new do
      define_method(:head) { |_| response }
      define_method(:get) { |_| response }
    end.new
    scanner = instance_double(SgWorker::Runtime::MalwareScanner)
    allow(scanner).to receive(:scan_io).and_return(SgWorker::Runtime::MalwareScanner::Result.new(status: "infected", signature: "Eicar-Test-Signature"))

    expect do
      described_class.new(
        storage_client: storage_client,
        max_bytes: 10 * 1024,
        resolver: ->(_) { ["93.184.216.34"] },
        http_client: fake_http_client,
        scanner: scanner
      ).call(url: "https://data.example.com/eicar.csv", storage_key: "uploads/external/eicar.csv")
    end.to raise_error(SgWorker::MalwareDetectedError, /public_link_malware_detected/)

    expect(storage_client.written).to be_nil
  end

  it "caps max_bytes at 100 MB" do
    expect(described_class::MAX_BYTES).to eq(100 * 1024 * 1024)

    head_response = SgWorker::Runtime::PublicLinkFetcher::HttpResponse.new(
      status: 200,
      headers: { "content-type" => "text/csv", "content-length" => ((100 * 1024 * 1024) + 1).to_s },
      body: StringIO.new(""),
      final_url: "https://data.example.com/huge.csv"
    )
    fake_client = Class.new do
      define_method(:head) { |_| head_response }
      define_method(:get) { |_| raise "should not be called" }
    end.new

    capped_fetcher = described_class.new(
      storage_client: storage_client,
      max_bytes: 200 * 1024 * 1024,
      resolver: ->(_) { ["93.184.216.34"] },
      http_client: fake_client
    )

    expect do
      capped_fetcher.call(url: "https://data.example.com/huge.csv", storage_key: "uploads/external/huge.csv")
    end.to raise_error(SgWorker::ProcessingLimitError, "public_link_too_large")

    expect(storage_client.written).to be_nil
  end

  it "reads the response in chunks and stops as soon as max_bytes is exceeded" do
    chunks_read = 0
    chunked_body = Class.new do
      define_method(:read_body) do |&block|
        %w[12345 67890 ABCDE].each do |chunk|
          chunks_read += 1
          block.call(chunk)
        end
      end
    end.new

    head_response = SgWorker::Runtime::PublicLinkFetcher::HttpResponse.new(
      status: 200,
      headers: { "content-type" => "text/csv" },
      body: StringIO.new(""),
      final_url: "https://data.example.com/stream.csv"
    )
    get_response = SgWorker::Runtime::PublicLinkFetcher::HttpResponse.new(
      status: 200,
      headers: { "content-type" => "text/csv" },
      body: chunked_body,
      final_url: "https://data.example.com/stream.csv"
    )
    streaming_http_client = Class.new do
      define_method(:head) { |_| head_response }
      define_method(:get) do |_url, &block|
        block.call(get_response)
      end
    end.new

    streaming_fetcher = described_class.new(
      storage_client: storage_client,
      max_bytes: 8,
      resolver: ->(_) { ["93.184.216.34"] },
      http_client: streaming_http_client
    )

    expect do
      streaming_fetcher.call(url: "https://data.example.com/stream.csv", storage_key: "uploads/external/stream.csv")
    end.to raise_error(SgWorker::ProcessingLimitError, "public_link_too_large")

    expect(chunks_read).to eq(2)
    expect(storage_client.written).to be_nil
  end

  it "streams GET responses through NetHttpClient without buffering response.body" do
    chunks_read = 0
    fake_net_response = Class.new do
      define_method(:code) { "200" }
      define_method(:each_header) { { "content-type" => "text/csv" } }
      define_method(:body) { raise "response.body must not be buffered" }
      define_method(:read_body) do |&block|
        %w[12345 67890 ABCDE].each do |chunk|
          chunks_read += 1
          block.call(chunk)
        end
      end
    end.new

    fake_http = Class.new do
      define_method(:request) do |_req, &block|
        raise "request must stream via block" unless block

        block.call(fake_net_response)
      end
    end.new

    allow(Net::HTTP).to receive(:start).and_yield(fake_http)

    client = described_class::NetHttpClient.new
    collected = []
    client.get("https://data.example.com/stream.csv") do |response|
      response.body.read_body do |chunk|
        collected << chunk
        break if collected.size == 2
      end
    end

    expect(collected).to eq(%w[12345 67890])
    expect(chunks_read).to eq(2)
  end

  def fake_http_client
    Class.new do
      def head(_url)
        raise "should not be called"
      end

      def get(_url)
        raise "should not be called"
      end
    end.new
  end
end
