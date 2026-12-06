# frozen_string_literal: true

require "rbconfig"
require "shellwords"

module Lain
  module CLI
    # The one recipe for a command a tmux pane can run: the environment a pane
    # does NOT inherit, then the pane client, which asks a warm spawner to fork
    # the launching binary and falls back to an exec of it. Its own class,
    # promoted out of {Up}, so `/fork`'s window and `/btw`'s popup reach it
    # without depending on {Up}'s session management -- the shape its three
    # production callers already forced before this file existed on its own.
    #
    # `lain up`'s input pane runs through it for the same reason the chat pane
    # does and one more: it is the pane a human TYPES in, so a pane that
    # resolved `lain` off an inherited PATH would take the whole conversation
    # somewhere else, rather than merely failing where it can be read.
    #
    # Every value is read from the LAUNCHING process at call time, never
    # pinned as a literal, and every one is Shellwords-escaped: tmux
    # interprets this string with its OWN `$SHELL -c`, so this is the shell
    # boundary {Up}'s class comment promises nothing crosses unescaped.
    class PaneCommand
      # Every name {EnvDefaults} reads, and only those. Sorted, so the
      # exported preamble is byte-stable across runs. `pane_command_spec`
      # re-derives this list from exe/lain and fails on drift -- a new
      # env-backed flag that never reached a pane would otherwise be
      # invisible -- and that check is an EXACT match, so a name no
      # `EnvDefaults` call declares cannot live here. A name that needs a
      # different rule needs a list of its own; the desktop consent was one,
      # and went with the surface that read it.
      PANE_ENV = EnvDefaults::READ

      # Variables lain needs that are not flag defaults, so PANE_ENV cannot hold
      # them: OpenSSL's library path, the shared temp directory, the
      # provider tuning (concurrency, connect timeout, stream stall timeout,
      # stream debug toggle), the human's env pass list, the bootsnap switch
      # and cache path, and the load-path cache path, so a pane's children
      # share one of each cache, the GitHub account override, so a pane's lain acts as the
      # account its parent did, and the daemon's off switch. Sorted.
      RUNTIME_ENV = %w[
        LAIN_BOOTSNAP LAIN_BOOTSNAP_CACHE LAIN_CONNECT_TIMEOUT LAIN_DAEMON LAIN_ENV_PASS LAIN_GH_ACCOUNT
        LAIN_LOAD_PATH_CACHE LAIN_PROVIDER_CONCURRENCY LAIN_STREAM_DEBUG LAIN_STREAM_STALL_TIMEOUT
        LD_LIBRARY_PATH TMPDIR
      ].freeze

      # Names lain sets on ITSELF that a pane would be poisoned by.
      # {ChatLaunch::PREFLIGHT_ENV} turns a `lain chat` into a construction
      # check that exits without conversing, and a tmux SERVER hands its own
      # environment to every pane it spawns -- measured: a pane on a server
      # started with LAIN_PREFLIGHT=1 reads back `1`, so the chat pane
      # pre-flighted and exited 0, which `remain-on-exit failed` does not
      # hold, taking the window, the session and the server with it in
      # silence.
      #
      # Scrubbed on the pane command rather than on `lain up`'s own
      # `new-session` because that is strictly stronger: a pane command
      # scrubs its own line whatever server it lands on, including one
      # poisoned before `lain up` ran.
      #
      # @return [Array<String>] the variables, in unset order
      def self.scrubbed = [ChatLaunch::PREFLIGHT_ENV].freeze

      # @param program [String] the binary the pane execs
      # @return [String] the `unset` preamble, then bundler's require dropped, first thing on the line
      def self.scrubs(program: $PROGRAM_NAME)
        "#{scrubbed.map { |name| "unset #{name}; " }.join}#{bundle_exports(program:)}"
      end

      # The client a pane asks a warm spawner through; it loads nothing of lain.
      CLIENT = File.join(Paths::Shipped::GEM_ROOT, "exe", "lain-pane")

      # Composed per call, never a constant, because `$PROGRAM_NAME` must be
      # read when the exe runs -- under rspec it is not the lain binary.
      #
      # @param argv [Array<String>] the program's arguments
      # @param forwarding [Boolean] whether the shell's own arguments follow `argv`, as {.launch} says
      # @return [String]
      def self.call(*argv, forwarding: false)
        program = launcher
        "#{scrubs(program:)}#{gem_exports}#{lain_exports}#{runtime_exports}#{launch(program, argv, forwarding:)}"
      end

      # The pane client, when a spawner could be listening, asks it to fork the program onto the
      # pane, and execs today's command when none does. Ruby and the client are named by absolute
      # path, since the pane's PATH is whatever tmux handed it; and a shell exits on an exec that
      # fails, so the test before it is what leaves today's command to run. The socket is tested
      # too: with none the client would only boot Ruby to fall back, and that boot delays how soon
      # a command that cannot start dies.
      #
      # @param program [String] the launching binary
      # @param argv [Array<String>] its arguments
      # @param env [#[]] the launching process's environment
      # @param host_os [String] the platform; only Linux's spawner listens for panes
      # @param client [String] the pane client
      # @param forwarding [Boolean] whether both execs end in `"$@"`, so words a restart hands the
      #   shell (`sh -c LINE sh WORD...`, or `set -- WORD...; LINE`) reach the program whichever runs
      # @return [String] the line's last step
      def self.launch(program, argv, env: ENV, host_os: RbConfig::CONFIG["host_os"], client: CLIENT,
                      forwarding: false)
        forwarded = forwarding ? ' "$@"' : ""
        today = "exec #{Shellwords.join([program, *argv])}#{forwarded}"
        return today unless forkable?(program, env, host_os)

        ruby = Shellwords.escape(RbConfig.ruby)
        socket = Paths.new(env:).spawner_socket
        asking = Shellwords.join([client, socket, "--", program, *argv])
        "test -x #{ruby} && test -f #{Shellwords.escape(client)} && test -S #{Shellwords.escape(socket)} && " \
          "exec #{ruby} #{asking}#{forwarded}; #{today}"
      end

      # A spawner forks only the program at its own exe/lain's path, so a bare name never could.
      def self.forkable?(program, env, host_os)
        host_os.include?("linux") && File.absolute_path?(program) && env[Daemon::SWITCH] != Daemon::OFF
      end
      private_class_method :forkable?

      # A pane starts in `-c`, so a relative path would resolve against the wrong directory; a
      # bare name is left for the pane's PATH.
      #
      # @param program [String] the launching binary
      # @return [String] the program, expanded when it names a path
      def self.launcher(program = $PROGRAM_NAME)
        program.include?(File::SEPARATOR) ? File.expand_path(program) : program
      end

      # The `-r` bundler/setup exports into RUBYOPT, whatever path it names.
      BUNDLER_REQUIRE = %r{\A-r\S*bundler/setup\z}

      # A pane inherits the tmux server's RUBYOPT, and the launching process's bundler/setup put its own
      # `-r` there, so every pane would load Bundler before exe/lain's first line. The exe sets up its
      # own bundle, from a cache when it can, so the pane is handed RUBYOPT without it. Only an exe
      # with a Gemfile beside it does: the packaged gem, run under another project's `bundle exec`,
      # keeps that project's bundle, the same test exe/lain makes.
      #
      # @param env [#[]] the launching process's environment
      # @param program [String] the binary the pane execs
      # @return [String] the preamble that drops bundler's require from the pane's Ruby
      def self.bundle_exports(env = ENV, program: $PROGRAM_NAME)
        return "" unless File.exist?(File.expand_path("../Gemfile", File.dirname(program)))

        rubyopt = env["RUBYOPT"].to_s.split.grep_v(BUNDLER_REQUIRE).join(" ")
        "unset BUNDLER_SETUP; #{rubyopt.empty? ? "unset RUBYOPT" : "export RUBYOPT=#{Shellwords.escape(rubyopt)}"}; "
      end

      # PATH alone is HALF a chruby, and the missing half made `lain up` die
      # instantly on macOS (2026-08-05, exit 7 in the chat pane) with
      # `Bundler::GemNotFound` listing every gem in the Gemfile.
      #
      # A pane inherits the tmux SERVER's environment and the server outlives
      # the shell that started it, so a server first started before chruby ran
      # hands every later pane an environment with no GEM_HOME however clean
      # the window that typed `lain up` was. Re-exporting PATH then finds the
      # right `ruby`, and that ruby computes its OWN default `Gem.dir` --
      # `~/.gem/ruby/4.0.0`, keyed on the ABI version rather than the 4.0.6
      # chruby points at. That directory exists and is empty, so
      # `bundler/setup` resolves nothing and the pane is dead before the
      # frontend draws.
      #
      # Read live from the launching process, so a pane lands in the same
      # bundle its parent did -- a `bundle config path` vendor directory
      # included. Both values come off the ONE `Gem.paths` rather than pairing
      # it with the `Gem.path` delegate, which is what keeps home and path
      # from ever disagreeing. The bindir comes from `RbConfig.ruby`, the
      # RUNNING interpreter, never a pinned version literal: the pin is a
      # moving floor (4.0.5 to 4.0.6 already happened, for a Ractor VM crash).
      #
      # PATH is the one INHERITED name tmux does not take from the server, so
      # the paragraph above is right about the failure and one step off about
      # the mechanism. Re-measured on 3.7b: set a name on the server AND on
      # the client asking for the window, and a pane reads the SERVER's value
      # -- except PATH, which tmux carves out and copies from the CLIENT.
      # (TERM, TMUX and TMUX_PANE answer to neither side: tmux synthesises
      # those, so they are outside the question a caller pushing a variable
      # is asking.) The
      # re-export stays necessary either way, because a client that never ran
      # chruby hands a pane the same half-PATH a stale server does. What the
      # carve-out changes is who else is exposed: a spec is a client, so a
      # pane opened from the suite inherits the RUNNER's PATH and can find a
      # binary production never sees. That trap has its own entry in
      # docs/devs/toolchain-traps.md, because it makes a pane spec pass over a
      # defect.
      #
      # UNquoted and Shellwords-escaped rather than wrapped in double quotes:
      # those backslashes are only correct as a bare shell word, and inside
      # double quotes a backslash before anything but dollar, backtick,
      # double-quote or backslash becomes a literal character in PATH.
      def self.gem_exports
        paths = Gem.paths
        ["PATH=#{Shellwords.escape(File.dirname(RbConfig.ruby))}:$PATH",
         "GEM_HOME=#{Shellwords.escape(paths.home)}",
         "GEM_PATH=#{Shellwords.escape(paths.path.join(File::PATH_SEPARATOR))}"]
          .map { |assignment| "export #{assignment}; " }.join
      end

      # The stale-server trap {.gem_exports} documents, applied to the flag
      # defaults {EnvDefaults} reads, and strictly worse here: a pane runs
      # under tmux's NON-interactive `$SHELL -c`, so zsh reads `.zshenv` and
      # never `.zshrc`, direnv's hook does not run, and the pane cannot
      # re-derive these for itself. Measured 2026-08-06: a pane on a
      # pre-existing server read an EMPTY value even with the variable set on
      # the `tmux new-window` invocation itself, because tmux hands a pane the
      # SERVER's environment rather than the client's -- every name that
      # matters here, PATH being the single carve-out {.gem_exports} now
      # documents. Pushing one in at spawn time is not impossible though,
      # only unavailable through the shell prefix that measurement used:
      # `new-window -e NAME=value` does reach the pane on 3.7b. It still
      # could not replace this line, and the reason is harder than
      # ergonomics: `-e` can only SET. Measured against a server holding
      # LAIN_PREFLIGHT=1, `-e LAIN_PREFLIGHT=` leaves the pane an EMPTY
      # value rather than an unset one, and a bare `-e LAIN_PREFLIGHT` is
      # accepted and ignored -- so {.scrubbed}'s contract, the variables in
      # UNSET order, has no `-e` spelling at all. Not live today, because
      # the one reader tolerates an empty value; the next name added to that
      # list whose reader tests PRESENCE would be silently unscrubbed.
      # Keeping the recipe one opaque string every caller already passes,
      # rather than an argv every tmux surface would grow a parameter for,
      # is then the cheaper half of the answer rather than the whole of it.
      #
      # An explicit allowlist, NOT a `LAIN_` prefix sweep: the prefix is shared
      # with the suite's own controls (LAIN_INTEGRATION, LAIN_LIVE, LAIN_NVIM
      # and their kin), which are set on exactly the developer machines that
      # also run `lain up`, so a sweep would hand a live chat pane the test
      # wiring of whoever launched it.
      #
      # Deliberately no ANTHROPIC_API_KEY: a pane command is readable from
      # `tmux list-panes` and from the process table, so a secret exported
      # here would be legible to every process on the box. A key belongs in
      # the environment the tmux server is started from.
      #
      # Walked in the list's own order rather than the environment's, so the
      # preamble stays byte-stable across runs.
      def self.lain_exports(env = ENV) = exports(PANE_ENV, env)

      # Same rules as {.lain_exports}: no secret, the launching shell's value,
      # stable order. The heap settings ride here so every caller that already
      # composes this preamble carries them.
      def self.runtime_exports(env = ENV) = exports(RUNTIME_ENV, env) + heap_exports(env)

      # The measured initial heap sizes; a pane's lain is a fresh process, so it starts with them
      # unless the launching shell already chose its own.
      def self.heap_exports(env = ENV) = exports(HeapEnv::VALUES.keys, HeapEnv.over(env))

      def self.exports(names, env)
        names.filter_map do |name|
          value = env[name]
          "export #{name}=#{Shellwords.escape(value)}; " unless value.to_s.strip.empty?
        end.join
      end
      private_class_method :exports
    end
  end
end
