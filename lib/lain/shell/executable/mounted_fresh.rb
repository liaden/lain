# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      # Freshness for a container: every command starts a new one, so only a mounted path can have changed.
      class MountedFresh
        # @param mounts [Array<String>] realpaths
        # @param host [#fresh?, #vetted?]
        def initialize(mounts:, host:)
          @mounts = mounts.map { |mount| mount.chomp("/") }.freeze
          @host = host
        end

        # @param path [String]
        # @return [Boolean]
        def fresh?(path) = mounted?(path) && @host.fresh?(path)

        # @param path [String]
        # @return [Boolean]
        def vetted?(path) = mounted?(path) && @host.vetted?(path)

        # @param deep [Array<String>]
        # @param shallow [Array<String>]
        # @param skips [Tree::Skips]
        # @return [Array<String>, nil] what the host lineage wrote under them
        def written_under(deep, shallow = [], skips = Tree::Skips::PYTEST) = @host.written_under(deep, shallow, skips)

        private

        def mounted?(path) = @mounts.any? { |mount| path == mount || path.start_with?("#{mount}/") }
      end
    end
  end
end
