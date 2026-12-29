# Queue of core-consumer. A message outside the contract goes to the DLQ; a failure to apply
# it (database down) goes back to the queue.
class StageStartedSubscription
  QUEUE = "streamgate.core.asset.stage_started.v1".freeze
  DLQ = "#{QUEUE}.dlq".freeze
  RETRY_PAUSE_SECONDS = 5

  def start
    config = Rails.application.config.x
    @session = Bunny.new(
      hostname: config.broker_host, port: config.broker_port, username: config.broker_username,
      password: config.broker_password, vhost: config.broker_vhost
    )
    @session.start
    channel = @session.create_channel
    channel.prefetch(10)
    queue = declare(channel, config.broker_exchange)
    queue.subscribe(manual_ack: true) { |delivery, _properties, body| handle(channel, delivery.delivery_tag, body) }
    self
  rescue StandardError
    stop
    raise
  end

  def stop
    @session&.close
  end

  private

  def declare(channel, exchange_name)
    exchange = channel.topic(exchange_name, durable: true)
    channel.queue(DLQ, durable: true).bind(exchange, routing_key: DLQ)
    queue = channel.queue(
      QUEUE, durable: true,
      arguments: { "x-dead-letter-exchange" => exchange_name, "x-dead-letter-routing-key" => DLQ }
    )
    queue.bind(exchange, routing_key: StageStartedConsumer::EVENT_NAME)
  end

  def handle(channel, tag, body)
    text = body.dup.force_encoding(Encoding::UTF_8)
    raise StageStartedConsumer::InvalidMessage, "not UTF-8" unless text.valid_encoding?

    Rails.application.executor.wrap { StageStartedConsumer.call(JSON.parse(text)) }
    channel.ack(tag)
  rescue JSON::ParserError, StageStartedConsumer::InvalidMessage
    Rails.logger.warn("stage_started.rejected bytes=#{body.bytesize}")
    channel.nack(tag, false, false)
  rescue ActiveRecord::ActiveRecordError => error
    Rails.logger.error("stage_started.failed class=#{error.class}")
    sleep RETRY_PAUSE_SECONDS
    channel.nack(tag, false, true)
  rescue StandardError => error
    # The same message would fail the same way for ever.
    Rails.logger.error("stage_started.rejected class=#{error.class}")
    channel.nack(tag, false, false)
  end
end
