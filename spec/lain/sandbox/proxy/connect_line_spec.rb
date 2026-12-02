# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Proxy::ConnectLine do
  def connect(host, port) = described_class::Connect.new(host:, port:)

  def plain(host) = described_class::PlainHttp.new(host:)

  {
    "crates.io:443" => ["crates.io", 443],
    "Crates.IO:443" => ["crates.io", 443],
    "crates.io.:443" => ["crates.io", 443],
    "localhost:1" => ["localhost", 1],
    "xn--bcher-kva.example:65535" => ["xn--bcher-kva.example", 65_535],
    "93.184.216.34:443" => ["93.184.216.34", 443],
    "1572395042:443" => ["1572395042", 443],
    "_dmarc.A_B.example:443" => ["_dmarc.a_b.example", 443],
    "[2606:4700:0:0::6810:84E5]:443" => ["2606:4700::6810:84e5", 443]
  }.each do |target, (host, port)|
    it "reads CONNECT #{target}" do
      expect(described_class.parse("CONNECT #{target} HTTP/1.1")).to eq(connect(host, port))
    end
  end

  it "reads a CONNECT of HTTP/1.0" do
    expect(described_class.parse("CONNECT crates.io:443 HTTP/1.0")).to eq(connect("crates.io", 443))
  end

  [
    "a:b:c", "crates.io", "crates.io:", ":443", "crates.io:0", "crates.io:65536", "crates.io:99999999", "crates.io:+1",
    "crates.io:-1", "crates.io:0x1bb", "crates.io:443/", "crates.io:443:443", "user@crates.io:443",
    "https://crates.io:443", "a..b:443", ".a:443", ".:443", "a..:443", "-a.b:443", "a-.b:443",
    "a%00b:443", "a\0b:443", "a\nb:443", "a\tb:443", "é.example:443", "\xFF.example:443", "2606:4700::1:443",
    "2606:4700::1]:443", "[2606:4700::1:443",
    "[2606:4700::1]", "[::1%25lo]:443", "[::1%lo]:443", "[::1/64]:443", "[crates.io]:443", "[]:443", "[[::1]]:443",
    "#{"a" * 64}.example:443", "#{(["a" * 60] * 5).join(".")}:443"
  ].each do |target|
    it "reads nothing from CONNECT #{target.dump}" do
      expect(described_class.parse("CONNECT #{target} HTTP/1.1")).to be_nil
    end
  end

  [
    "", " ", "CONNECT", "CONNECT crates.io:443", "CONNECT  crates.io:443 HTTP/1.1", "CONNECT crates.io:443  HTTP/1.1",
    " CONNECT crates.io:443 HTTP/1.1", "CONNECT crates.io:443 HTTP/1.1 ", "CONNECT crates.io:443 HTTP/1.1\n",
    "CONNECT crates.io:443 HTTP/1.1\r", "CONNECT crates.io:443 HTTP/2", "CONNECT crates.io:443 HTTP/1.10",
    "connect crates.io:443 HTTP/1.1", "CONNECT\tcrates.io:443 HTTP/1.1", "BREW crates.io:443 HTTP/1.1",
    "GET / HTTP/1.1", "GET crates.io:443 HTTP/1.1", "GET https://crates.io/ HTTP/1.1", "GET ftp://crates.io/ HTTP/1.1",
    "OPTIONS * HTTP/1.1", "GET http:/crates.io/ HTTP/1.1", " GET http://crates.io/ HTTP/1.1",
    "http://crates.io/", "G\u00c9T http://crates.io/ HTTP/1.1", "CONNECT crates.\u212ao:443 HTTP/1.1"
  ].each do |line|
    it "reads nothing from #{line.dump}" do
      expect(described_class.parse(line)).to be_nil
    end
  end

  {
    "GET http://example-registry.test/ HTTP/1.1" => "example-registry.test",
    "POST http://Example-Registry.test:8080/a?b=c HTTP/1.1" => "example-registry.test",
    "GET HTTP://example-registry.test HTTP/1.0" => "example-registry.test",
    "GET http://example-registry.test?q HTTP/1.1" => "example-registry.test",
    "GET http://user:pass@paste.example/ HTTP/1.1" => "paste.example",
    "GET http://crates.io@paste.example/ HTTP/1.1" => "paste.example",
    "GET http://paste.example/@crates.io HTTP/1.1" => "paste.example",
    "GET http://[::1]:80/ HTTP/1.1" => "::1",
    "GET http://a_b.test/ HTTP/1.1" => "a_b.test",
    "PROPFIND http://paste.example/ HTTP/1.1" => "paste.example",
    "BREW http://paste.example/ HTTP/1.1" => "paste.example",
    "CONNECT http://paste.example/ HTTP/1.1" => "paste.example",
    "GET http://paste.example/a b" => "paste.example",
    "GET http://paste.example/café HTTP/1.1" => "paste.example",
    "GET http://paste.example/#{"a" * 9000} HTTP/1.1" => "paste.example",
    "GET http://paste.example\r\nnonsense" => "paste.example"
  }.each do |line, host|
    it "reads plain http to #{host} from #{line}" do
      expect(described_class.parse(line)).to eq(plain(host))
    end
  end

  ["GET http:// HTTP/1.1", "GET http:///a HTTP/1.1", "GET http://a:b:c/ HTTP/1.1",
   "GET http://a\nb/ HTTP/1.1", "GET http://\xFF.test/ HTTP/1.1", "GET http://a@/ HTTP/1.1",
   "GET http://#{"a" * 9000}/ HTTP/1.1"].each do |line|
    it "reads plain http to a host it cannot read from #{line[0, 40].dump}" do
      expect(described_class.parse(line)).to eq(plain(nil))
    end
  end

  it "answers a host that is UTF-8 and deeply frozen, from bytes" do
    parsed = described_class.parse("CONNECT Crates.io:443 HTTP/1.1".b)

    expect(parsed).to be_deeply_frozen
    expect(parsed.host.encoding).to eq(Encoding::UTF_8)
  end
end
