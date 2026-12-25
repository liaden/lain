# frozen_string_literal: true

RSpec.describe Lain::AddressClass do
  describe ".row" do
    # One address inside each cidr of the table web_fetch refused under; the labels are its refusal text.
    where(:address, :label) do
      [
        ["127.0.0.1", "loopback"],
        ["::1", "loopback"],
        ["169.254.0.1", "link-local"],
        ["fe80::1", "link-local"],
        ["10.1.2.3", "private"],
        ["172.16.0.1", "private"],
        ["192.168.1.1", "private"],
        ["fc00::1", "unique-local"],
        ["0.0.0.0", "unspecified"],
        ["::", "unspecified"],
        ["100.64.0.1", "carrier-grade NAT"],
        ["192.0.0.1", "IETF protocol assignment"],
        ["224.0.0.1", "multicast"],
        ["240.0.0.1", "reserved"],
        ["255.255.255.255", "reserved"],
        ["198.18.0.1", "benchmarking"],
        ["::2", "IPv4-compatible IPv6"],
        ["::ffff:0:0:1", "IPv4-translated"],
        ["64:ff9b::1", "NAT64"],
        ["64:ff9b:1::a9fe:a9fe", "local NAT64"],
        ["64:ff9b:1:ffff::1", "local NAT64"],
        ["fec0::1", "site-local"],
        ["2002::1", "6to4"],
        ["192.0.2.1", "documentation"],
        ["198.51.100.1", "documentation"],
        ["203.0.113.1", "documentation"],
        ["192.88.99.1", "6to4 relay"],
        ["2001:db8::1", "documentation"],
        ["ff00::1", "multicast"],
        ["2001::1", "Teredo"],
        ["100::1", "discard"]
      ]
    end
    with_them do
      it "labels the address with the row's label" do
        expect(described_class.row(address).label).to eq(label)
      end
    end

    it "labels all 5 metadata addresses cloud metadata, ahead of the broader rows holding them" do
      addresses = %w[169.254.169.254 fd00:ec2::254 100.100.100.200 168.63.129.16 192.0.0.192]
      expect(addresses.map { |a| described_class.row(a).label }).to all(eq("cloud metadata"))
    end

    it "returns nil for a public address" do
      expect(described_class.row("8.8.8.8")).to be_nil
    end

    it "accepts an IPAddr" do
      expect(described_class.row(IPAddr.new("127.0.0.1")).label).to eq("loopback")
    end
  end

  describe ".of" do
    where(:address, :klass) do
      [
        ["127.0.0.1", :loopback],
        ["::1", :loopback],
        ["0.0.0.0", :unspecified],
        ["::", :unspecified],
        ["10.0.0.1", :private],
        ["192.168.1.1", :private],
        ["fc00::1", :private],
        ["169.254.0.1", :link_local],
        ["fe80::1", :link_local],
        ["100.100.100.200", :metadata],
        ["168.63.129.16", :metadata],
        ["192.0.0.192", :metadata],
        ["169.254.169.254", :metadata],
        ["fd00:ec2::254", :metadata],
        ["224.0.0.1", :reserved],
        ["8.8.8.8", :public],
        ["2606:4700::1", :public]
      ]
    end
    with_them do
      it "classes the address as the row's class" do
        expect(described_class.of(address)).to eq(klass)
      end
    end

    it "classifies a v4-mapped v6 address as its v4 address" do
      expect(%w[::ffff:127.0.0.1 ::ffff:10.0.0.1 ::ffff:8.8.8.8].map { |a| described_class.of(a) })
        .to eq(%i[loopback private public])
    end

    it "raises ArgumentError for a name" do
      expect { described_class.of("localhost") }.to raise_error(ArgumentError)
    end
  end

  describe ".public?" do
    it "is true only for a public address" do
      expect([described_class.public?("8.8.8.8"), described_class.public?("10.0.0.1")]).to eq([true, false])
    end
  end

  describe "ROWS" do
    it "is shareable and every row names a known class" do
      expect(Ractor.shareable?(described_class::ROWS)).to be(true)
      expect(described_class::ROWS.map(&:klass)).to all(satisfy { |k| described_class::CLASSES.include?(k) })
    end
  end

  describe "ADDRESS_SHAPED" do
    it "matches every dotted or whole-number spelling the C resolver reads as an address" do
      expect(%w[2130706433 0177.0.0.1 127.1 0x7f000001 8.8.2056].map { described_class::ADDRESS_SHAPED.match?(_1) })
        .to all(be(true))
    end

    it "leaves a name alone" do
      expect(%w[example.com 1.example.com localhost].map { described_class::ADDRESS_SHAPED.match?(_1) })
        .to all(be(false))
    end
  end
end
