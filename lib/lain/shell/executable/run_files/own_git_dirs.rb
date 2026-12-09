# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        # The git dirs of the repository the roots belong to, which hold a submodule's git dir. Only a real `.git`
        # directory, or a worktree git dir laid out under one, is believed: a gitfile or a link would vouch for the
        # very git dir it names.
        class OwnGitDirs
          # @param roots [Array<String>]
          # @param stat [Stat]
          def initialize(roots:, stat:)
            @roots = roots
            @stat = stat
          end

          # @param real [String] a real path
          # @return [Boolean] whether it lies in one of them
          def cover?(real) = covering(real).any?

          # A gitfile a run can write, so it is the file to hold when the run did.
          #
          # @param real [String] a real path
          # @return [Array<Pointer>] the gitfiles it is believed through; none where a `.git` directory vouches
          def gitfiles(real) = covering(real).filter_map(&:last).uniq

          private

          def covering(real) = dirs.select { |dir, _| real == dir || real.start_with?("#{dir}/") }

          def dirs = @dirs ||= @roots.flat_map { from(_1) }.uniq

          def from(directory)
            dot = File.join(directory, ".git")
            return own(dot) if real_directory?(dot)
            return worktree(dot) if exist?(dot)

            parent = File.dirname(directory)
            parent == directory ? [] : from(parent)
          rescue SystemCallError
            []
          end

          def own(dot) = exist?(File.join(dot, "commondir")) ? [] : [[@stat.real(dot), nil]]

          def worktree(dot)
            return [] if @stat.lstat(dot).symlink?

            gitdir = Isolation::GitPointer.target(dot)
            common = common_of(@stat.real(gitdir)) if gitdir
            common ? [@stat.real(gitdir), common].map { [_1, Pointer.new(dot)] } : []
          end

          # @return [String, nil] the `.git` directory the worktree git dir is laid out under, as git lays it out
          def common_of(gitdir)
            file = File.join(gitdir, "commondir")
            return unless @stat.regular?(file)

            common = @stat.real(File.absolute_path(File.read(file).sub(Isolation::GitPointer::LINE_END, ""), gitdir))
            common if File.basename(File.dirname(gitdir)) == "worktrees" && File.dirname(gitdir, 2) == common &&
                      File.basename(common) == ".git" && @stat.directory?(common)
          end

          # lstat, because a link is a pointer: believing one would vouch for the git dir it names.
          def real_directory?(path)
            @stat.lstat(path).directory?
          rescue SystemCallError
            false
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
