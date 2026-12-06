# frozen_string_literal: true

module Lain
  module Sandbox
    # The one git config a sandboxed command reads: the author a landing commit carries and nothing else, so no
    # global hook, signing key or `hooksPath` of the user's reaches it and a commit made inside names the same
    # author as a landing. The file is lain's own and is bound read-only, so the sandbox cannot widen it.
    class GitIdentity
      include Part

      # What a root with no git directory gets, which has no commit to author.
      class None
        include Part

        def initialize = freeze
      end

      # @param root [String] the checkout, absolute
      # @param paths [Paths] where the identity file is kept
      # @param identity [#read] answers the author for a directory, as {Isolation::GitIdentity.read}
      # @param journal [#<<] where an author that is not set is said
      # @return [GitIdentity, None] {None} where `root` holds no `.git`
      def self.for(root:, paths:, identity: Isolation::GitIdentity, journal: Channel::Null.instance)
        return None.new unless File.exist?(File.join(root, ".git"))

        new(root:, path: paths.container("git-identity", key: "#{paths.project_hash(root)}.gitconfig"), identity:,
            journal:)
      end

      # @param root [String]
      # @param path [String] where the file is written
      # @param identity [#read]
      # @param journal [#<<]
      def initialize(root:, path:, identity:, journal:)
        @journal = journal
        @root = root
        @path = path
        @identity = identity
      end

      # Read here, once, since the author of a landing is read once too. An author that is not set still gets the
      # file, empty of one, so the host's own config stays out and a commit fails as it does on the host.
      #
      # @return [void]
      def start
        AtomicFile.write(@path, section(author), mode: 0o644)
      end

      # @param _call [#checkout]
      # @return [Array<String>]
      def binds(_call) = ["--ro-bind", @path, @path]

      # @param _call [#checkout]
      # @return [Hash{String => String}]
      def env(_call) = { "GIT_CONFIG_GLOBAL" => @path, "GIT_CONFIG_NOSYSTEM" => "1" }

      private

      def author
        @identity.read(@root)
      rescue Isolation::GitIdentity::Missing => e
        @journal << Telemetry::CapabilityDegraded.new(capability: :git_identity, requirer: self.class.name,
                                                      provider: e.message)
        nil
      end

      def section(author)
        return "" unless author

        "[user]\n\tname = #{quoted(author.name)}\n\temail = #{quoted(author.email)}\n"
      end

      # `#` and `;` begin a comment in an unquoted value.
      def quoted(value) = %("#{value.gsub(/["\\]/) { "\\#{_1}" }}")
    end
  end
end
