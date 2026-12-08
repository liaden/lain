# frozen_string_literal: true

module Lain
  module Sandbox
    # A part whose call socket is bound at a fixed path inside, and reached from a loopback address through
    # lain-fence's `--forward`, because a new Unix socket of its own is what the fence refuses a model's command.
    # The part names `INSIDE` and `ADDRESS`, keeps a `@server` that answers `path`, `listen` and `stop`, and
    # answers `carried` with the binds that go before the socket's.
    module ForwardedSocket
      # The fence handles every filesystem and network right and grants none it is not given, so a command it runs
      # could not even exec; bwrap's view is what bounds the files, so Landlock is given them all.
      OPEN = %w[--private-net --read-dir / --write-dir / --exec-dir /].freeze

      # Names the call's socket and makes nothing, since an argv is built to be asked about as often as to be run. A
      # build made in no call gets nothing: a socket is one call's, and the network stays closed.
      #
      # @param call [CallContext]
      # @return [Array<String>] what the part carries in, and the call's socket on the host bound at INSIDE
      # @raise [Error] when the server has no directory for it
      def binds(call) = call.none? ? [] : [*carried, "--bind", @server.path(call), self.class::INSIDE]

      # @param call [CallContext]
      # @return [Array<String>]
      def fence_args(call)
        return [] if call.none?

        [*OPEN, "--forward", "#{self.class::ADDRESS}=#{self.class::INSIDE}", "--no-unix-sockets"]
      end

      # Opens the call's socket, which the part's `after` closes whatever the call does.
      #
      # @param call [CallContext]
      # @return [void]
      # @raise [Error] when the call's socket cannot be made
      def arm(call) = (listening(call) unless call.none?)

      # @return [void]
      def stop = @server.stop

      private

      def listening(call) = @server.listen(call)
    end
  end
end
