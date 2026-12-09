# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        # A port of `is_git_directory` (git 2.55 setup.c): a HEAD git can read, and objects and refs it can search
        # in the common dir, which a `commondir` file moves. The walk uses it for a `.git` directory and for a
        # directory that is a git dir itself, so it stops where `setup_git_directory_gently_1` does.
        class GitDir
          # @param stat [Stat]
          def initialize(stat:)
            @stat = stat
            freeze
          end

          # @param directory [String] absolute
          # @return [Boolean]
          def shaped?(directory)
            common = common(directory)
            !common.nil? && valid_head?(File.join(directory, "HEAD")) &&
              %w[objects refs].all? { @stat.searchable?(File.join(common, _1)) }
          rescue SystemCallError
            false
          end

          # A link is judged as the pointer it is: only a real directory is a `.git` directory.
          #
          # @param path [String]
          # @return [Boolean]
          def real_directory?(path)
            @stat.lstat(path).directory?
          rescue SystemCallError
            false
          end

          # git takes a real `.git` directory only when it passes is_git_directory, and dies on a commondir it
          # cannot read; any other one is walked past.
          #
          # @param dot [String] a `.git` path
          # @return [Boolean]
          def own_directory?(dot) = real_directory?(dot) && accepted?(dot)

          # A gitfile is a pointer, a link to one as well. So is a link to a git dir; a link to anything else is
          # walked past, as git does when `.git` is no git dir, to the directory itself as a bare one and then the
          # parent.
          #
          # @param dot [String] a `.git` path
          # @return [Boolean]
          def pointer?(dot)
            return false if !exist?(dot) || real_directory?(dot)

            !@stat.lstat(dot).symlink? || @stat.regular?(dot) || accepted?(@stat.real(dot))
          end

          private

          def accepted?(directory) = shaped?(directory) || unreadable_common?(directory)

          def unreadable_common?(directory)
            file = File.join(directory, "commondir")
            exist?(file) && (!@stat.regular?(file) || !File.readable?(file))
          end

          # @return [String, nil] nil when a `commondir` is there and is no plain file to read
          def common(directory)
            file = File.join(directory, "commondir")
            return directory unless exist?(file)
            return unless @stat.regular?(file)

            File.absolute_path(File.read(file).sub(Isolation::GitPointer::LINE_END, ""), directory)
          end

          # validate_headref reads at most 255 bytes, and the leading hex of a sha and nothing after it.
          def valid_head?(path)
            return File.readlink(path).start_with?("refs/") if @stat.lstat(path).symlink?

            @stat.regular?(path) && File.read(path, 255).to_s.match?(%r{\A(?:ref:\s*refs/|\h{40})})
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
