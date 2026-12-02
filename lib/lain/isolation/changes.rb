# frozen_string_literal: true

require "digest"

module Lain
  module Isolation
    # What a lease's `status` says changed, less what only a conversion changed. {SealedGit} compares raw bytes, so a
    # file a checkout converted differs from its blob though nobody edited it. Each such path is settled by what the
    # cut recorded for a filter driver ({Baseline}) or by git's built-in conversions ({Conversion}); anything else,
    # a staged change or another mode included, is a change.
    module Changes
      STATUS = %w[status --porcelain=v2 -z --no-renames].freeze

      # A tracked file whose content alone differs, and only in the working copy: 1 mode and 1 blob, in HEAD and index.
      CONTENT = /\A1 .. N\.\.\. (\d+) \1 \1 (\h+) \2 (.+)\z/mn
      DIGESTS = { 40 => Digest::SHA1, 64 => Digest::SHA256 }.freeze
      private_constant :CONTENT, :DIGESTS

      Entry = Data.define(:name, :mode, :blob)

      # @param path [String] a lease's checkout
      # @param listed [String] what {STATUS} printed there
      # @param tree [Checkout] how lain runs git there
      # @return [Boolean] whether anything differs from HEAD but by a conversion
      def self.any?(path, listed, tree)
        entries = entries(listed)
        return true unless entries.size == listed.b.split("\0").size

        recorded = Baseline.at(path)
        rest = entries.reject { recorded.accounts_for?(_1) }
        !rest.empty? && !tree.converted?(rest)
      end

      # @param listed [String] what {STATUS} printed
      # @return [Array<Entry>] each file whose content alone differs
      def self.entries(listed)
        listed.b.split("\0").filter_map { CONTENT.match(_1) }.map { Entry.new(name: _1[3], mode: _1[1], blob: _1[2]) }
      end

      # Hashed in process as git hashes a blob, and never through a link: a path is bytes a child chose.
      #
      # @param path [String] a lease's checkout
      # @param name [String] a path in it
      # @param width [Integer] how many digits the repository's ids have
      # @return [String, nil] the id its raw bytes have, or nil for no regular file
      def self.seen(path, name, width) = bytes(path, name)&.then { id(_1, width) }

      # @return [String, nil] a regular file's raw bytes
      def self.bytes(path, name)
        file = File.join(path.b, name)
        File.binread(file) if File.lstat(file).file?
      rescue SystemCallError
        nil
      end

      # @return [String, nil] the id git gives a blob of those bytes
      def self.id(bytes, width) = DIGESTS[width]&.hexdigest("blob #{bytes.bytesize}\0".b + bytes)
    end
  end
end
