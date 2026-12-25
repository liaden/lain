# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Proxy::Floor do
  # AddressClass reserves the documentation blocks, so the public examples here are real allocations.
  let(:answers) { {} }
  let(:resolver) { ->(name) { answers.fetch(name) } }
  let(:routes) { [] }
  let(:own) { [] }
  let(:floor) { described_class.new(resolver:, routes:, own: -> { own.map { Addrinfo.ip(_1) } }) }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def resolving(*addresses) = answers.store("example.org", addresses)

  where(:address, :klass) do
    [
      ["10.0.0.5", :private],
      ["169.254.169.254", :metadata],
      ["100.100.100.200", :metadata],
      ["168.63.129.16", :metadata],
      ["::1", :loopback],
      ["0.0.0.0", :unspecified],
      ["fe80::1", :link_local],
      ["240.0.0.1", :reserved]
    ]
  end
  with_them do
    it "refuses a name answering it" do
      resolving(address)

      expect(floor.check("example.org")).to eq(described_class::Refused.new(klass:, address:))
    end
  end

  it "refuses an IPv6 neighbour inside an on-link prefix as on_link, although its address is public" do
    routes = Lain::Sandbox::Proxy::Routes.new(ipv4: File::NULL, ipv6: ipv6_table("26064700000100000000000000000000 40"))
    resolving("2606:4700:1::42")

    expect(described_class.new(resolver:, routes:, own: -> { [] }).check("example.org"))
      .to eq(described_class::Refused.new(klass: :on_link, address: "2606:4700:1::42"))
  end

  it "refuses the host's own public address as host_own" do
    own << "198.41.0.4"
    resolving("198.41.0.4")

    expect(floor.check("example.org")).to eq(described_class::Refused.new(klass: :host_own, address: "198.41.0.4"))
  end

  it "alternates address families so a cap on the list keeps both" do
    v6 = Array.new(3) { |i| "2606:4700:4700::#{i + 1}" }
    v4 = %w[198.41.0.4 198.41.0.5]
    resolving(*v6, *v4)

    expect(floor.check("example.org").addresses)
      .to eq(["2606:4700:4700::1", "198.41.0.4", "2606:4700:4700::2", "198.41.0.5", "2606:4700:4700::3"])
  end

  it "keeps the resolver's order for a name with a single family" do
    resolving("198.41.0.6", "198.41.0.4", "198.41.0.5")

    expect(floor.check("example.org").addresses).to eq(%w[198.41.0.6 198.41.0.4 198.41.0.5])
  end

  it "answers public with the checked address for a name answering a public one" do
    resolving("198.41.0.4")

    expect(floor.check("example.org")).to eq(described_class::Public.new(addresses: ["198.41.0.4"]))
  end

  it "connects only to the checked public addresses of a name that also answers a refused one" do
    resolving("127.0.0.1", "2606:4700::6810:84e5", "10.0.0.5", "198.41.0.4")

    result = floor.check("example.org")

    expect([result.address, result.addresses]).to eq(["2606:4700::6810:84e5", ["2606:4700::6810:84e5", "198.41.0.4"]])
  end

  it "refuses with the first refusal when no answer is public" do
    resolving("10.0.0.5", "::1")

    expect(floor.check("example.org")).to eq(described_class::Refused.new(klass: :private, address: "10.0.0.5"))
  end

  it "refuses a name that does not resolve as unresolved" do
    answers.store("example.org", [])

    expect(floor.check("example.org")).to eq(described_class::Refused.new(klass: :unresolved, address: nil))
  end

  it "refuses a name whose lookup raises SocketError as unresolved" do
    floor = described_class.new(resolver: ->(_) { raise SocketError, "getaddrinfo: Name or service not known" },
                                routes:, own: -> { [] })

    expect(floor.check("example.org")).to eq(described_class::Refused.new(klass: :unresolved, address: nil))
  end

  it "refuses an IPv4-mapped spelling of the host's own address as host_own" do
    own << "::ffff:198.41.0.4"
    resolving("198.41.0.4")

    expect(floor.check("example.org").klass).to eq(:host_own)
  end

  it "refuses an IPv4-mapped answer inside an on-link IPv4 prefix as on_link" do
    routes << IPAddr.new("198.41.0.0/24")
    resolving("::ffff:198.41.0.4")

    expect(floor.check("example.org").klass).to eq(:on_link)
  end

  it "reads the routing table once per check, however many addresses a name answers" do
    routes = instance_double(Lain::Sandbox::Proxy::Routes)
    allow(routes).to receive(:to_a).and_return([])
    resolving(*Array.new(8) { "198.41.0.#{_1 + 1}" })

    described_class.new(resolver:, routes:, own: -> { [] }).check("example.org")

    expect(routes).to have_received(:to_a).once
  end

  it "reads the routing table on every check, so a prefix added after construction is refused" do
    routes = instance_double(Lain::Sandbox::Proxy::Routes)
    allow(routes).to receive(:to_a).and_return([], [IPAddr.new("198.41.0.0/24")])
    floor = described_class.new(resolver:, routes:, own: -> { [] })
    resolving("198.41.0.4")

    expect([floor.check("example.org"), floor.check("example.org")].map(&:class))
      .to eq([described_class::Public, described_class::Refused])
  end

  it "checks a name given with a port by its host" do
    resolving("10.0.0.5")

    expect(floor.check("example.org:443").klass).to eq(:private)
  end

  it "answers human for the CONNECT target 93.184.216.34:443, an IP literal" do
    expect(floor.check("93.184.216.34:443")).to eq(described_class::Human.new(address: "93.184.216.34"))
  end

  it "answers human for a bracketed IPv6 literal without resolving it" do
    expect(floor.check("[2606:4700::6810:84e5]:443")).to eq(described_class::Human.new(address: "2606:4700::6810:84e5"))
  end

  it "answers human for a number-spelled IPv4 literal, with the address it spells" do
    answers.store("1572395042", ["93.184.216.34"])

    expect(floor.check("1572395042:443")).to eq(described_class::Human.new(address: "93.184.216.34"))
  end

  it "refuses a number-spelled literal of a refused address, never asking the human" do
    answers.store("0x7f.1", ["127.0.0.1"])

    expect(floor.check("0x7f.1:443")).to eq(described_class::Refused.new(klass: :loopback, address: "127.0.0.1"))
  end

  it "reads a number spelling through the system resolver by default" do
    expect(described_class.new.check("1572395042:443")).to eq(described_class::Human.new(address: "93.184.216.34"))
  end

  it "refuses an IP literal the floor would refuse as a resolved answer, never asking the human" do
    expect(floor.check("169.254.169.254:80")).to eq(described_class::Refused.new(klass: :metadata,
                                                                                 address: "169.254.169.254"))
  end

  it "keeps every answer deeply frozen" do
    resolving("198.41.0.4")

    expect([floor.check("example.org"), floor.check("10.0.0.5:1")]).to all(satisfy { Ractor.shareable?(_1) })
  end

  it "resolves through the system resolver and reads the real routes and interfaces by default" do
    expect(described_class.new.check("localhost")).to have_attributes(klass: :loopback)
  end

  def ipv6_table(destination)
    File.join(@dir, "ipv6_route").tap do |path|
      File.write(path, "#{destination} #{"0" * 32} 00 #{"0" * 32} 00000100 00000001 00000000 00000001 enp6s0\n")
    end
  end
end
