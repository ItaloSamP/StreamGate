# frozen_string_literal: true

require "spec_helper"

RSpec.describe SgWorker::Config do
  it "scans by default" do
    expect(described_class.new(env: {}).clamav_enabled).to be(true)
  end

  it "defaults public_link_max_bytes to 100 MB" do
    expect(described_class.new(env: {}).public_link_max_bytes).to eq(100 * 1024 * 1024)
  end

  ["true", "yes", "", "2"].each do |value|
    it "refuses CLAMAV_ENABLED=#{value.inspect}" do
      expect { described_class.new(env: { "CLAMAV_ENABLED" => value, "WORKER_ENV" => "test" }) }.to raise_error(ArgumentError, /CLAMAV_ENABLED/)
    end
  end

  %w[development test].each do |name|
    it "allows the scanner to be off in #{name}" do
      expect(described_class.new(env: { "CLAMAV_ENABLED" => "0", "WORKER_ENV" => name }).clamav_enabled).to be(false)
    end
  end

  [{}, { "WORKER_ENV" => "production" }, { "WORKER_ENV" => "staging" }].each do |env|
    it "refuses to start with the scanner off when the environment is #{env.fetch("WORKER_ENV", "not set")}" do
      expect { described_class.new(env: env.merge("CLAMAV_ENABLED" => "0")) }.to raise_error(ArgumentError, /WORKER_ENV/)
    end
  end
end
