# frozen_string_literal: true

module Lain
  class Sensitivity
    # The literal directories lain itself puts a lease or a sandbox unit under, so a scan can
    # step over them. A run of path segments is judged whole, and one segment that is not a
    # word (a project directory named `MyProj`) makes the hex ids lain mints beside it read as a
    # key. The exemption is by exact value, never by shape: base64 holds `/`, so cutting a run at
    # its slashes would let a secret through in pieces.
    #
    # A path is blanked only where a path ends: another token character glued behind it, or
    # another one before it, means the text is not that path and is scanned as it stands.
    #
    # The project root is not blanked but handed to the entropy arm as its segments, since a
    # command names the checkout under spellings no exact value covers: an aliased home, a glob.
    class KnownPaths
      BEFORE = "(?<![A-Za-z0-9+/_-])"
      AFTER = "(?![A-Za-z0-9+_-])"
      private_constant :BEFORE, :AFTER

      # @param paths [Paths]
      # @param root [String, nil] the project root, whose segments the entropy arm reads as words
      # @return [KnownPaths] the lease root and the sandbox directories the session's state home and runtime dir name
      def self.of(paths, root: nil)
        new([lease_root(paths), File.join(paths.state_home, "research"),
             File.join(paths.state_home, "sandbox"), File.join(paths.runtime_dir, "sandbox")], root:)
      end

      # @param paths [Paths]
      # Asked through a placeholder key, since the project's own key would make the disk resolve a root.
      # @return [String] the directory every project's worktree leases sit under
      def self.lease_root(paths) = File.dirname(paths.container("worktrees", key: "lease"))
      private_class_method :lease_root

      # @return [Array<String>] the project root's segments, each once, BINARY
      attr_reader :root_segments

      # @param directories [Array<String>] absolute paths, matched exactly
      # @param root [String, nil] the project root
      def initialize(directories, root: nil)
        @directories = directories.map(&:-@).freeze
        @root = root&.to_s&.-@
        @root_segments = @root.to_s.b.split("/").reject(&:empty?).uniq.map(&:-@).freeze
        @pattern = pattern_of(@directories)
        freeze
      end

      # @yieldparam directory [String]
      # @return [KnownPaths] the same directories as the block spells them, as an aliased body spells them, over
      #   the same root
      def map(&block) = self.class.new(@directories.map(&block), root: @root)

      # @return [Hash{Symbol => Object}] the directories and the root, as a digest of what a scan steps over reads them
      def to_h = { directories: @directories, root: @root }

      # @param bytes [String] binary text
      # @return [String] the same length, each known path replaced by spaces
      def blank(bytes) = @pattern ? bytes.gsub(@pattern) { " " * Regexp.last_match(0).bytesize } : bytes

      def pattern_of(directories)
        listed = directories.uniq.sort_by { -_1.bytesize }.map { Regexp.escape(_1.b) }
        listed.empty? ? nil : Regexp.new("#{BEFORE}(?:#{listed.join("|")})#{AFTER}".b, Regexp::NOENCODING).freeze
      end
      private :pattern_of

      # Blanks nothing, for a scan with no session behind it.
      NONE = new([])
    end
  end
end
