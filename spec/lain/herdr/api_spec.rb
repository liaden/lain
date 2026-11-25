# frozen_string_literal: true

require "socket"
require "tmpdir"

RSpec.describe Lain::Herdr::Api do
  around do |example|
    Dir.mktmpdir("herdr-api") do |dir|
      @dir = dir
      example.run
    ensure
      @stand_in&.close
    end
  end

  let(:protocol) { 22 }
  let(:pong) { { "type" => "pong", "version" => "0.9.5", "protocol" => protocol } }

  def stand_in
    @stand_in ||= HerdrApiStandIn.new(File.join(@dir, "herdr.sock")) do |request|
      case request["method"]
      when "ping" then { "result" => pong }
      when "tab.get" then { "error" => { "code" => "tab_not_found", "message" => "no tab w1:t9" } }
      when "tab.list" then { "tabs" => [] }
      else { "result" => { "echo" => request["params"] } }
      end
    end
  end

  def api = described_class.new(socket: stand_in.path)

  it "pins the protocol it was written for" do
    expect(described_class::PROTOCOL_VERSION).to eq(22)
  end

  it "accepts a server on its own protocol" do
    expect { api.require_protocol }.not_to raise_error
    expect(stand_in.methods_asked).to eq(["ping"])
  end

  context "when the server speaks another protocol" do
    let(:protocol) { 23 }

    it "refuses, naming both versions" do
      expect { api.require_protocol }.to raise_error(described_class::Refused, /protocol 23.*protocol 22/)
    end
  end

  context "when the pong carries no protocol" do
    let(:pong) { { "type" => "pong", "version" => "0.9.5" } }

    it "says so rather than naming a blank version" do
      expect { api.require_protocol }.to raise_error(described_class::Refused, /no protocol.*protocol 22/)
    end
  end

  it "sends the method and its params, and answers the result" do
    expect(api.call("layout.apply", { "root" => { "type" => "pane" } }))
      .to eq({ "echo" => { "root" => { "type" => "pane" } } })
    expect(stand_in.requests.last)
      .to include("method" => "layout.apply", "params" => { "root" => { "type" => "pane" } })
  end

  it "refuses with herdr's own code and message when herdr answers an error" do
    expect { api.call("tab.get", { "tab_id" => "w1:t9" }) }
      .to raise_error(described_class::Refused, /\Aherdr tab\.get failed: tab_not_found: no tab w1:t9/)
  end

  it "refuses a reply that carries no result" do
    expect { api.call("tab.list") }.to raise_error(described_class::Refused, /\Aherdr tab\.list answered no result/)
  end

  it "refuses params that are not UTF-8 before reaching herdr, pointing at the tmux cockpit" do
    expect { api.call("layout.apply", { "tab_label" => "caf\xE9".b }) }
      .to raise_error(described_class::Refused, /--host tmux/)
    expect(stand_in.requests).to be_empty
  end

  it "refuses, naming the socket, when nothing listens there" do
    absent = File.join(@dir, "absent.sock")

    expect { described_class.new(socket: absent).call("ping") }
      .to raise_error(described_class::Refused, /#{Regexp.escape(absent)}.*--host tmux/)
  end

  describe "a server that misbehaves" do
    def misbehaving(&)
      @stand_in = HerdrApiStandIn.new(File.join(@dir, "bad.sock"), &)
      described_class.new(socket: @stand_in.path, timeout: 0.2)
    end

    it "refuses when the server accepts and never answers" do
      expect { misbehaving { :silent }.call("ping") }.to raise_error(described_class::Refused, /0\.2s/)
    end

    it "refuses when the server writes half a line and stalls" do
      expect { misbehaving { '{"id":"x","res' }.call("ping") }.to raise_error(described_class::Refused, /0\.2s/)
    end

    # More connections than a backlog of 1 holds, so the client's own connect is the one that waits.
    def fill_backlog(address) = Array.new(8) { Socket.new(:UNIX, :STREAM).tap { |socket| queue(socket, address) } }

    def queue(socket, address)
      socket.connect_nonblock(address, exception: false)
    rescue Errno::EAGAIN
      nil
    end

    it "refuses when the server never accepts and its backlog is full" do
      path = File.join(@dir, "full.sock")
      listener = Socket.new(:UNIX, :STREAM)
      listener.bind(Socket.sockaddr_un(path))
      listener.listen(1)
      queued = fill_backlog(Socket.sockaddr_un(path))

      expect { described_class.new(socket: path, timeout: 0.2).call("ping") }
        .to raise_error(described_class::Refused, /0\.2s/)
    ensure
      [*queued, listener].compact.each(&:close)
    end

    it "refuses when the server hangs up without answering" do
      expect { misbehaving { :hangup }.call("ping") }
        .to raise_error(described_class::Refused, /closed .* without answering/)
    end

    it "refuses a reply that is JSON but not an object" do
      expect { misbehaving { "[1,2]\n" }.call("ping") }.to raise_error(described_class::Refused, /not an object/)
    end
  end

  describe ".from_env" do
    it "reaches the server herdr names in HERDR_SOCKET_PATH" do
      described_class.from_env({ "HERDR_SOCKET_PATH" => stand_in.path }).require_protocol

      expect(stand_in.requests.size).to eq(1)
    end

    it "refuses an environment with no herdr socket" do
      expect { described_class.from_env({}) }
        .to raise_error(described_class::Refused, /HERDR_SOCKET_PATH is unset.*--host tmux/)
    end
  end
end
