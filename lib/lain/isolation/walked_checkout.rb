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

      # @param dir [String]
      # @param shell_out_factory [#call]
      # @return [Checkout] a clone lain cut keeps the pin it already has; anything else is walked
      def self.of(dir, shell_out_factory: Shell::Out.public_method(:new))
        return Checkout.of(dir, shell_out_factory:) if Clone::Guard.enclosing(dir)

        new(dir, shell_out_factory:)
      end

      # @param dir [String]
      # @param identity [#pins] lazily raising {GitIdentity::Missing}
      # @param shell_out_factory [#call]
      # @return [Landing]
      def self.landing(dir, identity:, shell_out_factory: Shell::Out.public_method(:new))
        Landing.new(dir, identity:, shell_out_factory:)
      end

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
        ENV_OFF = {
          "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1",
          "GIT_AUTHOR_NAME" => nil, "GIT_AUTHOR_EMAIL" => nil, "GIT_AUTHOR_DATE" => nil,
          "GIT_COMMITTER_NAME" => nil, "GIT_COMMITTER_EMAIL" => nil, "GIT_COMMITTER_DATE" => nil, "EMAIL" => nil
        }.freeze
        SIGNING_OFF = %w[commit.gpgsign=false tag.gpgsign=false].freeze
        private_constant :ENV_OFF, :SIGNING_OFF

        # @param dir [String]
        # @param identity [#pins]
        # @param shell_out_factory [#call]
        def initialize(dir, identity:, shell_out_factory: Shell::Out.public_method(:new))
          super(dir, shell_out_factory:, env: ENV_OFF)
          @identity = identity
        end

        private

        # Asked at each command, so a missing identity stops it before git is spawned.
        def spawned(*, pins: [], **)
          super(*, pins: [*@identity.pins, *SIGNING_OFF, *pins], **)
        end
      end
    end
  end
end
