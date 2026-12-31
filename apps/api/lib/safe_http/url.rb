require "uri"

module SafeHttp
  # The rule for the URL alone, without DNS, so a form can apply it when the URL is saved.
  module Url
    DEFAULT_PORTS = [ 443 ].freeze

    # The URI, or nil when the URL is not acceptable.
    def self.parse(value, ports: DEFAULT_PORTS, allow_http: false)
      uri = URI.parse(value.to_s)
      accepted = uri.is_a?(URI::HTTP) && (uri.scheme == "https" || allow_http) &&
                 uri.hostname.present? && uri.userinfo.nil? && ports.include?(uri.port)
      uri if accepted
    rescue URI::Error
      nil
    end
  end
end
