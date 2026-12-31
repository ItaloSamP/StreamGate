require "ipaddr"
require "socket"

module SafeHttp
  module Addresses
    # IANA special-purpose registry, plus the Azure platform address, which sits in a public range.
    BLOCKED_IPV4 = %w[
      0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 168.63.129.16/32 169.254.0.0/16 172.16.0.0/12
      192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24
      203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
    ].map { |range| IPAddr.new(range) }.freeze

    # Only global unicast is accepted, which already leaves out loopback, ULA, link-local, multicast,
    # NAT64 and IPv4 mapped in IPv6. The exceptions are protocol, documentation and 6to4 ranges.
    GLOBAL_IPV6 = IPAddr.new("2000::/3").freeze
    BLOCKED_IPV6 = %w[2001::/23 2001:db8::/32 2002::/16 3fff::/20].map { |range| IPAddr.new(range) }.freeze

    def self.lookup(host)
      Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map(&:ip_address).uniq
    end

    def self.public?(address)
      ip = IPAddr.new(address)
      return BLOCKED_IPV4.none? { |range| range.include?(ip) } if ip.ipv4?

      GLOBAL_IPV6.include?(ip) && BLOCKED_IPV6.none? { |range| range.include?(ip) }
    rescue IPAddr::Error
      false
    end
  end
end
