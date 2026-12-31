class NotificationSetting < ApplicationRecord
  include PrefixedId

  prefixed_id_with "notifset"

  belongs_to :user
  has_many :webhook_deliveries, dependent: :restrict_with_exception

  before_validation :ensure_webhook_secret, if: :webhook_enabled?

  validates :user_id, uniqueness: true
  validates :webhook_url, presence: true, if: :webhook_enabled?
  validate :webhook_url_must_be_acceptable

  attr_accessor :webhook_secret

  def self.for_user(user)
    find_or_create_by!(user: user)
  end

  private

  def ensure_webhook_secret
    return if webhook_secret_digest.present?

    self.webhook_secret = SecureRandom.hex(32)
    self.webhook_secret_digest = Digest::SHA256.hexdigest(webhook_secret)
  end

  # Same rule as the delivery, so a URL that could never be called is refused here.
  def webhook_url_must_be_acceptable
    return if webhook_url.blank?

    errors.add(:webhook_url, :invalid) unless SafeHttp::Url.parse(webhook_url)
  end
end
