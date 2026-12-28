# frozen_string_literal: true

module Lain
  module CLI
    # The durable session record's lifecycle for one chat run: the exe wires
    # collaborators; this object owns WHEN the journal opens, what the scribe's
    # header pins, which journal telemetry lands in, and how the record closes.
    #
    # Two-phase by necessity: the tools need {#observer} at construction, but the
    # scribe's header pins the FINISHED toolset -- so construction opens the
    # journal and {#start} writes the header. Anything needing the scribe earlier
    # raises {NotStarted} loudly, because a silently swallowed early event would
    # be record loss.
    class Chronicle
      class NotStarted < Error; end
      class AlreadyStarted < Error; end

      # The same duck with no record behind it (--no-journal), so the exe carries
      # no nil-checks. The `(**)` signatures accept the real methods' keywords
      # without naming arguments a Null never reads.
      class Null
        # Views to tell only once {#wrap_tee} names them.
        #
        # @param root [String, nil] the project root the --nvim tee journal files under;
        #   the working directory when nil
        # @param paths [Paths] resolves that journal's directory
        def initialize(root: nil, paths: Paths.new)
          @root = root
          @paths = paths
          @live = Channel::Null.instance
          @transition_listener = Agent::TransitionListener::Null
          @observers = []
        end

        # Nil is the honest answer: --no-journal has no file, and /fork reads
        # this to refuse composing a selector no record backs.
        def journal_path = nil
        def observer = EventLog::ChainWriter::Null.new
        def start(**) = self
        def wrap_session(session) = @tee ? session.cuts_into(@tee) : session
        def wrap_memory(recorder) = recorder

        def listen(listener)
          @transition_listener = listener
          self
        end

        def turn_middleware(_timeline) = Middleware::Stack.new
        def instrumentation = Chronicle.instrumentation(@tee).with(transition_listener: @transition_listener)

        # No record was ever opened, and {Channel::Null} is not a journal (it
        # answers `#<<`, not `#record`). The null device is the same duck,
        # discarding.
        def record_journal = @tee || durable_journal

        # Memoised because it OPENS the null device, and every journal-role
        # collaborator of a run asks for it. Never the tee: under --nvim that
        # is nvim's own journal, and these records were never nvim's to fold.
        def durable_journal = @durable_journal ||= Journal.new(io: File.open(File::NULL, "ab"))

        # Durable records and teed ones land in 2 different journals here, so
        # an observer goes on both, including a tee wrapped after it.
        #
        # @param observer [#<<] see {Journal#observe}
        # @return [self]
        def observe(observer)
          @observers << observer
          durable_journal.observe(observer)
          @tee_journal&.observe(observer)
          self
        end

        def catch_up(_timeline) = self
        def sync = self
        def turn_landed(**) = self
        def close(**) = self

        # The head moves, with no record to write them to but still live views
        # to tell: under --nvim a HUD that never heard a rewind keeps a figure
        # about a chain that is gone. There is no written chain, so a move
        # names no `from`.
        def rewound(to:)
          @live << SessionRecord.rewound(from: nil, to:)
          self
        end

        def replaced(to:, with:)
          landing = with.ancestors.take_while { |turn| turn.digest != to }.last
          @live << SessionRecord.retreat(from: nil, to:, landing: landing&.digest)
          self
        end

        def interrupted(head:, reason:, status: nil, detail: nil, reset_at: nil, paused: false)
          @live << Telemetry::RunInterrupted.new(head:, reason:, status:, detail:, reset_at:, paused:)
          self
        end

        def settled(record)
          @live << record
          self
        end

        # --no-journal + --nvim: there is no session record to share, so nvim
        # gets its OWN real journal. Returns it, the same duck the real
        # {Chronicle#wrap_tee} answers, so the exe's wiring is one line either
        # way.
        def wrap_tee(channel)
          journal = Journal.open(paths: @paths, root: @root)
          @observers.each { |observer| journal.observe(observer) }
          @tee_journal = journal
          @tee = JournalTee.new(journal, channel)
          @live = LiveLeg.new(channel, journal:)
          journal
        end

        # The same Null spool {Provider::Anthropic} already defaults to, so a
        # provider built with it opens no `.wal` and creates no file.
        def spool = Provider::Spool::Null.new
      end

      # Providers are constructed with the spool ONCE, before any promotion can
      # happen, so the object they hold must survive a mid-session rename. Two
      # cases, split by whether the wal file exists when {Chronicle#promote!}
      # relocates:
      #
      # - bytes already on disk: the rename is invisible to the inner
      #   {Provider::ResponseWal}, whose append fd tracks the inode.
      # - no wal yet: the inner would create its file at the STALE marked path on
      #   the first frame, so it is swapped for a fresh one at the promoted path.
      #
      # Known limitation: a frame OPEN across the promotion in the no-wal case
      # still holds the old inner and lands marked. Promotion is a user action
      # between round trips, so the window is not wired to occur.
      class RelocatableSpool
        def initialize(path)
          @path = path
          @wal = Provider::ResponseWal.new(path)
        end

        def open_frame(request_digest:, wire:) = @wal.open_frame(request_digest:, wire:)

        def close = @wal.close
        def retire = @wal.retire

        def landed = @wal.landed
        def recorded(fiber) = @wal.recorded(fiber)
        def marks = @wal.marks
        def durable(upto:) = @wal.durable(upto:)

        def relocate(path)
          @wal = Provider::ResponseWal.new(path) unless File.exist?(path)
          @path = path
          self
        end
      end

      # The model-phase member that syncs the record before the request it
      # just wrote goes on to the provider: salvage matches a streamed frame to
      # the last `request_sent`, and the provider opens that frame downstream
      # of this member, so no frame can outlive its request's record.
      class SyncedRequest < Middleware::Base
        # @param syncer [#sync] what makes `request_sent` durable: the journal it
        #   was written to, or the {Chronicle} over it, which also frees the
        #   response log of a turn this sync makes durable
        def initialize(syncer)
          @syncer = syncer
          super()
          freeze
        end

        def call(env, &app)
          @syncer.sync
          downstream(env, &app)
        end
      end

      # The live views alone, for a record the scribe has already written and
      # followed: a rewind, a fold's retreat, a stopped run. The views are the
      # sinks {#wrap_tee} fans telemetry to, reached through a
      # `JournalTee` over no journal, so a closed Channel is swallowed as it is
      # everywhere else.
      #
      # A view that raises is NOT raised into the caller, and that is the one
      # difference from the tee. Each of these records announces a move the
      # caller still has to make -- `/rewind` moves the Agent after it, a stop
      # closes the session after it -- and a raise there leaves the file ahead
      # of the run it describes: an Agent at a head the record has retreated
      # from, refused by every later catch_up, or a session never closed.
      #
      # Not silent either: the fault lands in the session file in the
      # Journal's own `journal_error` shape, as {Approval::Parked::Queue}'s degraded
      # evidence does, so a reader has one failure record to know. When even
      # that write fails the journal is gone, and the record it would describe
      # already failed to land with it.
      class LiveLeg
        # @param views [#<<] the sinks {#wrap_tee} fans telemetry to
        # @param journal [#<<] the session journal a view's fault is written to
        def initialize(views, journal:)
          @views = JournalTee.new(Channel::Null.instance, views)
          @journal = journal
          freeze
        end

        def <<(record)
          fault = JournalTee.landed { @views << record }
          report(fault, record) if fault
          self
        end

        private

        # A Hash record is named by its own type, since its class says nothing.
        def report(fault, record)
          @journal << { "type" => "journal_error", "error" => "#{fault.class}: #{fault.message}",
                        "entry_class" => record.is_a?(Hash) ? record.fetch("type") : record.class.name }
        rescue StandardError
          nil
        end
      end

      class << self
        # A recording Chronicle over a Paths-based journal that fsyncs when
        # synced (see {Chronicle#sync}), or the {Null}
        # duck under --no-journal. Takes no `tee:` -- --nvim wraps one AFTER
        # construction, through {#wrap_tee}, so the tee's journal leg is the ONE
        # journal this method opened. Two independent `Journal.open` calls
        # straddling a clock tick land on different filenames.
        #
        # `root:` is the project the session is filed under, so `--root` from
        # elsewhere still files where `lain sessions` run in that project looks.
        #
        # `btw:` marks the session ephemeral: the SAME default path wearing the
        # `.btw` mark, so the wal derivation and the record format are untouched.
        # Ephemerality is the filename, reaped by {#close} on a clean exit unless
        # {#promote!} ran first.
        # @param enabled [Boolean] whether the run records at all
        # @param root [String] the project root the session is filed under
        # @param btw [Boolean] whether the session is ephemeral
        # @param paths [Paths] resolves the sessions directory
        def for(enabled:, root:, btw: false, paths: Paths.new)
          return Null.new(root:, paths:) unless enabled

          # Computed here, not left to Journal.open's own default, so THIS path
          # is the one #spool derives the sibling `.wal` from -- the journal and
          # the spool must never be able to name different sessions.
          path = File.join(paths.filing_dir(root:), Journal.stem)
          path = Paths.ephemeral_for(path) if btw
          new(journal: Journal.open(path, fsync: :on_sync, chain: true), journal_path: path, root: resolve(root))
        end

        # The header's record of the root must never abort a session, so a root
        # that cannot be resolved is recorded as given.
        def resolve(root)
          File.realpath(root)
        rescue SystemCallError
          File.expand_path(root)
        end
        private :resolve

        # Where TurnUsage and RequestSent land: the given journal, or nowhere.
        # Class-level so {Null} shares the selection with the real thing.
        #
        # A nil journal answers the all-Null {Agent::Instrumentation} rather than
        # an empty Hash the Agent fills from its own defaults: "reports nowhere"
        # is a value, not an absent key.
        def instrumentation(journal, syncer: journal)
          return Agent::Instrumentation.new if journal.nil?

          requests = Middleware::Stack.new([Middleware::JournalRequests.new(journal:), SyncedRequest.new(syncer)])
          Agent::Instrumentation.new(journal:, model_middleware: requests)
        end
      end

      # `@tee` starts nil and is set only through {#wrap_tee}: --nvim wraps one
      # over the journal THIS opens, rather than handing in one built over a
      # second, independent journal.
      def initialize(journal:, journal_path: nil, root: nil)
        @journal = journal
        @root = root
        @tee = nil
        @live = Channel::Null.instance
        @journal_path = journal_path
        @recorder = nil
        @transition_listener = Agent::TransitionListener::Null
        @landing = nil
      end

      # Read by /fork to compose the child's `--fork <session>@<head>` selector.
      # Nil for an injected-io chronicle, exactly as {#promote!} refuses.
      attr_reader :journal_path

      # Late-bound through {#scribe}: an event before {#start} raises rather
      # than vanishing.
      def observer = ->(event) { scribe.call(event).tap { turn_recorded(event) } }

      # --nvim shares THIS session's own journal instead of opening a second
      # one, so telemetry lands in the SAME file the scribe writes turns into:
      # one Journal instance, one Monitor, no split-second race between two
      # independent `Journal.open` calls. Returns the journal itself, because the
      # nvim frontend's OWN `journal:` kwarg -- where a hand-edited resend lands
      # -- must be this identical instance.
      def wrap_tee(channel)
        @tee = JournalTee.new(@journal, channel)
        @live = LiveLeg.new(channel, journal: @journal)
        @journal
      end

      # The response WAL beside this session's NDJSON, lazily opened so a run
      # that never completes a round trip never creates the file. Memoized so
      # every provider this run builds -- the main Agent's and each subagent's --
      # spools into the SAME file.
      #
      # A subagent's frames have no matching `request_sent` digest in the record,
      # because {Middleware::JournalRequests} is wired only into the main Agent's
      # `model_middleware`. That is deliberate: salvage keys off `request_sent`,
      # so subagent frames cannot be salvage targets and salvage must not assume
      # every frame in the file is matchable.
      #
      # A {RelocatableSpool}, so {#promote!} can retarget a not-yet-created wal
      # without changing the duck providers were constructed with.
      def spool
        @spool ||= RelocatableSpool.new(wal_path)
      end

      # {Paths::Ephemeral} renames (WAL first), then this object's OWN paths
      # retarget, because it is the live holder of both: the journal fd survives
      # the rename untouched (append mode, same inode), and the spool must not
      # lazily create a wal at the stale marked path on its first frame.
      #
      # @return [String] the promoted journal path
      def promote!
        raise ArgumentError, "no journal path to promote (an injected-io chronicle has no file)" if @journal_path.nil?

        @journal_path = Paths::Ephemeral.new(@journal_path).promote!
        @spool&.relocate(wal_path)
        @journal_path
      end

      # Write the OPEN header, pinning exactly what the Agent renders with. A
      # resumed chat passes its resume, whose `resumed_from` and `written` go
      # through to the scribe.
      # `message_journal` is the tee when --nvim wrapped one, so Q/A message
      # records fan to the live views while the file gets them once. `sections`
      # is what the run resolved for the header; see {SessionRecord::Sections}.
      # @see SessionRecord::Scribe#initialize
      def start(context:, toolset:, sections:, workspace: Workspace.empty, resumed: nil)
        raise AlreadyStarted, "the chronicle has already started: a 2nd header would split the record" if @scribe

        @scribe = SessionRecord::Scribe.new(journal: @journal, context:, toolset:, workspace:, **resume_fields(resumed),
                                            message_journal: @tee, live: @live, sections:, root: @root)
        self
      end

      # Run-state records go to the session journal itself, never the tee: they
      # are record data like the scribe's turn records, not live-view telemetry.
      # Compaction cuts are the exception: they go through the tee so the live views count a handoff,
      # and the tee writes the same journal, so the file holds each once.
      # Usable before {#start}, because the Session writes through the journal
      # directly with no scribe involved.
      #
      # The SAME object comes back, which is what a resumed chat needs: its
      # Session was folded out of the old record by {SessionRecord::Replay}
      # with no journal attached, and rebuilding it here would lose the
      # read-set, pin-set and todo list that replay just restored.
      def wrap_session(session)
        session.journals_into(@journal).cuts_into(@tee || @journal)
      end

      # Registers the recorder so each turn_usage is paired with the memory root
      # in force at that turn. Wired only on the bench paths before, which left a
      # live chat's journal with no memory_root records and a replay silently
      # rebuilding empty memory. Returns the recorder UNCHANGED, because
      # {Memory::JournalMemoryRoot} decorates the journal, not the recorder.
      def wrap_memory(recorder)
        @recorder = recorder
        recorder
      end

      # Per-turn durability: every committed turn is written before any tool it
      # called runs, and the round's results before the NEXT model call. The
      # scribe duck handed on is `self`, so this stack can be wired before
      # {#start} -- turns commit only during asks.
      def turn_middleware(timeline)
        Middleware::Stack.new([Middleware::JournalTurns.new(scribe: self, timeline:)])
      end

      # The listener the chat's agent announces its state changes to; `LiveViews`
      # hands the status feed's here, as it hands the tee its sinks.
      #
      # @return [self]
      def listen(listener)
        @transition_listener = listener
        self
      end

      # Telemetry follows the tee when --nvim fans events to live views, and the
      # session journal otherwise. With a recorder wrapped, ONLY the turn_usage
      # leg is decorated: request_sent lands unpaired, run_recorder's precedent.
      def instrumentation
        destination = @tee || @journal
        resolved = self.class.instrumentation(destination, syncer: self).with(transition_listener: @transition_listener)
        return resolved if @recorder.nil?

        resolved.with(journal: Memory::JournalMemoryRoot.new(journal: destination, recorder: @recorder))
      end

      # The journal a run's own switches record into. They speak `#record`,
      # which {Channel::Null} does not, so "there is no record" and "the record
      # discards" are different answers and this reader is what tells them apart.
      # The same destination {#instrumentation} carries, so a flip and a
      # turn_usage cannot land in two different files.
      def record_journal = instrumentation.journal

      # The journal a record nothing live folds goes to: a shell arm, a lease, a
      # handback, a reap, a spawn seam's refusals. The session journal under
      # every setting and never the tee, because the tee also feeds
      # {StatusFeed} and {FleetWindows}, which count what reaches them. A record
      # a live view DOES fold goes to {#record_journal} instead.
      def durable_journal = @journal

      # The tee writes through the session journal too, so one registration
      # sees every record.
      #
      # @param observer [#<<] see {Journal#observe}
      # @return [self]
      def observe(observer)
        @journal.observe(observer)
        self
      end

      def catch_up(timeline)
        scribe.catch_up(timeline)
        self
      end

      # The session journal fsyncs only here and at {#close}: once a request is
      # written and before it is sent, before a call with side effects runs, and
      # once the repl's line is done and the chat waits on the human, so a turn
      # costs at most 2 fsyncs rather than 1 a record. A failed fsync raises,
      # and keeps raising, so nothing runs past a record the disk refused.
      #
      # A sync that returns is also what frees the response log of a turn the
      # main agent has said landed, because only now is that turn on the disk:
      # never at the mark, and not after a sync that raised.
      #
      # @return [self]
      def sync
        landing = @landing
        marks = @spool&.marks
        @journal.sync
        release_response_log(landing, marks)
        self
      end

      # Only the main agent's landing may empty the response log; a child's turn only marks its own frames.
      #
      # @param by [Fiber] the fiber whose turn landed
      # @return [self]
      def turn_landed(by: Fiber.current)
        @landing = by
        @spool&.recorded(by)
        self
      end

      # Announce a rewind to the scribe -- see {SessionRecord::Scribe#rewound}.
      def rewound(to:)
        scribe.rewound(to:)
        self
      end

      # A retreat and its replacement in one write -- see
      # {SessionRecord::Scribe#replaced}.
      def replaced(to:, with:)
        scribe.replaced(to:, with:)
        self
      end

      # The two call paths classify differently: {Conductor#close} holds the
      # signal's own reason, {Repl::Ask#refuse} derives one from the error that
      # tore the ask. Neither argument defaults -- an ArgumentError on a caller's
      # first run is cheaper than a plausible lie in the file.
      #
      # @param head [String, nil] the last committed turn the torn run ran from
      # @param reason [Symbol] one of {Telemetry::RunInterrupted::REASONS}
      # @param status [Integer, nil] the HTTP status a rejected request earned
      # @param detail [String, nil] the provider's own words for a quota stop
      # @param reset_at [String, nil] when that quota resets, ISO 8601
      # @param paused [Boolean] whether the run is waiting out that quota rather than stopped
      # @return [self]
      def interrupted(head:, reason:, status: nil, detail: nil, reset_at: nil, paused: false)
        scribe.interrupted(head:, reason:, status:, detail:, reset_at:, paused:)
        self
      end

      # Written once to the file and told to the live views, as {#interrupted} is.
      def settled(record)
        @journal << record
        @live << record
        self
      end

      # Skips the session_closed record when nothing started: chat's ensure runs
      # even when wiring raised before the header was written, and a closer with
      # no header would be an orphan record, while raising here would mask the
      # original error. `@spool&.close` and not `spool.close`, because calling
      # {#spool} would force the lazy open a never-spooled run must not create.
      # A record that already failed to become durable takes no closer, and
      # that failure was raised where it happened, so it is not raised again;
      # the spool and the journal close either way.
      def close(reason: :exit, **detail)
        closer(reason:, **detail)
        self
      ensure
        @spool&.close
        @journal.close
        settle_spool if reason == :exit
      end

      private

      # A child's turn is written by the time its event is told, in its own fiber.
      def turn_recorded(event)
        @spool&.recorded(Fiber.current) if event.kind == :turn
      end

      # `@spool&.landed` and not `spool.landed`, so a run with nothing spooled
      # still creates no wal.
      def release_response_log(landing, marks)
        @spool&.durable(upto: marks) if marks
        return unless landing

        @landing = nil if @landing.equal?(landing)
        @spool&.landed
      end

      def closer(**fields)
        @scribe&.close(**fields)
      rescue Journal::Unsynced
        nil
      end

      # One or the other, never both: a reaped pair has no wal left to retire.
      def settle_spool
        return reap_ephemeral if @journal_path && Paths.ephemeral?(@journal_path)

        @spool&.retire
      end

      # An UNPROMOTED ephemeral reaps on the one clean close: a promoted
      # session's path no longer wears the mark, so it survives the same test,
      # and every other reason leaves the pair on disk for salvage. Runs after
      # `@journal.close`, so the fd is gone before the unlink.
      def reap_ephemeral
        Paths::Ephemeral.new(@journal_path).reap!
      end

      # A resumed chat opens its NEW journal chained to the old one. Derived from
      # the Resume result so the exe never assembles the wire-format hashes.
      def resume_fields(resumed) = resumed ? { resumed_from: resumed.resumed_from, written: resumed.written } : {}

      def scribe
        @scribe or raise NotStarted, "the chronicle has not started: no toolset was pinned, so there " \
                                     "is no scribe to record through -- call #start first"
      end

      # {Paths.wal_for} is the one naming authority; {Resume::Salvager} reads
      # back the same derivation on the same file after a crash.
      def wal_path = Paths.wal_for(@journal_path)
    end
  end
end
