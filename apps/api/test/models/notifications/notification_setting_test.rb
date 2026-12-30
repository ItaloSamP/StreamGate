require "test_helper"

class NotificationSettingTest < ActiveSupport::TestCase
  test "accepts only a webhook URL that the delivery can call" do
    setting = NotificationSetting.new(user: users(:operator), webhook_enabled: true)

    [ "https://hooks.example.test/a?b=1", "https://hooks.example.test:443/" ].each do |url|
      setting.webhook_url = url
      assert setting.valid?, url
    end
    [ "http://hooks.example.test/", "https://hooks.example.test:8443/", "https://user@hooks.example.test/",
      "https:///path", "not a url" ].each do |url|
      setting.webhook_url = url
      assert_not setting.valid?, url
      assert setting.errors.of_kind?(:webhook_url, :invalid), url
    end
  end
end
