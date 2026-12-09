# frozen_string_literal: true

require "json"
require "time"

module Lain
  module Shell
    class Executable
      # Answers whether a file changed during this lineage, by either of 2
      # rules: a write record names it, or its ctime is after the lineage's
      # first record. ctime, because `touch -d` sets mtime back and no
      # unprivileged process can set ctime.
      #
      # A write record names the resolved file, so a path is matched as given
      # and as its realpath. The match is by path, not by inode: a hard link to
      # a written file is fresh only by its ctime.
      #
      # The write-record rule reads only the current lineage: the files a
      # resume chains to and this session's own journal. Another session in
      # the same project that this one did not resume is not searched.
      #
      # A {Telemetry::WritesUnread} record stands for writes no record names,
      # so once the lineage holds one every root has changed beneath it, while
      # each path keeps its own rule: answering those fresh too would refuse
      # every program for one opaque command.
      #
      # A {Telemetry::VenvBuilt} record settles a virtualenv entry at the ctime
      # its package manager's call left, as an entry the sandbox made is
      # settled, so only a later change or write record makes it fresh again.
      # Once the lineage holds a {Telemetry::LeftRunning} or a
      # {Telemetry::WritesUnread}, a build is read as a write instead: a stage
      # left running, or one lain could not read, may have swapped the entry
      # while the build ran. A stage left running changes nothing else.
      #
      # It fails closed. A record it cannot fold, or a lineage it cannot read,
      # leaves it answering every path fresh, since the journal reports an
      # observer's fault and carries on.
      class Fresh
        WRITTEN = "file_written"
        # Most lines of a session file are not write records; a substring test
        # skips them without parsing.
        WRITTEN_MARK = %("type":"#{WRITTEN}").freeze
        UNREAD = "writes_unread"
        UNREAD_MARK = %("type":"#{UNREAD}").freeze
        MADE = "entry_made"
        MADE_MARK = %("type":"#{MADE}").freeze
        VETTED = "config_vetted"
        VETTED_MARK = %("type":"#{VETTED}").freeze
        BUILT = "venv_built"
        BUILT_MARK = %("type":"#{BUILT}").freeze
        LEFT = "left_running"
        LEFT_MARK = %("type":"#{LEFT}").freeze
        MARKS = [WRITTEN_MARK, UNREAD_MARK, MADE_MARK, VETTED_MARK, BUILT_MARK, LEFT_MARK].freeze
        # A record from before the command was kept names none, and a bar still has to say what it waits on.
        UNNAMED = "a command an older lain did not name"
        # Far above any kernel tick, so it only bounds a clock that stopped.
        TICK_BOUND = 0.05
        # The coarse clock trails the wall clock by up to a tick, so a write just after a start read from the wall
        # clock could stamp a ctime before it. The start is handed back once the coarse clock has passed it.
        WALL_START = -> { Time.now.tap { past_coarse_clock(nanoseconds(_1)) } }

        # The lineage of a stack that reads none, which no command has marked unread.
        module Unmarked
          # @return [nil]
          def self.unread_command = nil

          # It reads no lineage, so it cannot vouch that any path is unwritten: it fails closed, as a lineage
          # that cannot be read does.
          #
          # @return [Boolean] true
          def self.fresh?(_path) = true

          # @return [Boolean] false: it holds no record of a config the sandbox read
          def self.vetted?(_path) = false

          # @param _deep [Array<String>]
          # @param _shallow [Array<String>]
          # @param _skips [Tree::Skips, nil]
          # @return [nil] it cannot say what was written
          def self.written_under(_deep, _shallow = [], _skips = nil) = nil
        end

        # Both the lineage and a live record name a path this way, so a record
        # that names none degrades the same wherever it is read.
        PATH_OF = lambda do |record|
          path = record.fetch("path")
          path.is_a?(String) ? path : raise(TypeError, "#{WRITTEN} names no path: #{path.inspect}")
        end
        private_constant :PATH_OF

        # A torn record degrades the lineage rather than settle a directory on a guess.
        MADE_OF = lambda do |record|
          directory = record.fetch("directory")
          ctime = record.fetch("ctime")
          raise TypeError, "#{MADE} is torn: #{record.inspect}" unless directory.is_a?(String) && ctime.is_a?(Integer)

          [directory, ctime]
        end
        private_constant :MADE_OF

        # A torn record degrades the lineage rather than clear a config on a guess.
        VETTED_OF = lambda do |record|
          path = record.fetch("path")
          ctime = record.fetch("ctime")
          raise TypeError, "#{VETTED} is torn: #{record.inspect}" unless path.is_a?(String) && ctime.is_a?(Integer)

          [path, ctime]
        end
        private_constant :VETTED_OF

        BUILT_OF = lambda do |record|
          path = record.fetch("path")
          ctime = record.fetch("ctime")
          raise TypeError, "#{BUILT} is torn: #{record.inspect}" unless path.is_a?(String) && ctime.is_a?(Integer)

          [path, ctime]
        end
        private_constant :BUILT_OF

        # Relative to the root: what a build writes, left out of the ctime check only.
        UNWATCHED = %w[target .git/objects].freeze
        # Where a cargo workspace keeps its members, each watched by its own ctime.
        MEMBERS = "crates"

        # @param paths [Array<String>] the lineage's session files, oldest first
        # @param stat [Stat] the filesystem port
        # @param clock [#call] the lineage's start when it has no file yet
        # @param journal [#<<] the session's durable journal: where the reason lands when the lineage cannot be
        #   read, and where an entry the sandbox makes is recorded, for a resume to fold
        # @return [Fresh]
        def self.for_lineage(paths, stat: Stat.new, clock: WALL_START, journal: Channel::Null.instance)
          written, unread, made, vetted, lingering = folded(paths)
          new(start: paths.empty? ? clock.call : first_ts(paths.first), written:, unread:, made:, vetted:, lingering:,
              stat:, journal:)
        rescue StandardError => e
          unknown(e, journal:, stat:)
        end

        # Waits until the coarse clock, which stamps every ctime, is past `floor`, or a stopped clock's bound ends.
        #
        # @param floor [Integer] nanoseconds since the epoch
        # @return [nil]
        def self.past_coarse_clock(floor)
          deadline = RunClock::MONOTONIC.call + TICK_BOUND
          sleep(0.0005) until coarse_now > floor || RunClock::MONOTONIC.call > deadline
        end

        def self.coarse_now = Process.clock_gettime(Process::CLOCK_REALTIME_COARSE, :nanosecond)

        # Integer nanoseconds, since a ctime in nanoseconds exceeds what a Float holds exactly.
        #
        # @param time [Time]
        # @return [Integer] nanoseconds since the epoch
        def self.nanoseconds(time) = (time.to_i * 1_000_000_000) + time.nsec

        # What a lineage that cannot be read answers: every path fresh, with
        # the reason recorded, so a run that lost the rule says so.
        #
        # @param error [StandardError] why the lineage could not be read
        # @param journal [#<<] where the reason lands
        # @param stat [Stat]
        # @return [Fresh]
        def self.unknown(error, journal:, stat: Stat.new)
          journal << { "type" => "journal_error", "observer" => name, "error" => "#{error.class}: #{error.message}" }
          new(start: Time.at(0), written: [], stat:, degraded: true)
        end

        # Session files are UTF-8 whatever the locale says.
        def self.first_ts(path)
          Time.iso8601(File.open(path, "r:UTF-8") { |file| JSON.parse(file.gets).fetch("ts") })
        end

        # A marked line that does not parse is a torn record, and so a fault
        # rather than a line to skip.
        #
        # @return [Array(Array<String>, String, nil, Hash{String=>Integer}, Hash{String=>Integer}, Boolean)] the
        #   written paths, the last command whose writes went unread, each path's settled ctime (a directory the
        #   sandbox made an entry in, or a virtualenv entry a package manager built), each git config's ctime once
        #   the sandbox vetted it, and whether a call left a stage running
        def self.folded(paths)
          paths.lazy.flat_map { |path| File.foreach(path, encoding: Encoding::UTF_8).lazy }
               .select { |line| MARKS.any? { line.include?(_1) } }
               .map { |line| JSON.parse(line) }
               .inject([[], nil, {}, {}, false]) { |state, record| fold(record, state) }
        end

        def self.fold(record, state)
          written, unread, made, vetted, lingering = state
          case record["type"]
          when WRITTEN then [written << PATH_OF.call(record), unread, made, vetted, lingering]
          when UNREAD then [written, named(record["command"]), made, vetted, lingering]
          when MADE then [written, unread, made.merge([MADE_OF.call(record)].to_h), vetted, lingering]
          when VETTED then [written, unread, made, vetted.merge([VETTED_OF.call(record)].to_h), lingering]
          when BUILT then built(BUILT_OF.call(record), state)
          when LEFT then [written, unread, made, vetted, true]
          else [written, unread, made, vetted, lingering]
          end
        end

        # A build after a write means the manager's bytes are what is there now; a write after it adds the path back.
        def self.built((path, ctime), (written, unread, made, vetted, lingering))
          return [written << path, unread, made, vetted, lingering] if unread || lingering

          [written - [path], unread, made.merge(path => ctime), vetted, lingering]
        end

        # @param command [Object] what a record names
        # @return [String]
        def self.named(command) = command.is_a?(String) ? command : UNNAMED

        private_class_method :first_ts, :folded, :fold, :built

        # @param start [Time] the lineage's first record
        # @param written [Array<String>] the paths the lineage's write records name
        # @param stat [Stat]
        # @param degraded [Boolean] whether to answer every path fresh
        # @param unread [String, nil] the last command the lineage ran whose writes no record names
        # @param made [Hash{String=>Integer}] each directory's ctime, in nanoseconds, once the sandbox made an entry
        #   there
        # @param vetted [Hash{String=>Integer}] each git config's ctime, in nanoseconds, once the sandbox took out what
        #   git would run from it; a config still at that ctime is no code the model wrote
        # @param journal [#<<] where an entry the sandbox makes is recorded
        # @param lingering [Boolean] whether a call in the lineage left a stage running
        def initialize(start:, written:, stat:, degraded: false, unread: nil, made: {}, vetted: {},
                       journal: Channel::Null.instance, lingering: false)
          @start = nanoseconds(start)
          @written = Set.new(written)
          @stat = stat
          @degraded = degraded
          @unread = unread&.dup&.freeze
          @made = made.transform_values { at_or_after_start(_1) }
          @vetted = vetted.dup
          @journal = journal
          @lingering = lingering
          @lock = Mutex.new
          @generation = 0
          @answers = {}
        end

        # A {Journal} observer. Called under the journal's monitor, so it only
        # folds; the lock it takes is never held around a journal write. A
        # fault degrades it and is raised on, for the journal to record.
        #
        # @param event [Telemetry::FileWritten, Telemetry::WritesUnread, Telemetry::ConfigVetted, Telemetry::VenvBuilt,
        #   Telemetry::LeftRunning, Hash, Object] any journal entry
        # @return [self]
        def <<(event)
          path = written_path(event)
          @lock.synchronize do
            @written << path if path
            forget
          end
          command = unread_command_of(event)
          @lock.synchronize { marked(command) } if command
          noted(event)
          entry = built_entry(event)
          @lock.synchronize { settle_built(*entry) } if entry
          self
        rescue StandardError
          @degraded = true
          raise
        end

        # A degrade partway through a session is not announced again; the journal's own error record has it.
        #
        # @return [Boolean] whether it lost the write-record rule and answers every path fresh
        def degraded? = @degraded

        # @param path [String] absolute
        # @return [Boolean]
        def fresh?(path)
          return true if @degraded

          [path, @stat.real(path)].uniq.any? { |candidate| written?(candidate) || changed?(candidate) }
        rescue StandardError
          true
        end

        # Whether the sandbox read this git config and took out what git would run, and nothing has changed it since.
        # Only a reader of git's own config may ask: the same file is also code to anything that is handed it to run,
        # for which {#fresh?} still answers true.
        #
        # @param path [String] absolute
        # @return [Boolean]
        def vetted?(path)
          return false if @degraded

          vetted = @lock.synchronize { @vetted[path] }
          !vetted.nil? && nanoseconds(@stat.lstat(path).ctime) == vetted
        rescue StandardError
          false
        end

        # What this lineage wrote beneath `deep` and directly inside `shallow`: the query a test runner's loaded
        # files are read by. A write record names a path wherever it lies; a file no record names, such as one a
        # shell redirect made or an unrecorded command rewrote, shows by its ctime, so each directory below a deep
        # root is listed once and every entry in it checked, within a bound on the entries read.
        #
        # One answer is kept per question until the next journal record, since a dispatch asks the same one
        # several times and nothing it asks can have changed in between.
        #
        # @param deep [Array<String>] absolute, each as given and by its realpath where a record may name either
        # @param shallow [Array<String>] absolute; only their own entries are asked
        # @param skips [Tree::Skips] the directories the runner passes over below a deep root
        # @return [Array<String>, nil] the written paths; nil when the lineage cannot be read, a command's
        #   writes went unread, or a link under a deep root leads to a directory the walk does not reach
        # @raise [Tree::Exceeded] when the walk would list more entries than it allows
        def written_under(deep, shallow = [], skips = Tree::Skips::PYTEST)
          return if @degraded || @unread

          key = [deep.dup, shallow.dup, skips]
          generation, known = @lock.synchronize { [@generation, @answers.fetch(key, UNASKED)] }
          answer = known.equal?(UNASKED) ? asked(key, generation, skips) : known
          raise Tree::Exceeded, "too many entries to check" if answer.equal?(TOO_MANY)

          answer
        end

        # Whether anything a build could load changed under `root`, each
        # workspace member included: a write record anywhere beneath it, or a
        # ctime after the lineage began on the root, an entry at its top, or a
        # member under `crates/`. A full walk cost 98 ms on lain's own checkout,
        # so a change no record names shows only where it adds, removes or
        # renames an entry at those levels, or rewrites one of them in place: an
        # in-place edit deeper down, by a command whose write was not recorded,
        # is missed. The ctime check leaves out `target/` and `.git/objects`; a
        # write into `target/` that the journal cannot see, from the string arm
        # or a script, stays a residual that the exec rule for build output there can run.
        #
        # It fails closed on what a granted call leaves: in a main checkout a
        # fetch writes `.git`, a first cargo build makes `target/` and a git add
        # rewrites the index, each withdrawing the next grant, so a lineage gets
        # about 1 grant.
        #
        # @param root [String] absolute; the checkout
        # @return [Boolean] true when degraded, when the lineage ran a command
        #   lain could not read, or when the root cannot be read
        def any_under?(root) = !unread_command.nil? || changed_under?(root)

        # {#any_under?} by every rule but the unread mark.
        #
        # @param root [String] absolute; the checkout
        # @return [Boolean]
        def changed_under?(root)
          return true if @degraded

          real = @stat.real(root)
          roots = [root, real].uniq
          @lock.synchronize { @written.any? { |path| roots.any? { Landing.under?(path, _1) } } } ||
            watched_entries(real).any? { changed?(_1) }
        rescue StandardError
          true
        end

        # @return [String, nil] the last command whose writes went unread
        def unread_command = @unread

        # Makes an entry the sandbox itself needs, such as a crate's first `target/`, so that making it is no
        # change that withdraws a grant: the parent's ctime it leaves becomes that dir's start, unless the
        # parent had changed already. That start is journaled, so a resume folds it too. The coarse clock is
        # waited past it, so an entry made later still counts.
        #
        # @param path [String] absolute; the entry to make
        # @yieldparam path [String]
        # @return [Object] the block's value
        def making(path)
          parent = @stat.real(File.dirname(path))
          quiet = !changed?(parent)
          yield(path).tap { made(parent, File.basename(path)) if quiet }
        end

        private

        UNASKED = Object.new.freeze
        TOO_MANY = Object.new.freeze
        private_constant :UNASKED, :TOO_MANY

        def asked(key, generation, skips)
          read_written(key.first, key[1], skips).tap { remember(key, _1, generation) }
        end

        def read_written(deep, shallow, skips)
          changed = changed_in(Tree.new(stat: @stat, skips:), deep, shallow)
          changed && [*recorded_under([*deep, *shallow]), *changed].uniq
        rescue Tree::Exceeded
          TOO_MANY
        rescue StandardError
          nil
        end

        def recorded_under(roots)
          @lock.synchronize { @written.select { |path| roots.any? { Landing.under?(path, _1) } } }
        end

        def remember(key, answer, generation)
          @lock.synchronize { @answers[key] = answer if @generation == generation }
        end

        # One pass over each deep root: every entry whose ctime moved, and a stop at a link whose target the walk
        # does not reach. A runner follows it to files the lineage can have written with no record under the roots
        # and no ctime to find.
        #
        # @return [Array<String>, nil] nil when a link leads where the walk does not go
        def changed_in(tree, deep, shallow)
          found = shallow.flat_map { |directory| tree.list(directory).select { changed?(_1) } }
          leaving = false
          tree.each(deep) do |_directory, children|
            leaving ||= children.reject { tree.skipped?(_1) }.any? { leaves?(_1, tree, deep) }
            found.concat(children.select { changed?(_1) })
            leaving ? [] : children
          end
          found unless leaving
        end

        def leaves?(path, tree, roots)
          @stat.lstat(path).symlink? && @stat.directory?(path) && !tree.reaches?(@stat.real(path), roots)
        end

        def watched?(path, root)
          return false unless Landing.under?(path, root)

          relative = path.delete_prefix(root).delete_prefix(File::SEPARATOR)
          UNWATCHED.none? { relative == _1 || relative.start_with?("#{_1}#{File::SEPARATOR}") }
        end

        def watched_entries(root)
          [root, *entries(root).select { watched?(_1, root) }, *members(File.join(root, MEMBERS))]
        end

        def members(directory)
          @stat.lstat(directory).directory? ? entries(directory) : []
        rescue Errno::ENOENT
          []
        end

        def entries(directory) = @stat.children(directory).map { File.join(directory, _1) }

        def written_path(event)
          return event.path if event.is_a?(Telemetry::FileWritten)
          return unless journal_type(event) == WRITTEN

          PATH_OF.call(Journal.parse(event))
        end

        def built_entry(event)
          return [event.path, event.ctime] if event.is_a?(Telemetry::VenvBuilt)

          BUILT_OF.call(Journal.parse(event)) if journal_type(event) == BUILT
        end

        def left_running?(event) = event.is_a?(Telemetry::LeftRunning) || journal_type(event) == LEFT

        def settle_built(path, ctime)
          return @written << path if @unread || @lingering

          @written.delete(path)
          @made[path] = at_or_after_start(ctime)
        end

        def unread_command_of(event)
          return self.class.named(event.command) if event.is_a?(Telemetry::WritesUnread)

          self.class.named(Journal.parse(event)["command"]) if journal_type(event) == UNREAD
        end

        def forget
          @generation += 1
          @answers.clear
        end

        def noted(event)
          vetted = vetted_by(event)
          @lock.synchronize { @vetted.store(*vetted) } if vetted
          @lock.synchronize { @lingering = true } if left_running?(event)
        end

        def marked(command) = @unread = command.dup.freeze

        def vetted_by(event)
          return [event.path, event.ctime] if event.is_a?(Telemetry::ConfigVetted)

          VETTED_OF.call(Journal.parse(event)) if journal_type(event) == VETTED
        end

        # Settled here, not by folding the record back: the live session holds the value already, and only a
        # resume needs the record.
        def made(directory, entry)
          ctime = nanoseconds(@stat.lstat(directory).ctime)
          @lock.synchronize { @made[directory] = at_or_after_start(ctime) }
          record(Telemetry::EntryMade.new(directory:, entry:, ctime:))
          past_coarse_clock(ctime)
        end

        # The coarse clock can stamp a ctime before the lineage's start, and a settlement must never read a
        # change from before the lineage began as one inside it.
        def at_or_after_start(ctime) = [ctime, @start].max

        # A record that cannot land costs only a resume's settlement, which then fails closed: the root reads
        # changed, as it did before the entry was made.
        def record(entry)
          @journal << entry
        rescue StandardError
          nil
        end

        def past_coarse_clock(floor) = self.class.past_coarse_clock(floor)

        def journal_type(event) = event.is_a?(Hash) ? (event["type"] || event[:type]).to_s : nil

        def written?(path) = @lock.synchronize { @written.include?(path) }

        def changed?(path)
          nanoseconds(@stat.lstat(path).ctime) > @lock.synchronize { @made.fetch(path, @start) }
        rescue Errno::ENOENT, Errno::ENOTDIR
          false
        end

        def nanoseconds(time) = self.class.nanoseconds(time)
      end
    end
  end
end
