require "net/http"
require "openssl"
require "timeout"
require "uri"

module SafeHttp
  class Request
    REDIRECTS = [ 301, 302, 303, 307, 308 ].freeze
    HEADER_NAME = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/n
    VERBS = { get: Net::HTTP::Get, post: Net::HTTP::Post }.freeze

    # allow_http exists for tests against a local server and is refused in any other environment.
    def initialize(verb, url, body: nil, headers: {}, read_body: true, max_bytes: 1.megabyte, connect_timeout: 3,
                   total_timeout: 10, max_redirects: 0, ports: Url::DEFAULT_PORTS, allow_http: false)
      raise ArgumentError, "allow_http is only for tests" if allow_http && !Rails.env.test?
      raise ArgumentError, "only GET follows redirects" if max_redirects.positive? && verb != :get
      # Net::HTTP would put the value, which may be a credential, in its own message.
      raise ArgumentError, "invalid header" unless headers.all? { |name, value| valid_header?(name, value) }

      @verb = VERBS.fetch(verb)
      @url = url
      @body = body
      @headers = headers
      @read_body = read_body
      @max_bytes = max_bytes
      @connect_timeout = connect_timeout
      @total_timeout = total_timeout
      @max_redirects = max_redirects
      @ports = ports
      @allow_http = allow_http
    end

    def call
      @deadline = now + total_timeout
      # Without a class, Timeout raises something Net::HTTP does not rescue, and a socket still connecting
      # stays open until the garbage collector finds it.
      Timeout.timeout(total_timeout, Timeout::Error) { follow }
    rescue Timeout::Error
      failed(:timeout)
    rescue SocketError
      failed(:dns)
    rescue OpenSSL::SSL::SSLError
      failed(:tls)
    rescue SystemCallError, IOError
      failed(:connect)
    rescue Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError
      failed(:invalid_response)
    end

    private

    attr_reader :verb, :url, :body, :headers, :read_body, :max_bytes, :connect_timeout, :total_timeout,
                :max_redirects, :ports, :allow_http

    def valid_header?(name, value)
      name.to_s.b.match?(HEADER_NAME) && !value.to_s.b.match?(/[\r\n\0]/n)
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # Without the cause: its message carries the address that was tried.
    def failed(kind)
      raise Error.new(kind), cause: nil
    end

    def follow
      uri = parse(url)
      sent_headers = headers
      redirects = 0

      loop do
        response = exchange(uri, sent_headers)
        return response if max_redirects.zero? || !REDIRECTS.include?(response.status)

        redirects += 1
        failed(:too_many_redirects) if redirects > max_redirects
        target = redirect_target(uri, response)
        # The headers may carry a credential meant only for the first destination.
        sent_headers = {} unless origin(target) == origin(uri)
        uri = target
      end
    end

    def redirect_target(uri, response)
      location = response.headers["location"]
      failed(:invalid_response) if location.blank?

      parse(URI.join(uri, location))
    rescue URI::Error
      failed(:blocked_destination)
    end

    def origin(uri)
      [ uri.scheme, uri.hostname.downcase, uri.port ]
    end

    def parse(value)
      Url.parse(value, ports: ports, allow_http: allow_http) || failed(:blocked_destination)
    end

    def exchange(uri, sent_headers)
      connection = connect(uri, checked_addresses(uri.hostname))
      connection.request(build(uri, sent_headers)) do |response|
        # Returning from the block leaves an unread body behind; the connection is closed below.
        return Response.new(
          status: response.code.to_i,
          headers: response.each_header.to_h,
          body: (response.read_body if read_body)
        )
      end
    ensure
      connection&.finish if connection&.started?
    end

    # One private address among public ones refuses the destination.
    def checked_addresses(host)
      addresses = Addresses.lookup(host)
      failed(:dns) if addresses.empty?
      failed(:blocked_destination) unless addresses.all? { |address| Addresses.public?(address) }

      addresses
    end

    def connect(uri, addresses)
      addresses.each_with_index do |address, index|
        return open(uri, address)
      rescue SystemCallError, Net::OpenTimeout
        raise if index == addresses.size - 1
      end
    end

    # ipaddr fixes where the socket goes; the host name still drives Host, SNI and the certificate.
    def open(uri, address)
      connection = Connection.new(uri.hostname, uri.port, nil) # nil: no proxy from the environment
      connection.ipaddr = address
      connection.max_bytes = max_bytes
      connection.use_ssl = uri.scheme == "https"
      connection.verify_mode = OpenSSL::SSL::VERIFY_PEER
      # This one applies twice, to TCP and to TLS, so less than half of the time left keeps both inside
      # the total time.
      connection.open_timeout = [ connect_timeout, (@deadline - now) * 0.45 ].min.clamp(0.001..)
      connection.read_timeout = total_timeout
      connection.write_timeout = total_timeout
      connection.max_retries = 0
      connection.ignore_eof = false # a body cut short is an error, not a shorter body
      connection.start
    end

    def build(uri, sent_headers)
      request = verb.new(uri, sent_headers)
      request["Accept-Encoding"] = "identity" # no decompression, so max_bytes holds
      request.body = body if body
      request
    end
  end
end
