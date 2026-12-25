# frozen_string_literal: true

require "fileutils"
require "socket"

# Where a sandboxed command can send bytes, on the path a real chat takes: {Lain::CLI::Wiring} builds the toolset and
# the unit with its proxy, bwrap and lain-fence run the command, and nothing sits between the gate and the kernel.
# Names resolve through a table, so no example reaches the internet: a public address appears only for a call that is
# refused before any dial, and every name a call is let through to resolves to an address the floor refuses.
RSpec.describe "the sandbox's forced egress", :seam do
  include_context "with a sandbox chat"

  let(:names) { {} }
  let(:public_address) { "93.184.216.34" }

  before do
    allow(Addrinfo).to receive(:getaddrinfo) do |name, *|
      Array(names.fetch(name) { raise SocketError }).map { Addrinfo.ip(_1) }
    end
  end

  after do
    unanswered = admitted.map { _1["reason"] } - %w[lockfile]
    raise "a CONNECT was admitted with no lockfile pre-grant: #{unanswered}" unless unanswered.empty?
  end

  def deny_the_park(task)
    task.with_timeout(10) { @wiring.approvals.dequeue }.tap { _1.deny(surface: "tty", authority: :human) }
  end

  def refused = journal_records(journal_io, "proxy_refused")

  def admitted = journal_records(journal_io, "proxy_admitted")

  def locked(**hosts)
    lock = hosts.fetch(:rubygems, []).map { "    #{_1}\n" }
    FileUtils.cp_r(
      "#{SeedRepo.at("Gemfile.lock" => "GEM\n  remote: https://rubygems.org/\n  specs:\n#{lock.join}")}/.", @root
    )
  end

  describe "a command that goes round the proxy" do
    let(:listener) { TCPServer.new("127.0.0.1", 0) }
    let(:python) { "/usr/bin/python3" }
    let(:udp) do
      "import socket;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.sendto(b'x',('127.0.0.1',%d))"
    end

    after { listener.close }

    it "reaches a loopback listener from the host, which is what the sandbox is judged against" do
      client = Thread.new { listener.accept.tap(&:close) }
      TCPSocket.new("127.0.0.1", listener.addr[1]).close

      expect(client.value).to be_a(TCPSocket)
    end

    it "fails to send UDP anywhere" do
      port = listener.addr[1]
      shown = bash(%(#{python} -c "#{format(udp, port)}; print('sent')"))

      expect(shown).to include("PermissionError").and(satisfy { !_1.include?("\nsent") })
    end

    it "fails to open TCP to a LAN address, whatever the port" do
      shown = bash(%(#{python} -c "import socket;socket.create_connection(('192.168.1.10',80),2)"))

      expect(shown).to match(/Network is unreachable|Operation not permitted/)
    end

    it "fails to open TCP to the host's own loopback, where this spec's listener is" do
      port = listener.addr[1]
      shown = bash(%(#{python} -c "import socket;socket.create_connection(('127.0.0.1',#{port}),2)"))

      expect(shown).to match(/Connection refused|Network is unreachable|Operation not permitted/)
    end
  end

  describe "a name the proxy is asked to connect to" do
    it "fails for a made-up name nobody granted, parking it to the human" do
      shown = bash("curl -sS -m 8 https://made-up-name.invalid/") { |task| deny_the_park(task) }

      expect(shown).to include("CONNECT tunnel failed, response 403")
      expect(refused).to contain_exactly(a_hash_including("host" => "made-up-name.invalid", "klass" => "ungranted"))
    end

    it "fails for a made-up name the human granted, since it resolves to nothing" do
      grants = Lain::Sandbox::Grants.for(root: @root, paths:)
      grants.grant(kind: :host, subject: "made-up-name.invalid", requester: Lain::Requester.main, by: "human")
      shown = bash("curl -sS -m 8 https://made-up-name.invalid/")

      expect(shown).to include("CONNECT tunnel failed, response 403", "made-up-name.invalid does not resolve")
      expect(refused).to contain_exactly(a_hash_including("host" => "made-up-name.invalid", "klass" => "unresolved"))
    end

    it "fails for a public host nobody granted, parking it to the human" do
      names["offlist.example"] = public_address
      shown = bash("curl -sS -m 8 https://offlist.example/") do |task|
        expect(deny_the_park(task).call_face).to include("host:offlist.example")
      end

      expect(shown).to include("CONNECT tunnel failed, response 403")
      expect(refused).to contain_exactly(a_hash_including("host" => "offlist.example", "klass" => "ungranted"))
    end
  end

  describe "an address the proxy would dial for a name it let in" do
    it "refuses a LAN address behind a lockfile's name, though first contact admitted the name" do
      names["rubygems.org"] = "192.168.1.10"
      locked(rubygems: [])
      shown = bash("curl -sS -m 8 https://rubygems.org/")

      expect(shown).to include("CONNECT tunnel failed, response 403")
      expect(refused).to contain_exactly(a_hash_including("host" => "rubygems.org", "klass" => "private"))
      expect(admitted).to contain_exactly(a_hash_including("host" => "rubygems.org", "reason" => "lockfile"))
    end

    it "refuses the host's own address behind a lockfile's name, as the host's own" do
      own = public_address
      allow(Socket).to receive(:ip_address_list).and_return([Addrinfo.ip(own)])
      names["rubygems.org"] = own
      locked(rubygems: [])
      shown = bash("curl -sS -m 8 https://rubygems.org/")

      expect(shown).to include("CONNECT tunnel failed, response 403")
      expect(refused).to contain_exactly(a_hash_including("host" => "rubygems.org", "klass" => "host_own"))
    end
  end

  describe "an IP-literal CONNECT" do
    it "parks to the human, and fails when the human says no" do
      shown = bash("curl -sS -m 8 https://#{public_address}/") do |task|
        expect(deny_the_park(task).call_face).to include("host:#{public_address}")
      end

      expect(shown).to include("CONNECT tunnel failed, response 403")
      expect(refused).to contain_exactly(a_hash_including("host" => public_address, "klass" => "ungranted"))
    end

    it "parks a metadata address to the human too, and never dials it" do
      shown = bash("curl -sS -m 8 https://169.254.169.254/") do |task|
        expect(deny_the_park(task).call_face).to include("host:169.254.169.254")
      end

      expect(shown).to include("CONNECT tunnel failed, response 403")
    end
  end
end
