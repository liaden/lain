# frozen_string_literal: true

module Lain
  module Sandbox
    # The files that run or steer something later as the human: CI config, hooks, agent config, build inputs and
    # git's own hooks and config. One list answers both which of them exist under a root and whether a relative
    # path is one; it reads the landing flags' and the toolchains' constants, so a name added there reaches here.
    module RunLater
      LandedFlags = Isolation::MergeCoordinator::LandedFlags
      # Relative to the root: files a later shell, hook or toolchain run reads and acts on. The lain dir a later session
      # reads is sealed too, at the path `ProjectDir` owns.
      SEALED = [".envrc", ".pre-commit-config.yaml", *Toolchains::Rust::TOOLCHAIN_FILES, ".cargo/config.toml",
                ".cargo/config", Toolchains::Mise::TOOL_VERSIONS, *Toolchains::Mise::CONFIGS].freeze
      GIT_DIRS = Regexp.union(GitLayout.tagged(:hooks, :config, :redirect, :modules, :worktrees))
      GIT_FILES = Regexp.union(GitLayout.tagged(:objects))
      GIT_STATE = %r{\A\.git(?:\z|/#{GIT_DIRS}(?:/|\z)|/#{GIT_FILES}\z)}
      GIT_OWN = (GitLayout.tagged(:hooks, :config) & GitLayout.tagged(:shared)).freeze
      PATTERNS = [LandedFlags::CI_CONFIG, LandedFlags::HOOKS, LandedFlags::AGENT_CONFIG, GIT_STATE].freeze

      # @param root [String] absolute checkout root
      # @param git [GitLayout, nil] nil reads only a `.git` directory's own hooks and config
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
        return git.run_later if git

        dot_git = File.join(root, ".git")
        File.directory?(dot_git) ? GIT_OWN.map { File.join(dot_git, _1) } : []
      end

      def self.exist?(path) = File.exist?(path) || File.symlink?(path)

      private_class_method :named_children, :sealed, :git_paths, :exist?
    end
  end
end
