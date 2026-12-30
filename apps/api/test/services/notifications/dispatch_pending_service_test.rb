require "test_helper"
require_relative "../../lib/safe_http/safe_http_test_support"

class DispatchPendingServiceTest < ActiveSupport::TestCase
  HOST = "hooks.example.test"

  setup do
    @setting = NotificationSetting.create!(user: users(:operator), webhook_enabled: true, webhook_url: "https://#{HOST}/streamgate")
    @delivery = WebhookDelivery.create!(
      notification_setting: @setting, channel: :webhook, event_name: "notification.webhook_test",
      payload: { "title" => "Teste" }, signature: "abc123", trace_id: "trace-1", next_attempt_at: 1.minute.ago
    )
  end

  test "a webhook that resolves to an internal address is not called and the error hides the address" do
    SafeHttpTestSupport.with_dns({ HOST => [ [ "10.0.0.5" ] ] }) do |lookups|
      Notifications::DispatchPendingService.call
      assert_equal [ HOST ], lookups
    end

    @delivery.reload
    assert @delivery.pending?
    assert_equal 1, @delivery.attempts_count
    assert_equal "blocked_destination", @delivery.last_error
  end

  test "a successful webhook is delivered with body and signature, without reading the response" do
    calls = answering(204) { Notifications::DispatchPendingService.call }

    @delivery.reload
    assert @delivery.delivered?
    assert_equal 204, @delivery.response_status
    url, options = calls.sole
    assert_equal "https://#{HOST}/streamgate", url
    assert_equal({ "title" => "Teste" }, JSON.parse(options[:body]))
    assert_equal "abc123", options[:headers]["X-StreamGate-Signature"]
    assert_equal false, options[:read_body]
  end

  test "an unexpected error stores only its class" do
    @delivery.update!(signature: "secret\r\nX-Other: 1")

    Notifications::DispatchPendingService.call

    assert_equal "ArgumentError", @delivery.reload.last_error
  end

  test "a redirect or an error status is retried with the status only" do
    answering(302) { Notifications::DispatchPendingService.call }

    @delivery.reload
    assert @delivery.pending?
    assert_equal "http_302", @delivery.last_error
  end

  private

  # Answers SafeHttp.post in this thread and returns the calls it received.
  def answering(status)
    calls = []
    original = SafeHttp.method(:post)
    test_thread = Thread.current
    SafeHttp.define_singleton_method(:post) do |url, **options|
      next original.call(url, **options) unless Thread.current == test_thread

      calls << [ url, options ]
      SafeHttp::Response.new(status: status, headers: {}, body: nil)
    end
    yield
    calls
  ensure
    SafeHttp.define_singleton_method(:post, original)
  end
end
