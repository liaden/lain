# frozen_string_literal: true

require "rbconfig"

module Lain
  module Sandbox
    # The host's toolchains, bound read-only where they really are, so a host update is seen on the next call. Only
    # install dirs are bound: the homes they sit in hold credentials and settings that list the human's projects.
    # Discovery reads files and never runs rustup or mise, since either may install what a project's file names.
    class Toolchains
      include Part

      # The homes the host may have moved, which a command inside would not find at their defaults.
      HOMES = %w[CARGO_HOME RUSTUP_HOME].freeze
      # Every name {#env} can set.
      ENV_NAMES = [*HOMES, "PATH", "RUSTUP_TOOLCHAIN"].freeze

      # A toolchain the project names, or a dir the host does, that cannot be bound as it is named.
      class Refused < Error
        # What ends a line in some terminals, beyond the controls.
        ENDS = /[\u2028\u2029]/

        # A pin's bytes are the model's to choose, so none reaches a terminal as it was written, and none starts a
        # line that would read as lain's. The parser's message is lain's own layout around 1 line of them.
        # @param message [#to_s]
        # @param parsed [#to_s] the TOML parser's message, which keeps its newlines
        def initialize(message = nil, parsed: nil)
          super(Utf8.escaped(message, also: ENDS) + Utf8.escaped(parsed, keep: "\n", also: ENDS))
        end
      end

      # The whole prefix also holds what the human's other users keep beside it.
      LINUXBREW = "/home/linuxbrew/.linuxbrew"
      # A formula's data and its config, which can hold a password.
      LINUXBREW_MASKED = %w[var etc].freeze
      SYSTEM_PATH = %w[/usr/bin /bin].freeze
      PRE_COMMIT = "pre-commit"

      # @param env [#to_h] the host env, where the toolchains are looked for
      # @param root [String] the checkout, absolute
      # @param home [String] the user's home, which the sandbox hides
      # @return [Toolchains]
      # @raise [Refused] when the project names a toolchain that is not installed, or a dir must not be bound
      def self.discover(env:, root:, home: env.to_h["HOME"] || Dir.home)
        host = Host.new(env, home).checked
        project = landed(root) || root
        guard = Guard.new(home: host.home, root:, tmpdir: host.value("TMPDIR"),
                          held: [host.cargo, host.rustup, host.installs, host.uv_tools])
        new(host:, guard:, rust: Rust.new(host:, root: project, guard:).dir, mise: Mise.new(host:, root: project).dirs)
      end

      # @param names [Array<String>] joined
      # @return [String, nil] the real path; nil where nothing is there or no path could be
      def self.landed(*names)
        File.realpath(File.join(*names))
      rescue SystemCallError, ArgumentError, EncodingError
        nil
      end

      # A name out of a project's file is model-writable, so one that lands anywhere but directly in the parent
      # names nothing.
      #
      # @param parent [String]
      # @param name [String]
      # @return [String, nil] the dir, as it is spelled
      def self.child(parent, name)
        real = landed(parent, name)
        File.join(parent, name) if real && File.dirname(real) == landed(parent) && File.directory?(real)
      end

      # @param host [Host]
      # @param guard [Guard]
      # @param rust [String, nil] the active toolchain's dir
      # @param mise [Array<String>] the dir of each pinned install
      def initialize(host:, guard:, rust:, mise:)
        @guard = guard
        @hidden = [*Argv::TMPFS_ROOTS, host.home].freeze
        first = [*mise, RbConfig::CONFIG.fetch("prefix")].filter_map { real(_1) }
        last = [pre_commit(host)].filter_map { real(_1) }
        bind(first + [cargo_bin(host), rust, *last].filter_map { real(_1) })
        @env = { **host.moved, **named(rust), "PATH" => path(first, host.path, last) }.freeze
        freeze
      end

      # @param _call [#checkout]
      # @return [Array<String>]
      def binds(_call) = @installs.flat_map(&:words)

      # @param _call [#checkout]
      # @return [Hash{String => String}]
      def env(_call) = @env

      private

      # One dir the sandbox shows already needs no bind, and is still refused where a command can write it.
      def real(path)
        return unless path

        landing = self.class.landed(path)
        landing && (hidden?(landing) ? @guard.admit(path) : @guard.unwritten(path))
      end

      def hidden?(path) = @hidden.any? { Landing.under?(path, _1) }

      def bind(dirs)
        @dirs = dirs.uniq.select { hidden?(_1) }.freeze
        brew = real(LINUXBREW)
        @installs = [*(Install.new(brew, masked: LINUXBREW_MASKED) if brew), *@dirs.map { Install.new(_1) }]
                    .each(&:checked).freeze
        @dirs = [*@dirs, *brew].freeze
      end

      # A cargo somewhere else may sit among the human's own scripts.
      def cargo_bin(host)
        found = host.find("cargo") || host.find("rustup")
        bin = File.join(host.cargo, "bin")
        bin if found && self.class.landed(File.dirname(found)) == self.class.landed(bin)
      end

      def pre_commit(host)
        program = host.find(PRE_COMMIT)&.then { self.class.landed(_1) }
        tool = self.class.child(host.uv_tools, PRE_COMMIT)
        tool if program && tool && Landing.under?(program, self.class.landed(tool))
      end

      # pre-commit comes last, because its dir also holds a python that must not stand in for the system's.
      def path(first, host, last)
        [*programs(first), *shown(host), *SYSTEM_PATH, *programs(last)].uniq.join(File::PATH_SEPARATOR)
      end

      # A tool with no bin keeps its programs at the top of its install.
      def programs(dirs) = dirs.map { |dir| [File.join(dir, "bin"), dir].find { File.directory?(_1) } }

      def named(rust) = rust ? { "RUSTUP_TOOLCHAIN" => File.basename(self.class.landed(rust)) } : {}

      # A hidden entry would be absent inside, and a relative or a writable one would run what a command put there.
      def shown(entries)
        entries.select { _1.start_with?("/") }.filter_map { self.class.landed(_1) }.select do |dir|
          !@guard.writable?(dir) && (!hidden?(dir) || @dirs.any? { Landing.under?(dir, _1) })
        end
      end
    end
  end
end
