require "bunny"

module Messaging
  # A publish only succeeds when the broker confirms it and some queue receives it.
  # Inside `open` the connection is reused; outside, each publish opens its own.
  class RabbitPublisher
    TIMEOUT_MS = 5_000

    def initialize(
      host: Rails.application.config.x.broker_host,
      port: Rails.application.config.x.broker_port,
      username: Rails.application.config.x.broker_username,
      password: Rails.application.config.x.broker_password,
      vhost: Rails.application.config.x.broker_vhost,
      exchange_name: Rails.application.config.x.broker_exchange
    )
      @host = host
      @port = port
      @username = username
      @password = password
      @vhost = vhost
      @exchange_name = exchange_name
      @keep_open = false
    end

    def open
      @keep_open = true
      yield self
    ensure
      close
      @keep_open = false
    end

    def publish!(routing_key:, payload:, headers: {}, message_id: nil)
      returned = false
      exchange = channel.topic(exchange_name, durable: true)
      exchange.on_return { returned = true }
      exchange.publish(
        payload.to_json,
        routing_key: routing_key,
        message_id: message_id,
        content_type: "application/json",
        persistent: true,
        mandatory: true,
        headers: headers
      )
      raise PublishError, "broker did not confirm the message" unless channel.wait_for_confirms
      raise PublishError, "unroutable: no queue bound to #{routing_key}" if returned
    rescue PublishError
      close
      raise
    rescue StandardError => error
      close
      raise BrokerUnavailableError, "failed to publish message: #{error.message}"
    ensure
      close unless @keep_open
    end

    # Messages ready in the queue; nil when the queue does not exist.
    def message_count(queue_name)
      channel.queue(queue_name, passive: true).message_count
    rescue Bunny::NotFound
      close
      nil
    ensure
      close unless @keep_open
    end

    def close
      @session&.close
    rescue StandardError
      nil
    ensure
      @session = @channel = nil
    end

    private

    attr_reader :host, :port, :username, :password, :vhost, :exchange_name

    def channel
      return @channel if @session&.open? && @channel&.open?

      close
      @session = Bunny.new(
        hostname: host,
        port: port,
        username: username,
        password: password,
        vhost: vhost,
        automatically_recover: false,
        # Defaults to true even without automatically_recover, and a recovering channel blocks the publish.
        recover_from_connection_close: false,
        connection_timeout: TIMEOUT_MS / 1000,
        continuation_timeout: TIMEOUT_MS
      )
      @session.start
      @channel = @session.create_channel.tap(&:confirm_select)
    end
  end
end
