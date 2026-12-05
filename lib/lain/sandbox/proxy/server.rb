# frozen_string_literal: true

require "io/wait"
require "securerandom"
require "socket"

module Lain
  module Sandbox
    module Proxy
      # A CONNECT proxy with 1 Unix socket for each call, so a connection names its call by where it arrived. It reads
      # no TLS: it checks the host against the grants and then the floor, and passes bytes to the address checked.
      #
      # Each connection has threads of its own. No thread is killed, since that could cut short a journal line: a call
      # that closes shuts its sockets down, and a thread that outlasts that, waiting on first contact or a resolver,
      # finds the call closed and opens nothing.
      #
      # A grant is read on every request and again before every dial, so a revoke bites at the next of them. A tunnel
      # that is open outlives it: nothing is read of a tunnel's bytes, and the call that opened it ends it.
      class Server
        # What a tool result names. host is nil for a request that named none that could be read.
        Refusal = Data.define(:host, :klass, :reason)

        # A first contact's no. parked says whether a human was asked, and klass how the refusal is journaled.
        Declined = Data.define(:reason, :parked, :klass) do
          def initialize(reason:, parked:, klass: :ungranted) = super
        end

        # The first contact of a server given none: no host is ever let in by it.
        REFUSE = lambda do |host, **|
          Declined.new(reason: "#{host} is not granted to this project's sandbox", parked: false)
        end

        # Only ever given an address the floor checked, so nothing is resolved here.
        DIAL = ->(address, port, timeout:) { Addrinfo.tcp(address, port).connect(timeout:) }

        UNBOUND = "the sandbox's proxy cannot listen at %<path>s: %<reason>s"
        UNPLACED = "the sandbox's proxy has no directory for its sockets: its dir slot raised or answered " \
                   "none (%<error>s)"
        CLOSING = "the sandbox's proxy is closing this call, and gives it no other socket until it has"
        NO_CALL = "the sandbox's proxy gives a socket to 1 call, and this is in none"
        # How often the lock is asked for between other threads' turns before each ask waits LOCK_PAUSE.
        PASSES = 3
        LOCK_PAUSE = 0.001
        private_constant :PASSES, :LOCK_PAUSE, :DIAL, :UNBOUND, :UNPLACED, :NO_CALL, :CLOSING

        # @!attribute [r] head_seconds
        #   @return [Numeric] what a client has to send its whole head
        # @!attribute [r] connections
        #   @return [Integer] the most 1 call may hold open
        # @!attribute [r] refusals
        #   @return [Integer] the most 1 call is answered, after which its socket is closed
        # @!attribute [r] accepts
        #   @return [Integer] the most connections 1 call may make, those that say nothing among them, after which its
        #     socket is closed
        # @!attribute [r] dial_seconds
        #   @return [Numeric] what all the dials of 1 request have
        # @!attribute [r] half_closed
        #   @return [Numeric] how long a tunnel with 1 side ended may go without a byte either way, after which
        #     it is cut whole
        # @!attribute [r] grace
        #   @return [Numeric] how long a close waits for a call's threads, and a stop for every call's together
        Bounds = Data.define(:head_seconds, :connections, :refusals, :accepts, :dial_seconds, :half_closed, :grace) do
          def initialize(head_seconds: 10, connections: 64, refusals: 1000, accepts: 10_000, dial_seconds: 10,
                         half_closed: 30, grace: 1)
            super
          end
        end

        # @param grants [Grants]
        # @param floor [Floor]
        # @param journal [#<<]
        # @param dir [#call] answers the directory the sockets sit in, read at each {#listen}
        # @param first_contact [#call] `(host, call:)`, asked of a host with no grant; `:admit` alone lets it in, and
        #   any other answer refuses, with its reason where it has one
        # @param connect [#call] `(address, port, timeout:)` -> an open socket
        # @param bounds [Hash] the members of {Bounds} that differ from its own
        def initialize(grants:, floor:, journal:, dir:, first_contact: REFUSE, connect: DIAL, **bounds)
          @journal = journal
          @dir = dir
          @bounds = Bounds.new(**bounds)
          @admission = Admission.new(grants:, floor:, first_contact:, connect:, seconds: @bounds.dial_seconds)
          @calls = {}
          @lock = Mutex.new
          @opening = Mutex.new
          @naming = Mutex.new
          @names = {}
        end

        # Where the call's socket is, or will be: the same path until the call is closed, and nothing made. The name
        # is chosen once and kept, since it is not to be guessed and a question must not open a socket.
        #
        # @param call [CallContext]
        # @return [String]
        # @raise [Error] when the call is none, or the dir slot answers no directory
        def path(call)
          raise Error, NO_CALL if call.none?

          dir = placed
          @naming.synchronize { File.join(dir, @names[call.call_id] ||= SecureRandom.hex(8)) }
        end

        # A call that has spent its socket, by its refusals or its connections, is answered the same path, which
        # nothing listens at any more.
        #
        # @param call [CallContext]
        # @return [String] the path of the call's socket, the same one until the call is closed
        # @raise [Error] when it cannot be made, the call is none, or a close of it has begun and not ended
        def listen(call)
          raise Error, NO_CALL if call.none?

          @opening.synchronize do
            listener = calls { _1[call.call_id] } || opened(call).tap { |made| calls { _1[call.call_id] = made } }
            raise Error, CLOSING if listener.closed?

            listener.path
          end
        end

        # Removes the call's socket and ends its tunnels. The call is forgotten last, so a close that was cancelled
        # can be asked for again.
        #
        # @param call [CallContext]
        # @return [Array<Refusal>] one for each host and class refused, in the order first met
        def close(call)
          listeners = [calls { _1[call.call_id] }].compact
          shut(listeners)
          listeners.flat_map { settled(_1, ending) }.tap { @naming.synchronize { @names.delete(call.call_id) } }
        end

        # Closes every call's socket and then waits for what they began. A later {#listen} opens a new socket.
        #
        # @return [void]
        def stop
          listeners = calls(&:values)
          shut(listeners)
          ends = ending
          listeners.each { settled(_1, ends) }
          @naming.synchronize { @names.clear }
          nil
        end

        private

        # Nothing done under the lock waits, and a wait for it is no point a cancel can land at: a close that was
        # cancelled there would have shut nothing. A holder the first passes do not outlast is waited on in short
        # sleeps, in a blocking fiber, since a scheduler's sleep is a cancel point too.
        def calls
          tries = 0
          until @lock.try_lock
            (tries += 1) > PASSES ? Fiber.blocking { sleep(LOCK_PAUSE) } : Thread.pass
          end
          begin
            yield @calls
          ensure
            @lock.unlock
          end
        end

        # Takes no lock and waits for nothing, so no cancel lands between 1 call and the next.
        def shut(listeners)
          listeners.first&.shut
        ensure
          shut(listeners.drop(1)) unless listeners.empty?
        end

        def settled(listener, ends)
          listener.settle(ends).tap { calls { |held| held.delete_if { |_, one| one.equal?(listener) } } }
        end

        def ending = RunClock::MONOTONIC.call + @bounds.grace

        # File.join refuses the nil of a slot that answers nothing, which is then named.
        def placed
          File.join(@dir.call)
        rescue StandardError => e
          raise Error, format(UNPLACED, error: "#{e.class}: #{e.message}")
        end

        def opened(call)
          path = path(call)
          Listener.new(call:, path:, admission: @admission, journal: @journal, bounds: @bounds).tap(&:start)
        rescue SystemCallError => e
          raise Error, format(UNBOUND, path:, reason: Error.reason_of(e))
        rescue ArgumentError, ThreadError => e
          raise Error, format(UNBOUND, path:, reason: e.message)
        end

        # A request that ends here, with the status it is answered.
        class Turned < Error
          attr_reader :status, :refusal

          def initialize(status, host, klass, reason)
            reason = Utf8.escaped(reason)
            super(reason)
            @status = status
            @refusal = Refusal.new(host:, klass:, reason: -reason)
          end
        end

        # The client left before its request was whole, or the call closed under it.
        class Gone < Error; end

        # Whether a host is reached, and how. The grant is known before anything is resolved, so no name a call made
        # up leaves the box as a lookup. A fetch asks it too, through {#admit}, and dials for itself.
        class Admission
          FLOORED = "%<host>s is refused: its address is %<klass>s, and the sandbox reaches public addresses only"
          UNRESOLVED = "%<host>s does not resolve"
          LITERAL = "%<host>s is an IP address, which only a grant for it lets in"
          # No grant names an IPv6 literal, so none is put to first contact either.
          V6_LITERAL = "%<host>s is an IPv6 address, which is never let in"
          UNGRANTED = "%<host>s is not granted"
          UNREACHABLE = "%<host>s cannot be reached at any address it resolves to"

          # The most of a name's addresses that are dialled.
          MOST = 8

          # What a host is let in as: the addresses the floor passed, in the resolver's order, and whether a grant
          # (rather than a first contact) let it in, which the dial reads again before each address.
          Admitted = Data.define(:addresses, :granted)

          # @param grants [Grants]
          # @param floor [Floor]
          # @param first_contact [#call] `(host, call:)`
          # @param connect [#call] `(address, port, timeout:)`; a caller that only {#admit}s never dials
          # @param seconds [Numeric] what all the dials of 1 request have
          def initialize(grants:, floor:, first_contact:, connect: DIAL, seconds: 10)
            @grants = grants
            @floor = floor
            @first_contact = first_contact
            @connect = connect
            @seconds = seconds
          end

          # @param request [ConnectLine::Connect]
          # @param call [CallContext]
          # @yield before each dial; may raise
          # @return [IO] the open upstream
          # @raise [Turned]
          def upstream(request, call)
            host = request.host
            admitted = admit(request, call)
            dial(host, request.port, admitted.addresses) do
              yield
              raise ungranted(host) unless held?(admitted, request, call)
            end
          end

          # Whether a host let in by a grant still has it, which a revoke between 2 addresses ends.
          #
          # @param admitted [Admitted]
          # @param request [ConnectLine::Connect]
          # @param call [CallContext]
          # @return [Boolean]
          # @raise [Turned] when the grants cannot be read
          def held?(admitted, request, call) = !admitted.granted || granted?(request, call)

          # Grant, then first contact, then the floor, with nothing dialled.
          #
          # @param request [ConnectLine::Connect]
          # @param call [CallContext]
          # @return [Admitted]
          # @raise [Turned]
          def admit(request, call)
            host = request.host
            raise Turned.new(403, host, :literal, format(V6_LITERAL, host:)) if host.include?(":")

            granted = granted?(request, call)
            met(host, call) unless granted
            Admitted.new(addresses: addresses(host, granted), granted:)
          end

          private

          def granted?(request, call)
            subjects(request).any? { @grants.granted?(:host, _1, requester: call.origin.requester) }
          rescue Grants::Unreadable => e
            raise Turned.new(403, request.host, :grants_unreadable, "#{request.host} is refused: #{e.message}")
          end

          def subjects(request) = [request.host, "#{request.host}:#{request.port}"]

          def met(host, call)
            answer = @first_contact.call(host, call:)
            return if answer == :admit

            raise answer.respond_to?(:reason) ? ungranted(host, answer.reason, klass_of(answer)) : ungranted(host)
          end

          def klass_of(answer) = answer.respond_to?(:klass) ? answer.klass : :ungranted

          def ungranted(host, reason = format(UNGRANTED, host:), klass = :ungranted)
            Turned.new(403, host, klass, reason)
          end

          def addresses(host, granted)
            case @floor.check(host)
            in Floor::Public(addresses:) then addresses
            in Floor::Human(address:) if granted then [address]
            in Floor::Human then raise Turned.new(403, host, :literal, format(LITERAL, host:))
            in Floor::Refused(klass: :unresolved) then raise Turned.new(403, host, :unresolved,
                                                                        format(UNRESOLVED, host:))
            in Floor::Refused(klass:) then raise Turned.new(403, host, klass, format(FLOORED, host:, klass:))
            end
          end

          # Each has the time left over the addresses left, so a silent one leaves time for those behind it.
          def dial(host, port, addresses)
            ends = now + @seconds
            tried = addresses.first(MOST)
            tried.each_with_index.lazy.filter_map do |address, index|
              yield
              left = ends - now
              reached(address, port, left / (tried.size - index)) if left.positive?
            end.first || raise(Turned.new(502, host, :unreachable, format(UNREACHABLE, host:)))
          end

          def now = RunClock::MONOTONIC.call

          def reached(address, port, timeout)
            @connect.call(address, port, timeout:)
          rescue SystemCallError, IO::TimeoutError
            nil
          end
        end

        # 1 call's socket, its connections, and what they were refused.
        class Listener
          BUSY = "the call holds as many connections as the proxy gives 1 call"
          UNRECORDED = "a refusal of this call could not be journaled (%<error>s)"
          TOO_MANY = "the call was refused or connected so often that the proxy answers it no more"
          # A descriptor table that is full empties as connections end.
          PAUSE = 0.05

          # @return [String]
          attr_reader :path

          # Bound, and its mode set, before it listens, so nobody can connect to one that others may.
          #
          # @raise [SystemCallError, ArgumentError] when there can be no socket at the path
          def initialize(call:, path:, admission:, journal:, bounds:)
            @call = call
            @path = path
            @admission = admission
            @journal = journal
            @bounds = bounds
            @lock = Mutex.new
            @held = [].freeze
            @threads = [].freeze
            @refused = [].freeze
            @accepted = 0
            @closed = @spent = false
          end

          # @return [void]
          # @raise [SystemCallError, ArgumentError, ThreadError] with nothing left behind
          def start
            @wakes, @bell = IO.pipe
            @socket = Socket.new(:UNIX, :STREAM)
            @socket.bind(Addrinfo.unix(path))
            File.chmod(0o600, path)
            @socket.listen(Socket::SOMAXCONN)
            @acceptor = quiet { CallContext.within(@call) { accepting } }
          ensure
            abandon unless @acceptor
          end

          # @return [Boolean] whether a close of the call has begun
          def closed? = @closed

          # Ends everything the call could be reached by. Nothing here blocks or takes a lock: the lists it reads are
          # replaced and never changed, and what is held after they are read finds the call closed. The acceptor closes
          # the socket, since a close a cancel cuts short can leave it waiting for good.
          #
          # @return [void]
          def shut
            @closed = true
            deafen
          ensure
            begin
              unlink
            ensure
              sever(*@held)
            end
          end

          # Waits, until the deadline, for the threads of a call that was shut. The acceptor is first, since it may be
          # about to add one.
          #
          # @param ends [Float]
          # @return [Array<Refusal>]
          def settle(ends)
            @acceptor.join(left(ends))
            @threads.each { _1.join(left(ends)) }
            [*@refused.uniq { [_1.host, _1.klass] }, *@unrecorded]
          end

          # @param socket [IO] ended at once when the call is closed
          # @return [void]
          def hold(socket)
            @lock.synchronize { @held = [*@held, socket].freeze }
            sever(socket) if @closed
          end

          # Listed before it is journaled or answered, so a client that heard a refusal is one whose call names it.
          #
          # @param refusal [Refusal]
          # @return [void]
          def refuse(refusal)
            count = @lock.synchronize { (@refused = [*@refused, refusal].freeze).size }
            record(refusal)
            exhausted if count == @bounds.refusals
          end

          # @param sockets [Array<IO>]
          # @return [void]
          def end_of(*sockets)
            @lock.synchronize { @held = (@held - sockets).freeze }
            sockets.each(&:close)
          end

          # @param sockets [Array<IO>]
          # @return [void]
          def sever(*sockets)
            sockets.each do |socket|
              socket.shutdown(Socket::SHUT_RDWR)
            rescue IOError, SystemCallError
              nil
            end
          end

          # @return [Thread] that says nothing of a failure, on stderr or to a join
          def quiet
            Thread.new do
              yield
            rescue Exception # rubocop:disable Lint/RescueException -- a join raises what ended its thread
              nil
            end
          end

          private

          # The path is another's where there was no socket of ours to bind at it.
          def abandon
            unlink if @socket&.local_address&.unix_path == path
          ensure
            put_down
          end

          def put_down = [@socket, @wakes, @bell].compact.each(&:close)

          # The shutdown refuses whoever connects. Where a listener's is refused, as on macOS, the bell still ends it.
          def deafen
            sever(@socket)
            @bell.write_nonblock(".")
          rescue IOError, SystemCallError
            nil
          end

          def exhausted
            return unless @lock.synchronize { !@spent && (@spent = true) }

            deafen
            refuse(Refusal.new(host: nil, klass: :too_many, reason: TOO_MANY))
          end

          def accepting
            accept until over?
          rescue SystemCallError
            sleep PAUSE
            retry
          ensure
            put_down
          end

          def accept
            IO.select([@socket, @wakes])
            accepted = @socket.accept_nonblock(exception: false)
            attend(accepted.first) unless accepted == :wait_readable
          end

          def over? = @closed || @spent

          def attend(client)
            admit(client)
          ensure
            exhausted if (@accepted += 1) >= @bounds.accepts
          end

          def admit(client)
            return turn_away(client) unless room?

            hold(client)
            thread = quiet { Connection.new(self, @call, client, @admission, @bounds).serve }
            @lock.synchronize { @threads = [*@threads.select(&:alive?), thread].freeze }
          rescue ThreadError
            turn_away(client)
          end

          def turn_away(client)
            refuse(Refusal.new(host: nil, klass: :busy, reason: BUSY))
          ensure
            end_of(client)
          end

          def room? = @threads.count(&:alive?) < @bounds.connections

          def unlink
            File.unlink(path)
          rescue SystemCallError
            nil
          end

          def left(ends) = [ends - RunClock::MONOTONIC.call, 0].max

          # A refusal stands whether or not it can be written down: a chat that is closing may have closed its journal.
          # These threads are no task's, so nothing caught here is a cancel of one.
          def record(refusal)
            @journal << Telemetry::ProxyRefused.new(host: refusal.host, klass: refusal.klass, call: @call.call_id)
          rescue Exception => e # rubocop:disable Lint/RescueException -- named once in the call's refusals instead
            @unrecorded ||= Refusal.new(host: nil, klass: :unrecorded, reason: format(UNRECORDED, error: e.class))
          end
        end

        # 1 client: its head, read under 1 deadline and 1 bound, and then a refusal or a tunnel.
        class Connection
          LINE = 8192
          LIMIT = 16_384
          CHUNK = 4096
          ENDING = "\r\n\r\n"
          EOL = "\r\n"
          HEADER = /\A[!#$%&'*+.^_`|~0-9A-Za-z-]+:[^\r\n\0]*\z/
          MALFORMED = "the request is not a CONNECT to 1 host and port that the proxy can read"
          SLOW = "the request did not arrive whole in time"
          PLAIN = "plain http is not proxied; use https"
          FAILED = "the proxy could not decide the request (%<error>s)"
          REASONS = { 400 => "Bad Request", 403 => "Forbidden", 408 => "Request Timeout",
                      502 => "Bad Gateway" }.freeze
          # Closing on unread bytes resets the connection, which can lose the client its answer.
          DRAIN_SECONDS = 1
          DRAIN = 1 << 20

          def initialize(listener, call, client, admission, bounds)
            @listener = listener
            @call = call
            @client = client
            @admission = admission
            @bounds = bounds
          end

          # @return [void]
          def serve
            request = decided { read }
            upstream = decided(request.host) { @admission.upstream(request, @call) { dialable } }
            begin
              @listener.hold(upstream)
              Tunnel.new(@listener, request.host, @client, upstream, @bounds.half_closed).run
            ensure
              @listener.end_of(upstream)
            end
          rescue Turned => e
            turn(e)
          rescue Gone, IOError, SystemCallError
            nil
          ensure
            @listener.end_of(@client)
          end

          private

          # What the client did to its own socket is {Gone} by now, so whatever else is raised refuses.
          def decided(host = nil)
            yield
          rescue Turned, Gone
            raise
          rescue Exception => e # rubocop:disable Lint/RescueException -- whatever a collaborator raises refuses
            raise Turned.new(403, host, :failed, format(FAILED, error: e.class))
          end

          # Writes nothing to a client that is there. One that left, or whose call closed, is a broken pipe.
          def dialable
            @client.sendmsg("")
          rescue SystemCallError
            raise Gone, "the client left"
          end

          # @return [ConnectLine::Connect]
          def read
            head, early = read_head.partition(ENDING).values_at(0, 2)
            line, *headers = head.split(EOL, -1)
            malformed unless headers.all? { HEADER.match?(_1) }

            request = ConnectLine.parse(line.to_s)
            request && early.empty? ? request : malformed
          end

          def malformed = raise(Turned.new(400, nil, :malformed, MALFORMED))

          def read_head
            ends = now + @bounds.head_seconds
            head = "".b
            until head.include?(ENDING)
              malformed if head.bytesize > LIMIT || unended?(head)
              head << chunk(@client, ends)
              refuse_plain(head, ends) if ConnectLine.plain(head)
            end
            head.index(ENDING) > LIMIT ? malformed : head
          end

          # Read on only for the host, and not past what names it. A host that may go on is none that can be read.
          def refuse_plain(head, ends)
            begin
              head << chunk(@client, ends) while ConnectLine.unended?(head) && head.bytesize <= LINE
            rescue Turned, Gone
              nil
            end
            host = ConnectLine.plain(head).host unless ConnectLine.unended?(head)
            raise Turned.new(403, host, :plain_http, PLAIN)
          end

          # Whether the first line has run past its bound, whole or not.
          def unended?(head)
            head.bytesize > LINE && !head.byteslice(0, LINE + EOL.bytesize).include?(EOL)
          end

          def chunk(socket, ends)
            case (bytes = socket.read_nonblock(CHUNK, exception: false))
            when String then bytes
            when nil then raise Gone, "the client left"
            else
              slow unless socket.wait_readable([ends - now, 0].max)
              chunk(socket, ends)
            end
          rescue IOError, SystemCallError
            raise Gone, "the client left"
          end

          def slow = raise(Turned.new(408, nil, :timed_out, SLOW))

          def now = RunClock::MONOTONIC.call

          def turn(turned)
            @listener.refuse(turned.refusal)
            answer(turned)
            drain
          rescue IOError, SystemCallError
            nil
          end

          def answer(turned)
            body = turned.message
            @client.write("HTTP/1.1 #{turned.status} #{REASONS.fetch(turned.status)}\r\n" \
                          "Content-Type: text/plain; charset=utf-8\r\nContent-Length: #{body.bytesize}\r\n" \
                          "Connection: close\r\n\r\n#{body}")
            @client.close_write
          end

          def drain
            ends = now + DRAIN_SECONDS
            read = 0
            read += chunk(@client, ends).bytesize while read < DRAIN
          rescue Gone, Turned
            nil
          end
        end

        # The bytes of 1 admitted connection, each way on a thread of its own. Once 1 way has ended the other goes on
        # while bytes move in either, and then the tunnel is cut whole.
        class Tunnel
          CHUNK = 65_536
          ESTABLISHED = "HTTP/1.1 200 Connection established\r\n\r\n"

          def initialize(listener, host, client, upstream, idle)
            @listener = listener
            @host = host
            @client = client
            @upstream = upstream
            @idle = idle
            @answered, @sent, @received = Array.new(3) { Thread::Queue.new }
          end

          # The thread is made before the client is answered, and waits, since an upstream may speak first.
          #
          # @return [void]
          # @raise [Turned] when there is no thread for the way back, with nothing written
          def run
            back = returning
            begin
              @client.write(ESTABLISHED)
              @answered << true
              carry(@client, @upstream, @sent, @received)
            ensure
              @answered << false
              back.join
            end
          end

          private

          def returning
            @listener.quiet { carry(@upstream, @client, @received, @sent) if @answered.pop }
          rescue ThreadError
            raise Turned.new(403, @host, :busy, Listener::BUSY)
          end

          def carry(from, to, mine, other)
            pass(from, to)
          ensure
            @moved = now
            mine << true
            outlast(other)
          end

          # The other way goes on when this one ends, and neither does when this one fails.
          def pass(from, to)
            buffer = String.new(capacity: CHUNK)
            while (bytes = received(from, buffer))
              send_on(bytes, to)
            end
            to.close_write
            whole = true
          rescue IOError, SystemCallError
            nil
          ensure
            @listener.sever(from, to) unless whole
          end

          def received(from, buffer)
            from.readpartial(CHUNK, buffer)
          rescue EOFError
            nil
          end

          # A part at a time, since what a slow reader takes is movement too.
          def send_on(bytes, to)
            until bytes.empty?
              written = to.write_nonblock(bytes, exception: false)
              if written == :wait_writable
                to.wait_writable
              else
                @moved = now
                bytes = bytes.byteslice(written..)
              end
            end
          end

          def outlast(other)
            while (left = @moved + @idle - now).positive?
              return if other.pop(timeout: left)
            end
            @listener.sever(@client, @upstream)
          end

          def now = RunClock::MONOTONIC.call
        end

        private_constant :Gone, :Listener, :Connection, :Tunnel
      end
    end
  end
end
