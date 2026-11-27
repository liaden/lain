# frozen_string_literal: true

require "async"

module Lain
  module Frontend
    class Neovim
      # The editor's surface on {Lain::Approval::Parked::Queue}: lain://approval lists
      # what is parked, and `y`/`n` on a row answers it -- the second surface
      # {Frontend::ApprovalPolicy} coexists with, first answer winning.
      #
      # IT OBSERVES, IT DOES NOT CONSUME, which is {Approval::Parked::QueueSurface}'s
      # rule and not a detail: the arrival queue hands each pending to exactly
      # ONE `dequeue` caller, and that caller is {Frontend::ApprovalPolicy} --
      # the surface that can ask a person. A second one here would STEAL
      # pendings the terminal then never asks about. Not hypothetical: the
      # desktop-notification surface (since deleted) drained it too until it was
      # made an observer, and from the second gated call of a turn onward the
      # terminal got nothing, which on `--no-nvim` is a session with no approval
      # surface at all. {#sweep}
      # walks the PARKED set instead, and `Pending#decide`'s first-answer-wins
      # makes the loser's answer a quiet no-op by construction.
      #
      # A TWO-KEY GESTURE, NOT A COMPOSE BUFFER. {QuestionView} is the
      # precedent for everything else here, but a question is free text with no
      # clock on it. An approval is a CLOSED BINARY CHOICE UNDER A TIMEOUT --
      # nothing to compose, one bit of answer, and a window that expired
      # mid-typing would have to tell the human their text was wasted.
      #
      # THE VERDICT RIDES THE WIRE, one command per verdict, for the reason
      # `46_sidebar.lua`'s MARK_KEYS states: a decision computed from a
      # rendering that has since moved answers the WRONG call, silently,
      # because both values are legal. What the human pressed is what is sent.
      #
      # ACKED, NEVER ANSWERED, and the whole wiring follows from it. Deciding a
      # pending resolves a {Lain::Promise}, which must happen on the REACTOR, so
      # the gesture cannot be served on the RPC thread the way a question's `:w`
      # is. It rides the command inbox to the editor-command consumer fiber
      # ({CLI::HumanReplies::Gestures}), which is on the reactor.
      #
      # THREAD CONTRACT. {#sweep} from the watch fiber and {#decide} from the
      # editor-command consumer are fibers of the SAME reactor thread, and
      # neither has a yield point between reading this object's state and
      # writing it: the editor post is the non-blocking `RenderInlet` path,
      # which refuses a full queue rather than parking on it. A caller reaching
      # this from the RPC thread would break that, which is why the gesture is
      # acked.
      #
      # {#prime} is the exception, on the drain thread, and nothing orders it
      # before the sweeps: the conversation starts the watch fiber before
      # {Neovim#run} starts the thread that primes. So every write -- reading
      # `@shown`, minting a stamp, posting, storing `@shown` -- happens under
      # one `Mutex`, or a late prime posts its lines after a sweep's and the
      # editor shows the older ones. Not reentrant, so a draw nested in a draw
      # raises rather than posting mid-render. {#decide} takes no lock: it reads
      # the ring's frozen snapshot.
      #
      # THE RING IS {ListView}'s, shared with lain://inbox, and lock-free: this
      # view serializes its writes under the same `Mutex`.
      class ApprovalView
        # Absent from the runtime's BUFFERS set (00_constants.lua) like
        # {Compose::BUFFER} and {QuestionView::BUFFER}, because that set is what
        # the User LainAttach payload publishes and the runtime creates this one
        # itself -- but UNLIKE those two it IS primed at attach ({#prime}).
        # `runtime/62_approval.lua` opens a window only `if rows > 0`, so a
        # prime carrying no rows creates the buffer and takes no screen; compose
        # and question have no such guard and would each open on nothing.
        BUFFER = "lain://approval"

        # DISTINCT from {Frontend::ApprovalPolicy::SURFACE}, and the distinction
        # is the evidence: a shared name would make an editor keypress and a
        # terminal `y` indistinguishable in a transcript.
        SURFACE = "nvim"

        # Its own line rather than an empty buffer, for {InboxView::EMPTY}'s
        # reason: a blank projection reads as broken.
        EMPTY = ["(no approvals pending)"].freeze

        # The only discoverability this surface has: the buffer takes focus when
        # an approval lands, and a human who has never read `:help lain-approval`
        # has to learn what to press FROM the thing in front of them.
        HINT = "-- y approve, n deny  (:LainApprove / :LainDeny / :LainHold [note])"

        # Shown when a parked call reads secrets, led by what y and network do there, so a push that fails for
        # want of network is no surprise.
        NETWORK_HINT = "-- %<choice>s; n deny  (:LainApprove network / :LainApprove / :LainDeny / :LainHold [note])"
        SECRETS_HINT = "-- %<choice>s; n deny  " \
                       "(:LainApprove network / :LainApprove secrets / :LainApprove / :LainDeny / :LainHold [note])"
        # Shown when only bash calls that read no secrets are parked, which a plain y runs unconfined.
        UNCONFINED_HINT = "-- %<choice>s; n deny  (:LainApprove / :LainDeny / :LainHold [note])"
        # The hint sits under every parked row, so its y names which of them it contains.
        SECRET_CALL = "a call that reads secrets"
        UNCONFINED_CALL = "a bash call"
        OTHER_CALL = "any other bash call"

        # A FOLD's measurement rather than a terminal's: a closed item shows
        # this line plus `10_folds.lua`'s "  (+N lines)" marker on ONE screen
        # line, and the cockpit's nvim pane measures 110 columns. Generous at
        # the other end on purpose -- {Approval::Parked::Queue::Outstanding#preamble}
        # runs to ~84 columns on its own, and a bar cutting into that would hide
        # the one sentence a `y` on this row is most about.
        #
        # {Fold}'s own, not a second measurement of the same pane: {InboxView}
        # draws the same width and both used to spell it out independently,
        # which is the duplication {Fold}'s doc explains.
        WIDTH = Fold::WIDTH

        # The whole of the runtime's boundary test: `05_records.lua`'s
        # CONTINUATION pattern is this string anchored, so "does this line start
        # a record" is answerable there without parsing the call's own text.
        # {Fold}'s own, pinned against the Lua there.
        INDENT = Fold::INDENT

        # ASCII, `65_review.lua`'s SENTINEL spelling, so a font with no ellipsis
        # glyph shows a cut rather than a replacement box. {Fold}'s own.
        ELISION = Fold::ELISION

        # An item's body: the row, hard-wrapped, NEVER at a word boundary. What
        # the human is asked to approve is a COMMAND, and a wrap that moved bytes
        # around -- swallowing a run of spaces at a break -- would show them
        # something other than what a `y` releases. `/m` so a newline is CARRIED
        # rather than silently dropped; `input.inspect` is what keeps a raw one
        # unreachable, and it has to, because nothing downstream re-checks
        # (`RenderQueue#checked_lines` guards `RenderQueue#post_view`, and this
        # view posts on the approval rail, which it does not guard).
        #
        # ONE MODE, RULED. Word-wrapping the PREAMBLE (lain's own prose) while
        # hard-wrapping the CALL (bytes that must survive) was considered and
        # rejected: a mid-sentence break is legibility only -- the human reading
        # the opened fold has the whole sentence either way -- and two modes
        # would be two code paths over one buffer whose seam falls exactly at
        # the elision point. One mode keeps {#lines_for}'s summary a cut PREFIX
        # of the body, a property checkable by reading. {Fold}'s own regex.
        BODY = Fold::BODY

        # None attached, dead, or no longer draining -- one sentence for all
        # three, because they are one fact from the human's side.
        DETACHED = "showing a parked approval needs an attached editor"

        # A sibling fiber on the reactor, so this is a scheduler yield rather
        # than a wall-clock stall.
        DEFAULT_POLL_INTERVAL = 0.05

        # How many renderings stay resolvable, handed to {ListView} rather than
        # spelled inside it: a memory bound, not a correctness one. A rendering
        # still held resolves exactly and one forgotten is refused BY NAME, so
        # this only says how far behind the screen may be before a keypress has
        # to be pressed again.
        #
        # lain://inbox holds SIXTEEN, and the two are deliberately not
        # reconciled: nothing known says why this surface remembers half as
        # many, and inventing a reason is worse than carrying a parameter.
        HELD = 8

        # The Null editor, and the default: an unwired view refuses the render
        # honestly rather than pretending it landed. Nothing is ever posted, so
        # no rendering is handed out, so every gesture citing one is refused.
        module Detached
          module_function

          def set_approval(_lines, _generation, _rows, _calls, _call_index) = DETACHED
        end

        # A keypress turned into a decided pending, or into the sentence saying
        # why none was decided: this object touches neither nvim nor stdio, so
        # "report the failure" can only mean "hand it back".
        Decided = Data.define(:pending, :report) do
          def decided? = !pending.nil?
        end

        # One rendering of the parked set, ON ITS WAY TO THE EDITOR: everything
        # {#posted} hands the rail in one value, and nothing that is read back
        # afterwards. What survives the post is `owners` alone, kept by
        # {ListView} under the stamp the editor took -- so this is a render
        # payload and the ring is not asked to know what a tool call is.
        #
        # `owners` is WHICH parked call each of the LEADING lines belongs to --
        # one entry per LINE, never one per call, which is the addressing
        # {ListView} resolves a cursor through and its own doc argues for. The
        # editor's inert test (`line <= b:lain_approval_rows`) is the same value
        # seen from the far side, because {#rows} is `owners.size`.
        #
        # BUILT IN ONE PASS with the lines it maps, so an index built by a
        # second walk cannot disagree with the rendering the first one drew.
        #
        # `calls` AND `call_index` exist for a reader OUTSIDE Ruby -- `owners`
        # already answers "which pending" for every caller in this file, so
        # these two are for the editor, and specifically for the wrap
        # `#body_for` draws HARD, mid-token: every continuation line opens
        # with {INDENT}, so a reader who reassembles a command by
        # concatenating rendered lines puts two spaces in the middle of what
        # was one contiguous run of bytes, and a substring match against the
        # ORIGINAL command misses (measured live -- the runtime spec's
        # `buffer_lines(...).join` is exactly that reader). `calls` is
        # {#call_of}'s unwrapped string, ONE PER PARKED CALL rather than one
        # per line: an item's `.inspect` runs once here no matter how many
        # rows it wraps into, and the msgpack payload this crosses stays
        # linear in the number of parked calls rather than quadratic in one
        # call's length times its row count -- object sharing does not dedupe
        # msgpack, so a duplicate-per-line array re-serializes the same bytes
        # on every wire crossing. `call_index` is `owners`' own shape (one
        # entry per LINE) holding not the pending but WHICH member of `calls`
        # names it, 1-based for the lua table that indexes it, so a cursor on
        # any of an item's rows still resolves the identical unbroken copy --
        # at the cost of one small integer per line instead of the string
        # itself.
        Rendering = Data.define(:lines, :owners, :calls, :call_index) do
          # How many of the leading lines answer a call, which is what
          # `b:lain_approval_rows` means -- not how many calls there are.
          def rows = owners.size
        end

        MODE_VERB = "mode"

        NO_MODE_SWITCH = "no session is attached to set an approval mode on"

        # One line for the same reason the sentences below are.
        UNKNOWN_MODE = "approval takes %<levels>s; nothing changed"

        class Unwired < StandardError
        end

        # The default mode switch: an editor with no session behind it refuses
        # rather than pretending a mode was set.
        module NoModeSwitch
          module_function

          def flip(**) = raise(Unwired, NO_MODE_SWITCH)
        end

        # A mode set from the editor, shaped as {Decided} is for the one caller
        # that asks `decided?` of either.
        ModeSet = Data.define(:report) do
          def decided? = true
        end

        # The four ways a keypress decides nothing, four sentences because four
        # different things happened.
        #
        # EACH IS ONE MESSAGE LINE, a hard constraint rather than a style: all
        # four are echoed through one `nvim_echo` into the MESSAGE AREA, and a
        # sentence that does not fit raises `Press ENTER or type command to
        # continue`, which blocks RPC on the very gesture it is refusing. The
        # bar is 80 columns INCLUDING `65_review.lua`'s `"lain: "` prefix --
        # inside the cockpit nvim pane's 110 and inside an ordinary terminal.
        #
        # MEASURED RENDERED, NEVER AS THE TEMPLATE: `%<verdicts>s` expands to
        # "approve/deny" and `%<generation>s` to digits, so a bar checked
        # against the format string measures far less than what the editor
        # receives -- these ran to 145, 196 and 241 characters before they were
        # cut. Each keeps the CONDITION and the REMEDY; the reasoning behind
        # them lives in {#decide}'s own comments.
        UNSHOWN = "#{BUFFER} has re-rendered since rendering %<generation>s -- press again".freeze
        NO_ROW = "no parked approval on #{BUFFER} line %s".freeze
        UNKNOWN = "%<given>s is not a verdict -- answer approve, deny or hold; still parked"
        SETTLED = "%<surface>s %<decision>s #{BUFFER} line %<line>s first, and that stands".freeze

        # @param rpc [#set_approval] the editor's render inlet ({RpcThread}):
        #   takes the lines, the stamp to write onto the buffer, how many of
        #   those lines are rows, the unwrapped call per PARKED CALL, and the
        #   row->call index that resolves one from a cursor line, and answers
        #   why the rendering did not land
        # @param poll_interval [Numeric] seconds between sweeps of the parked
        #   set
        def initialize(rpc: Detached, poll_interval: DEFAULT_POLL_INTERVAL)
          @rpc = rpc
          @poll_interval = poll_interval
          @renderings = ListView.new(held: HELD)
          # Deliberately nil rather than []: the FIRST sweep must render, even
          # of an empty queue, so `:buffer lain://approval` is somewhere to
          # look from the moment a session can be gated at all.
          @shown = nil
          @drawing = Mutex.new
          @mode_switch = NoModeSwitch
        end

        # Where `:LainMode` lands. Bound after construction, as the approval
        # list itself is, because the session is built after the editor.
        #
        # @param mode_switch [#flip] the session's {CLI::Switchboard::BoundSwitch}, whose flip
        #   is serialized against the approval key's
        # @return [self]
        def bind_mode_switch(mode_switch)
          @mode_switch = mode_switch
          self
        end

        # One fiber beside the TTY prompt, spawned per ask and stopped with it.
        #
        # THE ENSURE IS THE POINT, not tidiness. The surfaces are stopped the
        # moment an ask settles, which can land between a pending being decided
        # and the next poll -- leaving a row on screen that claims to be
        # answerable for the whole of the human's next `you>`. The last sweep
        # cannot park (the post is non-blocking) and cannot raise (a refusal is
        # its answer), so it is safe inside an `Async::Stop` unwind.
        def watch(queue)
          loop do
            sweep(queue)
            Async::Task.current.sleep(@poll_interval)
          end
        ensure
          sweep(queue)
        end

        # The at-rest projection, posted at attach. Without it a human looking
        # for the approval surface on an idle cockpit finds no buffer and
        # `:buffer lain://approval` answers E94.
        #
        # IT DOES NOT WRITE `@shown`: the nil {#initialize} leaves there is what
        # makes the FIRST sweep render even an empty queue, and recording the
        # empty list here as "what the screen shows" would make that sweep skip.
        # The cost is one extra whole-buffer replace of the same line, at attach.
        #
        # It READS it, because a sweep may have drawn first (the class doc's
        # thread contract): an at-rest projection posted then would blank a
        # parked call's row until the parked set next moved.
        # @return [void]
        def prime
          @drawing.synchronize { posted(@shown || []) }
          nil
        end

        # The snapshot is taken with NO yield point (the block reads a flag), so
        # the enumeration cannot mutate under a concurrent park or settle.
        #
        # It renders only when the set MOVED: at 20Hz a re-post per poll would
        # be twenty whole-buffer replaces a second for a screen nobody is
        # changing, each minting a stamp that retires the one the human's cursor
        # is sitting in.
        # @return [void]
        def sweep(queue)
          parked = queue.reject(&:decided?)
          @drawing.synchronize { render(parked) unless parked == @shown }
          nil
        end

        # The `y`/`n` gesture from lain://approval, resolved against the
        # rendering it came from and handed to
        # {Approval::Parked::Queue::Pending#decide}, whose single-shot answer is the
        # whole of the race.
        #
        # THERE IS NO `decided?` PRE-CHECK, and its absence is deliberate: a
        # check-then-act would be a window in which the terminal, an oracle
        # or the clock answers between the test and the decision, and this
        # surface would report a verdict that never landed. `decide` answers
        # whether THIS answer won, atomically.
        #
        # KNOWN, OPEN, AND NOT WHAT THE STAMP CATCHES -- the stationary cursor.
        # The stamp answers "which rendering is this line a line OF", never "is
        # this still the call the human AIMED at". Cursor on item B; the
        # terminal answers A; the list re-renders under a cursor that did not
        # move; `y` carries the CURRENT stamp, nothing refuses, and whichever
        # item took those lines is approved. Everything is behaving as
        # specified, which is why no check in this method can see it.
        #
        # Multi-line items WIDENED it: while every item was one line a shifted
        # cursor usually landed past `rows`, in the inert trailer, where the
        # keypress died. Closing it needs identity on the wire (which this
        # transport deliberately does not carry -- see {Rendering}) or a diffing
        # write in `set_approval` so nvim's own line adjustment carries the
        # cursor with its item. Neither is contained in this file.
        #
        # @param line [Integer] 1-based, as nvim's cursor reports it
        # @param verdict [String] a word {Approval::Reply} reads, in any case, as the
        #   human's key sent it, optionally followed by the human's note or reason
        # @param generation [Integer] the stamp on the buffer they are looking
        #   at (b:lain_view_generation)
        # @return [Decided]
        def decide(line, verdict, generation:)
          return adopt_mode(verdict) if mode?(verdict)

          answer_row(line, verdict, generation:)
        end

        private

        def mode?(verdict) = verdict.to_s.split(/\s+/, 2).first == MODE_VERB

        def answer_row(line, verdict, generation:)
          resolved = @renderings.at(line, generation:)
          # It does not guess: the list has moved since that rendering was
          # drawn, so this line could name two different calls and both values
          # are legal. "Press again" is the whole of what the human has to do --
          # the rows under their cursor now are a rendering this view holds.
          return undecided(format(UNSHOWN, generation: generation.inspect)) if resolved.unshown?
          return undecided(format(NO_ROW, line.inspect)) unless resolved.owned?

          answer = read(verdict, **Frontend::ApprovalPolicy.offered(resolved.owner).except(:scope))
          return undecided(unknown(verdict)) if answer.is_a?(Approval::Reply::Unrecognised)

          settled(resolved.owner, answer, line)
        end

        # The whole line first, so a note punctuated onto the word survives;
        # the editor's plain "approve <note>" has no separator Reply's approve
        # grammar accepts, so it falls back to the word and the rest.
        def read(verdict, network:, secrets:)
          line = verdict.to_s.strip
          whole = Approval::Reply.parse(line, network:, secrets:, scope: false)
          return whole unless whole.is_a?(Approval::Reply::Unrecognised)

          word, said = line.split(/\s+/, 2)
          fallback = Approval::Reply.parse(word.to_s)
          return fallback if fallback.is_a?(Approval::Reply::Unrecognised)
          return whole if network && Approval::Reply.both?(fallback, line)

          fallback.with(note: said)
        end

        # Rides the verdict wire as "mode <level>" because that is the one
        # acked route to the reactor the editor has; a mode needs no row, so the
        # line and stamp it arrives with are not consulted.
        def adopt_mode(verdict)
          level = verdict.to_s.split(/\s+/, 2)[1].to_s.strip.downcase
          unless Mode::Approval::NAMES.map(&:to_s).include?(level)
            return undecided(format(UNKNOWN_MODE, levels: level_names))
          end

          @mode_switch.flip(surface: SURFACE) { |current| current.with(approval: level.to_sym) }
          ModeSet.new(report: "approval #{level}")
        rescue Unwired => e
          undecided(e.message)
        end

        def level_names
          *init, last = Mode::Approval::NAMES
          "#{init.join(", ")} or #{last}"
        end

        def settled(pending, answer, line)
          return lost(pending, line) unless pending.decide(answer, surface: SURFACE, authority: :human)

          Decided.new(pending:, report: "#{pending.tool} #{outcome(pending)}")
        end

        # The race this surface lost, reported with the winner NAMED: "denied"
        # reading as the human's own no is the confusion
        # {Command::Approve.outcome_line} already guards against at the terminal.
        def lost(pending, line)
          undecided(format(SETTLED, line: line.inspect, surface: pending.surface, decision: outcome(pending)))
        end

        # Not the Symbol `Pending#decision` carries: "deny" reads as an
        # instruction where the sentence is about something already done.
        def outcome(pending) = pending.verdict_face

        # A word this surface does not recognise decides NOTHING rather than
        # falling toward approve, and the pending it leaves alone is still the
        # clock's -- which is what "still parked" tells the human.
        def unknown(verdict)
          format(UNKNOWN, given: verdict.inspect)
        end

        def undecided(report) = Decided.new(pending: nil, report:)

        # Recorded only for a rendering that reached the screen, so a refused
        # post leaves `@shown` alone and the next sweep RETRIES rather than
        # treating the lost rendering as the state of the editor.
        def render(parked)
          @shown = parked if posted(parked, lapsed_from(@shown))
        end

        # What the clock denied or a stop closed since the last drawing: a row
        # that left the parked set unanswered would otherwise just vanish. Said in the one
        # rendering that follows, since the next set is no longer holding it.
        def lapsed_from(shown) = (shown || []).select(&:unanswered?)

        # The ONE rule that keeping a rendering needs: a stamp is handed out
        # only once the editor has TAKEN the lines it names. A refused post is a
        # rendering nobody can see, so a burst of refusals that stayed in the
        # ring would push out every rendering a human IS looking at -- hence the
        # {ListView#forget}, which drops the entry WITHOUT rewinding the counter
        # so no stamp is ever minted twice.
        #
        # ONE CALL MINTS AND STORES, so the number these lines go out with is
        # the number they are kept under. Reading the counter first and storing
        # afterwards leaves a gap in which another render takes the same number.
        # The drawing lock keeps {#prime} on the drain thread out of that gap
        # today, and the spec still holds two renderings to two stamps.
        #
        # Separate from {#render} because {#prime} needs exactly this half and
        # must not have the other.
        # @return [Integer, nil] the stamp the editor took, or nothing when it
        #   refused the post
        def posted(parked, lapsed = [])
          rendering = rendering_of(parked, lapsed)
          generation = @renderings.remember(owners: rendering.owners)
          return @renderings.forget(generation) unless taken?(rendering, generation)

          generation
        end

        # The rail answers the sentence saying why the rendering did not land,
        # or nothing at all when it did.
        # @return [Boolean] whether the editor took the lines
        def taken?(rendering, generation)
          @rpc.set_approval(rendering.lines, generation, rendering.rows, rendering.calls, rendering.call_index).nil?
        end

        # Rows FIRST and nothing above them, which is what lets the editor's
        # keys be inert outside the list from a COUNT alone rather than from a
        # pattern match on rendered text kept in step with this method.
        #
        # `calls` IS COMPUTED ONCE PER PENDING, here, and threaded into
        # {#lines_for}/{#summary_for} rather than re-derived from the rendered
        # text: {#call_of} runs `.inspect` over a tool's whole input, and
        # calling it again per LINE a wrapped item spans -- once measured at a
        # 64KB heredoc wrapping to 699 rows -- is 699 allocations of a string
        # that size for one command nobody asked to see re-cut.
        def rendering_of(parked, lapsed)
          notes = lapsed.flat_map { |pending| Fold.lines(lapse_note(pending)) }
          return Rendering.new(lines: EMPTY + notes, owners: [], calls: [], call_index: []) if parked.empty?

          calls = parked.map { |pending| call_of(pending) }
          items = parked.zip(calls).map { |pending, call| lines_for(pending, call) }
          Rendering.new(lines: items.flatten(1) + notes + ["", hint_for(parked)], owners: owners_for(items, parked),
                        calls:, call_index: call_index_for(items))
        end

        def hint_for(parked)
          offering = parked.select(&:offers_network?)
          return unconfined_hint(parked) if offering.empty?

          hint = offering.any?(&:offers_secrets?) ? SECRETS_HINT : NETWORK_HINT
          choice = widest(offering.map(&:containment)).choice(SECRET_CALL)
          choice = offering.reduce(choice) { |text, row| row.masked(text) }
          other = unconfined_choice(parked, OTHER_CALL)
          format(hint, choice: [choice, other].compact.join("; "))
        end

        def unconfined_hint(parked)
          choice = unconfined_choice(parked, parked.one? ? "it" : UNCONFINED_CALL)
          choice ? format(UNCONFINED_HINT, choice:) : HINT
        end

        # @return [String, nil] what a plain y does to the bash rows that read no secrets, when there are any
        def unconfined_choice(parked, call)
          unconfined = parked.select { _1.tool == Approval::Parked::Queue::BASH && _1.containment.unstated? }
          unconfined.first&.containment&.choice(call)
        end

        # One hint stands under every row, so it names every port any of them could be granted, and every file
        # a secrets answer to any of them would lift the masks from.
        def widest(containments)
          containments.reduce do |wide, other|
            wide.with(ports: (wide.ports | other.ports).freeze, unmasks: (wide.unmasks | other.unmasks).freeze)
          end
        end

        # Names the call because the row it described is gone from the list.
        def lapse_note(pending) = "! #{pending.label}  #{call_of(pending)}  -- #{pending.closure}"

        # One entry per LINE, the pending it belongs to -- what {ListView}
        # resolves a cursor through, and never sent across the wire itself.
        def owners_for(items, parked)
          items.zip(parked).flat_map { |lines, pending| Array.new(lines.size, pending) }
        end

        # {#owners_for}'s shape, holding not the pending but its 1-based
        # position in `calls` -- the lua side's own resolution; {Rendering}'s
        # doc derives why it rides separately from `owners`.
        def call_index_for(items)
          items.each_with_index.flat_map { |lines, index| Array.new(lines.size, index + 1) }
        end

        # A summary line and -- only where it had to be cut -- the call in full
        # beneath it, foldable away, so the ordinary list is still one line per
        # call and stays quiet at rest.
        def lines_for(pending, call)
          Fold.lines(summary_for(pending, call))
        end

        # THE WHOLE ROW, never just the call. A body carrying only `call_of`
        # reads fine until the summary is cut INSIDE
        # {Approval::Parked::Queue::Outstanding#preamble} -- a deep enough path does it
        # on its own -- and then "4 sensitive regions outstanding" is in the
        # buffer NOWHERE, on the one surface whose premise is that a human reads
        # what they approve. Wrapping the summary makes the fold's first line a
        # cut PREFIX of what is underneath it.
        def body_for(summary) = Fold.wrap(summary)

        def call_of(pending) = pending.call_face

        # {Frontend::ApprovalPolicy#prompt_for}'s facts in the terminal's own
        # spelling, so a human who has answered one of these at the prompt reads
        # the same call here. The release sentence is the terminal's own
        # ({Approval::Parked::Queue::Outstanding#preamble}) rather than a second spelling
        # of it: `y` on a row is a FULL approval signing `surface: "nvim"`, so a
        # row omitting it would let a human release a file's secrets from the
        # editor having been shown no warning at all.
        #
        # The requester LEADS: with a fleet running, "who is asking" is what
        # separates two identical-looking rows. The release sentence sits between
        # it and the call rather than at the end, because `input.inspect` is
        # unbounded and a warning past the edge of a nomodifiable window is a
        # warning nobody read. That ordering keeps the warning on SCREEN for the
        # common row; it is NOT what makes {WIDTH}'s cut safe -- a long enough
        # path puts the cut inside the warning itself, and what makes THAT safe
        # is {#body_for} carrying this whole sentence.
        #
        # A summary must never OPEN with {INDENT}, which is why the `lstrip` is
        # here and not a tidying: that prefix is the runtime's whole test for a
        # continuation line, so a context naming NOBODY would draw a summary the
        # fold surface reads as part of the item above it.
        #
        # `call` arrives COMPUTED rather than being `call_of(pending)` again --
        # {#rendering_of} calls {#call_of} exactly once per pending and threads
        # the result through here and through {#lines_for}, so an item that
        # wraps into many rows still runs `.inspect` on its input once.
        def summary_for(pending, call)
          deadline = "#{pending.remaining_face} left, #{pending.settles_at_face}"
          "#{pending.label}  #{pending.outstanding.preamble}#{judged(pending)}#{call}  #{deadline}".lstrip
        end

        def judged(pending)
          said = [*pending.reasons.map(&:to_s), *pending.containment.note]
          said.empty? ? "" : "(#{said.join("; ")}) "
        end
      end
    end
  end
end
