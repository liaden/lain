# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "shellwords"
require "socket"

module Lain
  module Sandbox
    class GhShim
      # Answers the stub's requests, 1 Unix socket for each call, so a request names its call by where it arrived.
      # A request is the directory, the number of words and the words, each ended by a NUL; the answer is a line
      # of `status stdout-bytes stderr-bytes`, then the 2 streams.
      #
      # Closing a call shuts its connections and ends the gh it started, so the threads waiting on that gh return.
      # Should a thread outlast that, it finds its socket gone and writes nothing.
      class Server
        MOST_WORDS = 256
        MOST_HEAD = 64 * 1024
        MOST_OUTPUT = 4 * 1024 * 1024
        MOST_CONNECTIONS = 4
        HEAD_SECONDS = 10
        GRACE = 1

        NO_CALL = "the gh shim gives a socket to 1 call, and this is in none"
        UNPLACED = "the gh shim has no directory for its sockets: its dir slot raised or answered none (%<error>s)"
        UNBOUND = "the gh shim cannot listen at %<path>s: %<reason>s"
        REFUSED = "REFUSED by the sandbox, not a transient error: %<why>s. Retrying will be refused again."
        CUT = "[gh printed more than %<most>d bytes; its output was truncated by the sandbox]"
        ACCOUNT = "the logged-in gh account"
        HOST = "github.com"
        CALL_SECONDS = Tools::Bash::DEFAULT_TIMEOUT
        OUT_OF_TIME = "the call has no time left for gh"
        CONFIG_DIR = "gh-config"
        HOME_DIR = "gh-home"
        # What gh is told so it never stops to ask or paints for a terminal.
        QUIET = { "NO_COLOR" => "1", "GH_PROMPT_DISABLED" => "1", "GH_NO_UPDATE_NOTIFIER" => "1" }.freeze
        # What of lain's own environment gh keeps. The account's token is not here: the runner adds it.
        KEPT = %w[LANG LC_ALL GH_TOKEN].freeze
        BLANK_DIR = "gh-cwd"
        NO_GIT = { "GIT_DIR" => "/nonexistent", "GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => "/dev/null",
                   "GIT_TERMINAL_PROMPT" => "0" }.freeze
        # Statuses gh's own failures cannot be told from: 124 is timeout's, 127 a command not found.
        TIMED_OUT = 124
        MISSING = 127

        Outcome = Data.define(:status, :out, :err)

        # A request that is not whole, too long, or never finished: closed with no answer.
        class Malformed < Error; end

        # @param runner [Forge::Gh::Runner]
        # @param grants [Grants]
        # @param policy [#call] `(question, call:)`, answering at once
        # @param dir [#call] answers the directory the sockets sit in, read at each {#listen}
        # @param root [String] the checkout
        # @param account [String, nil]
        # @param host [String] the one host gh is pinned to
        # @param call_seconds [Numeric] what a call has in all, of which each gh is given what is left
        # @param head_seconds [Numeric] what a client has to send its whole request
        # @param repo [#argv] puts the repository, read by lain, in the words
        def initialize(runner:, grants:, policy:, dir:, root:, account: nil, host: HOST, call_seconds: CALL_SECONDS,
                       head_seconds: HEAD_SECONDS, repo: Repo.new(root:, host:))
          @runner = runner
          @grants = grants
          @policy = policy
          @dir = dir
          @account = account || ACCOUNT
          @host = host
          @call_seconds = call_seconds
          @head_seconds = head_seconds
          @repo = repo
          @lock = Mutex.new
          @listeners = {}
          @names = {}
        end

        # The same path for the call until it is closed; nothing is made.
        #
        # @param call [CallContext]
        # @return [String]
        # @raise [Error] when the call is none, or the dir slot answers no directory
        def path(call)
          raise Error, NO_CALL if call.none?

          dir = placed
          @lock.synchronize { File.join(dir, @names[call.call_id] ||= SecureRandom.hex(8)) }
        end

        # @param call [CallContext]
        # @return [String] the path of the call's socket
        # @raise [Error] when it cannot be made
        def listen(call)
          socket = path(call)
          @lock.synchronize { (@listeners[call.call_id] ||= opened(call, socket)).path }
        end

        # @param call [CallContext]
        # @return [void]
        def close(call)
          listener = @lock.synchronize { @listeners.delete(call.call_id) }
          listener&.close(RunClock::MONOTONIC.call + GRACE)
          @lock.synchronize { @names.delete(call.call_id) }
          nil
        end

        # @return [void]
        def stop
          @lock.synchronize { @listeners.values.tap { @listeners.clear } }.each { _1.close(RunClock::MONOTONIC.call + GRACE) }
          @lock.synchronize { @names.clear }
          nil
        end

        private

        def placed
          File.join(@dir.call)
        rescue StandardError => e
          raise Error, format(UNPLACED, error: "#{e.class}: #{e.message}")
        end

        def opened(call, socket)
          listener = Listener.new(path: socket) { |connection| serve(connection, call, listener) }
          listener.tap(&:start)
        rescue SystemCallError, ArgumentError => e
          raise Error, format(UNBOUND, path: socket, reason: e.message)
        end

        def serve(connection, call, listener)
          head = Head.new(connection, seconds: @head_seconds)
          head.field
          words = Array.new(head.count) { head.field }
          outcome = CallContext.within(call) { answer(words, call, listener) }
          connection.write(reply(outcome))
        rescue Malformed, SystemCallError, IOError
          nil
        end

        def answer(words, call, listener)
          verdict = Allowlist.verdict(words, host: @host)
          return failure(verdict.reason) if verdict.reason

          argv = @repo.argv(words)
          refusal = admitted(argv, call, verdict.kind)
          refusal ? failure(refusal) : ran(argv, listener)
        rescue Repo::Unresolved => e
          failure(e.message)
        end

        def admitted(words, call, kind)
          kind == :write ? asked_once(words, call) : granted(words, call)
        rescue Error, SystemCallError => e
          e.message
        end

        # The question names the whole command as it runs, repository and head included, and its digest is of those
        # words, so a yes meets only the command the human was shown: a remote that changed since is another digest.
        def asked_once(words, call)
          shown = shown(words)
          once = Canonical.digest(["gh question", @account, call.origin.requester.name, words])
          question = Question.new(kind: :gh, subject: "#{shown} as #{@account}", once: true, digest: once,
                                  text: "gh #{shown} as #{@account}")
          declined(question, call)
        end

        def granted(words, call)
          requester = call.origin.requester
          subject = "read as #{@account}"
          return if @grants.granted?(:gh, subject, requester:)

          question = Question.new(kind: :gh, subject:, once: false, digest: digest(call, subject),
                                  text: "gh #{shown(words)} (a read) as #{@account}")
          declined(question, call)
        end

        def declined(question, call)
          said = @policy.call(question, call:)
          return if said == :admit

          said.respond_to?(:reason) ? said.reason : "no one answered"
        end

        # Masked, with each word's edges kept by quoting and no control character left to forge a line.
        def shown(words) = Utf8.escaped(mask(Shellwords.join(words)))

        def mask(text) = Sensitivity::TextMask.text(text, secrets: @runner.secrets)

        def digest(call, what) = Canonical.digest(["gh question", @account, call.origin.requester.name, what])

        def ran(words, listener)
          left = listener.left(@call_seconds)
          return failure(OUT_OF_TIME, TIMED_OUT) unless left.positive?

          shell = run_gh(words, left, listener)
          cut(Outcome.new(status: (shell.exitstatus || 1).clamp(0, 255), out: shell.stdout.to_s,
                          err: shell.stderr.to_s))
        rescue Forge::Gh::Runner::Missing => e
          failure(e.message, MISSING)
        rescue Shell::Out::Timeout => e
          failure(e.message, TIMED_OUT)
        rescue Forge::Gh::Runner::Refused, Forge::Gh::Account::Refused => e
          failure(e.message)
        end

        def run_gh(words, left, listener)
          pid = nil
          @runner.run(words, role: :model, cwd: blank, timeout: left, env: pinned,
                             on_spawn: ->(started) { listener.spawned(pid = started) })
        ensure
          listener.forgot(pid) if pid
        end

        # gh gets what it needs and nothing of lain's environment besides: every other name lain holds is unset in
        # the child, so a key lain keeps for itself is not there for a filter or an editor to print. gh reads an
        # empty config and home, so the host's own answers for no other host or account.
        #
        # No git repository is reachable from where gh runs: git is told there is none, and may not look up from the
        # empty directory, so nothing the sandbox wrote into a checkout is read or run with the token.
        def pinned
          home, config = [HOME_DIR, CONFIG_DIR].map { File.join(placed, _1) }
          FileUtils.mkdir_p([home, config], mode: 0o700)
          unset = ENV.keys.to_h { [_1, nil] }.except(*KEPT)
          own = { "GIT_CEILING_DIRECTORIES" => File.dirname(blank), "PATH" => @runner.search_path, "HOME" => home,
                  "GH_HOST" => @host, "GH_CONFIG_DIR" => config }
          unset.merge(QUIET, NO_GIT, own)
        end

        def blank = File.join(placed, BLANK_DIR).tap { FileUtils.mkdir_p(_1, mode: 0o700) }

        def failure(why, status = 1)
          Outcome.new(status:, out: "", err: format("%<text>s\n", text: format(REFUSED, why:)))
        end

        # Masked first, and cut after, so the cut cannot split a secret into a shape the mask does not know.
        def cut(outcome)
          out, err = [outcome.out, outcome.err].map { mask(Utf8.legible(_1)).b }
          note = out.bytesize > MOST_OUTPUT ? "#{format(CUT, most: MOST_OUTPUT)}\n".b : "".b
          Outcome.new(status: outcome.status, out: out.byteslice(0, MOST_OUTPUT), err: err + note)
        end

        def reply(outcome)
          "#{outcome.status} #{outcome.out.bytesize} #{outcome.err.bytesize}\n".b + outcome.out + outcome.err
        end

        # The request's fields, read with the time left of the whole.
        class Head
          # @param socket [IO]
          # @param seconds [Numeric]
          def initialize(socket, seconds:)
            @socket = socket
            @ends = RunClock::MONOTONIC.call + seconds
            @buffer = "".b
            @taken = 0
          end

          # @return [String] the next field, as text
          # @raise [Malformed]
          def field
            more until (at = @buffer.index("\0"))
            @buffer.slice!(0..at).chomp("\0").force_encoding(Encoding::UTF_8).tap do |text|
              raise Malformed, "a field is not text" unless text.valid_encoding?
            end
          end

          # @return [Integer] the number of words that follow
          # @raise [Malformed]
          def count
            text = field
            raise Malformed, "no word count" unless text.match?(/\A\d{1,4}\z/) && text.to_i <= MOST_WORDS

            text.to_i
          end

          private

          def more
            left = @ends - RunClock::MONOTONIC.call
            raise Malformed, "the request did not end in time" unless left.positive? && @socket.wait_readable(left)

            chunk = @socket.read_nonblock(4096, exception: false)
            raise Malformed, "the request ended early" if chunk.nil?

            @buffer << chunk unless chunk == :wait_readable
            @taken += chunk.bytesize if chunk.is_a?(String)
            raise Malformed, "the request is too long" if @taken > MOST_HEAD
          end
        end

        # 1 call's socket and its connections.
        class Listener
          # @return [String]
          attr_reader :path

          # @param path [String]
          # @yieldparam connection [UNIXSocket] one connection, served on its own thread
          def initialize(path:, &serve)
            @path = path
            @serve = serve
            @lock = Mutex.new
            @connections = {}
            @pids = Set.new
          end

          # @param seconds [Numeric] what the call has in all
          # @return [Numeric] what is left of it
          def left(seconds) = seconds - (RunClock::MONOTONIC.call - @began)

          # A gh the server started for this call, to be ended with it.
          #
          # @param pid [Integer]
          # @return [void]
          def spawned(pid) = @lock.synchronize { @pids << pid }

          # A gh that has been reaped: its pid may be another process's by now, so close must not signal it.
          #
          # @param pid [Integer]
          # @return [void]
          def forgot(pid) = @lock.synchronize { @pids.delete(pid) }

          # @return [void]
          # @raise [SystemCallError, ArgumentError] with nothing left behind
          def start
            @began = RunClock::MONOTONIC.call
            @socket = Socket.new(:UNIX, :STREAM)
            @socket.bind(Addrinfo.unix(path))
            File.chmod(0o600, path)
            @socket.listen(Socket::SOMAXCONN)
            @acceptor = Thread.new { accepting }
          rescue StandardError
            abandon
            raise
          end

          # @param ends [Numeric] the monotonic time the threads are waited on until
          # @return [void]
          def close(ends)
            @socket.close unless @socket.closed?
            @lock.synchronize { @connections.each_key { |socket| shut(socket) } }
            @lock.synchronize { @pids.to_a }.each { end_process(_1) }
            ([@acceptor] + @lock.synchronize { @connections.values }).each { _1.join([ends - RunClock::MONOTONIC.call, 0].max) }
            File.unlink(path)
          rescue Errno::ENOENT
            nil
          end

          private

          def accepting
            loop { take(@socket.accept.first) }
          rescue IOError, Errno::EBADF, Errno::EINVAL
            nil
          end

          def take(socket)
            @lock.synchronize do
              return socket.close if @connections.size >= MOST_CONNECTIONS

              @connections[socket] = Thread.new { handle(socket) }
            end
          end

          def handle(socket)
            @serve.call(socket)
          ensure
            socket.close unless socket.closed?
            @lock.synchronize { @connections.delete(socket) }
          end

          # The runner reaps what it started once it is gone.
          def end_process(pid)
            Process.kill("KILL", -pid)
          rescue SystemCallError
            begin
              Process.kill("KILL", pid)
            rescue SystemCallError
              nil
            end
          end

          def shut(socket)
            socket.shutdown
          rescue SystemCallError, IOError
            nil
          end

          def abandon
            @socket&.close
            FileUtils.rm_f(path)
          end
        end
      end
    end
  end
end
