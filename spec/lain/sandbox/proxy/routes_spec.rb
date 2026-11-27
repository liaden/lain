# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Proxy::Routes do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def table(name, text) = File.join(@dir, name).tap { File.write(_1, text) }

  # The first 3 rows are copied from a real /proc/net/route: a default via 192.168.1.1 and the on-link
  # 192.168.1.0/24. Then a full-tunnel `default dev wg0`, a /32 reject route and a route that is down.
  let(:v4) do
    table("route", <<~ROUTE)
      Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT
      enp6s0\t00000000\t0101A8C0\t0003\t0\t0\t1024\t00000000\t0\t0\t0
      enp6s0\t0001A8C0\t00000000\t0001\t0\t0\t1024\t00FFFFFF\t0\t0\t0
      enp6s0\t0101A8C0\t00000000\t0005\t0\t0\t1024\tFFFFFFFF\t0\t0\t0
      wg0\t00000000\t00000000\t0001\t0\t0\t0\t00000000\t0\t0\t0
      enp6s0\t0400298C\t00000000\t0201\t0\t0\t0\tFFFFFFFF\t0\t0\t0
      enp6s0\t0000298C\t00000000\t0000\t0\t0\t0\t00FFFFFF\t0\t0\t0
    ROUTE
  end

  def v6_row(destination, length, nexthop: "0" * 32, flags: "00000001", dev: "enp6s0")
    "#{destination} #{length} #{"0" * 32} 00 #{nexthop} 00000100 00000001 00000000 #{flags} #{dev}\n"
  end

  it "reads the on-link IPv4 prefixes, leaving out a gateway, a zero-length default, a reject and a down route" do
    routes = described_class.new(ipv4: v4, ipv6: File::NULL)

    expect(routes.map(&:to_range).map { [_1.first.to_s, _1.last.to_s] })
      .to eq([%w[192.168.1.0 192.168.1.255], %w[192.168.1.1 192.168.1.1]])
  end

  it "reads an on-link IPv6 /64 and leaves out a routed prefix, a reject route and a zero-length default" do
    v6 = table("ipv6_route", [
      v6_row("20010db8000100000000000000000000", "40"),
      v6_row("20010db8000200000000000000000000", "40", nexthop: "fe80#{"0" * 27}1", flags: "00000003"),
      v6_row("0" * 32, "00", flags: "00200200", dev: "lo"),
      v6_row("0" * 32, "00")
    ].join)

    expect(described_class.new(ipv4: File::NULL, ipv6: v6).map(&:to_s)).to eq(["2001:db8:1::"])
  end

  it "reads the files again on every walk, so a route added later is seen" do
    v6 = table("ipv6_route", "")
    routes = described_class.new(ipv4: File::NULL, ipv6: v6)
    before = routes.to_a
    File.write(v6, v6_row("20010db8000100000000000000000000", "40"))

    expect([before.size, routes.count]).to eq([0, 1])
  end

  it "answers no prefixes where the kernel has no such file" do
    expect(described_class.new(ipv4: File.join(@dir, "absent"), ipv6: File.join(@dir, "absent6")).to_a).to eq([])
  end

  it "reads this host's real tables by default" do
    expect(described_class.new.to_a).to all(be_a(IPAddr))
  end
end
