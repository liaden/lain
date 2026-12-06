# frozen_string_literal: true

require "socket"

# Real bwrap, the real fence and real Unix sockets; the upstream is a loopback listener this file made. The names
# resolve through the floor's own resolver to a public address, and only the dial is turned to the upstream.
RSpec.describe Lain::Sandbox::ProxyPart, :seam do
  let(:host) { "example-registry.test" }
  let(:public_address) { "198.41.0.4" }
  let(:floor) do
    Lain::Sandbox::Proxy::Floor.new(resolver: ->(name) { name == host ? [public_address] : raise(SocketError) },
                                    routes: [], own: -> { [] })
  end
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:unit) do
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
    Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home)
  end
  let(:dialled) { Hash.new { |hash, key| hash[key] = [] } }
  let(:servers) { {} }
  let(:call) { a_call(call_id: "call-1", tool_use_id: "tu_1") }
  let(:units) { Lain::Sandbox::Units.new(chat: -> { unit }) }
  let(:exec) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units:) }

  before do
    SandboxGate.require!(:userns)
    absent_binary("no curl") unless system("curl", "--version", %i[out err] => File::NULL)
    allow(Lain::Sandbox::Parts).to receive(:standard) do |unit:, root:, **|
      [Lain::Sandbox::Home.new(root:), part_for(unit)]
    end
  end

  around do |example|
    example.run
  rescue SystemExit, SignalException, NoMemoryError, Async::Cancel => e
    raise "a #{e.class} was let out of the example"
  end

  around do |example|
    socket_tmpdir("sandbox-proxy") do |dir|
      @home = File.join(dir, "home")
      FileUtils.mkdir_p(checkout)
      @upstream = TCPServer.new("127.0.0.1", 0)
      @serving = serve(@upstream)
      example.run
    ensure
      @serving&.kill
      @upstream&.close
    end
  end

  def part_for(owner)
    connect = lambda do |address, port, **|
      dialled[owner.id] << [address, port]
      TCPSocket.new("127.0.0.1", @upstream.addr[1])
    end
    server = Lain::Sandbox::Proxy::Server.new(grants: owner.grants, floor:, journal:, dir: -> { owner.runtime_dir },
                                              connect:)
    servers[owner.id] = server
    described_class.new(server:, journal: owner.journal, remake: owner.method(:remake_runtime_dir))
  end

  def serve(listener)
    Thread.new do
      loop do
        Thread.new(listener.accept) do |socket|
          socket.gets("\r\n\r\n")
          socket.write("HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\nthe-body-ok")
          socket.close
        end
      end
    rescue IOError
      nil
    end
  end

  def grant(subject = host) = unit.grants.grant(kind: :host, subject:, requester: Lain::Requester.main, by: "human")

  def run(command, timeout: 10, owner: exec, env: {}, cwd: checkout)
    Lain::CallContext.within(call) { owner.call(command:, cwd:, env:, timeout:) }
  end

  # The CONNECT is made for a plain URL by -p, which is how a test with no TLS reaches a granted host.
  def fetch(url, flags: "-p") = "curl -s #{flags} #{url}"

  def socket_files = Dir.children(unit.runtime_dir)

  def journaled(klass) = journal.events.grep(klass)

  around do |example|
    example.run
  ensure
    unit.stop
  end

  describe "a call through the unit's exec" do
    before { unit.start }

    it "reaches a granted host through the proxy" do
      grant

      capture = run(fetch("http://#{host}/ok"))

      expect(capture.stdout).to eq("the-body-ok")
      expect(dialled[unit.id]).to eq([[public_address, 80]])
    end

    it "gives the command the proxy at 127.0.0.1:3128 and no other way out" do
      capture = run("echo $HTTPS_PROXY $https_proxy $HTTP_PROXY $http_proxy")

      expect(capture.stdout).to eq("#{(["127.0.0.1:3128"] * 4).join(" ")}\n")
    end

    it "cannot open a Unix socket of its own" do
      absent_binary("no perl") unless system("/usr/bin/perl", "-e", "1", %i[out err] => File::NULL)
      perl = 'use Socket; socket(S, PF_UNIX, SOCK_STREAM, 0) or die $!; bind(S, sockaddr_un("/tmp/x.sock")) or die $!'
      script = "/usr/bin/perl -e '#{perl}' 2>&1; echo $?"

      expect(run(script).stdout).to match(/\n[1-9]\d*\n\z|Operation not permitted|Permission denied/)
    end

    it "removes the call's socket when the call ends, and holds no listener for it" do
      run("true")

      expect(socket_files).to be_empty
      expect(servers.fetch(unit.id).close(call)).to eq([])
    end

    it "removes the call's socket when the call timed out" do
      expect { run("sleep 5", timeout: 1) }.to raise_error(Lain::Exec::Timeout)

      expect(socket_files).to be_empty
      expect(servers.fetch(unit.id).close(call)).to eq([])
    end

    it "refuses plain http by name in the tool result, and journals the class" do
      grant

      capture = run(fetch("http://#{host}/ok", flags: "-s -i"))

      expect(capture.stderr).to include("plain http is not proxied; use https")
      expect(capture.stderr).to include("#{host} (plain_http)")
      expect(journaled(Lain::Telemetry::ProxyRefused)).to contain_exactly(have_attributes(host:, klass: :plain_http,
                                                                                          call: "call-1"))
    end

    it "names a host no grant lets in" do
      capture = run(fetch("http://#{host}/ok"))

      expect(capture.stderr).to include("#{host} (ungranted)")
    end
  end

  describe "a proxy that died" do
    before { unit.start }

    # The runtime directory is where every call's socket is made, so removing it is a death a call can meet.
    def kill = FileUtils.rm_rf(unit.runtime_dir)

    it "journals proxy_down, restarts it once and says so in the tool result" do
      run("true")
      kill

      capture = run("echo ran")

      expect(capture.stdout).to eq("ran\n")
      expect(capture.stderr).to include("proxy restarted")
      expect(journaled(Lain::Telemetry::ProxyDown)).to contain_exactly(have_attributes(call: "call-1", restarted: true))
    end

    it "serves the restarted call, and the calls after it" do
      grant
      run("true")
      kill

      expect(run(fetch("http://#{host}/ok")).stdout).to eq("the-body-ok")
      expect(run(fetch("http://#{host}/ok")).stdout).to eq("the-body-ok")
    end

    it "refuses with proxy_down on a second death, and runs nothing" do
      kill
      run("true")
      kill

      expect { run("echo ran") }.to raise_error(Lain::Error, /proxy_down/)
      expect(journaled(Lain::Telemetry::ProxyDown).map(&:restarted)).to eq([true, false])
    end

    it "refuses with proxy_down when the restart itself fails" do
      kill
      File.write(unit.runtime_dir, "")

      expect { run("echo ran") }.to raise_error(Lain::Error, /proxy_down/)
      expect(journaled(Lain::Telemetry::ProxyDown)).to contain_exactly(have_attributes(restarted: false))
    end

    it "gives a restarted unit one restart again" do
      kill
      run("true")
      unit.stop
      unit.start
      kill

      expect(run("echo ran").stdout).to eq("ran\n")
    end

    it "restarts through the standard parts, which know how to make the unit's directory again" do
      part = Lain::Sandbox::Parts.proxy(unit)
      kill

      part.arm(call)

      expect(socket_files.size).to eq(1)
      expect(part.after(call, journal:)).to eq([described_class::RESTARTED])
    end

    it "restarts only the failing call's socket, and leaves the others' servers running" do
      server = servers.fetch(unit.id)
      allow(server).to receive(:stop).and_call_original
      kill

      run("true")

      expect(server).not_to have_received(:stop)
    end
  end

  describe "a call that is asked about and never run" do
    before { unit.start }

    let(:elsewhere) { File.join(@home, "dev", "other").tap { FileUtils.mkdir_p(_1) } }

    it "leaves no socket when its cwd is refused" do
      expect { run("true", cwd: elsewhere) }.to raise_error(Lain::Error, /does not show the directory/)

      expect(socket_files).to be_empty
    end

    it "leaves no socket when the judge asks what the sandbox hides" do
      Lain::CallContext.within(call) { unit.hidden.covers?(File.join(@home, ".netrc")) }

      expect(socket_files).to be_empty
    end

    it "leaves no socket when the view is asked of an argv built and never run" do
      Lain::CallContext.within(call) { Lain::Sandbox::Argv.for(unit.parts, call, term: %w[true], home: @home) }

      expect(socket_files).to be_empty
    end

    it "spends no restart on a question" do
      FileUtils.rm_rf(unit.runtime_dir)
      Lain::CallContext.within(call) { unit.hidden.covers?(File.join(@home, ".netrc")) }
      Dir.mkdir(unit.runtime_dir)

      expect(run("echo ran").stdout).to eq("ran\n")
      expect(journaled(Lain::Telemetry::ProxyDown)).to be_empty
    end
  end

  describe "a call made in no call" do
    before { unit.start }

    it "runs with no proxy, opens no socket, and journals nothing" do
      capture = exec.call(command: "echo ${HTTPS_PROXY:-none}", cwd: checkout, env: {}, timeout: 10)

      expect(capture.stdout).to eq("none\n")
      expect(socket_files).to be_empty
      expect(journaled(Lain::Telemetry::ProxyDown)).to be_empty
    end
  end

  describe "2 leases in one chat" do
    let(:leases) do
      %w[one two].to_h do |name|
        path = File.join(@home, "dev", name).tap { FileUtils.mkdir_p(_1) }
        [name, Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: path, env: {}),
                                          origin: Lain::Isolation::Lease::Origin.new(path:))]
      end
    end
    let(:shield) { ->(&block) { block.call } }

    def inside(name, command, worker)
      Lain::CallContext.within(call) do
        exec.call(command:, cwd: leases.fetch(name).origin.path, env: worker.env, timeout: 10)
      end
    end

    it "sends each call's CONNECT to its own lease's server, and releasing one stops only its server" do
      unit.start
      grant
      one_id = two_id = nil
      units.holding(leases.fetch("one"), leases.fetch("one").worker_env, shield:) do |one|
        one_id = one.env.fetch(Lain::Sandbox::Units::KEY)
        units.holding(leases.fetch("two"), leases.fetch("two").worker_env, shield:) do |two|
          two_id = two.env.fetch(Lain::Sandbox::Units::KEY)
          expect(inside("two", fetch("http://#{host}/ok"), two).stdout).to eq("the-body-ok")
        end
        expect(inside("one", fetch("http://#{host}/ok"), one).stdout).to eq("the-body-ok")
      end

      expect([dialled[one_id].size, dialled[two_id].size, dialled[unit.id].size]).to eq([1, 1, 0])
      expect(Dir.children(File.dirname(unit.runtime_dir))).to eq([unit.id])
    end
  end

  describe "a part by itself" do
    let(:server) do
      instance_double(Lain::Sandbox::Proxy::Server, listen: "/run/user/1/sock", path: "/run/user/1/sock", close: [],
                                                    stop: nil)
    end
    let(:part) { described_class.new(server:) }

    it "shows the fence, and binds the call's socket at the fixed path inside" do
      part = described_class.new(server:, fence: "/opt/lain-fence")

      expect(part.binds(call)).to eq(%w[--ro-bind /opt/lain-fence /opt/lain-fence --bind /run/user/1/sock
                                        /run/lain/proxy.sock])
      expect(server).not_to have_received(:listen)
    end

    it "runs a forwarder to that path and blocks new Unix sockets, leaving the files to the sandbox's view" do
      expect(part.fence_args(call))
        .to eq(%w[--private-net --read-dir / --write-dir / --exec-dir / --forward 127.0.0.1:3128=/run/lain/proxy.sock
                  --no-unix-sockets])
    end

    it "names each refused host and class once in the notes" do
      refusal = Lain::Sandbox::Proxy::Server::Refusal.new(host: "a.test", klass: :ungranted,
                                                          reason: "a.test is not granted")
      allow(server).to receive(:close).with(call).and_return([refusal])

      expect(part.after(call, journal:)).to eq(["proxy refused a.test (ungranted): a.test is not granted"])
    end

    it "names a refusal that read no host" do
      refusal = Lain::Sandbox::Proxy::Server::Refusal.new(host: nil, klass: :malformed, reason: "unreadable")
      allow(server).to receive(:close).with(call).and_return([refusal])

      expect(part.after(call, journal:).first).to start_with("proxy refused a request that named no host (malformed)")
    end

    it "holds what a call's close refused as host and class, frozen, and hands it over once" do
      refusal = Lain::Sandbox::Proxy::Server::Refusal.new(host: "a.test", klass: :ungranted, reason: "no")
      none = Lain::Sandbox::Proxy::Server::Refusal.new(host: nil, klass: :malformed, reason: "unreadable")
      allow(server).to receive(:close).with(call).and_return([refusal, none])
      part.after(call, journal:)

      taken = part.take_refusals(call)

      expect(taken).to eq([{ host: "a.test", class: :ungranted }, { host: nil, class: :malformed }])
      expect(taken).to be_frozen.and(all(be_frozen))
      expect(part.take_refusals(call)).to eq([])
    end

    it "holds no refusals for a call it never closed" do
      expect(part.take_refusals(call)).to eq([])
    end

    it "gives a build made in no call nothing: no bind, no env, no forwarder, and no socket asked for" do
      none = Lain::CallContext::NONE

      part.arm(none)

      expect([part.binds(none), part.env(none), part.fence_args(none)]).to eq([[], {}, []])
      expect(server).not_to have_received(:listen)
    end

    it "listens when armed, for the call it is armed for" do
      part.arm(call)

      expect(server).to have_received(:listen).with(call)
    end

    it "ends what the proxy still holds for the call before it listens again, since a close may be unfinished" do
      events = []
      allow(server).to receive(:listen) do
        events << :listen
        events.one? ? raise(Lain::Error, "closing") : "/run/user/1/sock"
      end
      allow(server).to receive(:close) do
        events << :close
        []
      end

      part.arm(call)

      expect(events).to eq(%i[listen close listen])
    end

    it "stops its server when the unit stops" do
      part.stop

      expect(server).to have_received(:stop)
    end
  end
end
