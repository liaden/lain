# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      # A path as the directories on its way, from the top. Every call asks these of every mount, so none allocates
      # where it need not: nearly every path is clean, and cleaning 1 costs more than judging it.
      module Steps
        ENDS = %w[/. /..].freeze
        WITHIN = %w[/./ /../].freeze

        # @param path [String]
        # @return [Boolean]
        def self.unclean?(path)
          return false if path == File::SEPARATOR

          path.end_with?("/") || path.include?("//") || (path.include?("/.") && dotted?(path))
        end

        def self.dotted?(path) = path.end_with?(*ENDS) || WITHIN.any? { path.include?(_1) }
        private_class_method :dotted?

        # @param path [String] absolute
        # @return [String]
        def self.clean(path) = unclean?(path) ? Landing.lexical(path) : path

        # @param path [String] absolute and clean
        # @param base [String] absolute and clean
        # @return [Boolean] whether the path is strictly beneath the base
        def self.beneath?(path, base)
          return path != base if base == File::SEPARATOR

          path.size > base.size && path.start_with?(base) && path[base.size] == File::SEPARATOR
        end

        # @param path [String] absolute and clean, and not the root
        # @return [String] the directory it is in
        def self.above(path) = path[0, [path.rindex(File::SEPARATOR), 1].max]

        # @param path [String] absolute and clean
        # @return [Array<String>] each directory strictly above the path
        def self.to(path)
          return [] if path == File::SEPARATOR

          found = [File::SEPARATOR]
          at = 0
          found << path[0, at] while (at = path.index(File::SEPARATOR, at + 1))
          found
        end

        # @param base [String] absolute and clean
        # @param path [String] beneath it
        # @return [Array<String>] each directory strictly between the 2
        def self.between(base, path) = to(path).select { beneath?(_1, base) }
      end
    end
  end
end
