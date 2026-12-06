# frozen_string_literal: true

module Lain
  module Sandbox
    # A `gh` that works inside the sandbox with no token in it. The `gh` on PATH is a stub that sends its words and
    # directory to a server of the unit's, and the server runs the real gh on the host as the configured account.
    # The stub reaches the server through a second lain-fence `--forward` port, because a new Unix socket of its own
    # is what the fence refuses a model's command.
    #
    # A read parks once for the project, as the grant `gh:read as <account>`; a write parks every time, for that
    # call only. Verbs a model may never run are refused before anyone is asked.
    class GhShim
      include Part

      # What is asked of a human: a read is kept as a grant of the project, a write is for 1 run of those words.
      # The digest names the asker and the masked words.
      Question = Data.define(:kind, :subject, :text, :once, :digest)

      # The stub's TCP port inside, forwarded to the call's socket.
      PORT = 3129
      ADDRESS = "127.0.0.1:#{PORT}".freeze
      INSIDE = "/run/lain/gh.sock"
      STUB_DIR = "/run/lain/gh"
      SYSTEM_PATH = "/usr/bin:/bin"

      # @param runner [Forge::Gh::Runner] runs the real gh on the host, in the role `:model`
      # @param grants [Grants] the project's, where a read's grant is kept
      # @param policy [#call] `(question, call:)` answers `:admit`, or an object whose `reason` says no, at once: the
      #   server's thread has no reactor and never waits on a human
      # @param dir [#call] answers the directory the call's socket sits in
      # @param root [String] the checkout; gh runs nowhere else
      # @param account [String, nil] the account gh acts as, as the questions name it
      # @param path [String] what PATH is inside, which the stub is put in front of
      # @param rest [Hash] the {Server}'s other settings
      def initialize(runner:, grants:, policy:, dir:, root:, account: nil, path: SYSTEM_PATH, **rest)
        @server = Server.new(runner:, grants:, policy:, dir:, root:, account:, **rest)
        @stub = Stub.new(dir:, port: PORT)
        @path = path
      end

      # @param call [CallContext]
      # @return [Array<String>] the stub, and the call's socket bound at {INSIDE}; none for a build made in no call
      def binds(call)
        call.none? ? [] : ["--ro-bind", @stub.write, "#{STUB_DIR}/gh", "--bind", @server.path(call), INSIDE]
      end

      # @param call [CallContext]
      # @return [Hash{String => String}] PATH with the stub first
      def env(call) = call.none? ? {} : { "PATH" => "#{STUB_DIR}:#{@path}" }

      # The fence handles every right it is not given, so it is given those the proxy part gives; bwrap's view is
      # what bounds the files.
      #
      # @param call [CallContext]
      # @return [Array<String>]
      def fence_args(call)
        return [] if call.none?

        [*ProxyPart::OPEN, "--forward", "#{ADDRESS}=#{INSIDE}", "--no-unix-sockets"]
      end

      # @param call [CallContext]
      # @return [void]
      # @raise [Error] when the call's socket cannot be made
      def arm(call) = (@server.listen(call) unless call.none?)

      # @param call [CallContext]
      # @return [Array<String>] none: what gh refused is told to the command itself
      def after(call, **)
        @server.close(call)
        []
      end

      # @return [void]
      def stop = @server.stop
    end
  end
end
