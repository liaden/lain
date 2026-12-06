# frozen_string_literal: true

require "pathname"

module Lain
  module Isolation
    # A {Checkout} held to the repository the walk found, for every reader of a project's files. A call can set
    # `core.worktree` or `core.bare` in its repository's config, which git reads while it finds the repository,
    # so a `-c` pin comes too late and only `--git-dir` with `--work-tree` holds a command to the tree. The top
    # is the nearest `.git` above the directory, found without asking git, since asking reads the same config;
    # `--git-dir` holds git to it, so a `.git` git would skip, such as an empty one, fails the command instead of
    # letting git find a farther repository whose index then names the directory's own paths.
    class WalkedCheckout < Checkout
      GIT_DIR = ".git"
      LANDING_ENV = {
        "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1", "EMAIL" => nil,
        **GitEnv::SCRUB.slice(*GitEnv::IDENTITY_NAMES)
      }.freeze
      SIGNING_OFF = %w[commit.gpgsign=false tag.gpgsign=false].freeze
      private_constant :LANDING_ENV, :SIGNING_OFF

      # The line-ending settings the user's own git config holds, which a landing otherwise cannot read. The tree it
      # rebases was cut under them, so without them every file reads as edited. Both are built-in settings that run
      # nothing. A filter driver is not passed on, since it runs a program: a landing leaves it unset, which can stop
      # a rebase on its own, so a failure says so when a driver is set only in the global config. A key the
      # repository sets itself is left to it. The global file is read alone, so an `include.path` in it is not
      # followed and a setting in an included file is missed. The system config is neither read nor pinned.
      # git normalizes the boolean spellings (yes, 1, on) to true on the read.
      module UserConversion
        KEYS = '^(core\.(autocrlf|eol)|filter\..*\.(clean|smudge|process))$'
        DRIVER = /\Afilter\.(.*)\.(?:clean|smudge|process)\z/m
        # The only values passed on: git fails every command on one it cannot read.
        VALID = { "core.autocrlf" => %w[true false input], "core.eol" => %w[lf crlf native] }.freeze
        # The landing's own env blanks both, so the read puts the caller's back.
        USER_CONFIG = %w[GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM].freeze
        DRIVER_NOTE = "a filter driver (%s) is set only in your global git config, which a landing does not read: " \
                      "if it is what stopped this, set the same filter in the repository's own config, or run the " \
                      "landing outside lain"
        Settings = Data.define(:pins, :bad, :drivers)
        private_constant :KEYS, :DRIVER, :VALID, :USER_CONFIG, :DRIVER_NOTE

        def run(*, **)
          shell = super
          note = Shell::Out.ok?(shell) ? "" : failure_note
          return shell if note.empty?

          Checkout::Done.new(exitstatus: shell.exitstatus, stdout: shell.stdout,
                             stderr: "#{shell.stderr.chomp}\n#{note}")
        end

        private

        def failure_note
          bad = conversion.bad.map do |key, value|
            "lain ignored #{key}=#{value} from your global git config: git refuses it"
          end
          drivers = conversion.drivers
          bad << (DRIVER_NOTE % drivers.join(", ")) unless drivers.empty?
          bad.map { "#{_1}\n" }.join
        end

        def conversion_pins = conversion.pins

        def conversion
          @conversion ||= begin
            global = scoped("--global")
            local = scoped("--local")
            good, bad = global.slice(*VALID.keys).except(*local.keys).partition do |key, value|
              VALID.fetch(key).include?(value.downcase)
            end
            Settings.new(pins: good.map { |key, value| "#{key}=#{value}" }, bad: bad.to_h,
                         drivers: driver_names(global) - driver_names(local))
          end
        end

        def driver_names(settings) = settings.keys.filter_map { |key| key[DRIVER, 1] }.uniq.map { "filter.#{_1}" }

        def scoped(scope)
          shell = Checkout.instance_method(:spawned).bind_call(self, "config", scope, "--type=bool-or-str", "-z",
                                                               "--get-regexp", KEYS,
                                                               env: USER_CONFIG.to_h { [_1, ENV.fetch(_1, nil)] })
          return {} unless Shell::Out.ok?(shell)

          shell.stdout.split("\0").to_h { |entry| entry.split("\n", 2).then { |key, value| [key, value || "true"] } }
        end
      end
      private_constant :UserConversion

      # @param dir [String]
      # @param shell_out_factory [#call]
      # @return [Checkout] a clone or worktree lain cut keeps the pin it already has; anything else is walked
      def self.of(dir, shell_out_factory: Shell::Out.public_method(:new))
        return Checkout.of(dir, shell_out_factory:) if Clone::Guard.enclosing(dir) || registered(dir)

        new(dir, shell_out_factory:)
      end

      # @param dir [String]
      # @param identity [#pins] lazily raising {GitIdentity::Missing}
      # @param shell_out_factory [#call]
      # @return [Checkout] a clone lain cut keeps its own pin and its tamper refusal, which come before the
      #   identity is read; anything else is a {Landing}
      def self.landing(dir, identity:, shell_out_factory: Shell::Out.public_method(:new))
        clone = Clone::Guard.enclosing(dir)
        return ClonedLanding.new(dir, clone:, identity:, shell_out_factory:) if clone

        registration = registered(dir)
        return Landing.new(dir, identity:, shell_out_factory:) unless registration

        LeasedLanding.new(dir, registration:, identity:, shell_out_factory:)
      end

      def self.registered(dir) = Worktree::Registration.enclosing(dir)
      private_class_method :registered

      # @return [String, nil] the nearest directory above this one holding a `.git`, as the pin names it
      def top = repository_top

      private

      # Looked for at each command, so a repository made after this object was is seen.
      def spawned(*, **)
        super(*pin, *, **)
      end

      def pin
        top = repository_top
        top ? ["--git-dir=#{File.join(top, GIT_DIR)}", "--work-tree=#{top}"] : []
      end

      # Real, as git judges the directory it runs in, so a directory reached through a link finds the same top.
      def repository_top
        Pathname(File.realpath(@dir)).ascend.find { _1.join(GIT_DIR).exist? }&.to_s
      rescue SystemCallError
        nil
      end

      # A {WalkedCheckout} for a command that writes history: neither the user's nor the system's git config is
      # read, and the identity is pinned on the command line with signing off, so a global hook, signing program
      # or merge setting cannot change a landing. The repository's own config and hooks still apply.
      class Landing < WalkedCheckout
        include UserConversion

        # @param dir [String]
        # @param identity [#pins]
        # @param shell_out_factory [#call]
        def initialize(dir, identity:, shell_out_factory: Shell::Out.public_method(:new))
          super(dir, shell_out_factory:, env: LANDING_ENV)
          @identity = identity
        end

        private

        # Asked at each command, so a missing identity stops it before git is spawned.
        def spawned(*, pins: [], **)
          super(*, pins: [*@identity.pins, *SIGNING_OFF, *conversion_pins, *pins], **)
        end
      end

      # {Landing}'s config and identity pins inside a clone lain cut, where {Clone::Guarded} still pins the
      # clone's own git dir and refuses a tampered clone before the identity is asked for.
      class ClonedLanding < Clone::Guarded
        include UserConversion

        # @param dir [String]
        # @param clone [String] the clone lain cut
        # @param identity [#pins]
        # @param shell_out_factory [#call]
        def initialize(dir, clone:, identity:, shell_out_factory:)
          super(dir, clone:, shell_out_factory:, env: LANDING_ENV)
          @identity = identity
        end

        private

        def spawned(*, pins: [], **)
          super(*, pins: [*@identity.pins, *SIGNING_OFF, *conversion_pins, *pins], **)
        end

        # A call writes the clone's config, so only the hooks directory lain's record names may run.
        def hook_pins
          hooks = File.readlines(Clone::Guard.record(@clone), chomp: true)[1].to_s
          hooks.empty? ? SealedGit::HOOKS_OFF : ["core.hooksPath=#{hooks}"]
        end
      end

      # {Landing}'s config and identity pins inside a worktree lain cut. Hooks run, as they do in a landing, unless
      # the path to them is relative or inside the tree, where a child writes them.
      class LeasedLanding < Worktree::Leased
        include UserConversion

        # @param dir [String]
        # @param registration [Worktree::Registration]
        # @param identity [#pins]
        # @param shell_out_factory [#call]
        def initialize(dir, registration:, identity:, shell_out_factory:)
          super(dir, registration:, shell_out_factory:, env: LANDING_ENV)
          @identity = identity
          @top = registration.path
        end

        private

        def spawned(*, pins: [], **)
          super(*, pins: [*@identity.pins, *SIGNING_OFF, *conversion_pins, *pins], **)
        end

        # Off while the config is asked, which is why the pin itself is the last value answered.
        def hook_pins
          return @hook_pins if @hook_pins

          @hook_pins = SealedGit::HOOKS_OFF
          asked = spawned("config", "--type=path", "-z", "--get-all", "core.hooksPath")
          return @hook_pins unless Shell::Out.ok?(asked)

          @hook_pins = safe_hooks?(asked.stdout.split("\0")[...-1].last) ? [] : SealedGit::HOOKS_OFF
        end

        def safe_hooks?(path)
          return true if path.nil?

          File.absolute_path?(path) && !Lain::Landing.under?(Paths.resolved(path), Paths.resolved(@top))
        end
      end
    end
  end
end
