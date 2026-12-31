require "test_helper"
require_relative "safe_http_test_support"

class SafeHttpTest < ActiveSupport::TestCase
  HOST = "hooks.example.test"
  OK = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"

  teardown { @stops&.each(&:call) }

  # --- URL ---

  test "refuses every URL that is not https on an allowed port without a user" do
    [ "http://#{HOST}/", "ftp://#{HOST}/", "file:///etc/hosts", "https://#{HOST}:8443/", "https://#{HOST}:22/",
      "https://user@#{HOST}/", "https://user:secret@#{HOST}/", "https:///path", "//#{HOST}/",
      "https://exa mple.test/", "https://#{HOST}\r\nX: y/", "", nil ].each do |url|
      with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do |lookups|
        assert_kind(:blocked_destination, url.inspect) { SafeHttp.get(url) }
        assert_empty lookups, url.inspect
      end
    end
  end

  test "plain http is refused outside the test environment" do
    original = Rails.env
    Rails.env = "production"
    assert_raises(ArgumentError) { SafeHttp.get("http://#{HOST}/", allow_http: true) }
  ensure
    Rails.env = original
  end

  # --- Address ---

  test "refuses the numeric forms of an internal IPv4 address" do
    %w[127.0.0.1 2130706433 0x7f000001 0x7f.1 017700000001 0177.0.0.1 127.1 2852039166 0xa9fea9fe].each do |host|
      assert_kind(:blocked_destination, host) { SafeHttp.get("https://#{host}/") }
    end
  end

  test "refuses internal IPv6 destinations" do
    %w[::1 :: fe80::1 fd00:ec2::254 ::ffff:127.0.0.1 ::ffff:169.254.169.254 64:ff9b::a9fe:a9fe].each do |host|
      assert_kind(:blocked_destination, host) { SafeHttp.get("https://[#{host}]/") }
    end
  end

  test "refuses a name when any of its addresses is internal" do
    server = serve { |io| io.write(OK) }

    [ [ "127.0.0.1", "10.0.0.5" ], [ "10.0.0.5", "127.0.0.1" ], [ "127.0.0.1", "fd00::1" ] ].each do |addresses|
      with_dns({ HOST => [ addresses ] }) do
        assert_kind(:blocked_destination) { get(server) }
      end
    end
    assert server.connections.empty?
  end

  test "resolves once and connects to the checked address when DNS changes" do
    server = serve { |io| io.write(OK) }

    with_dns({ HOST => [ [ "127.0.0.1" ], [ "169.254.169.254" ] ] }) do |lookups|
      assert_equal 200, get(server).status
      assert_equal [ HOST ], lookups
    end
    assert_match(/^host: #{HOST}:#{server.port}\r?$/i, server.requests.pop[:head])
  end

  test "tries the next checked address when the first refuses the connection" do
    server = serve { |io| io.write(OK) }

    with_dns({ HOST => [ [ "127.0.0.2", "127.0.0.1" ] ] }, reachable: %w[127.0.0.1 127.0.0.2]) do
      assert_equal 200, get(server).status
    end
  end

  test "ignores the proxy of the environment" do
    server = serve { |io| io.write(OK) }
    proxy = serve { |io| io.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nproxy") }
    names = %w[http_proxy https_proxy HTTP_PROXY HTTPS_PROXY]
    original = ENV.to_h.slice(*names)
    names.each { |name| ENV[name] = "http://127.0.0.1:#{proxy.port}" }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) { assert_equal "ok", get(server).body }
    assert proxy.connections.empty?
  ensure
    names.each { |name| ENV[name] = original[name] }
  end

  # --- TLS ---

  test "keeps the host name in SNI and in the certificate check" do
    names = Queue.new
    server = serve(tls: tls_context(HOST, names: names)) { |io| io.write(OK) }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
      assert_equal "ok", SafeHttp.get("https://#{HOST}:#{server.port}/", ports: [ server.port ]).body
    end
    assert_equal HOST, names.pop(timeout: 2)
  end

  test "refuses a certificate for another name or from an unknown authority" do
    [ tls_context("other.example.test"), tls_context(HOST, trusted: false) ].each do |context|
      server = serve(tls: context) { |io| io.write(OK) }

      with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
        assert_kind(:tls) { SafeHttp.get("https://#{HOST}:#{server.port}/", ports: [ server.port ]) }
      end
      assert server.requests.empty?
    end
  end

  test "closes the socket when the server stalls or drips the handshake" do
    record = "\x16\x03\x03\x40\x00".b
    { "stalls" => ->(_) { }, "drips" => ->(io) { io.write(record); loop { io.write("x"); sleep 0.05 } } }.each do |name, behaviour|
      listener = TCPServer.new("127.0.0.1", 0)
      port = listener.addr[1]
      closed = Queue.new
      server = Thread.new do
        socket = listener.accept
        writer = Thread.new { behaviour.call(socket) rescue nil }
        begin
          loop { socket.readpartial(4096) }
        rescue IOError, SystemCallError
          closed << true
        end
        writer.kill.join
        socket.close
      end

      with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
        # Long enough for the connection to exist on a busy machine: without one there is nothing to close.
        assert_kind(:timeout, name) { SafeHttp.get("https://#{HOST}:#{port}/", ports: [ port ], total_timeout: 1) }
      end
      assert closed.pop(timeout: 1), name
    ensure
      server&.kill&.join
      listener&.close
    end
  end

  test "closes the socket when the total time ends during the handshake" do
    listener = TCPServer.new("127.0.0.1", 0)
    port = listener.addr[1]
    # Without the shorter limit of its own, only the total time can interrupt the handshake.
    SafeHttp::Connection.define_method(:open_timeout=) { |_| super(60) }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
      assert_kind(:timeout) { SafeHttp.get("https://#{HOST}:#{port}/", ports: [ port ], total_timeout: 1) }
    end
    socket = listener.accept_nonblock
    assert socket.wait_readable(1), "no handshake"
    socket.readpartial(16_384)
    assert socket.wait_readable(1), "still open"
    assert_raises(EOFError) { socket.readpartial(1) }
  ensure
    SafeHttp::Connection.remove_method(:open_timeout=)
    socket&.close
    listener&.close
  end

  test "threads share one test authority" do
    authorities = Array.new(4) { Thread.new { SafeHttpTestSupport.certificate_authority } }.map(&:value)
    assert_equal 1, authorities.uniq(&:object_id).size
  end

  # --- Redirects ---

  test "does not follow a redirect by default" do
    server = serve { |io| io.write(redirect_to("/next")) }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) { assert_equal 302, get(server).status }
    assert_equal 1, server.connections.size
  end

  test "refuses a redirect to the metadata address" do
    server = serve { |io| io.write(redirect_to("http://169.254.169.254/latest/meta-data/")) }

    # The address is what refuses it: scheme and port are allowed here.
    with_dns({ HOST => [ [ "127.0.0.1" ] ], "169.254.169.254" => [ [ "169.254.169.254" ] ] }) do |lookups|
      assert_kind(:blocked_destination) { get(server, max_redirects: 3, ports: [ server.port, 80 ]) }
      assert_equal [ HOST, "169.254.169.254" ], lookups
    end
  end

  test "checks the address again on every hop" do
    server = serve { |io| io.write(redirect_to("/next")) }

    with_dns({ HOST => [ [ "127.0.0.1" ], [ "10.0.0.5" ] ] }) do |lookups|
      assert_kind(:blocked_destination) { get(server, max_redirects: 3) }
      assert_equal 2, lookups.size
    end
    assert_equal 1, server.connections.size
  end

  test "stops at the redirect limit" do
    server = serve { |io| io.write(redirect_to("/again")) }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) { assert_kind(:too_many_redirects) { get(server, max_redirects: 2) } }
    assert_equal 3, server.connections.size
  end

  test "keeps the headers on the same origin and drops them on another" do
    final = serve { |io| io.write(OK) }
    first = serve do |io, head|
      io.write(redirect_to(head.start_with?("GET /start") ? "/same" : "http://other.example.test:#{final.port}/"))
    end

    with_dns({ HOST => [ [ "127.0.0.1" ] ], "other.example.test" => [ [ "127.0.0.1" ] ] }) do
      response = SafeHttp.get("http://#{HOST}:#{first.port}/start", headers: { "Authorization" => "Bearer abc" },
                              max_redirects: 2, allow_http: true, ports: [ first.port, final.port ])
      assert_equal 200, response.status
    end
    2.times { assert_match(/^authorization: Bearer abc/i, first.requests.pop[:head]) }
    assert_no_match(/^authorization:/i, final.requests.pop[:head])
  end

  test "a post never follows redirects" do
    assert_raises(ArgumentError) { SafeHttp.post("https://#{HOST}/", body: "x", max_redirects: 1) }
  end

  # --- Limits ---

  test "a response that drips does not outlive the total time" do
    server = serve do |io|
      io.write("HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n")
      1000.times { io.write("x"); sleep 0.05 }
    end

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_kind(:timeout) { get(server, total_timeout: 0.4) }
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3
    end
  end

  test "a server that never answers times out" do
    server = serve { sleep }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) { assert_kind(:timeout) { get(server, total_timeout: 0.3) } }
  end

  test "the byte limit covers body, chunks and headers" do
    oversized = {
      "declared body" => "HTTP/1.1 200 OK\r\nContent-Length: 50000\r\n\r\n#{'x' * 50_000}",
      "body without length" => "HTTP/1.1 200 OK\r\n\r\n#{'x' * 50_000}",
      "chunked body" => "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n#{"3e8\r\n#{'x' * 1000}\r\n" * 50}0\r\n\r\n",
      "header line" => "HTTP/1.1 200 OK\r\nX-Long: #{'x' * 50_000}\r\n\r\n"
    }
    oversized.each do |name, raw|
      server = serve { |io| io.write(raw) }
      with_dns({ HOST => [ [ "127.0.0.1" ] ] }) { assert_kind(:response_too_large, name) { get(server, max_bytes: 20_000) } }
    end
  end

  test "does not ask for or expand a compressed body" do
    zipped = ActiveSupport::Gzip.compress("x" * 100_000)
    server = serve { |io| io.write("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: #{zipped.bytesize}\r\n\r\n#{zipped}") }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) { assert_equal zipped.b, get(server, max_bytes: 5_000).body.b }
    assert_match(/^accept-encoding: identity/i, server.requests.pop[:head])
  end

  test "read_body false returns after the headers" do
    server = serve { |io| io.write("HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\npartial"); sleep }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
      response = get(server, read_body: false, total_timeout: 3)
      assert_equal 200, response.status
      assert_nil response.body
    end
  end

  # --- Errors ---

  test "a body cut short is an error" do
    [ "Content-Length: 1000\r\n\r\npartial", "Transfer-Encoding: chunked\r\n\r\n3e8\r\npartial" ].each do |rest|
      server = serve { |io| io.write("HTTP/1.1 200 OK\r\n#{rest}") }
      with_dns({ HOST => [ [ "127.0.0.1" ] ] }) { assert_kind(:connect, rest) { get(server) } }
    end
  end

  test "refuses an invalid header without repeating it" do
    [ { "X-Test" => "secret\r\nX-Other: 1" }, { "X-Test" => "secret\n" }, { "X-Test" => "secret\0" },
      { "X-secret\r\nX-Other" => "1" }, { "" => "secret" } ].each do |headers|
      error = assert_raises(ArgumentError) { SafeHttp.post("https://#{HOST}/", body: "x", headers: headers) }
      assert_equal "invalid header", error.message
    end
  end

  test "an error carries only its kind" do
    closed = TCPServer.new("127.0.0.1", 0).then { |listener| listener.addr[1].tap { listener.close } }
    garbage = serve { |io| io.write("internal secret\r\n\r\n") }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
      connect = assert_kind(:connect) { SafeHttp.get("http://#{HOST}:#{closed}/", allow_http: true, ports: [ closed ]) }
      invalid = assert_kind(:invalid_response) { get(garbage) }
      dns = assert_kind(:dns) { SafeHttp.get("https://unknown.example.test/") }
      [ connect, invalid, dns ].each do |error|
        assert_equal error.kind.to_s, error.message
        assert_nil error.cause
      end
    end
  end

  test "posts the body and the headers" do
    server = serve { |io| io.write("HTTP/1.1 204 No Content\r\n\r\n") }

    with_dns({ HOST => [ [ "127.0.0.1" ] ] }) do
      response = SafeHttp.post("http://#{HOST}:#{server.port}/hook?a=1", body: '{"a":1}', headers: { "X-Test" => "yes" },
                               allow_http: true, ports: [ server.port ])
      assert response.success?
    end
    request = server.requests.pop
    assert request[:head].start_with?("POST /hook?a=1 HTTP/1.1")
    assert_match(/^x-test: yes/i, request[:head])
    assert_equal '{"a":1}', request[:body]
  end

  private

  delegate :with_dns, :tls_context, to: :SafeHttpTestSupport

  def serve(tls: nil, &block)
    server, stop = SafeHttpTestSupport.start_server(tls: tls, &block)
    (@stops ||= []) << stop
    server
  end

  def get(server, **options)
    SafeHttp.get("http://#{HOST}:#{server.port}/", allow_http: true, ports: [ server.port ], **options)
  end

  def redirect_to(location)
    "HTTP/1.1 302 Found\r\nLocation: #{location}\r\nContent-Length: 0\r\n\r\n"
  end

  def assert_kind(kind, message = nil, &block)
    error = assert_raises(*[ SafeHttp::Error, message ].compact, &block)
    assert_equal kind, error.kind, message
    error
  end
end
