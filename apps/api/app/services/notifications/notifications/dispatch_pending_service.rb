module Notifications
  class DispatchPendingService < ApplicationService
    def initialize(limit: 25)
      @limit = limit
    end

    def call
      WebhookDelivery.pending.where("next_attempt_at <= ?", Time.current).limit(limit).find_each do |delivery|
        dispatch(delivery)
      end
    end

    private

    attr_reader :limit

    def dispatch(delivery)
      case delivery.channel
      when "email"
        delivery.update!(status: :delivered, attempts_count: delivery.attempts_count + 1, delivered_at: Time.current)
      when "webhook"
        post_webhook(delivery)
      end
    rescue SafeHttp::Error => error
      delivery.schedule_retry!(error: error.message)
    rescue StandardError => error
      # Only the class: the message may carry a header, an address or data.
      delivery.schedule_retry!(error: error.class.name)
    end

    def post_webhook(delivery)
      url = delivery.notification_setting.webhook_url
      return delivery.schedule_retry!(error: "missing webhook url") if url.blank?

      headers = { "Content-Type" => "application/json" }
      headers["X-StreamGate-Signature"] = delivery.signature if delivery.signature.present?

      response = SafeHttp.post(url, body: JSON.generate(delivery.payload), headers: headers, read_body: false,
                                    connect_timeout: 2, total_timeout: 5)

      if response.success?
        delivery.update!(status: :delivered, attempts_count: delivery.attempts_count + 1, delivered_at: Time.current, response_status: response.status)
      else
        delivery.schedule_retry!(error: "http_#{response.status}")
      end
    end
  end
end
