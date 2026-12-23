# frozen_string_literal: true

module Lain
  module Exec
    # The in-process backend: a command runs as a child of THIS process, under
    # this process's uid, filesystem and network.
    #
    # It owns BOTH in-process arms, and one runner runs them: a TERM reaches
    # `execvp` through {Shell::Pipeline} as it is, and a String reaches the same
    # runner as the one-stage term `["/bin/sh", "-c", command]`. So the session of its
    # own, the group kill, the live sinks, the capture bound and the child's
    # `/dev/null` stdin are one implementation, and its {ChildEnv} is applied in one place above
    # them -- the same reason {Tools::Bash.render_output} is one rendering rather
    # than one per arm.
    #
    # The string is wrapped, never a term joined: a term offered here never
    # reaches a shell, and the model's string reaches `sh -c` as one argv word,
    # byte for byte as it was written.
    class Local
      # Absolute, so a PATH the child is lent can neither lose the shell nor put
      # a project's own `sh` ahead of it.
      SHELL = "/bin/sh"

      # @param pipeline [#call] runs both arms; injectable so a spec can pin a
      #   shorter TERM->KILL grace without giving up the real process-group kill
      # @param ceiling [Integer] the output ceiling the bytes are bound for
      # @param child_env [#call] decides what a child inherits and is lent
      # @param paths [Paths] whose state home keeps the child's pycache directory
      def initialize(pipeline: Shell::Pipeline.new, ceiling: Tool::Bounds::CEILINGS.fetch("bash"),
                     child_env: ChildEnv::DEFAULT, paths: Paths.new)
        @pipeline = pipeline
        @paths = paths
        @ceiling = ceiling
        @child_env = child_env
        freeze
      end

      # @return [ChildEnv] what a child inherits and is lent
      attr_reader :child_env

      # Both arms are this backend's own, so its answer does not depend on the
      # term. It is still ASKED about one, because the contract's question is
      # about a shape rather than about a backend: {Docker} takes a one-stage
      # term and refuses a pipe, which no argument-less predicate could say.
      #
      # ⚠️ THIS LINE HOLDS UP THE TWO-ARM BYTE-IDENTITY INVARIANT. Because it
      # is true for EVERY term, no command that reaches the term arm here can
      # fall back to the string arm, so the two arms never run the same command
      # differently. Narrow it -- a subclass taking only a one-stage term is
      # enough -- and `cat README.md | head -20` silently takes the string arm
      # on a term-capable backend, which is the divergence
      # `spec/lain/tools/bash_spec.rb` pins.
      #
      # @param _term [Shell::Term] the term a caller is about to offer
      # @return [true]
      def takes_term?(_term) = true

      # @param command [String, Shell::Term] a shell command string, or a
      #   term, which never reaches a shell
      # @param cwd [String] already resolved by the caller ({WorkerEnv#resolve})
      # @param env [Hash] the caller's overrides, before the framework scrub
      # @param timeout [Numeric] seconds before the process group is killed
      # @param stdout_sink [#<<] where stdout bytes are pumped as they arrive
      # @param stderr_sink [#<<] where stderr bytes are pumped as they arrive
      # @param fds [Hash{Integer => IO}] descriptors handed to each stage of a
      #   term; the caller closes its own copies
      # @param launch [#call] turns the term, once checked, into the one that runs
      # @param pinned_env [Hash] laid over the env after the framework scrub,
      #   which would otherwise delete a framework variable the caller sets
      # @param confinement [Confine::Request] checked for its type and otherwise
      #   ignored: this backend confines nothing
      # @return [Capture] what ran, whatever its exit status, holding at most
      #   one byte past the ceiling and counting every byte
      # @raise [Timeout] when the deadline passed and the group was killed
      def call(command:, cwd:, env:, timeout:, stdout_sink: Sink::Null.new, stderr_sink: Sink::Null.new,
               fds: {}, launch: Shell::Pipeline::AS_WRITTEN, pinned_env: {}, confinement: Confine::Request::NONE)
        confinement => Confine::Request
        capture = Capture::Bounded.new(ceiling: @ceiling, stdout_sink:, stderr_sink:)
        @pipeline.call(term(command), cwd:, env: given(env, pinned_env), timeout:, capture:, fds:, launch:)
      rescue Shell::Pipeline::Timeout => e
        raise Timeout, e.message
      end

      private

      def given(env, pinned_env) = @child_env.call(env).merge(Pycache.env(@paths), pinned_env)

      def term(command) = command.is_a?(String) ? Shell::Term.of([SHELL, "-c", command]) : command
    end
  end
end
