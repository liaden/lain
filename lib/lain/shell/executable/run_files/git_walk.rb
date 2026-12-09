# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        # Where git finds its repository: a port of setup_git_directory_gently_1's walk, per level a real `.git`
        # directory git accepts, a gitfile or link, the directory itself as a bare git dir, then the parent. What it
        # finds is judged against the roots, so a git dir lain cannot look after reads as {RunFiles::OUTSIDE}.
        class GitWalk
          # @param roots [Array<String>] the project root and any lease; none means nothing is outside
          # @param stat [Stat]
          # @param git_dir [GitDir]
          # @param own_git_dirs [OwnGitDirs]
          def initialize(roots:, stat:, git_dir:, own_git_dirs:)
            @roots = roots
            @stat = stat
            @git_dir = git_dir
            @own_git_dirs = own_git_dirs
            freeze
          end

          # @param from [String] where git starts, absolute
          # @param named [Hash{String=>String}] the paths the call's git-dir and work-tree options named, kept raw
          # @return [Array(String, String, String, String), :none, nil] git dir, common dir (or OUTSIDE), work tree
          #   top and the pointer that led there; :none outside a repository; nil when a pointer cannot be read
          def directories(from, named)
            named.key?("git-dir") ? named_directories(from, named) : git_directories(@stat.real(from))
          end

          private

          def named_directories(from, named)
            dot = File.absolute_path(named.fetch("git-dir"), from)
            return layout(dot, from) if @git_dir.real_directory?(dot)

            linked(dot, from) if exist?(dot)
          end

          # The walk's own `.git` directory keeps the rule it always had; what a pointer names, and a directory that
          # is a git dir without a `.git`, is held to the layout check as well.
          #
          # @return [Array(String, String, String), :none, nil] git dir, common dir and
          #   work tree top; :none outside a repository; nil when the pointer cannot be read
          def git_directories(from)
            dot = File.join(from, ".git")
            return layout(dot, from, pointed: false) if @git_dir.own_directory?(dot)
            return linked(dot, from) if @git_dir.pointer?(dot)
            return layout(from, from) if @git_dir.shaped?(from)

            parent = File.dirname(from)
            parent == from ? :none : git_directories(parent)
          end

          # The gitfile rides along as the 4th member, so a run that wrote it can be held.
          def linked(dot, top)
            gitdir = @stat.directory?(dot) ? @stat.real(dot) : Isolation::GitPointer.target(dot)
            layout(gitdir, top)&.then { [*_1, RunFiles::Pointer.new(dot)] } if gitdir && @stat.directory?(gitdir)
          end

          # Git reads its config from the common dir a `commondir` file names, opened by its real path, so a git dir
          # that holds one is no longer where the config is. A common dir that lies outside the checkout and that no
          # `worktrees` layout vouches for is a config lain cannot look after, so git there is read as unknown. So is
          # a git dir a pointer names outside the checkout, unless it sits in the repository the checkout is part of.
          def layout(gitdir, top, pointed: true)
            common = File.join(gitdir, "commondir")
            return [gitdir, !pointed || vouched_dir?(gitdir) ? gitdir : RunFiles::OUTSIDE, top] unless exist?(common)

            real = real_common(gitdir, common)
            vouched = laid_out?(gitdir, real) || (inside_roots?(real) && (!pointed || vouched_dir?(gitdir)))
            [gitdir, vouched ? real : RunFiles::OUTSIDE, top]
          rescue SystemCallError
            nil
          end

          def real_common(gitdir, common)
            raise Errno::EINVAL, common unless @stat.regular?(common)

            @stat.real(File.absolute_path(File.read(common).sub(Isolation::GitPointer::LINE_END, ""), gitdir))
          end

          # With no root named there is no checkout to leave.
          def inside_roots?(path) = @roots.empty? || @roots.any? { path == _1 || path.start_with?("#{_1}/") }

          def vouched_dir?(gitdir)
            real = @stat.real(gitdir)
            inside_roots?(real) || @own_git_dirs.cover?(real)
          end

          # A linked worktree's git dir is `<common>/worktrees/<name>`, and its common dir is outside its checkout.
          def laid_out?(gitdir, common)
            real = @stat.real(gitdir)
            File.basename(File.dirname(real)) == "worktrees" && File.dirname(real, 2) == common
          end

          def exist?(path)
            @stat.lstat(path)
            true
          rescue SystemCallError
            false
          end
        end
      end
    end
  end
end
