# frozen_string_literal: true

require "socket"
require "stringio"

# Real Unix sockets and a loopback upstream this file made. The names resolve through the floor's own resolver to a
# public address, and only the dial is turned to the upstream, so nothing here leaves the box.
RSpec.describe Lain::Sandbox::Proxy::Server, :seam do
  # AddressClass reserves the documentation blocks, so the public examples here are real allocations.
  let(:host) { "example-registry.test" }
  let(:public_address) { "198.41.0.4" }
  let(:answers) { { host => [public_address] } }
  let(:resolved) { [] }
  let(:resolver) do
    lambda do |name|
      resolved << name
      answers.fetch(name) { raise SocketError, "no such name" }
    end
  end
  let(:floor) { Lain::Sandbox::Proxy::Floor.new(resolver:, routes: [], own: -> { [] }) }
  let(:dialled) { [] }
  let(:connect) do
    lambda do |address, port, **|
      dialled << [address, port]
      TCPSocket.new("127.0.0.1", @upstream.addr[1])
    end
  end
  let(:journal) { [] }
  let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(@dir, "home") }) }
  let(:grants) { Lain::Sandbox::Grants.for(root: @dir, paths:) }
  let(:options) { {} }
  let(:server) { described_class.new(grants:, floor:, journal:, dir: -> { @dir }, connect:, **options) }
  let(:call) { a_call(call_id: "call-1") }

  around do |example|
    socket_tmpdir("lain-proxy") do |dir|
      @dir = dir
      @upstream = TCPServer.new("127.0.0.1", 0)
      @clients = []
      example.run
    ensure
      server.stop
      @clients.each(&:close)
      @upstream.close
    end
  end

  def resolving
    resolver = lambda do |name|
      yield
      answers.fetch(name)
    end
    Lain::Sandbox::Proxy::Floor.new(resolver:, routes: [], own: -> { [] })
  end

  # The chat's own agent is told from a child by being that object.
  def grant(subject = host, requester: Lain::Requester.main)
    grants.grant(kind: :host, subject:, requester:, by: "human")
  end

  def named(name) = Lain::Requester.new(name:)

  # Each by number and target, so one that closed elsewhere in the process cannot stand in for one left open.
  def descriptors
    Dir.children("/proc/self/fd").filter_map do |fd|
      [fd, File.readlink("/proc/self/fd/#{fd}")]
    rescue Errno::ENOENT
      nil
    end
  end

  # What is there now and was not then. Another example's thread or descriptor may end at any time, so 2 whole
  # lists need never match again.
  def new_since(threads, open) = [Thread.list - threads, descriptors - open]

  # With the collector off, so nothing it would close is taken for closed.
  def left_behind
    GC.disable
    threads = Thread.list
    before = descriptors
    yield
    new_since(threads, before)
  ensure
    GC.enable
  end

  def client(path = server.listen(call))
    UNIXSocket.new(path).tap do |socket|
      socket.timeout = 10
      @clients << socket
    end
  end

  def say(text, to: client) = to.tap { _1.write(text) }

  def connect_to(target, **) = say("CONNECT #{target} HTTP/1.1\r\nHost: #{target}\r\n\r\n", **)

  # What is written to a connection the proxy already closed is a reset, which is its answer too.
  def answer(socket)
    socket.read
  rescue Errno::ECONNRESET
    ""
  end

  # Nothing is written where the proxy may already have closed, since that write can fail.
  def closed_unread = answer(client)

  def place?
    answer(connect_to("paste.example:443")).start_with?("HTTP/1.1 403")
  rescue Errno::EPIPE
    false
  end

  def gone?(path) = !File.exist?(path)

  def head(socket) = socket.gets("\r\n\r\n")

  # Bounded, so a byte or an end the proxy never passes on fails the example rather than hanging it.
  def upstream_side = @upstream.accept.tap { (@clients << _1) && (_1.timeout = 10) }

  def refusals = server.close(call).map { [_1.host, _1.klass] }

  def tunnel(target = "#{host}:443")
    socket = connect_to(target)
    raise "refused: #{answer(socket)}" unless head(socket).start_with?("HTTP/1.1 200")

    [socket, upstream_side]
  end

  def expect_refused(socket, status, klass, named = host)
    expect(answer(socket)).to start_with("HTTP/1.1 #{status} ").or eq("")
    expect([refusals, dialled]).to eq([[[named, klass]], []])
    expect(journal.map { [_1.host, _1.klass, _1.call] }).to eq([[named, klass, "call-1"]])
  end

  describe "a granted host" do
    before { grant }

    it "is answered 200 and relayed both ways" do
      socket, upstream = tunnel
      socket.write("ping\n")
      upstream.write("pong\n")

      expect([upstream.gets, socket.gets]).to eq(%W[ping\n pong\n])
      expect([dialled, journal, refusals]).to eq([[[public_address, 443]], [], []])
    end

    it "is tunnelled for any spelling of its name" do
      tunnel("Example-Registry.TEST.:8443")

      expect([resolved, dialled]).to eq([[host], [[public_address, 8443]]])
    end

    it "carries more than a buffer of bytes whole, each way" do
      blob = Random.new(1).bytes(3_000_000)
      socket, upstream = tunnel
      { socket => upstream, upstream => socket }.each do |from, to|
        writer = Thread.new { from.write(blob) }
        expect(to.read(blob.bytesize) == blob).to be(true)
        writer.join
      end
    end

    it "passes each side's end of writing on, and goes on carrying the other" do
      socket, upstream = tunnel
      socket.write("request")
      socket.close_write
      expect(upstream.read).to eq("request")
      upstream.write("reply")
      upstream.close

      expect(socket.read).to eq("reply")
    end

    it "carries what the client sends before it hears the 200" do
      asked, admitted = Array.new(2) { Thread::Queue.new }
      options[:first_contact] = lambda do |_host, **|
        asked << true
        admitted.pop
        :admit
      end
      answers["slow.test"] = [public_address]
      socket = connect_to("slow.test:443")
      asked.pop
      socket.write("early")
      admitted << true
      head(socket)
      upstream = upstream_side

      expect(upstream.read(5)).to eq("early")
    end

    it "is tried at each checked address in turn, and at no other" do
      answers[host] = ["2606:4700::6810:84e5", "10.0.0.5", "198.41.0.4", "198.41.0.9"]
      tried = []
      options[:connect] = lambda do |address, _port, **|
        tried << address
        raise Errno::ENETUNREACH if address.include?(":")

        TCPSocket.new("127.0.0.1", @upstream.addr[1])
      end
      tunnel

      expect(tried).to eq(["2606:4700::6810:84e5", "198.41.0.4"])
      expect(resolved).to eq([host])
    end

    it "is refused as unreachable when no checked address answers" do
      options[:connect] = ->(*, **) { raise Errno::ECONNREFUSED }
      socket = connect_to("#{host}:443")

      expect(answer(socket)).to start_with("HTTP/1.1 502 ")
      expect(refusals).to eq([[host, :unreachable]])
    end

    it "is refused when it resolves to an address the floor refuses" do
      answers[host] = ["10.0.0.5"]

      expect_refused(connect_to("#{host}:443"), 403, :private)
    end

    it "is refused when it does not resolve" do
      answers.clear

      expect_refused(connect_to("#{host}:443"), 403, :unresolved)
    end

    it "is refused once the grant is revoked" do
      grants.revoke(grants.first.id)

      expect_refused(connect_to("#{host}:443"), 403, :ungranted)
    end

    it "is refused, saying why, when the grants cannot be read" do
      File.write(File.join(paths.container("grants", key: paths.project_hash(@dir)), "grants.ndjson"), "{\n", mode: "a")
      body = answer(connect_to("#{host}:443"))

      expect(body).to include("HTTP/1.1 403 ", "cannot read the grants")
      expect(server.close(call).map { [_1.klass, _1.reason] })
        .to match([[:grants_unreadable, /cannot read the grants/]])
      expect([resolved, dialled]).to eq([[], []])
    end

    it "is asked of the store again before each dial" do
      answers[host] = ["198.41.0.4", "198.41.0.9"]
      options[:connect] = lambda do |address, port, **|
        dialled << [address, port]
        grants.revoke(grants.first.id)
        raise Errno::ECONNREFUSED
      end
      answer(connect_to("#{host}:443"))

      expect([dialled.size, refusals]).to eq([1, [[host, :ungranted]]])
    end

    it "is not dialled when it is revoked while it resolves" do
      options[:floor] = resolving { grants.revoke(grants.first.id) }

      expect_refused(connect_to("#{host}:443"), 403, :ungranted)
    end

    it "is not dialled when the grants are damaged while it resolves" do
      file = File.join(paths.container("grants", key: paths.project_hash(@dir)), "grants.ndjson")
      options[:floor] = resolving { File.write(file, "{\n", mode: "a") }

      expect_refused(connect_to("#{host}:443"), 403, :grants_unreadable)
    end

    it "keeps an open tunnel when it is revoked" do
      socket, upstream = tunnel
      grants.revoke(grants.first.id)
      socket.write("still")

      expect(upstream.read(5)).to eq("still")
    end

    it "is not dialled again once the client has left" do
      answers[host] = ["198.41.0.4", "198.41.0.9"]
      socket = nil
      dialling = Thread::Queue.new
      # As in the example below: the close waits for the spec thread's write to return.
      written = Thread::Queue.new
      options[:connect] = lambda do |address, port, **|
        dialled << [address, port]
        written.pop(timeout: 10)
        socket.close
        dialling << true
        raise Errno::ECONNREFUSED
      end
      socket = client
      connect_to("#{host}:443", to: socket)
      written << true
      dialling.pop
      server.close(call)

      expect([dialled.size, journal]).to eq([1, []])
    end

    it "is dialled at 8 of its addresses at most, under 1 deadline" do
      answers[host] = Array.new(20) { "198.41.0.#{_1 + 1}" }
      timeouts = []
      options[:connect] = lambda do |*, timeout:|
        timeouts << timeout
        raise IO::TimeoutError
      end

      expect(answer(connect_to("#{host}:443"))).to start_with("HTTP/1.1 502 ")
      expect(timeouts.size).to eq(8)
      expect(timeouts).to all(be_between(0, 10))
    end

    it "gives each address the time left over the addresses left" do
      answers[host] = ["2606:4700::6810:84e5", "198.41.0.4", "198.41.0.9", "198.41.0.10"]
      timeouts = []
      options[:dial_seconds] = 8
      options[:connect] = lambda do |*, timeout:|
        timeouts << timeout
        raise IO::TimeoutError
      end
      answer(connect_to("#{host}:443"))

      expect(timeouts).to match([be_between(1.5, 2), be_between(2, 2.7), be_between(2.7, 4), be_between(4, 8)])
    end

    it "reaches a live address behind a silent one" do
      answers[host] = ["2606:4700::6810:84e5", "198.41.0.4"]
      options[:dial_seconds] = 0.2
      options[:connect] = lambda do |address, _port, timeout:|
        sleep(timeout) && raise(IO::TimeoutError) if address.include?(":")

        TCPSocket.new("127.0.0.1", @upstream.addr[1])
      end

      expect(tunnel.size).to eq(2)
    end

    it "is dialled no more once the deadline has passed" do
      options[:dial_seconds] = 0

      expect_refused(connect_to("#{host}:443"), 502, :unreachable)
    end

    it "is dialled for real with what is left of the deadline" do
      address = instance_double(Addrinfo)
      timeouts = []
      allow(Addrinfo).to receive(:tcp).with(public_address, 443).and_return(address)
      allow(address).to receive(:connect) do |timeout:|
        timeouts << timeout
        raise Errno::ETIMEDOUT
      end
      real = described_class.new(grants:, floor:, journal:, dir: -> { @dir }, dial_seconds: 7)
      answer(connect_to("#{host}:443", to: client(real.listen(call))))

      expect(timeouts).to contain_exactly(be_between(0, 7))
    ensure
      real&.stop
    end

    it "is closed at once when its dial ends after the call closed" do
      dialling, release = Array.new(2) { Thread::Queue.new }
      options[:grace] = 0.01
      options[:connect] = lambda do |*, **|
        dialling << true
        release.pop
        TCPSocket.new("127.0.0.1", @upstream.addr[1])
      end
      connect_to("#{host}:443")
      dialling.pop
      server.close(call)
      release << true

      expect(upstream_side.read).to eq("")
    end

    it "gives the place back as soon as both its sides have ended" do
      options[:connections] = 1
      socket, upstream = tunnel
      [socket, upstream].each(&:close)

      wait_until(reason: "the place given back") { place? }
    end

    it "gives the place back of a client that left as it was about to be answered" do
      socket = nil
      # Closing the spec's own socket from the server thread while its write is
      # still returning raises in the spec thread, so the close waits for it.
      written = Thread::Queue.new
      options[:connections] = 1
      options[:connect] = lambda do |*, **|
        written.pop(timeout: 10)
        socket.close
        TCPSocket.new("127.0.0.1", @upstream.addr[1])
      end
      socket = client
      connect_to("#{host}:443", to: socket)
      written << true
      upstream_side

      wait_until(reason: "the place given back") { place? }
    end

    where(:side, :kind) { [["client", Socket], ["upstream", TCPSocket]] }
    with_them do
      it "ends both ways, with the place given back, when reading that side fails out of hand" do
        options[:connections] = 1
        allow_any_instance_of(described_class.const_get(:Tunnel)) # rubocop:disable RSpec/AnyInstance
          .to receive(:received).and_wrap_original do |received, from, buffer|
            from.instance_of?(kind) ? raise(NoMemoryError) : received.call(from, buffer)
          end
        socket, upstream = tunnel

        expect([answer(socket), answer(upstream)]).to eq(["", ""])
        wait_until(reason: "the place given back") { place? }
      end
    end

    it "ends both ways when 1 of them fails" do
      socket, upstream = tunnel
      upstream.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
      upstream.close

      expect(answer(socket)).to eq("")
    end

    it "goes on past the half-closed bound while its upstream drips to a client that ended" do
      options[:half_closed] = 0.5
      socket, upstream = tunnel
      socket.close_write
      20.times { sleep(0.05) && upstream.write("y") }
      upstream.close

      expect(socket.read).to eq("y" * 20)
    end

    it "goes on past the half-closed bound while its client drips to an upstream that ended" do
      options[:half_closed] = 0.5
      socket, upstream = tunnel
      upstream.close_write
      20.times { sleep(0.05) && socket.write("y") }
      socket.close

      expect(upstream.read).to eq("y" * 20)
    end

    it "goes on past the half-closed bound while a slow reader takes 1 read of it a piece at a time" do
      options[:half_closed] = 0.5
      options[:connect] = lambda do |*, **|
        TCPSocket.new("127.0.0.1", @upstream.addr[1]).tap { _1.setsockopt(:SOCKET, :SNDBUF, 4096) }
      end
      @upstream.setsockopt(:SOCKET, :RCVBUF, 4096)
      socket, upstream = tunnel
      upstream.close_write
      writer = Thread.new { socket.write("y" * 60_000) && socket.close_write }
      got = 0
      20.times { sleep(0.05) && (got += upstream.readpartial(2000).bytesize) }
      got += upstream.read.bytesize
      writer.join

      expect(got).to eq(60_000)
    end

    it "is given the whole half-closed bound from the end of 1 side, however long it was idle before" do
      options[:half_closed] = 0.3
      socket, upstream = tunnel
      socket.write("x")
      upstream.readpartial(1)
      sleep 0.4
      socket.close_write
      upstream.read
      upstream.write("late")

      expect(socket.readpartial(4)).to eq("late")
    end

    it "lists a tunnel it has no thread for as busy, before it answers 200" do
      path = server.listen(call)
      starts = 0
      allow(Thread).to receive(:new).and_wrap_original do |new, *given, &block|
        (starts += 1) > 1 ? raise(ThreadError, "can't create Thread") : new.call(*given, &block)
      end
      socket = connect_to("#{host}:443", to: client(path))

      expect(answer(socket)).to start_with("HTTP/1.1 403")
      expect(refusals).to eq([[host, :busy]])
    end

    it "is let go when its client left and its upstream says nothing" do
      options.merge!(connections: 1, half_closed: 0.05)
      socket, = tunnel
      socket.close

      wait_until(reason: "the place given back") { place? }
    end

    it "is let go when its upstream ended and its client says nothing" do
      options.merge!(connections: 1, half_closed: 0.05)
      _, upstream = tunnel
      upstream.close

      wait_until(reason: "the place given back") { place? }
    end

    it "is dialled for real at the address the floor checked" do
      floor = instance_double(Lain::Sandbox::Proxy::Floor)
      allow(floor).to receive(:check).and_return(
        Lain::Sandbox::Proxy::Floor::Public.new(addresses: ["127.0.0.2", "127.0.0.1"])
      )
      real = described_class.new(grants:, floor:, journal:, dir: -> { @dir })
      socket = connect_to("#{host}:#{@upstream.addr[1]}", to: client(real.listen(call)))
      head(socket)
      socket.write("hello\n")

      expect(upstream_side.gets).to eq("hello\n")
    ensure
      real&.stop
    end
  end

  describe "a requester" do
    let(:call) { child_call(requester: "dev-1", call_id: "call-1") }

    def child_call(requester:, **) = a_call(origin: Lain::CallContext::Origin.child(requester:), **)

    it "is refused a host only another requester was granted" do
      grant(requester: named("dev-2"))

      expect_refused(connect_to("#{host}:443"), 403, :ungranted)
    end

    it "holds what it was granted itself" do
      grant(requester: named("dev-1"))

      expect(tunnel.size).to eq(2)
    end

    it "holds what the chat's own agent was granted" do
      grant

      expect(tunnel.size).to eq(2)
    end
  end

  describe "first contact" do
    it "refuses every ungranted host by default and names it, resolving nothing" do
      socket = connect_to("paste.example:443")

      expect_refused(socket, 403, :ungranted, "paste.example")
      expect(resolved).to eq([])
    end

    it "is built as production builds it, with no keyword past its collaborators" do
      real = described_class.new(grants:, floor: Lain::Sandbox::Proxy::Floor.new, dir: -> { @dir },
                                 journal: Lain::Journal.new(io: (io = StringIO.new)))
      body = answer(connect_to("paste.example:443", to: client(real.listen(call))))

      expect(body).to start_with("HTTP/1.1 403 ").and(include("paste.example"))
      expect(real.close(call).map(&:host)).to eq(["paste.example"])
      expect(JSON.parse(io.string)).to include("type" => "proxy_refused", "host" => "paste.example", "call" => "call-1")
    ensure
      real&.stop
    end

    it "is asked with the host and the call, and lets in what it admits" do
      asked = []
      options[:first_contact] = lambda do |name, call:|
        asked << [name, call, Lain::CallContext.current]
        :admit
      end
      tunnel

      expect(asked).to eq([[host, call, call]])
    end

    it "is not asked for a host that is granted" do
      grant
      options[:first_contact] = ->(*, **) { raise "asked" }

      expect(tunnel.size).to eq(2)
    end

    it "refuses with the reason it answers" do
      options[:first_contact] = ->(*, **) { described_class::Declined.new(reason: "the human was asked", parked: true) }

      expect(answer(connect_to("#{host}:443"))).to end_with("the human was asked")
      expect(server.close(call).map(&:reason)).to eq(["the human was asked"])
    end

    it "refuses with the class it answers, so a judge's no is not journaled as a plain missing grant" do
      options[:first_contact] = lambda do |*, **|
        described_class::Declined.new(reason: "the judge refused", parked: false, klass: :judge_denied)
      end

      expect_refused(connect_to("#{host}:443"), 403, :judge_denied)
    end

    where(:word) { [[nil], [true], [:admitted], ["admit"]] }
    with_them do
      it "refuses when it answers that word" do
        options[:first_contact] = ->(*, **) { word }

        expect_refused(connect_to("#{host}:443"), 403, :ungranted)
      end
    end

    it "refuses when it raises" do
      options[:first_contact] = ->(*, **) { raise "judge down" }

      expect_refused(connect_to("#{host}:443"), 403, :failed)
    end

    where(:fault) do
      [
        [NotImplementedError],
        [SystemStackError],
        [NoMemoryError],
        [Async::Cancel],
        [SecurityError],
        [Interrupt],
        [SystemExit]
      ]
    end
    with_them do
      it "refuses when it raises, and stops every call" do
        options[:first_contact] = ->(*, **) { raise fault, "judge down" }
        paths = [call, a_call(call_id: "call-2")].map { server.listen(_1) }
        answered = answer(connect_to("#{host}:443"))

        expect { server.stop }.not_to raise_error
        expect([answered[0, 12], journal.map(&:klass), paths.map { gone?(_1) }])
          .to eq(["HTTP/1.1 403", [:failed], [true, true]])
      end

      it "refuses when it raises, and the call still closes" do
        options[:first_contact] = ->(*, **) { raise fault, "judge down" }

        expect_refused(connect_to("#{host}:443"), 403, :failed)
      end
    end

    it "cannot admit an address the floor refuses" do
      options[:first_contact] = ->(*, **) { :admit }
      answers[host] = ["127.0.0.1"]

      expect_refused(connect_to("#{host}:443"), 403, :loopback)
    end

    it "cannot admit an IP literal, which only a grant can" do
      options[:first_contact] = ->(*, **) { :admit }

      expect_refused(connect_to("93.184.216.34:443"), 403, :literal, "93.184.216.34")
    end
  end

  it "tunnels a host with an underscore that was granted" do
    answers["a_b.example"] = [public_address]
    grant("a_b.example")

    expect(tunnel("A_B.example:443").size).to eq(2)
  end

  it "refuses a host with an underscore that was not granted as ungranted" do
    expect_refused(connect_to("a_b.example:443"), 403, :ungranted, "a_b.example")
  end

  it "says an IPv6 address is never let in, since no grant can name one" do
    options[:first_contact] = ->(*, **) { :admit }

    expect(answer(connect_to("[2606:4700::1]:443"))).to end_with("is an IPv6 address, which is never let in")
    expect([refusals, resolved]).to eq([[["2606:4700::1", :literal]], []])
  end

  it "passes the client's end of writing on to the upstream, within a bound" do
    grant
    socket, upstream = tunnel
    socket.write("last")
    socket.close_write
    upstream.timeout = 2

    expect(upstream.read).to eq("last")
  end

  it "tunnels an IP literal a person granted, to that address" do
    grant("93.184.216.34")
    tunnel("93.184.216.34:443")

    expect([dialled, resolved]).to eq([[["93.184.216.34", 443]], []])
  end

  it "refuses a granted IP literal of a refused address" do
    grant("10.0.0.5")

    expect_refused(connect_to("10.0.0.5:443"), 403, :private, "10.0.0.5")
  end

  describe "a request it cannot read" do
    before { grant }

    {
      "a head with no first line" => "\r\n\r\n",
      "a head of 3 line endings" => "\r\n\r\n\r\n",
      "a host with 2 ports" => "CONNECT a:b:c HTTP/1.1\r\n\r\n",
      "an unknown method" => "BREW example-registry.test:443 HTTP/1.1\r\n\r\n",
      "an origin-form request" => "GET / HTTP/1.1\r\nHost: example-registry.test\r\n\r\n",
      "an https absolute-form request" => "GET https://example-registry.test/ HTTP/1.1\r\n\r\n",
      "a header with no colon" => "CONNECT example-registry.test:443 HTTP/1.1\r\nnonsense\r\n\r\n",
      "a folded header" => "CONNECT example-registry.test:443 HTTP/1.1\r\nA: b\r\n c\r\n\r\n",
      "a bare newline in its head" => "CONNECT example-registry.test:443 HTTP/1.1\r\nA: b\nC: d\r\n\r\n",
      "a second CONNECT behind the first" => "CONNECT example-registry.test:443 HTTP/1.1\r\n\r\n" * 2,
      "bytes behind its head" => "CONNECT example-registry.test:443 HTTP/1.1\r\n\r\nGET / HTTP/1.1\r\n\r\n",
      "a line past its bound" => "CONNECT #{"a" * 9000}",
      "a head past its bound" => "CONNECT example-registry.test:443 HTTP/1.1\r\n#{"A: #{"b" * 4000}\r\n" * 5}",
      "a whole head past its bound" =>
        "CONNECT example-registry.test:443 HTTP/1.1\r\nA: #{"b" * 16_384}\r\n\r\n"
    }.each do |what, text|
      it "answers 400 to #{what}, and resolves and opens nothing" do
        expect_refused(say(text), 400, :malformed, nil)
        expect(resolved).to eq([])
      end
    end

    it "answers 408 to a client that does not send its head in time" do
      options[:head_seconds] = 0.05

      expect_refused(say("CONNECT example-registry.test:443 HTTP/1.1\r\n"), 408, :timed_out, nil)
    end

    it "answers 408 to a client whose time is up before it says anything" do
      options[:head_seconds] = 0

      expect_refused(client, 408, :timed_out, nil)
    end

    where(:fault) { [[ArgumentError], [SystemExit]] }
    with_them do
      it "answers 403, and lists and journals it, when reading the request raises that fault" do
        allow(Lain::Sandbox::Proxy::ConnectLine).to receive(:parse).and_raise(fault)

        expect_refused(connect_to("#{host}:443"), 403, :failed, nil)
      end
    end

    it "gives a client 1 deadline for its whole head, however often it writes" do
      options[:head_seconds] = 0.2
      socket = say("CONNECT example-registry.test:443 HTTP/1.1\r\n")
      writer = Thread.new do
        500.times do
          socket.write("A: b\r\n")
          sleep 0.01
        end
      rescue SystemCallError
        nil
      end

      expect(answer(socket)).to start_with("HTTP/1.1 408 ").or eq("")
      writer.kill.join
      expect(refusals).to eq([[nil, :timed_out]])
    end

    it "refuses nothing for a client whose connection is reset before its head is whole" do
      allow_any_instance_of(Socket).to receive(:read_nonblock).and_raise(Errno::ECONNRESET) # rubocop:disable RSpec/AnyInstance

      expect([answer(client), refusals, journal]).to eq(["", [], []])
    end

    it "refuses nothing for a client that leaves before its head is whole" do
      socket = say("CONNECT example-registry.test:443 HT")
      socket.close_write

      expect([answer(socket), refusals, journal]).to eq(["", [], []])
    end
  end

  it "passes a tunnel's bytes on whatever they are, a CONNECT among them" do
    grant
    socket, upstream = tunnel
    socket.write("CONNECT paste.example:443 HTTP/1.1\r\n\r\n")
    socket.close_write

    expect(upstream.read).to eq("CONNECT paste.example:443 HTTP/1.1\r\n\r\n")
    expect([resolved, refusals]).to eq([[host], []])
  end

  describe "plain http" do
    before { grant }

    it "is refused by name, whether or not its host is granted" do
      body = answer(say("GET http://example-registry.test/ HTTP/1.1\r\nHost: example-registry.test\r\n\r\n"))

      expect(body).to start_with("HTTP/1.1 403 ").and(end_with("\r\n\r\nplain http is not proxied; use https"))
      expect(server.close(call).map { [_1.host, _1.klass, _1.reason] })
        .to eq([[host, :plain_http, "plain http is not proxied; use https"]])
      expect(journal.map { [_1.host, _1.klass] }).to eq([[host, :plain_http]])
      expect([resolved, dialled]).to eq([[], []])
    end

    {
      "a PROPFIND" => ["PROPFIND http://example-registry.test/ HTTP/1.1\r\n\r\n", "example-registry.test"],
      "a URL of 9000 bytes" =>
        ["GET http://example-registry.test/#{"a" * 9000} HTTP/1.1\r\n\r\n", "example-registry.test"],
      "a URL that is not ASCII" => ["GET http://example-registry.test/café HTTP/1.1\r\n\r\n", "example-registry.test"],
      "a head past its bound" =>
        ["GET http://example-registry.test/ HTTP/1.1\r\nCookie: #{"a" * 17_000}\r\n\r\n", "example-registry.test"],
      "a header it cannot read" =>
        ["GET http://example-registry.test/ HTTP/1.1\r\nX : y\r\n\r\n", "example-registry.test"],
      "a head that goes on" => ["GET http://example-registry.test/ HTTP/1.1\r\n", "example-registry.test"],
      "a host with an underscore" => ["GET http://a_b.test/ HTTP/1.1\r\n\r\n", "a_b.test"],
      "a host it cannot read" => ["GET http://a:b:c/ HTTP/1.1\r\n\r\n", nil],
      "a host past the bound" => ["GET http://#{"a" * 9000}", nil]
    }.each do |what, (text, named)|
      it "is refused by name with #{what}" do
        expect(answer(say(text))).to end_with("plain http is not proxied; use https")
        expect([refusals, journal.map(&:host)]).to eq([[[named, :plain_http]], [named]])
      end
    end

    it "is refused by name from a client that stops within its host" do
      options[:head_seconds] = 0.05

      expect(answer(say("GET http://exam"))).to end_with("plain http is not proxied; use https")
      expect(refusals).to eq([[nil, :plain_http]])
    end

    it "is refused by name from a client that ends within its host" do
      socket = say("GET http://exam")
      socket.close_write

      expect(answer(socket)).to end_with("plain http is not proxied; use https")
    end

    it "is refused by name to a client that is still sending a long body" do
      socket = say("POST http://example-registry.test/ HTTP/1.1\r\nContent-Length: 700000\r\n\r\n")
      socket.write("x" * 700_000)

      expect(answer(socket)).to end_with("plain http is not proxied; use https")
    end

    it "is refused by name with a body behind its head" do
      body = answer(say("POST http://example-registry.test/ HTTP/1.1\r\nContent-Length: 4\r\n\r\nbody"))

      expect(body).to end_with("plain http is not proxied; use https")
    end
  end

  describe "the bounds" do
    it "answers no more connections of 1 call than its bound, and names that" do
      grant
      options[:connections] = 1
      socket, upstream = tunnel
      expect(closed_unread).to eq("")
      begin
        socket.write("still")
      rescue Errno::EPIPE
        raise "the held tunnel was closed"
      end

      expect([upstream.read(5), refusals]).to eq(["still", [[nil, :busy]]])
    end

    it "gives a connection's place back when it ends" do
      options[:connections] = 1
      socket = connect_to("paste.example:443")
      answer(socket)
      socket.close

      wait_until(reason: "the place given back") { place? }
    end

    it "answers nothing more to a call that was refused too often, and names that" do
      options[:refusals] = 2
      path = server.listen(call)
      answered = Array.new(2) { answer(connect_to("paste#{_1}.example:443")) }

      expect(answered).to all(start_with("HTTP/1.1 403 "))
      expect { client(path) }.to raise_error(Errno::ECONNREFUSED)
      expect(refusals).to eq([["paste0.example", :ungranted], ["paste1.example", :ungranted], [nil, :too_many]])
      expect(journal.map(&:klass)).to eq(%i[ungranted ungranted too_many])
    end

    it "answers no more connections once the call has made too many, silent ones among them" do
      options[:accepts] = 3
      path = server.listen(call)
      3.times { client(path).close }
      wait_until(reason: "the socket closed") { journal.any? }

      expect { client(path) }.to raise_error(Errno::ECONNREFUSED)
      expect([refusals, journal.map(&:klass)]).to eq([[[nil, :too_many]], [:too_many]])
    end

    it "leaves no thread to a call that has spent its socket" do
      before = Thread.list
      options[:refusals] = 1
      socket = connect_to("paste.example:443")
      answer(socket)
      socket.close

      wait_until(reason: "the threads gone") { (Thread.list - before).empty? }
    end

    it "names that a call made too many once, though it was refused too often as well" do
      options.merge!(accepts: 2, refusals: 2)
      path = server.listen(call)
      2.times { answer(connect_to("paste#{_1}.example:443", to: client(path))) }
      server.close(call)

      expect(journal.map(&:klass).tally).to eq(ungranted: 2, too_many: 1)
    end

    it "answers the same dead path to a listen once the call has spent its socket" do
      options[:refusals] = 1
      path = server.listen(call)
      answer(connect_to("paste.example:443"))

      expect(server.listen(call)).to eq(path)
      expect { client(path) }.to raise_error(Errno::ECONNREFUSED)
    end

    it "closes a connection it has no thread for, and names that" do
      path = server.listen(call)
      allow(Thread).to receive(:new).and_raise(ThreadError, "can't create Thread")

      expect([answer(client(path)), refusals]).to eq(["", [[nil, :busy]]])
    end

    it "goes on accepting once the descriptor table has room, and waits between" do
      fails = [Errno::EMFILE, Errno::ENFILE]
      paused = []
      allow(Socket).to receive(:new).and_wrap_original do |made, *given|
        made.call(*given).tap do |socket|
          allow(socket).to receive(:accept_nonblock).and_wrap_original do |accept, **given|
            (fault = fails.shift) ? raise(fault) : accept.call(**given)
          end
        end
      end
      allow_any_instance_of(described_class.const_get(:Listener)) # rubocop:disable RSpec/AnyInstance
        .to receive(:sleep) { |_, seconds| paused << seconds }

      expect(answer(connect_to("paste.example:443"))).to start_with("HTTP/1.1 403 ")
      expect(paused).to eq([0.05, 0.05])
    end

    it "lists 1 host once for each class it was refused as" do
      answer(connect_to("#{host}:443"))
      answer(say("GET http://#{host}/ HTTP/1.1\r\n\r\n"))

      expect(refusals).to eq([[host, :ungranted], [host, :plain_http]])
    end

    it "journals each refusal of 1 host, and lists it once" do
      2.times { answer(connect_to("paste.example:443")) }

      expect(journal.size).to eq(2)
      expect(refusals).to eq([["paste.example", :ungranted]])
    end
  end

  it "asks the store for the host, and for the host with its port" do
    grant("#{host}:443")

    expect(tunnel.size).to eq(2)
    expect_refused(connect_to("#{host}:8443"), 403, :ungranted) if dialled.clear
  end

  it "refuses a host granted for a port once that grant is revoked" do
    grant("#{host}:443")
    options[:floor] = resolving { grants.revoke(grants.first.id) }

    expect_refused(connect_to("#{host}:443"), 403, :ungranted)
  end

  it "still refuses when the journal is closed" do
    allow(journal).to receive(:<<).and_raise(Lain::Journal::Closed, "journal is closed")

    expect(answer(connect_to("paste.example:443"))).to start_with("HTTP/1.1 403 ")
  end

  where(:fault) do
    [
      [NotImplementedError],
      [SystemStackError],
      [NoMemoryError],
      [SecurityError],
      [Async::Cancel],
      [Interrupt],
      [SystemExit]
    ]
  end
  with_them do
    it "goes on accepting when the journal raises that fault" do
      options[:connections] = 0
      allow(journal).to receive(:<<).and_raise(fault)

      expect([closed_unread, closed_unread, refusals]).to eq(["", "", [[nil, :busy], [nil, :unrecorded]]])
    end
  end

  where(:fault) { [[RuntimeError], [SystemExit], [Async::Cancel]] }
  with_them do
    it "answers a refusal the journal raised it for, and names it once" do
      allow(journal).to receive(:<<).and_raise(fault)
      answered = Array.new(2) { answer(connect_to("paste#{_1}.example:443")) }

      expect(answered).to all(start_with("HTTP/1.1 403 "))
      expect(server.close(call).filter_map { _1.reason if _1.klass == :unrecorded }).to match([/#{fault}/])
    end
  end

  it "names the first fault of a journal that raised several" do
    faults = [RuntimeError, ArgumentError]
    allow(journal).to receive(:<<) { raise faults.shift }
    2.times { answer(connect_to("paste#{_1}.example:443")) }

    expect(server.close(call).last.reason).to include("RuntimeError")
  end

  it "closes a client it turns away when the refusal cannot be made" do
    options[:connections] = 0
    allow_any_instance_of(described_class.const_get(:Listener)) # rubocop:disable RSpec/AnyInstance
      .to receive(:refuse).and_raise(SecurityError)

    expect(closed_unread).to eq("")
  end

  describe "a reason" do
    { "an escape" => ["\e[31m", "\\e[31m"], "a line ending" => ["\r\nX-Evil: 1", "\\r\\nX-Evil: 1"],
      "a byte that is no text" => ["\xFF", "�"], "a reversal" => ["‮", "\\u202E"] }.each do |what, (raw, shown)|
      it "is escaped for every reader when it holds #{what}" do
        options[:first_contact] = ->(*, **) { described_class::Declined.new(reason: "no #{raw}", parked: false) }

        expect(answer(connect_to("#{host}:443")).dup.force_encoding("UTF-8")).to end_with("\r\n\r\nno #{shown}")
        expect(server.close(call).map(&:reason)).to eq(["no #{shown}"])
      end
    end
  end

  it "says of its own refusal that no human was asked" do
    expect(described_class::REFUSE.call(host, call:)).to have_attributes(parked: false, reason: include(host))
  end

  describe "a call's socket" do
    it "is its user's alone whatever the umask" do
      old = File.umask(0)

      expect(File.stat(server.listen(call)).mode & 0o777).to eq(0o600)
    ensure
      File.umask(old)
    end

    it "can be connected to by nobody until it is its user's alone" do
      tried = []
      allow(File).to receive(:chmod).and_wrap_original do |chmod, mode, path|
        tried << begin
          UNIXSocket.new(path).close
        rescue SystemCallError => e
          e.class
        end
        chmod.call(mode, path)
      end
      server.listen(call)

      expect(tried).to eq([Errno::ECONNREFUSED])
    end

    it "is never made for a call outside any dispatch" do
      expect { server.listen(Lain::CallContext::NONE) }.to raise_error(Lain::Error, /proxy.*call/)
      expect(Dir.children(@dir).grep(/\A\h{16}\z/)).to eq([])
    end

    it "is not left behind when it has no thread" do
      server
      allow(Thread).to receive(:new).and_raise(ThreadError, "can't create Thread")

      expect { server.listen(call) }.to raise_error(Lain::Error, /proxy.*can't create Thread/)
      expect(Dir.children(@dir).grep(/\A\h{16}\z/)).to eq([])
    end

    it "cannot be made when its dir slot answers nothing, and names the proxy and the slot" do
      server = described_class.new(grants:, floor:, journal:, dir: -> {})

      expect { server.listen(call) }.to raise_error(Lain::Error, /proxy.*dir slot/)
    end

    it "is not made while the call's close has begun, and says the proxy is closing it" do
      release, asked = waiting_first_contact
      connect_to("#{host}:443")
      asked.pop
      Sync { |task| task.async { server.close(call) }.stop }

      expect { server.listen(call) }.to raise_error(Lain::Error, /proxy.*clos/)
      release << nil
      server.close(call)
    end

    it "is waited on, and not polled, while nobody connects" do
      asked = 0
      allow(Socket).to receive(:new).and_wrap_original do |made, *given|
        made.call(*given).tap do |socket|
          allow(socket).to receive(:accept_nonblock).and_wrap_original do |accept, **how|
            asked += 1
            accept.call(**how)
          end
        end
      end
      server.listen(call)
      sleep 0.1

      expect(asked).to eq(0)
    end

    it "is gone when its close is cancelled, and a 2nd close answers its refusals" do
      release, asked = waiting_first_contact
      path = server.listen(call)
      answer(connect_to("paste.example:443"))
      connect_to("#{host}:443")
      asked.pop
      Sync { |task| task.async { server.close(call) }.stop }

      expect(gone?(path)).to be(true)
      release << nil
      expect(refusals).to eq([["paste.example", :ungranted], [host, :ungranted]])
    end

    it "is gone when its close is cancelled while a thread holds the call's lock" do
      path = server.listen(call)
      calls = server.instance_variable_get(:@sockets).instance_variable_get(:@calls)
      lock = calls.values.first.instance_variable_get(:@lock)
      held, release = Array.new(2) { Thread::Queue.new }
      holder = Thread.new { lock.synchronize { (held << true) && release.pop } }
      held.pop
      Sync { |task| task.async { server.close(call) }.stop }

      expect(gone?(path)).to be(true)
    ensure
      release << true
      holder.join
    end

    it "sits in the directory the slot answers at listen, with a name that fits beneath it" do
      slot = nil
      server = described_class.new(grants:, floor:, journal:, dir: -> { slot })
      slot = @dir
      path = server.listen(a_call(call_id: "blake3:#{"a" * 64}"))

      expect([File.dirname(path), File.socket?(path)]).to eq([@dir, true])
      expect("/#{File.basename(path)}".bytesize).to be <= Lain::Sandbox::Unit::RuntimeDir::SOCKET
    ensure
      server.stop
    end

    it "is its own for each call, and names the call by where a CONNECT arrived" do
      other = a_call(call_id: "call-2")
      server.listen(call)
      answer(connect_to("paste.example:443", to: client(server.listen(other))))

      expect([server.close(call), server.close(other).map(&:host)]).to eq([[], ["paste.example"]])
      expect(journal.map(&:call)).to eq(["call-2"])
    end

    it "is gone once the call is closed, and another call's is not" do
      mine, other = %w[call-1 call-2].map { server.listen(a_call(call_id: _1)) }
      server.close(call)

      expect([File.exist?(mine), File.exist?(other)]).to eq([false, true])
      expect(client(other)).to be_a(UNIXSocket)
    end

    it "answers no refusal for a call it never listened for" do
      expect(server.close(call)).to eq([])
    end

    it "answers the refusals of a call once, since a call listened for again is a new one" do
      answer(connect_to("paste.example:443"))

      expect([refusals.size, refusals.size]).to eq([1, 0])
    end

    it "ends the call's open tunnels when it is closed" do
      grant
      socket, upstream = tunnel
      server.close(call)

      expect([answer(socket), answer(upstream)]).to eq(["", ""])
    end

    it "opens no connection for a call that closed while first contact was asked" do
      asked, answer = Array.new(2) { Thread::Queue.new }
      options[:first_contact] = lambda do |*, **|
        asked << Thread.current
        answer.pop
      end
      options[:grace] = 0.01
      connect_to("#{host}:443")
      serving = asked.pop
      server.close(call)
      answer << :admit
      serving.join(10)

      expect([serving.alive?, dialled]).to eq([false, []])
    end

    it "names a host whose refusal was still being decided when the call closed" do
      asked = Thread::Queue.new
      options[:first_contact] = lambda do |*, **|
        asked << true
        sleep 0.05
      end
      options[:grace] = 10
      connect_to("#{host}:443")
      asked.pop

      expect(refusals).to eq([[host, :ungranted]])
    end

    # A sandbox holds the socket by its bind, whatever becomes of its name outside.
    it "refuses whoever still holds it once it is closed, though its acceptor is kept busy" do
      accepted, go = Array.new(2) { Thread::Queue.new }
      options[:grace] = 0.01
      allow_any_instance_of(described_class.const_get(:Listener)) # rubocop:disable RSpec/AnyInstance
        .to receive(:hold).and_wrap_original do |hold, socket|
          (accepted << true) && go.pop
          hold.call(socket)
        end
      File.link(server.listen(call), File.join(@dir, "inside"))
      client
      accepted.pop
      server.close(call)

      expect { client(File.join(@dir, "inside")) }.to raise_error(Errno::ECONNREFUSED)
      go << true
    end

    it "ends a connection that was accepted as the call closed" do
      accepted, go = Array.new(2) { Thread::Queue.new }
      options[:head_seconds] = 60
      options[:grace] = 0.01
      allow_any_instance_of(described_class.const_get(:Listener)) # rubocop:disable RSpec/AnyInstance
        .to receive(:hold).and_wrap_original do |hold, socket|
          accepted << true
          go.pop
          hold.call(socket)
        end
      socket = client
      accepted.pop
      server.close(call)
      go << true

      expect(answer(socket)).to eq("")
    end

    where(:fault) { [[SecurityError], [Interrupt], [SystemExit]] }
    with_them do
      it "closes when the journal raised it in a call's thread" do
        allow(journal).to receive(:<<).and_raise(fault)
        path = server.listen(call)
        answer(connect_to("paste.example:443", to: client(path)))

        expect([refusals, gone?(path)]).to eq([[["paste.example", :ungranted], [nil, :unrecorded]], true])
      end
    end

    it "is never unlinked when it is another's" do
      allow(SecureRandom).to receive(:hex).and_return("taken")
      File.write(File.join(@dir, "taken"), "")

      expect { server.listen(call) }.to raise_error(Lain::Error, /proxy.*in use/)
      expect(File.exist?(File.join(@dir, "taken"))).to be(true)
    end

    it "keeps nothing of a connection that ended" do
      socket = connect_to("paste.example:443")
      answer(socket)
      socket.close
      listener = server.instance_variable_get(:@sockets).instance_variable_get(:@calls).values.first

      wait_until(reason: "the connection let go") { listener.instance_variable_get(:@held).empty? }
    end

    it "leaves no thread behind a call that closed" do
      grant
      before = Thread.list
      tunnel
      server.close(call)

      expect(Thread.list - before).to eq([])
    end

    it "cannot be made beneath a directory that is not there, and says so" do
      server = described_class.new(grants:, floor:, journal:, dir: -> { File.join(@dir, "gone") })

      expect { server.listen(call) }.to raise_error(Lain::Error, /proxy.*: No such file or directory\z/)
    end

    it "cannot be made at a path too long for a socket, and says so" do
      deep = FileUtils.mkdir_p(File.join(@dir, "d" * 100)).first
      server = described_class.new(grants:, floor:, journal:, dir: -> { deep })

      expect { server.listen(call) }.to raise_error(Lain::Error, /proxy.*too long/)
    end
  end

  it "closes every call's socket when it stops" do
    paths = %w[call-1 call-2].map { server.listen(a_call(call_id: _1)) }
    server.stop

    expect(paths.map { File.exist?(_1) }).to eq([false, false])
  end

  # Refuses paste.example at once, and holds every other host.
  def waiting_first_contact
    release, asked = Array.new(2) { Thread::Queue.new }
    options[:grace] = 10
    options[:first_contact] = lambda do |name, **|
      (asked << true) && release.pop unless name == "paste.example"
    end
    [release, asked]
  end

  it "closes every call's socket when its stop is cancelled in the first join, and a 2nd stop ends the rest" do
    release, asked = waiting_first_contact
    calls = Array.new(3) { a_call(call_id: "call-#{_1}") }
    paths = calls.map { server.listen(_1) }
    connect_to("#{host}:443", to: client(paths.first))
    asked.pop
    Sync { |task| task.async { server.stop }.stop }

    expect(paths.map { gone?(_1) }).to eq([true, true, true])
    release << nil
    server.stop
    expect(calls.map { server.listen(_1) } & paths).to eq([])
  end

  it "shares 1 deadline among the calls it stops" do
    release, asked = waiting_first_contact
    options[:grace] = 0.05
    3.times { connect_to("#{host}:443", to: client(server.listen(a_call(call_id: "call-#{_1}")))) && asked.pop }
    waits = []
    allow_any_instance_of(Thread).to receive(:join).and_wrap_original do |join, *given| # rubocop:disable RSpec/AnyInstance
      waits << given.first
      join.call(*given)
    end
    server.stop
    3.times { release << nil }

    expect([waits.size, waits.drop(2)]).to eq([6, [0] * 4])
  end

  def within?(thread, method) = thread.backtrace.to_a.join.include?(method)

  # Answered once first, so the acceptor is waiting when the call closes.
  def served_and_closed(id)
    this = a_call(call_id: id)
    socket = connect_to("paste.example:443", to: client(server.listen(this)))
    answer(socket)
    socket.close
    wait_until(reason: "the acceptor alone") { Thread.list.none? { within?(_1, "Connection#serve") } }
    server.close(this)
  end

  it "leaves no thread and no descriptor behind the calls it closed" do
    grant
    left = left_behind do
      6.times do |number|
        this = a_call(call_id: "call-#{number}")
        socket = connect_to("#{host}:443", to: client(server.listen(this)))
        head(socket)
        upstream = upstream_side
        server.close(this)
        [socket, upstream].each(&:close)
      end
    end

    expect(left).to eq([[], []])
  end

  it "leaves no thread and no descriptor where a listener's shutdown is refused, and does not wait out the grace" do
    options[:grace] = 10
    allow(Socket).to receive(:new).and_wrap_original do |made, *given|
      made.call(*given).tap { |socket| allow(socket).to receive(:shutdown).and_raise(Errno::ENOTCONN) }
    end
    left = left_behind { 6.times { |number| served_and_closed("call-#{number}") } }

    expect(left).to eq([[], []])
  end

  it "never pauses its acceptor for a socket it shut" do
    paused = []
    allow_any_instance_of(described_class.const_get(:Listener)) # rubocop:disable RSpec/AnyInstance
      .to receive(:sleep) { |_, seconds| paused << seconds }
    20.times { |number| served_and_closed("call-#{number}") }

    expect(paused).to eq([])
  end

  it "leaves no thread and no descriptor where a listener cannot be bound, set or listened on, or has no thread" do
    server
    left = left_behind do
      { File => :chmod, Thread => :new, Addrinfo => :unix }.each do |owner, name|
        allow(owner).to receive(name).and_raise(owner == Thread ? ThreadError : Errno::EACCES)
        expect { server.listen(call) }.to raise_error(Lain::Error)
        allow(owner).to receive(name).and_call_original
      end
      allow(Socket).to receive(:new).and_raise(Errno::EMFILE)
      expect { server.listen(call) }.to raise_error(Lain::Error)
      allow(Socket).to receive(:new).and_call_original
    end

    expect(left).to eq([[], []])
  end

  it "leaves no descriptor and no thread of a call that spent its socket where a shutdown is refused" do
    options[:refusals] = 1
    allow(Socket).to receive(:new).and_wrap_original do |made, *given|
      made.call(*given).tap { |socket| allow(socket).to receive(:shutdown).and_raise(Errno::ENOTCONN) }
    end
    server
    left = left_behind do
      threads = Thread.list
      before = descriptors
      socket = connect_to("paste.example:443")
      answer(socket)
      socket.close
      wait_until(reason: "the threads and descriptors gone") { new_since(threads, before) == [[], []] }
    end

    expect(left).to eq([[], []])
  end

  it "keeps a tunnel's place until both its threads have ended" do
    grant
    held, go = Array.new(2) { Thread::Queue.new }
    allow_any_instance_of(described_class.const_get(:Tunnel)) # rubocop:disable RSpec/AnyInstance
      .to receive(:received).and_wrap_original do |received, from, buffer|
        next_bytes = received.call(from, buffer)
        (held << true) && go.pop if from.is_a?(TCPSocket)
        next_bytes
      end
    options.merge!(connections: 1, half_closed: 0)
    socket, upstream = tunnel
    upstream.close
    held.pop
    socket.close

    wait_until(reason: "the connection waiting for its other thread") do
      Thread.list.any? { within?(_1, "Tunnel#run") && within?(_1, "Thread#join") }
    end
    go << true
    wait_until(reason: "the place given back") { place? }
  end

  it "holds no thread of a tunnel once its connection has ended" do
    grant
    left = left_behind do
      options[:grace] = 10
      socket, upstream = tunnel
      passing = Thread.list
      server.close(call)
      [socket, upstream].each(&:close)
      expect(passing.size).to be >= 4
    end

    expect(left).to eq([[], []])
  end

  it "bounds a call by default" do
    expect(described_class::Bounds.new)
      .to have_attributes(head_seconds: 10, connections: 64, refusals: 1000, accepts: 10_000, dial_seconds: 10,
                          half_closed: 30, grace: 1)
  end

  it "forgets every call it stopped" do
    old = server.listen(call)
    server.stop

    expect(client(server.listen(call))).to be_a(UNIXSocket)
    expect(server.listen(call)).not_to eq(old)
  end

  it "runs beside a reactor, and answers a listen and a close made in 1" do
    answered = Sync do
      socket = connect_to("paste.example:443")
      [answer(socket)[0, 12], refusals]
    end

    expect(answered).to eq(["HTTP/1.1 403", [["paste.example", :ungranted]]])
  end

  describe "the admission a fetch asks too" do
    let(:contact) { ->(_host, call:) { call && :admit } }
    let(:admission) { described_class::Admission.new(grants:, floor:, first_contact: contact) }
    let(:request) { Lain::Sandbox::Proxy::ConnectLine::Connect.new(host:, port: 443) }

    it "answers the addresses the floor checked for a granted host, with no dial" do
      grant

      expect(admission.admit(request, call)).to have_attributes(addresses: [public_address], granted: true)
      expect(dialled).to be_empty
    end

    it "answers the addresses of a host first contact lets in, as not granted" do
      expect(admission.admit(request, call)).to have_attributes(addresses: [public_address], granted: false)
    end

    describe "an IP literal" do
      let(:asked) { [] }
      let(:contact) { ->(host, call:) { call && (asked << host) && :admit } }
      let(:literal) { Lain::Sandbox::Proxy::ConnectLine::Connect.new(host: "192.168.1.1", port: 443) }

      it "is refused by its class before first contact or a grant is read, when the floor refuses it" do
        allow(grants).to receive(:granted?).and_raise("grants read")

        expect { admission.admit(literal, call) }.to raise_error(described_class::Turned) { |error|
          expect(error.refusal).to have_attributes(host: "192.168.1.1", klass: :private)
        }
        expect([asked, resolved]).to eq([[], []])
      end

      it "still reaches first contact when it is public, and is then let in only by a grant" do
        public_literal = Lain::Sandbox::Proxy::ConnectLine::Connect.new(host: "93.184.216.34", port: 443)

        expect { admission.admit(public_literal, call) }.to raise_error(described_class::Turned) { |error|
          expect(error.refusal).to have_attributes(klass: :literal)
        }
        expect(asked).to eq(["93.184.216.34"])
      end

      it "passes when a person granted it" do
        grant("93.184.216.34")
        public_literal = Lain::Sandbox::Proxy::ConnectLine::Connect.new(host: "93.184.216.34", port: 443)

        expect(admission.admit(public_literal, call)).to have_attributes(addresses: ["93.184.216.34"], granted: true)
        expect([asked, resolved]).to eq([[], []])
      end

      it "is refused first in a numeric spelling too" do
        answers["127.1"] = ["127.0.0.1"]
        allow(grants).to receive(:granted?).and_raise("grants read")
        short = Lain::Sandbox::Proxy::ConnectLine::Connect.new(host: "127.1", port: 443)

        expect { admission.admit(short, call) }.to raise_error(described_class::Turned) { |error|
          expect(error.refusal).to have_attributes(host: "127.1", klass: :loopback)
        }
        expect(asked).to be_empty
      end

      it "is checked by the floor once" do
        answers["16909060"] = [public_address]
        grant("16909060")
        spelled = Lain::Sandbox::Proxy::ConnectLine::Connect.new(host: "16909060", port: 443)

        admission.admit(spelled, call)

        expect(resolved).to eq(["16909060"])
      end

      where(:name) { [["1.example"], ["0x7f.example"]] }
      with_them do
        it "leaves that name to grant and first contact before it is resolved" do
          answers[name] = [public_address]
          named_request = Lain::Sandbox::Proxy::ConnectLine::Connect.new(host: name, port: 443)

          admission.admit(named_request, call)

          expect(asked).to eq([name])
        end
      end
    end

    it "raises the refusal, with its class and sentence, for a host first contact turns away" do
      turned = Lain::Sandbox::Proxy::Server::Declined.new(reason: "no human here", parked: false)
      refusing = described_class::Admission.new(grants:, floor:, first_contact: ->(*, **) { turned })

      expect { refusing.admit(request, call) }
        .to raise_error(described_class::Turned, "no human here") { |error|
          expect(error.refusal).to have_attributes(host:, klass: :ungranted)
        }
    end
  end
end
