require "openssl"
require "socket"

# As in production. Loaded on demand, its files would spend the time limit of the first request, which
# could then end before there is a connection.
Rails.autoloaders.main.eager_load_namespace(SafeHttp)

# A real local server and a fake DNS. Only the test thread sees the fake answers, and only the
# loopback addresses it lists are treated as public.
module SafeHttpTestSupport
  module FakeAddresses
    def lookup(host)
      fake = Thread.current[:safe_http_dns]
      return super unless fake

      fake[:lookups] << host
      answers = fake[:answers].fetch(host) { raise SocketError, "unknown host" }
      answers.size > 1 ? answers.shift : answers.first
    end

    def public?(address)
      fake = Thread.current[:safe_http_dns]
      (fake && fake[:reachable].include?(address)) || super
    end
  end
  SafeHttp::Addresses.singleton_class.prepend(FakeAddresses)

  Server = Struct.new(:port, :requests, :connections, keyword_init: true)

  AUTHORITY_LOCK = Mutex.new

  module_function

  # answers: host => list of successive DNS answers, each a list of addresses.
  def with_dns(answers, reachable: [ "127.0.0.1" ])
    lookups = []
    Thread.current[:safe_http_dns] = { answers: answers.transform_values(&:dup), reachable: reachable, lookups: lookups }
    yield lookups
  ensure
    Thread.current[:safe_http_dns] = nil
  end

  # The block receives the socket once the request was read and writes the raw response. Returns the
  # server and what stops it.
  def start_server(tls: nil)
    listener = TCPServer.new("127.0.0.1", 0)
    server = Server.new(port: listener.addr[1], requests: Queue.new, connections: Queue.new)
    handlers = []
    acceptor = Thread.new do
      loop do
        socket = listener.accept
        handlers << Thread.new { handle(socket, server, tls) { |io, request| yield io, request } }
      end
    rescue IOError, SystemCallError
      nil
    end
    [ server, -> { [ acceptor, *handlers ].each(&:kill).each(&:join); listener.close } ]
  end

  def handle(socket, server, tls)
    server.connections << true
    if tls
      socket = OpenSSL::SSL::SSLSocket.new(socket, tls)
      socket.sync_close = true
      socket.accept
    end
    request = +""
    request << socket.readpartial(4096) until request.include?("\r\n\r\n")
    length = request[/^content-length: (\d+)/i, 1].to_i
    head, body = request.split("\r\n\r\n", 2)
    body << socket.readpartial(4096) while body.bytesize < length
    server.requests << { head: head, body: body }
    yield socket, head
  rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
    nil
  ensure
    socket.close
  end

  def certificate_authority
    # Tests run in threads: two authorities with one name would break the chain check.
    AUTHORITY_LOCK.synchronize do
      @certificate_authority ||= begin
        key = OpenSSL::PKey::RSA.new(2048)
        certificate = build_certificate("/CN=SafeHttp test CA", key, serial: 1)
        sign(certificate, certificate, key, [ [ "basicConstraints", "CA:TRUE", true ], [ "keyUsage", "keyCertSign", true ] ])
        OpenSSL::SSL::SSLContext::DEFAULT_CERT_STORE.add_cert(certificate)
        { key: key, certificate: certificate }
      end
    end
  end

  # A server certificate for one name, signed by the test authority or, untrusted, by itself.
  # The queue receives the name each client asks for (SNI).
  def tls_context(name, trusted: true, names: Queue.new)
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = build_certificate("/CN=#{name}", key, serial: SecureRandom.random_number(2**32) + 2)
    issuer = trusted ? certificate_authority : { key: key, certificate: certificate }
    sign(certificate, issuer[:certificate], issuer[:key], [ [ "subjectAltName", "DNS:#{name}", false ] ])
    OpenSSL::SSL::SSLContext.new.tap do |context|
      context.cert = certificate
      context.key = key
      context.servername_cb = ->((_, requested)) { names << requested; nil }
    end
  end

  def build_certificate(subject, key, serial:)
    OpenSSL::X509::Certificate.new.tap do |certificate|
      certificate.version = 2
      certificate.serial = serial
      certificate.subject = OpenSSL::X509::Name.parse(subject)
      certificate.public_key = key.public_key
      certificate.not_before = 1.hour.ago
      certificate.not_after = 1.hour.from_now
    end
  end

  def sign(certificate, issuer, key, extensions)
    certificate.issuer = issuer.subject
    factory = OpenSSL::X509::ExtensionFactory.new(issuer, certificate)
    extensions.each { |name, value, critical| certificate.add_extension(factory.create_extension(name, value, critical)) }
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
  end
end
