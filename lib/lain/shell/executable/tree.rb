# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      # A walk below some directories that a test runner would collect from, bounded two ways: it does not enter
      # what a runner skips, and it stops being able to answer once it has listed too many entries, because a
      # huge tree costs more than an unattended call is worth and a half-read one proves nothing.
      class Tree
        # Past this the walk raises {Exceeded}, so a caller reads nil, never a partial list.
        LIMIT = 20_000

        # Raised once more entries were listed than the walk allows.
        class Exceeded < StandardError
        end

        # What a runner passes over below the directories it is handed. A dot directory is never entered by either:
        # pytest's `.*` default, and a glob's `**`, which does not match one. The rest is each runner's own rule,
        # and a directory a runner does enter must not be skipped, since a file the run wrote there would go unseen.
        #
        # @!attribute [r] names
        #   @return [Array<String>] directory names it skips
        # @!attribute [r] suffixes
        #   @return [Array<String>] directory name endings it skips
        # @!attribute [r] virtualenv
        #   @return [Boolean] whether a directory holding pyvenv.cfg is skipped
        Skips = Data.define(:names, :suffixes, :virtualenv)

        # pytest's own `norecursedirs` defaults, and a virtualenv.
        Skips::PYTEST = Skips.new(names: %w[_darcs build CVS dist node_modules venv {arch}].freeze,
                                  suffixes: %w[.egg].freeze, virtualenv: true)
        # rspec's pattern excludes nothing else.
        Skips::RSPEC = Skips.new(names: [].freeze, suffixes: [].freeze, virtualenv: false)

        VIRTUALENV = "pyvenv.cfg"

        # @param stat [Stat]
        # @param limit [Integer] the entries it may list in all
        # @param skips [Skips]
        def initialize(stat:, limit: LIMIT, skips: Skips::PYTEST)
          @stat = stat
          @limit = limit
          @skips = skips
          @listed = 0
          @walked = Set.new
        end

        # @param directory [String] absolute
        # @return [Array<String>] its entries, absolute, sorted; none when it cannot be read
        # @raise [Exceeded]
        def list(directory)
          names = @stat.children(directory)
          @listed += names.size
          raise Exceeded, "more than #{@limit} entries" if @listed > @limit

          names.map { File.join(directory, _1) }
        rescue SystemCallError
          []
        end

        # Lists each directory once, then each of the directories the block names that it may enter.
        #
        # @param roots [Array<String>] absolute
        # @yieldparam directory [String]
        # @yieldparam children [Array<String>]
        # @yieldreturn [Array<String>] the children to go into, of which only the enterable ones are
        # @return [void]
        # @raise [Exceeded]
        def each(roots)
          pending = roots.dup
          while (directory = pending.shift)
            pending.concat(yield(directory, list(directory)).select { enterable?(_1) }) if unwalked?(directory)
          end
        end

        # @param path [String] absolute
        # @return [Boolean] whether its name is one a runner passes over
        def skipped?(path)
          name = File.basename(path)
          name.start_with?(".") || @skips.names.include?(name) || @skips.suffixes.any? { name.end_with?(_1) }
        end

        # @param path [String] absolute
        # @param roots [Array<String>] absolute, the directories walked
        # @return [Boolean] whether {#each} would reach it from one of the roots
        def reaches?(path, roots)
          root = roots.find { path == _1 || path.start_with?("#{_1}/") }
          return false unless root

          parts = path.delete_prefix(root).split("/").reject(&:empty?)
          parts.each_index.none? do |at|
            below = File.join(root, *parts.take(at + 1))
            skipped?(below) || virtualenv?(below)
          end
        end

        private

        def enterable?(path) = !skipped?(path) && directory?(path) && !virtualenv?(path)

        # A directory is listed once, whether named as a path or by its realpath, or reached from another root.
        def unwalked?(directory) = @walked.add?(@stat.real(directory))

        def directory?(path)
          @stat.lstat(path).directory?
        rescue SystemCallError
          false
        end

        def virtualenv?(path)
          return false unless @skips.virtualenv

          @stat.lstat(File.join(path, VIRTUALENV))
          true
        rescue SystemCallError
          false
        end
      end
    end
  end
end
