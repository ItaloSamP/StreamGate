# frozen_string_literal: true

require "spec_helper"

class FakeWorkerChannel
  attr_reader :acked_tags

  def initialize
    @acked_tags = []
  end

  def ack(delivery_tag)
    @acked_tags << delivery_tag
  end
end

class FakeWorkerExchange
  attr_reader :published

  def initialize
    @published = []
  end

  def publish(payload, options = {})
    @published << options.merge(payload: payload)
  end
end

RSpec.describe SgWorker::Runtime::Consumer do
  let(:config) { SgWorker::Config.new(env: { "WORKER_MAX_RETRIES" => "3" }) }
  let(:logger) { instance_double(Logger, info: nil, warn: nil, error: nil) }
  let(:consumer) { described_class.new(config: config, logger: logger) }
  let(:channel) { FakeWorkerChannel.new }
  let(:exchange) { FakeWorkerExchange.new }
  let(:delivery_info) { Struct.new(:delivery_tag).new("delivery-1") }

  before do
    consumer.instance_variable_set(:@processor, processor)
    consumer.instance_variable_set(:@public_link_processor, public_link_processor)
    consumer.instance_variable_set(:@db_client, db_client)
    allow(consumer).to receive(:sleep)
  end

  let(:processor) { instance_double(SgWorker::Runtime::UploadReceivedProcessor, process: :processed) }
  let(:public_link_processor) { instance_double(SgWorker::Runtime::PublicLinkRequestedProcessor, process: public_link_result) }
  let(:public_link_result) { :processed }
  let(:db_client) { instance_double(SgWorker::Runtime::DbClient, record_processing_metric: nil) }
  let(:handled_before) { 0 }

  before do
    connection = instance_double(PG::Connection, exec_params: instance_double(PG::Result, ntuples: handled_before))
    allow(db_client).to receive(:with_connection).and_yield(connection)
  end

  it "takes one message in advance per queue, so that the others stay counted in the broker" do
    queue = instance_double(Bunny::Queue, bind: nil)
    calls = []
    allow(queue).to receive(:subscribe) { calls << :subscribe }
    bunny_channel = instance_double(Bunny::Channel, topic: exchange, queue: queue, open?: false)
    allow(bunny_channel).to receive(:prefetch) { |count| calls << [:prefetch, count] }
    allow(consumer).to receive(:build_session)
      .and_return(instance_double(Bunny::Session, start: nil, create_channel: bunny_channel, open?: false))

    consumer.run

    expect(calls).to eq([[:prefetch, 1], :subscribe, :subscribe, :subscribe, :subscribe])
  end

  context "when the message had its effect before" do
    let(:handled_before) { 1 }

    it "acks it without processing it again" do
      consumer.send(:handle_message, channel, exchange, delivery_info, properties, public_link_payload.to_json)

      expect(public_link_processor).not_to have_received(:process)
      expect(exchange.published).to be_empty
      expect(channel.acked_tags).to eq(["delivery-1"])
      expect(db_client).to have_received(:record_processing_metric).with(hash_including(status: "duplicate"))
    end
  end

  it "acks valid messages and records processing metrics" do
    payload = event_payload.to_json

    consumer.send(:handle_message, channel, exchange, delivery_info, properties, payload)

    expect(processor).to have_received(:process).with(hash_including("event_id" => "event_fixture"), retry_count: 0)
    expect(channel.acked_tags).to eq(["delivery-1"])
    expect(exchange.published).to be_empty
    expect(db_client).to have_received(:record_processing_metric).with(hash_including(status: "processed", moved_to_dlq: false))
  end

  it "routes public link requests to the dedicated processor and publishes the follow-up event" do
    followup = {
      publish: {
        routing_key: "upload.received.v1",
        payload: {
          event_id: "event_received_from_public",
          event_name: "upload.received.v1",
          payload_version: 1,
          job_id: "job_fixture",
          upload_id: "upload_fixture",
          trace_id: "trace_fixture",
          payload: { storage_key: "uploads/external/orders.csv", content_type: "text/csv" }
        }
      }
    }
    allow(public_link_processor).to receive(:process).and_return(followup)

    consumer.send(:handle_message, channel, exchange, delivery_info, properties, public_link_payload.to_json)

    expect(public_link_processor).to have_received(:process).with(hash_including("event_name" => "upload.public_link.requested.v1"), retry_count: 0)
    expect(processor).not_to have_received(:process)
    expect(exchange.published.first).to include(routing_key: "upload.received.v1")
    expect(channel.acked_tags).to eq(["delivery-1"])

    consumer.send(:handle_message, channel, exchange, delivery_info, properties, public_link_payload.to_json)
    expect(exchange.published.map { |message| JSON.parse(message[:payload])["event_id"] }.uniq.size).to eq(1)
  end

  it "moves public link poison messages to the dedicated DLQ after max retries" do
    allow(public_link_processor).to receive(:process).and_raise(SgWorker::TransientProcessingError, "remote timeout")

    consumer.send(:handle_message, channel, exchange, delivery_info, properties("x-retry-count" => 3), public_link_payload.to_json)

    expect(exchange.published.first).to include(
      routing_key: "upload.public_link.requested.v1.dlq",
      headers: hash_including("x-dead-letter-reason" => "max_retries_exceeded", "x-retry-count" => 3)
    )
    expect(channel.acked_tags).to eq(["delivery-1"])
  end

  it "moves invalid json to DLQ and acks without requeue" do
    consumer.send(:handle_message, channel, exchange, delivery_info, properties, "{invalid-json")

    expect(channel.acked_tags).to eq(["delivery-1"])
    expect(exchange.published.first).to include(
      payload: "{invalid-json",
      routing_key: "upload.received.v1.dlq",
      headers: hash_including("x-dead-letter-reason" => "invalid_json")
    )
  end

  it "retries transient errors with bounded backoff before acking" do
    allow(processor).to receive(:process).and_raise(SgWorker::TransientProcessingError, "storage timeout")

    consumer.send(:handle_message, channel, exchange, delivery_info, properties("x-retry-count" => 1), event_payload.to_json)

    expect(consumer).to have_received(:sleep).with(2)
    expect(channel.acked_tags).to eq(["delivery-1"])
    expect(exchange.published.first).to include(
      routing_key: "upload.received.v1",
      headers: hash_including("x-retry-count" => 2, "x-backoff-seconds" => 2)
    )
    expect(db_client).to have_received(:record_processing_metric).with(hash_including(status: "retried", retry_count: 2, moved_to_dlq: false))
  end

  it "moves transient poison messages to DLQ after max retries" do
    allow(processor).to receive(:process).and_raise(SgWorker::TransientProcessingError, "storage timeout")

    consumer.send(:handle_message, channel, exchange, delivery_info, properties("x-retry-count" => 3), event_payload.to_json)

    expect(consumer).not_to have_received(:sleep)
    expect(channel.acked_tags).to eq(["delivery-1"])
    expect(exchange.published.first).to include(
      routing_key: "upload.received.v1.dlq",
      headers: hash_including("x-dead-letter-reason" => "max_retries_exceeded", "x-retry-count" => 3)
    )
    expect(db_client).to have_received(:record_processing_metric).with(hash_including(status: "dlq", retry_count: 3, moved_to_dlq: true))
  end

  it "acks terminal errors without retry or DLQ requeue" do
    allow(processor).to receive(:process).and_raise(SgWorker::TerminalProcessingError, "invalid_event_name")

    consumer.send(:handle_message, channel, exchange, delivery_info, properties, event_payload.to_json)

    expect(channel.acked_tags).to eq(["delivery-1"])
    expect(exchange.published).to be_empty
    expect(db_client).to have_received(:record_processing_metric).with(hash_including(status: "failed_terminal", moved_to_dlq: false))
  end

  def event_payload
    {
      "event_id" => "event_fixture",
      "event_name" => "upload.received.v1",
      "job_id" => "job_fixture",
      "upload_id" => "upload_fixture",
      "trace_id" => "trace_fixture",
      "payload" => { "storage_key" => "uploads/user/file.csv", "content_type" => "text/csv" }
    }
  end

  def public_link_payload
    event_payload.merge(
      "event_id" => "event_public_link",
      "event_name" => "upload.public_link.requested.v1",
      "payload" => {
        "acquisition_id" => "acq_public",
        "source_url" => "https://data.example.com/orders.csv",
        "storage_key" => "uploads/external/orders.csv"
      }
    )
  end

  def properties(headers = {})
    Struct.new(:headers).new(headers)
  end
end
