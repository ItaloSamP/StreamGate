require "net/http"

# The only way out to a destination chosen by a user (webhooks and the like). It never reaches an
# internal address: the name is resolved once, every address is checked and the connection goes to
# a checked address. Internal services (storage, broker, analytics) do not use it.
#
#   SafeHttp.get(url, headers:, max_redirects: 0, **limits)
#   SafeHttp.post(url, body:, headers:, **limits)
#
# Limits: connect_timeout, total_timeout (seconds, redirects included), max_bytes (received per
# response, headers included), ports and read_body (false closes the connection after the headers).
# Any failure to get a response raises SafeHttp::Error; its message is only the kind.
module SafeHttp
  Response = Struct.new(:status, :headers, :body, keyword_init: true) do
    def success?
      status.between?(200, 299)
    end
  end

  def self.get(url, **options)
    Request.new(:get, url, **options).call
  end

  def self.post(url, body:, **options)
    Request.new(:post, url, body: body, **options).call
  end
end
