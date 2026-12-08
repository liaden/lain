# frozen_string_literal: true

module Lain
  module Sandbox
    # The files that run or steer something later as the human: CI config, hooks, agent config, build inputs and
    # git's own hooks and config. One list answers both which of them exist under a root and whether a relative
    # path is one; it reads the landing flags' and the toolchains' constants, so a name added there reaches here.
    module RunLater
      # The resolved git directories of a checkout; the caller resolves them, this unit parses no git pointer.
      GitDirs = Data.define(:common, :gitdir)

      LandedFlags = Isolation::MergeCoordinator::LandedFlags
      # Relative to the root: files a later shell, hook or toolchain run reads and acts on. The lain dir a later session
      # reads is sealed too, at the path `ProjectDir` owns.
      SEALED = [".envrc", ".pre-commit-config.yaml", *Toolchains::Rust::TOOLCHAIN_FILES, ".cargo/config.toml",
                ".cargo/config", Toolchains::Mise::TOOL_VERSIONS, *Toolchains::Mise::CONFIGS].freeze
      ALTERNATES = Regexp.union(GitConfig::ALTERNATES)
      GIT_STATE = %r{\A\.git(?:\z|/(?:hooks|config|config\.worktree|commondir|modules|worktrees)(?:/|\z)|
        /objects/info/#{ALTERNATES}\z)}x
      PATTERNS = [LandedFlags::CI_CONFIG, LandedFlags::HOOKS, LandedFlags::AGENT_CONFIG, GIT_STATE].freeze

      # @param root [String] absolute checkout root
      # @param git [GitDirs, nil] nil reads only a `.git` directory's own hooks and config
      # @return [Array<String>] existing absolute paths, a dangling link included; a directory match such as
      #   `.github` or `.githooks` comes back as the directory, not the files in it
      # @raise [SystemCallError] when `root` does not exist
      def self.under(root, git: nil)
        (named_children(root) + sealed(root) + git_paths(root, git)).select { exist?(_1) }.uniq
      end

      # @param relative [String] a path relative to the root
      def self.match?(relative)
        shown = relative.scrub
        PATTERNS.any? { _1.match?(shown) } || SEALED.include?(relative)
      end

      def self.named_children(root)
        (Dir.children(root) - [".git"]).filter_map do |name|
          path = File.join(root, name)
          path if match?(File.directory?(path) ? "#{name}/" : name)
        end
      end

      def self.sealed(root) = SEALED.map { File.join(root, _1) }

      def self.git_paths(root, git)
        return resolved(root, git) if git

        dot_git = File.join(root, ".git")
        File.directory?(dot_git) ? %w[hooks config].map { File.join(dot_git, _1) } : []
      end

      def self.resolved(root, git) = GitConfig.git_names(root, git.common, git.gitdir)

      def self.exist?(path) = File.exist?(path) || File.symlink?(path)

      private_class_method :named_children, :sealed, :git_paths, :resolved, :exist?
    end
  end
end
