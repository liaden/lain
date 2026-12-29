# frozen_string_literal: true

module Lain
  module CLI
    # `lain watch SELECTOR`: a read-only live view of ONE actor's stream. Tails
    # a session journal (a plain poll on one fd -- surviving rename/rotation is
    # deliberately out of scope), admits only the records whose lineage chains
    # to the spawn the selector names ({LineageFilter}), renders each through
    # the injected sink duck, and stops at the session_closed record -- or once
    # the process the header records as its writer is gone, since a session
    # killed before it could close would otherwise be tailed forever.
    # Read-only BY CONSTRUCTION: it opens the journal with mode "r" and holds no
    # Store, no provider, and no Channel -- there is nothing here that could
    # write, push, or spend. Asking after the writer signals nothing.
    #
    # {#run} answers an exit status the exe passes straight through: 0 when the
    # session closed with the watched spawn seen, 1 when the selector never
    # matched or the writer ended without closing -- a typo'd prefix must be
    # distinguishable from a quiet actor, and a crash from a finish, so each is
    # said on the sink AND in the status, never silent.
    class Watch
      SESSION_CLOSED_TYPE = "session_closed"
      POLL_SECONDS = 0.2

      # @param selector [String] a prefix of the watched spawn's event digest
      # @param sink [#puts] the IO-shaped sink duck ({Sink::IOAdapter}'s
      #   surface); the exe hands the terminal in, specs hand a StringIO. A
      #   sink that also answers `flush` is flushed after every line.
      # @param path [String, nil] the session file to tail; nil follows this
      #   project's newest recorded session
      # @param paths [Paths] resolves this project's session directory when
      #   `path` is nil, so the newest recording can be found
      # @param view [#lines] turns one admitted record into the plain-text lines
      #   written to `sink` ({View}'s shape, over NDJSON records rather than
      #   Channel events)
      # @param sleeper [#call] the poll wait, injectable so a spec tails
      #   deterministically instead of sleeping
      # @param probe [Liveness::Probe] asks whether the session's writer runs
      # @param project [#root, #cwd] whose sessions are searched when `path` is nil
      # @param env [Hash{String=>String}] where a herdr pane to report the watched child to is looked for
      def initialize(selector:, sink:, path: nil, paths: Paths.new, view: View.new,
                     sleeper: ->(seconds) { sleep(seconds) }, probe: Liveness::Probe.new,
                     project: Project::Resolver.default_project, env: ENV.to_h)
        # A bare selector would anchor on the first spawn in the file -- a guess
        # wearing a match's clothes -- so it is refused before any read happens.
        # A bare scheme names no hex, so it is the same empty selector.
        raise Error, "selector must be a spawn-digest prefix, got #{selector.inspect}" unless DigestPrefix.hex(selector)

        @selector = selector
        @noticed = false
        @sink = sink
        @say = Mutex.new
        @path = path
        @paths = paths
        @project = project
        @view = view
        @sleeper = sleeper
        @probe = probe
        @writer = Liveness::Writer::UNRECORDED
        @reporting = Reporting.for(env:, notes: Notes.new(method(:say)))
        @filter = LineageFilter.new(selector:, on_shadowed: ->(digest) { shadowed(digest) },
                                    on_illegal: ->(move) { refused(move) })
      end

      # @return [Integer] 0 once session_closed lands with the watched spawn
      #   seen; 1 when no spawn ever matched, or the writer ended without closing
      def run
        path = journal_path
        announce_wait(path)
        closed = File.open(path, "r") { |io| follow(io) }
        conclude(path, closed)
      rescue Errno::EPIPE
        # `lain watch | head -1`: the reader leaving is how this watch ends.
        0
      ensure
        @reporting.release
      end

      private

      # An explicitly named file is an instruction, not a guess, so a `--session`
      # holding nothing yet is still tailed -- a live session IS empty for the
      # instant between {Journal.open} and its header. But a wait with no
      # output, no exit and no reason is indistinguishable from a hang, and
      # until a header names a writer to ask after, it is unbounded. One line
      # makes it a deliberate wait the user can judge and interrupt.
      def announce_wait(path)
        return unless Journal.empty?(path)

        say("waiting for records in #{path}")
      end

      # The tail as composition: {Tail} yields the records of COMPLETE lines,
      # each is read leniently, so a record that will not rebuild arrives as
      # {Telemetry::Untyped} rather than stopping the watch, and the first
      # closer stops the pull -- `any?` IS the loop, short-circuiting on the
      # closer. A tail that ends because its writer is gone ends it with no
      # closer seen.
      #
      # @return [Boolean] whether session_closed arrived
      def follow(io)
        tail = Tail.new(io, wait: -> { wait_for_more },
                            writing: -> { @writer.verdict(@probe) != :dead })
        tail.lazy.map { |hash| Telemetry.read(hash, strict: false) }.any? { |record| closed_by?(record) }
      end

      # A live file with no match is indistinguishable from a quiet actor until
      # the session closes.
      def wait_for_more
        unless @filter.anchored? || @noticed
          @noticed = true
          say("no spawn matched selector #{@selector.inspect} yet (still watching)")
        end
        @sleeper.call(POLL_SECONDS)
      end

      # One parsed record: learn the writer from the header as it passes, render
      # what chains to the watched spawn, and answer whether this record closed
      # the session.
      def closed_by?(record)
        @writer = Liveness::Writer.from_header(record) if header?(record)
        render(record) if @filter.admit?(record)
        @reporting.step(record, @filter.anchor)
        closer?(record)
      end

      def header?(record) = untyped?(record, SessionRecord::HEADER_TYPE)

      # A closer whose reason this build does not know reads back untyped, and it still closed the session.
      def closer?(record) = record.is_a?(Telemetry::SessionClosed) || untyped?(record, SESSION_CLOSED_TYPE)

      def untyped?(record, type) = record.is_a?(Telemetry::Untyped) && record["type"] == type

      def render(record)
        @view.lines(record).each { |line| say(line) }
      end

      # Each verdict spoken AND returned: an unmatched selector must never end
      # indistinguishable from a quiet actor, nor a crash from a close.
      def conclude(path, closed)
        file = File.basename(path)
        verdicts = [("#{file}: its writer ended without closing the session" unless closed),
                    ("no spawn matched selector #{@selector.inspect} in #{file}" unless @filter.anchored?)].compact
        verdicts.each { |line| say(line) }
        verdicts.empty? ? 0 : 1
      end

      # The one loud diagnostic for an ambiguous selector ({LineageFilter}'s
      # `on_shadowed` seam): the later matching spawn is named, then ignored.
      def shadowed(digest)
        say("selector also matches #{digest}; watching #{@filter.anchor} only")
      end

      def refused(move) = say("illegal spawn move, state kept: #{move.message}")

      # A file or pipe sink is block-buffered, so without the flush a watch
      # redirected to a file shows nothing until the process exits.
      def say(line)
        @say.synchronize do
          @sink.puts(line)
          @sink.flush if @sink.respond_to?(:flush)
        end
      end

      def journal_path
        @path || newest_session
      end

      # {Sessions}' discovery idiom: Dir.children, sorted -- the filenames are
      # UTC-timestamped, so lexicographic IS chronological.
      def newest_session
        dir = @paths.filing_dir(root: @project.root)
        names = watchable(dir)
        # No `path:` and no recorded sessions: nothing to tail, said loudly.
        raise Error, "no sessions to watch under #{dir}#{skipped(dir)}" if names.empty?

        Paths.session_file(names.last, dir:)
      end

      # "No sessions" said about a directory the user can SEE files in is a
      # refusal they stop believing. Name what was passed over, and why it could
      # never have ended: an empty file has no writer, so the session_closed
      # that stops the tail is never coming.
      def skipped(dir)
        counts = { "empty (nothing is writing them, so they can never close)" =>
                     Paths.durable_session_names(dir).size - watchable(dir).size,
                   "ephemeral (--btw)" => Paths.session_names(dir).size - Paths.durable_session_names(dir).size }
        named = counts.filter_map { |label, count| "#{count} #{label}" if count.positive? }
        named.empty? ? "" : ": skipped #{named.join(" and ")}"
      end

      # The same three-tier narrowing {Resume::Selector} names, so the two
      # readers agree on what "the newest session" means: every `.ndjson`, then
      # the durable ones {Sessions} lists, then the ones a watch can actually
      # FINISH. A zero-byte file is the sharpest case: it is what
      # {Journal.open} leaves when a chat dies before its header, nobody is
      # writing it, and a choice that lands on it chose nothing to watch.
      def watchable(dir)
        Paths.durable_session_names(dir).reject { |name| Journal.empty?(Paths.session_file(name, dir:)) }
      end

      Notes = Data.define(:say) do
        def puts(line) = say.call(line)
      end
      private_constant :Notes

      # Tells herdr how the watched child is doing, from the tab `lain watch` runs in, under the
      # name `lain-<role>-<spawn prefix>`. The prefix is what tells two watch tabs for one role apart.
      # A watch beside a tmux window reports nothing: only a herdr tab is its own pane.
      class Reporting
        # The reporter asks its session for a path; a watch has none, and resume: false is the stated intent.
        NO_SESSION = Data.define(:journal_path).new(journal_path: nil)
        private_constant :NO_SESSION

        PREFIX_WIDTH = 4

        FALLBACK_NAME = "child"

        Off = Data.define do
          def step(_record, _anchor) = nil
          def release = nil
        end

        # @return [Reporting, Off]
        def self.for(env:, notes:)
          env["HERDR_ENV"] == "1" && env["TMUX"].to_s.empty? ? new(env:, notes:) : Off.new
        end

        def initialize(env:, notes:)
          @env = env
          @notes = notes
          @tracker = Lain::AgentStates::Tracker.new(clock: RunClock.new)
          @reporter = nil
        end

        # @param record [Telemetry::Journalable, Telemetry::Untyped] one record of the whole file
        # @param anchor [String, nil] the watched spawn's digest, once a spawn has matched
        # @return [nil]
        def step(record, anchor)
          start(record) if anchor && spawn_of?(record, anchor)
          @tracker << record if @reporter
          nil
        end

        # @return [nil]
        def release
          @reporter&.release
          nil
        end

        private

        def spawn_of?(record, anchor)
          record.is_a?(Telemetry::Message) && record.kind == :spawn && record.digest == anchor
        end

        def start(record)
          return if @reporter

          # No `held:` sink: a watch has no chat journal to keep the held-pane record in.
          resolver = Herdr::Target::Resolver.new(env: @env, interactive: true, notes: @notes)
          @reporter = Herdr::Reporter.new(resolver:, session: NO_SESSION, agent: agent_for(record),
                                          display: role_of(record), child_argv: ChildArgv.bare,
                                          resume: false, notes: @notes)
          @tracker.on_change { |change| tell(change, record.digest) }
        end

        # A watch reports one agent: the rollup of the whole file belongs to the chat that wrote it.
        def tell(change, spawn)
          @reporter.call(change.with(rollup: change.agent.state)) if change.agent.id == spawn
        end

        def role_of(record)
          payload = record.payload.to_h
          payload["role"] || payload["prefix"] || FALLBACK_NAME
        end

        def agent_for(record)
          prefix = DigestPrefix.bare(record.digest)[0, PREFIX_WIDTH]
          "#{Herdr::AGENT}-#{role_of(record)}-#{prefix}"
        end
      end

      # The fd tail as an Enumerable of the records of COMPLETE ("\n"-terminated)
      # lines. At EOF, IO#gets consumes a torn write's first half WITHOUT its
      # newline, and a tailer that handed that half onward would lose the
      # record (a torn session_closed would hang the watch forever), so the
      # halves wait in a {Journal::Tail} until the writer lands the rest.
      #
      # Unbounded while the file has a writer: the consumer stops pulling at a
      # closer (see {Watch#follow}), which this altitude cannot detect. It ends
      # only once the writer is gone, and only at the end of what that writer
      # left.
      class Tail
        include Enumerable

        # @param io [IO] an fd positioned wherever the caller wants the tail
        #   to start
        # @param wait [#call] invoked once per EOF before re-reading
        # @param writing [#call] whether anything may still write the file;
        #   asked at each EOF
        def initialize(io, wait:, writing:)
          @io = io
          @wait = wait
          @writing = writing
          @lines = Journal::Tail.new
          @gone = false
          @over = false
        end

        def each(&block)
          return enum_for(:each) unless block_given?

          pull(&block) until @over
        end

        private

        def pull(&block)
          piece = @io.gets
          piece.nil? ? at_end : (@lines << piece).each(&block)
        end

        # A writer found gone gets one more read before the tail ends: it may
        # have landed its last records between the read that met the end of
        # the file and the question.
        def at_end
          @over = @gone
          @gone ||= !@writing.call
          @wait.call unless @gone
        end
      end

      # The display duck -- {Frontend::Neovim::JournalView}'s shape (#lines:
      # one record in, plain text lines out), over admitted message records
      # instead of Channel events. Plain text on purpose: the sink may be a
      # terminal or a buffer, and neither wants ANSI invented here.
      class View
        REASON_WIDTH = 120

        # @param record [Telemetry::Message] one admitted message record
        # @return [Array<String>] attributed lines, one per body line
        def lines(record)
          prefix = "[#{shorten(record.digest)} #{record.kind}]"
          body(record).chomp.split("\n", -1).map { |line| line.empty? ? prefix : "#{prefix} #{line}" }
        end

        private

        # Dispatches on KIND -- the record's discriminator -- never on which
        # payload keys happen to be present. A payload that is not a Hash (an
        # old or foreign writer's shape) renders as nothing at all: tolerated
        # garbage, like every other skipped line, never a crash.
        def body(record)
          payload = record.payload
          return "" unless payload.is_a?(Hash)

          decorated(text_for(record.kind.to_s, payload), marked(payload))
        end

        # `text` is what {Tools::Subagent::Lineage#note} carries, `result`
        # what a one-shot's return message does; a :spawn carries neither and
        # renders as its own announcement.
        def text_for(kind, payload)
          kind == "spawn" ? spawn_note(payload) : payload["text"] || payload["result"]
        end

        # The lifecycle marker, when present, is the transition a reader keys
        # on -- surfaced, never parsed away.
        def decorated(text, lifecycle)
          return text.to_s if lifecycle.nil?

          ["(#{lifecycle})", text].reject { |part| part.to_s.empty? }.join(" ")
        end

        # A failure's reason reads inside its mark, where a reader looks for it.
        def marked(payload)
          mark = lifecycle_of(payload)
          reason = payload["message"]
          mark == StatusFeed::SpawnLifecycle::FAILED && reason.is_a?(String) ? "#{mark}: #{glanced(reason)}" : mark
        end

        # The record keeps the whole message; the mark is one escaped line.
        def glanced(reason)
          Utf8.escaped(reason.lines.first.to_s.chomp.truncate(REASON_WIDTH))
        end

        # A one-shot that answered writes the same "stopped" mark a killed one
        # does; only the answer tells them apart.
        def lifecycle_of(payload)
          mark = payload["lifecycle"]
          answered = StatusFeed::SpawnLifecycle.from_body(payload).finished?
          answered && mark == StatusFeed::SpawnLifecycle::STOPPED ? "done" : mark
        end

        def spawn_note(payload)
          "#{payload["prefix"]}/#{payload["posture"]} spawned from #{shorten(payload["spawned_from"])}"
        end

        def shorten(digest) = Canonical.abbreviate(digest)
      end
    end
  end
end
