# frozen_string_literal: true

require "spec_helper"

RSpec.describe SgWorker::Runtime::StorageClient do
  let!(:s3) { Aws::S3::Client.new(stub_responses: true, region: "us-east-1") }
  let(:storage) { described_class.new(config: SgWorker::Config.new(env: {})) }

  before do
    allow(Aws::S3::Client).to receive(:new).and_return(s3)
    stub_const("SgWorker::Runtime::MalwareScanner::MAX_BYTES", 10)
  end

  it "reads an object of the largest size that can be scanned" do
    s3.stub_responses(:get_object, body: "x" * 10)

    expect(storage.read_object(storage_key: "k")).to eq("x" * 10)
  end

  it "refuses a larger object without asking for all of it" do
    s3.stub_responses(:get_object, body: "x" * 11)

    expect { storage.read_object(storage_key: "k") }.to raise_error(SgWorker::FileNotClearedError, "file_too_large_to_scan")
    expect(s3.api_requests.last.fetch(:params)).to include(range: "bytes=0-10")
  end

  it "reads an empty object, for which a range is invalid" do
    s3.stub_responses(:get_object, "InvalidRange")

    expect(storage.read_object(storage_key: "k")).to eq("")
  end
end
