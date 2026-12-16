# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"

module Lain
  module Sandbox
    # What a project was granted to leave its sandbox for, in a file of the project's state that is only added to.
    # Every chat of the project reads the 1 file, so a revoke from any of them, or from a terminal, bites at the next
    # read.
    class Grants
      include Enumerable

      KIND = "grants"
      FILE = "grants.ndjson"
      LOCK = "grants.lock"
      MOST = 1024 * 1024
      IRREGULAR = "it is no regular file"
      TOO_BIG = "it is over #{MOST / (1024 * 1024)} MB".freeze
      UNNAMED = "the requester must be a Requester, got %s"
      COVERS_ALL = "a requester named %s that is not the chat's own agent can be granted nothing, since the grant " \
                   "would be the chat's and every child's"

      # A revoke of a grant that is not live.
      class Unknown < Error
        def initialize(id) = super("no live grant has the id #{id.to_s.inspect}")
      end

      # A grants file that is there and cannot be read whole, so nothing is known to be granted or revoked.
      class Unreadable < Error
        def initialize(path, reason) = super("cannot read the grants in #{path}: #{reason}")
      end

      # The grants no revoke names. An id once revoked stays dead wherever its grant is read, so a line cannot be
      # brought back by adding it again.
      class Live < Journal::Projection
        # @return [Live]
        def self.unit = new({ entries: {}, revoked: Set[] })

        # @param record [Telemetry::Journalable, Telemetry::Untyped]
        # @return [Live] self for a record that is neither a grant nor a revoke
        def step(record)
          return self unless record.is_a?(Telemetry::Untyped)

          return combine(with(revoked: Set[record["revoke"]])) if record.fields.key?("revoke")

          entry = Entry.read(record.fields)
          entry ? combine(with(entries: { entry.id => entry })) : self
        end

        # @param other [Live]
        # @return [Live]
        def combine(other)
          self.class.new(entries: state.fetch(:entries).merge(other.state.fetch(:entries)),
                         revoked: state.fetch(:revoked) | other.state.fetch(:revoked))
        end

        # @param id [String]
        # @return [Boolean] whether a grant has had the id, or a revoke has named it
        def taken?(id) = state.fetch(:entries).key?(id) || state.fetch(:revoked).include?(id)

        # @return [Array<Entry>] in the order they were granted
        def value = state.fetch(:entries).except(*state.fetch(:revoked)).values

        # @param id [String]
        # @return [Boolean] whether a revoke names it
        def revoked_id?(id) = state.fetch(:revoked).include?(id)

        # @return [Array<Entry>] each that a revoke names, in the order they were granted
        def revoked = state.fetch(:entries).slice(*state.fetch(:revoked)).values

        private

        def with(entries: {}, revoked: Set[]) = self.class.new({ entries:, revoked: })
      end

      # The grants of a run that keeps none.
      class None
        include Enumerable

        # @return [Boolean]
        def granted?(_kind, _subject, **) = false

        # @return [Boolean]
        def revoked?(_kind, _subject, _requester) = false

        # @return [Boolean]
        def revoked_id?(_id) = false

        # @return [nil]
        def grant(**) = nil

        # @return [nil]
        def revoke(_id) = nil

        # @return [Array<Declared>] none
        def declared = []

        # @return [Array<String>] none, so there is no root it must be kept apart from
        def dirs = []

        # @return [Enumerator, self]
        def each = block_given? ? self : [].each
      end

      NONE = None.new.freeze

      # What the file was when it was last folded, and the fold.
      Read = Data.define(:stamp, :live) do
        # 2 writes can share a time, and a write can set the mtime but never the ctime.
        def self.stamp(stat) = [stat.mtime, stat.ctime, stat.size, stat.ino, stat.dev].freeze
      end
      private_constant :Read

      # Creates nothing: the directory is made by the first grant.
      #
      # @param root [String] the project's
      # @param paths [Paths] whose state holds the file, and whose config files declare the rest
      # @param declared [#call, Array<Config::Grants::Row>] what the config grants, read on first use by default so
      #   a store that is only built never opens a config that cannot be trusted yet
      # @return [Grants]
      def self.for(root:, paths:, declared: -> { Config.declared_grants(root:, paths:) })
        new(paths.container(KIND, key: paths.project_hash(root)), declared:)
      end

      # @param dir [String] the directory the file and its lock sit in
      # @param clock [#call] answers now
      # @param declared [#call, Array<Config::Grants::Row>] what the config grants, held apart from the file
      def initialize(dir, clock: -> { Time.now }, declared: [])
        @declared_rows = declared
        @dir = dir
        @path = File.join(dir, FILE)
        @clock = clock
        @read = Read.new(stamp: nil, live: Live.unit)
      end

      # @return [Array<String>] where no call may write: what holds every project's grants, and this project's own,
      #   which lands elsewhere when it is a link
      def dirs = [File.dirname(@dir), @dir]

      # @return [Array<Declared>] what the config grants, which is no entry of the file and is not revoked
      # @raise [Project::Trust::Untrusted, Config::Refusal] as {Config.declared_grants}, when it is first read
      def declared = @declared ||= rows.map { Declared.of(_1) }.freeze

      # @param kind [Symbol, String]
      # @param subject [String] anything else is granted to no one
      # @param requester [Requester, String] who is asking
      # @return [Boolean] whether the config grants it, or a grant to this requester, or to 1 above it, is live
      # @raise [Unreadable] which a caller treats as a refusal, saying why
      def granted?(kind, subject, requester:)
        declared.any? { _1.covers?(kind, subject) } || any? { _1.covers?(kind, subject, requester) }
      end

      # @param kind [Symbol, String]
      # @param subject [String] anything else was revoked from no one
      # @param requester [Requester, String] whose grant it was: the chat's own agent stands for no child here
      # @return [Boolean] whether a grant of it was ever revoked, granted again since or not
      # @raise [Unreadable] which a caller treats as a refusal, saying why
      def revoked?(kind, subject, requester) = live.revoked.any? { _1.of?(kind, subject, requester) }

      # @param id [String] a grant's, as {#grant} answered it
      # @return [Boolean] whether a revoke names it, so a grant of the same thing made since is another id
      # @raise [Unreadable]
      def revoked_id?(id) = live.revoked_id?(id)

      # @param kind [Symbol, String]
      # @param subject [String]
      # @param requester [Requester] who asked
      # @param by [String] who answered
      # @return [Entry] once it is on disk
      # @raise [ArgumentError] for a grant that could not be read back, or a requester it would not stay with
      # @raise [Unreadable, Paths::Unwritable, SystemCallError]
      def grant(kind:, subject:, requester:, by:)
        check(requester)
        entry = Entry.new(id: drawn, kind:, subject:, requester:, by:, at: @clock.call.utc.iso8601(6))
        append do
          entry = entry.with(id: fresh(entry.id))
          [entry.to_journal]
        end
        entry
      end

      # Revokes every live grant of the same thing to the same requester, since a human who revokes a host means the
      # host and not 1 of the times it was granted.
      #
      # @param id [String]
      # @return [void]
      # @raise [Unknown] when no live grant has the id
      # @raise [Unreadable]
      def revoke(id)
        same_as(id)
        append { same_as(id).map { { revoke: _1.id } } }
      end

      # @yieldparam entry [Entry]
      # @return [Enumerator, self] over the live entries, in the order they were granted
      # @raise [Unreadable]
      def each(&block)
        return enum_for(:each) unless block_given?

        live.value.each(&block)
        self
      end

      private

      def rows = @declared_rows.respond_to?(:call) ? @declared_rows.call : @declared_rows

      # A child wired or labelled with the chat's name is told from the chat by being another object, not by value.
      def check(requester)
        raise ArgumentError, format(UNNAMED, requester.class) unless requester.is_a?(Requester)
        return if requester.equal?(Requester.main)

        main = Requester.main.name
        raise ArgumentError, format(COVERS_ALL, main) if [requester.name, requester.to_s].include?(main)
      end

      def drawn = SecureRandom.hex(4)

      # An id a revoke has named is dead wherever it is read, so a grant that took it would never be live.
      def fresh(id)
        held = live
        Enumerator.produce(id) { drawn }.find { !held.taken?(_1) }
      end

      def same_as(id)
        held = to_a
        named = held.find { _1.id == id } || raise(Unknown, id)
        held.select { _1.same_grant?(named) }
      end

      # Read again only when the file is not the one last read. A file read while it is replaced is stamped from the
      # descriptor read, so a later write always differs from it. What is answered is the fold compared, since
      # another thread may publish an older one at any time.
      def live
        read = @read
        read = @read = folded if Read.stamp(File.lstat(@path)) != read.stamp
        read.live
      rescue Errno::ENOENT
        Live.unit
      rescue SystemCallError => e
        raise Unreadable.new(@path, Error.reason_of(e))
      end

      def folded
        File.open(@path, File::RDONLY | File::NONBLOCK | File::NOFOLLOW) do |io|
          stat = readable(io.stat)
          Read.new(stamp: Read.stamp(stat), live: Live.over(records(io.read)))
        end
      end

      def readable(stat)
        raise Unreadable.new(@path, IRREGULAR) unless stat.file?
        raise Unreadable.new(@path, TOO_BIG) if stat.size > MOST

        stat
      end

      # A last line counts with or without its newline: one written by hand may be a revoke.
      def records(bytes) = bytes.each_line.with_index(1).map { |line, number| record(line) || refuse(number) }

      # Whatever a line's type says, since a line read as another record would lose a revoke it holds.
      def record(line)
        fields = Journal.parse(line.dup.force_encoding(Encoding::UTF_8))
        Telemetry::Untyped.new(fields:) if fields && known?(fields)
      end

      # An object that is neither a grant nor a revoke is a later lain's, and is passed over.
      def known?(fields)
        if fields.key?("revoke") then Entry.id?(fields["revoke"])
        else !(fields.key?("id") && fields.key?("kind")) || !Entry.read(fields).nil?
        end
      end

      def refuse(number)
        raise Unreadable.new(@path, "line #{number} is damaged and may have been a revoke; repair or remove it")
      end

      # 2 chats of a project may append at once, and each publishes the whole file. What to add is asked under the
      # lock, and adds nothing when it raises. A file that could not be read again is never written.
      def append
        make_dir
        FileLock.new(File.join(@dir, LOCK), label: "the project's grants").hold do
          lines = yield
          held = File.exist?(@path) ? File.binread(@path) : ""
          lead = held.empty? || held.end_with?("\n") ? "" : "\n"
          added = lines.map { "#{JSON.generate(_1)}\n".b }
          bytes = [held, lead, *added].join
          raise Unreadable.new(@path, TOO_BIG) if bytes.bytesize > MOST

          AtomicFile.write(@path, bytes, mode: 0o600, fsync: true)
        end
      end

      def make_dir
        FileUtils.mkdir_p(@dir, mode: 0o700)
      rescue SystemCallError => e
        raise Paths::Unwritable.new(@dir, e)
      end
    end
  end
end
