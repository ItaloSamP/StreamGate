require "test_helper"

class SafeHttpAddressesTest < ActiveSupport::TestCase
  INTERNAL = {
    "unspecified" => %w[0.0.0.0 ::],
    "private" => %w[10.0.0.1 172.16.0.1 172.31.255.255 192.168.1.1],
    "loopback" => %w[127.0.0.1 127.255.255.254 ::1],
    "link-local and metadata" => %w[169.254.169.254 fe80::1 fe80::1%eth0 168.63.129.16 fd00:ec2::254 100.100.100.200],
    "carrier-grade NAT" => %w[100.64.0.1 100.127.255.255],
    "multicast" => %w[224.0.0.1 239.255.255.255 ff02::1],
    "reserved" => %w[192.0.0.192 192.0.2.1 198.18.0.1 198.51.100.1 203.0.113.1 240.0.0.1 255.255.255.255 2001:db8::1 3fff::1],
    "unique local" => %w[fc00::1 fd12:3456::1],
    "IPv4 inside IPv6" => %w[::ffff:127.0.0.1 ::ffff:8.8.8.8 ::127.0.0.1 64:ff9b::a9fe:a9fe 2002:7f00:1::1 2001:0:1::1]
  }.freeze

  INTERNAL.each do |name, addresses|
    test "refuses #{name}" do
      addresses.each { |address| assert_not SafeHttp::Addresses.public?(address), address }
    end
  end

  test "accepts public addresses next to the blocked ranges" do
    %w[1.1.1.1 9.255.255.255 11.0.0.0 100.63.255.255 100.128.0.0 172.15.255.255 172.32.0.0 223.255.255.255
       2606:4700:4700::1111 2a00:1450:4001::1].each do |address|
      assert SafeHttp::Addresses.public?(address), address
    end
  end

  test "refuses what is not an address" do
    assert_not SafeHttp::Addresses.public?("example.test")
    assert_not SafeHttp::Addresses.public?("")
  end
end
