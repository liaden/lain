# frozen_string_literal: true

module Lain
  module Exec
    # The environment a child of this process is handed, decided once for every
    # backend so the transport a command took cannot change what it sees.
    #
    # An ALLOWLIST over what the child would otherwise INHERIT, for the reason
    # {Docker::CROSSES} gives: a denylist over an unbounded set missed
    # `ANTHROPIC_API_KEY`, which a child read straight back out of its own
    # environ. A name the caller added, or whose value it changed, passes
    # whatever its shape; a name it merely copied from the process is held to
    # the allowlist like any inherited one, which is what keeps
    # {WorkerEnv.default}, a full snapshot of ENV, from handing on every secret.
    #
    # The four scrubs on {Exec} hold over what is inherited or lent; a name
    # that runs code is refused at launch when passed.
    class ChildEnv
      # The human named a secret-shaped variable, or one that runs code, to pass to every child.
      class Refused < Lain::Error; end

      # Names the child always gets from the process, each a toolchain fact a
      # command needs to find its tools, its home or its git config. The
      # DOCKER_ and CONTAINER_ names are how a client reaches a remote or
      # rootless daemon; {Docker}'s own client runs through {Local} and needs
      # them, and {Docker::CROSSES} keeps them out of the container.
      KEEP = /\A(?:PATH|HOME|USER|LOGNAME|SHELL|PWD|TMPDIR|LANG|LC_[A-Z]+|TZ|TERM|COLORTERM|NO_COLOR|CI|
                 GIT_CONFIG_(?:GLOBAL|NOSYSTEM)|GEM_[A-Z_]+|MISE_[A-Z_]+|CARGO_HOME|RUSTUP_HOME|
                 XDG_[A-Z_]+|SSL_CERT_(?:FILE|DIR)|LAIN_[A-Z_]+|
                 DOCKER_(?:HOST|CONTEXT|CONFIG|CERT_PATH|TLS_VERIFY)|CONTAINER_(?:HOST|CONNECTION))\z/x

      # Withheld from the process's environment even where {KEEP} names it.
      # A shape, not a meaning, so it fails closed: TOKENIZERS_PARALLELISM is
      # refused too, and the refusal names it.
      SECRET = /KEY|TOKEN|SECRET|PASSW|CREDENTIAL|AUTH_SOCK/i

      # The herdr cockpit's hold wrapper hands these to the chat alone: a child that read them could
      # make the chat it runs under restart.
      COCKPIT = %w[LAIN_UP_HOST LAIN_CHAT_RESTART].freeze

      SCRUB = Regexp.union(FRAMEWORK_ENV, SHELL_ENV, LOADER_ENV, FUNCTION_ENV)

      # Names a shell or loader runs code from, so a host value passed on would run inside every command.
      # LD_LIBRARY_PATH is not here: CLAUDE.md documents passing it.
      RUNS_CODE = Regexp.union(LOADER_ENV, FUNCTION_ENV,
                               /\A(?:BASH_ENV|ENV|SHELLOPTS|BASHOPTS|PS4|PROMPT_COMMAND)\z/)

      REFUSED_PASS = Regexp.union(SECRET, RUNS_CODE)

      # Each names a file or library a shell, an interpreter, the loader or git reads before a command's own
      # words run. GIT_CONFIG_GLOBAL is in {KEEP} and its file is read as git's run file instead. None is in
      # {KEEP} today, so each is already barred as a name past it; the list keeps the bar if {KEEP} widens, as it
      # once held LD_LIBRARY_PATH. Not {Exec}'s LOADER_ENV, which refuses a pass rather than a judge's script.
      LOADS_CODE = %w[BASH_ENV ENV ZDOTDIR PYTHONPATH PYTHONHOME PYTHONSTARTUP NODE_PATH NODE_OPTIONS RUBYLIB RUBYOPT
                      PERL5LIB PERL5OPT PERLLIB LD_LIBRARY_PATH LD_PRELOAD LD_AUDIT GIT_CONFIG_SYSTEM].freeze

      # The stage a lend of code bars, since no word of a command names everything that runs.
      LENT_CODE = Shell::Executable.unresolved("a variable the session lends that loads code before the command")

      PASS_VARIABLE = "LAIN_ENV_PASS"

      REFUSAL = "#{PASS_VARIABLE} names variables that would reach every command lain runs (%<names>s), " \
                "secret-shaped or run as code by a shell or loader; remove them from #{PASS_VARIABLE}".freeze

      # @param env [#[], #to_h] the process environment the child would inherit
      # @param pass [Array<String>] the names a project's `env pass:` lists
      # @return [ChildEnv] passing those and the names {PASS_VARIABLE} lists
      # @raise [Refused] when one of them is secret-shaped or runs code
      def self.from(env, pass: [])
        new(pass: pass + Listed.comma(env.fetch(PASS_VARIABLE, "")), env:)
      end

      # A name past {KEEP} reached the child on purpose, through a project's pass list, and nothing says what
      # reads it; a kept one that loads code is barred by name. The kept toolchain names pass: they are the
      # user's own environment, fixed at launch, and the model cannot set them in a call.
      #
      # @param received [Hash{String=>String, nil}] what the call's commands are lent
      # @return [Boolean] whether any of it may load code before the command's own words run
      def self.lends_code?(received)
        received.any? { |name, value| !KEEP.match?(name) || (LOADS_CODE.include?(name) && !value.to_s.empty?) }
      end

      # The cockpit names run code too: a child that held one could restart the chat.
      #
      # @param names [Array<String>]
      # @return [Array<String>] those that a shell, loader or the cockpit would run as code
      def self.runs_code(names) = names.grep(RUNS_CODE) | (names & COCKPIT)

      # @param pass [Array<String>] names to keep from the process beyond {KEEP}
      # @param env [#[], #to_h] the process environment the child would
      #   inherit, read on every call so a later change is seen
      # @raise [Refused] when a passed name is secret-shaped or runs code
      def initialize(pass: [], env: ENV)
        refused = pass.grep(REFUSED_PASS) | self.class.runs_code(pass)
        raise Refused, format(REFUSAL, names: refused.join(", ")) if refused.any?

        @pass = pass.to_set.freeze
        @env = env
        freeze
      end

      # What {Exec.child_env} asks. Built at boot, so a secret-shaped name in
      # {PASS_VARIABLE} refuses the launch rather than the first command.
      DEFAULT = from(ENV)

      # A kept name the caller omitted is left to inheritance, so a backend
      # that inherits nothing, {Docker}, crosses only what the caller named.
      #
      # @param lent [Hash] the caller's environment ({WorkerEnv#env})
      # @return [Hash] the values of names the caller added or changed or that
      #   are kept, and nil for every other inherited or scrubbed name
      def call(lent)
        inherited = @env.to_h
        passed = lent.select { |name, value| inherited[name] != value || keep?(name) }
        withheld = inherited.keys.reject { |name| passed.key?(name) || keep?(name) }
        passed.merge(removed(withheld), removed((lent.keys + inherited.keys).grep(SCRUB)))
      end

      # A copy, so a reader that keeps it to compare against later is not edited by a Hash env's own change.
      #
      # @return [Hash] the parent environment as it is now
      def environment = @env.to_h.dup

      # What a child handed `lent` really holds, so a reader judging that child reads the env it runs with.
      #
      # @param lent [Hash] the caller's environment ({WorkerEnv#env})
      # @return [Hash{String=>String}] the parent's, with {#call}'s answer laid over it
      def received(lent) = environment.merge(call(lent)).compact

      # @param name [String] a variable name
      # @return [Boolean] whether the pass list names it
      def passes?(name) = @pass.include?(name)

      private

      def keep?(name) = (KEEP.match?(name) && !SECRET.match?(name) && !COCKPIT.include?(name)) || passes?(name)

      def removed(names) = names.to_h { |name| [name, nil] }
    end
  end
end
