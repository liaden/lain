# frozen_string_literal: true

module Lain
  module Sandbox
    # A call's way out of the sandbox's network: the proxy's socket bound at a fixed path inside, and a forwarder
    # from the one loopback address the proxy settings name to it, started and ended with the command. The socket
    # lives as long as the call; the server, as long as the unit.
    class ProxyPart
      include Part

      INSIDE = "/run/lain/proxy.sock"
      ADDRESS = "127.0.0.1:3128"
      # Clients read the lower-case names, and curl reads only those for http.
      ENV_NAMES = %w[HTTPS_PROXY https_proxy HTTP_PROXY http_proxy].freeze
      OPEN = %w[--private-net --read-dir / --write-dir / --exec-dir /].freeze
      REFUSED = "proxy refused %<host>s (%<klass>s): %<reason>s"
      NO_HOST = "a request that named no host"
      RESTARTED = "the sandbox's proxy had stopped, and the proxy restarted for this call (proxy_down)"
      DOWN = "REFUSED by the sandbox, not a transient error: its proxy is down (proxy_down) and %<outcome>s, so " \
             "nothing ran. Retrying will be refused again. Tell the human the proxy is down."
      AGAIN = "was restarted once already"
      UNRESTARTED = "could not be restarted (%<error>s)"

      # @return [Proxy::Floor] the one the server checks addresses with
      attr_reader :floor
      # @return [#call] the one the server asks of a host no grant covers
      attr_reader :first_contact

      # @param server [Proxy::Server] one for the unit, which this part stops
      # @param floor [Proxy::Floor] the server's, kept so a fetch is checked by the same one
      # @param first_contact [#call] the server's, kept for the same reason
      # @param fence [String] the lain-fence binary {Argv} runs the command under, which the sandbox must show
      # @param journal [#<<] where a proxy found down is said, since the call that finds it is refused before its
      #   `after` has anything to say
      # @param remake [#call] makes the unit's runtime directory again, which a restart needs when it was removed
      def initialize(server:, floor: Proxy::Floor.new, first_contact: Proxy::Server::REFUSE,
                     journal: Channel::Null.instance, fence: ::Lain::Confine::Bwrap.fence_binary, remake: -> {})
        @server = server
        @floor = floor
        @first_contact = first_contact
        @journal = journal
        @fence = fence
        @remake = remake
        @lock = Mutex.new
        @restarted = false
        @restarted_for = Set.new
        @refused = {}
      end

      # Names the call's socket and makes nothing, since an argv is built to be asked about as often as to be run. A
      # build made in no call gets no proxy: a socket is one call's, and the network stays closed.
      #
      # @param call [CallContext]
      # @return [Array<String>] the fence, and the call's socket on the host bound at {INSIDE}
      # @raise [Error] when the proxy has no directory for it
      def binds(call) = call.none? ? [] : ["--ro-bind", @fence, @fence, "--bind", @server.path(call), INSIDE]

      # Opens the call's socket, which {#after} closes whatever the call does.
      #
      # @param call [CallContext]
      # @return [void]
      # @raise [Error] when the proxy is down and cannot be restarted
      def arm(call) = (listening(call) unless call.none?)

      # @param call [CallContext]
      # @return [Hash{String => String}]
      def env(call) = call.none? ? {} : ENV_NAMES.to_h { [_1, ADDRESS] }

      # The fence handles every filesystem and network right and grants none it is not given, so a command it runs
      # could not even exec; bwrap's view is what bounds the files, so Landlock is given them all.
      #
      # @param call [CallContext]
      # @return [Array<String>]
      def fence_args(call) = call.none? ? [] : [*OPEN, "--forward", "#{ADDRESS}=#{INSIDE}", "--no-unix-sockets"]

      # Closes the call's socket, and tells the model what was refused and whether the proxy was restarted for it,
      # since no client prints the body of a refusal.
      #
      # @param call [CallContext]
      # @return [Array<String>]
      def after(call, **)
        closed = @server.close(call)
        @lock.synchronize { @refused[call.call_id] = closed.map { { host: _1.host, class: _1.klass }.freeze }.freeze }
        refused = closed.map { refusal_note(_1) }
        restarted = @lock.synchronize { @restarted_for.delete?(call.call_id) }
        [*(RESTARTED if restarted), *refused]
      end

      # What the call's {#after} found refused, as data rather than as the prose the model is told, and forgotten once
      # taken so a long chat holds no call's refusals for good.
      #
      # @param call [CallContext]
      # @return [Array<Hash{Symbol => Object}>] frozen `{host:, class:}` items; host is nil when none was read
      def take_refusals(call) = @lock.synchronize { @refused.delete(call.call_id) } || []

      # @return [void]
      def start = @lock.synchronize { @restarted = false }

      # @return [void]
      def stop = @server.stop

      private

      def listening(call)
        @server.listen(call)
      rescue Error
        revived(call)
      end

      # Only the failing call's socket is made again, so the calls running are left as they are.
      def revived(call) = first_death ? restart(call) : refuse(call, AGAIN)

      def restart(call)
        @server.close(call)
        @remake.call
        @server.listen(call).tap { said(call, restarted: true) }
      rescue Error => e
        refuse(call, format(UNRESTARTED, error: e.message))
      end

      def first_death = @lock.synchronize { !@restarted && (@restarted = true) }

      def refuse(call, outcome)
        said(call, restarted: false)
        raise Error, format(DOWN, outcome:)
      end

      def said(call, restarted:)
        @journal << Telemetry::ProxyDown.new(call: call.call_id, restarted:)
        @lock.synchronize { @restarted_for << call.call_id } if restarted
      end

      def refusal_note(refusal)
        format(REFUSED, host: refusal.host || NO_HOST, klass: refusal.klass, reason: refusal.reason)
      end
    end
  end
end
