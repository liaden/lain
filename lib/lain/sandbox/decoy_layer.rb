# frozen_string_literal: true

require "fileutils"
require "find"
require "tmpdir"

module Lain
  module Sandbox
    # A lease's decoys as a read-only layer of its overlay, above the lease's own tree: each masked file's decoy at
    # its path in the lease, so the merged view reads the decoy and no bind mount has to be pinned beneath the
    # overlay. Each directory on the way takes the lease's own mode, since the merged directory shows the top layer's.
    class DecoyLayer
      # What a call with no decoys in the overlay is given: no layer and nothing masked.
      class None
        def initialize = freeze

        # @return [Array<String>] no words
        def words = []

        # @return [Array<String>] no paths
        def masked = []

        # @return [Array<String>] no bytes
        def served = []

        # @return [void]
        def remove = nil
      end

      NONE = None.new

      # @param root [String] the lease's checkout, absolute and real
      # @param files [Array<Array(String, String)>] each masked file inside it and the bytes it reads as
      # @param tmp [String] where the layer is made, beside no lease or upper, since overlayfs refuses nested layers
      # @return [DecoyLayer, None]
      def self.build(root:, files:, tmp: Dir.tmpdir)
        return NONE if files.empty?

        new(Dir.mktmpdir("lain-decoy-layer", tmp), root, files)
      end

      # @return [Array<String>] each masked file, relative to the lease's checkout
      attr_reader :masked

      # An empty decoy is left out, since the call's own empty files are far commoner than a copied decoy.
      #
      # @return [Array<String>] each non-empty decoy's bytes
      attr_reader :served

      # @param dir [String] empty, and filled here
      # @param root [String]
      # @param files [Array<Array(String, String)>]
      def initialize(dir, root, files)
        @dir = dir
        @root = root
        @made = []
        @masked = files.map { |path, bytes| put(path, bytes) }.freeze
        @served = files.map(&:last).reject(&:empty?).uniq.freeze
        @made.reverse_each { File.chmod(File.stat(File.join(@root, _1)).mode & 0o7777, File.join(@dir, _1)) }
      end

      # @return [Array<String>] the layer as one more source of the overlay, above the lease's own
      def words = ["--overlay-src", @dir]

      # A directory may have taken a read-only mode from the lease, which rm_rf would skip without a word.
      #
      # @return [void]
      def remove
        Find.find(@dir) { File.chmod(0o700, _1) if File.lstat(_1).directory? }
        FileUtils.rm_rf(@dir)
      rescue Errno::ENOENT
        nil
      end

      private

      def put(path, bytes)
        relative = path.delete_prefix("#{@root}/")
        directories(File.dirname(relative))
        File.binwrite(File.join(@dir, relative), bytes)
        File.chmod(0o400, File.join(@dir, relative))
        relative
      end

      def directories(relative)
        return if relative == "."

        directories(File.dirname(relative))
        made = File.join(@dir, relative)
        return if File.directory?(made)

        Dir.mkdir(made, 0o700)
        @made << relative
      end
    end
  end
end
