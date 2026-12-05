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
    class KnownPaths
      BEFORE = "(?<![A-Za-z0-9+/_-])"
      AFTER = "(?![A-Za-z0-9+_-])"
      private_constant :BEFORE, :AFTER

      # @param paths [Paths]
      # @return [KnownPaths] the lease root and the sandbox directories the session's state home and runtime dir name
      def self.of(paths)
        new([lease_root(paths), File.join(paths.state_home, "research"),
             File.join(paths.state_home, "sandbox"), File.join(paths.runtime_dir, "sandbox")])
      end

      # @param paths [Paths]
      # Asked through a placeholder key, since the project's own key would make the disk resolve a root.
      # @return [String] the directory every project's worktree leases sit under
      def self.lease_root(paths) = File.dirname(paths.container("worktrees", key: "lease"))
      private_class_method :lease_root

      # @param directories [Array<String>] absolute paths, matched exactly
      def initialize(directories)
        @directories = directories.map(&:-@).freeze
        listed = @directories.uniq.sort_by { -_1.bytesize }.map { Regexp.escape(_1.b) }
        @pattern = listed.empty? ? nil : Regexp.new("#{BEFORE}(?:#{listed.join("|")})#{AFTER}".b, Regexp::NOENCODING).freeze
        freeze
      end

      # @yieldparam directory [String]
      # @return [KnownPaths] the same directories as the block spells them, as an aliased body spells them
      def map(&block) = self.class.new(@directories.map(&block))

      # @param bytes [String] binary text
      # @return [String] the same length, each known path replaced by spaces
      def blank(bytes) = @pattern ? bytes.gsub(@pattern) { " " * Regexp.last_match(0).bytesize } : bytes

      # Blanks nothing, for a scan with no session behind it.
      NONE = new([])
    end
  end
end
