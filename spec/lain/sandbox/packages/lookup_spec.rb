# frozen_string_literal: true

require "openssl"
require "socket"

# A real TLS handshake against a loopback server with a certificate this file made and trusts; nothing leaves the box.
RSpec.describe Lain::Sandbox::Packages::Lookup do
  let(:key) { OpenSSL::PKey::RSA.new(2048) }
  let(:certificate) do
    OpenSSL::X509::Certificate.new.tap do |cert|
      name = OpenSSL::X509::Name.parse("/CN=rubygems.org")
      cert.version = 2
      cert.serial = 1
      cert.subject = cert.issuer = name
      cert.public_key = key.public_key
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + 3600
      extensions = OpenSSL::X509::ExtensionFactory.new(cert, cert)
      cert.add_extension(extensions.create_extension("subjectAltName", "DNS:rubygems.org,DNS:example.org"))
      cert.sign(key, OpenSSL::Digest.new("SHA256"))
    end
  end
  let(:store) { OpenSSL::X509::Store.new.tap { _1.add_cert(certificate) } }
  let(:status) { "200 OK" }
  let(:body) { "body" }
  let(:requests) { [] }
  let(:lookup) { described_class.new(store:, route: ->(_host) { ["127.0.0.1", @server.addr[1]] }, timeout: 5) }

  around do |example|
    context = OpenSSL::SSL::SSLContext.new.tap do |made|
      made.cert = certificate
      made.key = key
    end
    @server = OpenSSL::SSL::SSLServer.new(TCPServer.new("127.0.0.1", 0), context)
    @serving = serve
    # WebMock reads the URL's host, not the routed address, so the loopback permission cannot name this one.
    NetworkAccess.permit { example.run }
  ensure
    @serving&.kill
    @server&.close
  end

  def serve
    Thread.new do
      loop do
        Thread.new(@server.accept) do |socket|
          requests << socket.gets("\r\n\r\n")
          socket.write("HTTP/1.1 #{status}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          socket.close
        end
      rescue OpenSSL::SSL::SSLError
        nil
      end
    rescue IOError
      nil
    end
  end

  it "reads a registry page over verified TLS, by the host's own name" do
    expect(lookup.call("https://rubygems.org/api/v1/versions/rack.json")).to eq("body")
    expect(requests.sole).to start_with("GET /api/v1/versions/rack.json HTTP/1.1\r\n")
  end

  it "names the 4 registry API hosts and no other" do
    expect(described_class::HOSTS).to eq(%w[rubygems.org crates.io registry.npmjs.org api.npmjs.org])
    expect { lookup.call("https://example.org/x") }
      .to raise_error(Lain::Sandbox::Packages::Registry::Unreadable, /not a registry API host/)
    expect { lookup.call("http://rubygems.org/x") }.to raise_error(Lain::Sandbox::Packages::Registry::Unreadable)
    expect(requests).to be_empty
  end

  context "when the certificate is not one it trusts" do
    let(:lookup) { described_class.new(route: ->(_host) { ["127.0.0.1", @server.addr[1]] }, timeout: 5) }

    it "raises Unreadable and sends no request" do
      expect { lookup.call("https://rubygems.org/x") }.to raise_error(Lain::Sandbox::Packages::Registry::Unreadable)
      expect(requests).to be_empty
    end
  end

  context "when the registry redirects" do
    let(:status) { "302 Found" }

    it "follows nothing and raises Unreadable naming the status" do
      expect { lookup.call("https://rubygems.org/x") }
        .to raise_error(Lain::Sandbox::Packages::Registry::Unreadable, /302/)
      expect(requests.size).to eq(1)
    end
  end

  context "when the registry answers more than it may" do
    let(:body) { "x" * (described_class::LARGEST + 10) }

    it "raises Unreadable rather than hold the page" do
      expect { lookup.call("https://rubygems.org/x") }
        .to raise_error(Lain::Sandbox::Packages::Registry::Unreadable, /too large/)
    end
  end

  it "raises Unreadable for a registry nothing listens at" do
    dead = described_class.new(store:, route: ->(_host) { ["127.0.0.1", 1] }, timeout: 1)

    expect { dead.call("https://rubygems.org/x") }.to raise_error(Lain::Sandbox::Packages::Registry::Unreadable)
  end
end
