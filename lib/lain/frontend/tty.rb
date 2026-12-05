# frozen_string_literal: true

require "fileutils"
require "io/console"
require "json"
require "pastel"
require "reline"
require "time"
require "tty-cursor"
require "tty-screen"

module Lain
  module Frontend
    # Owns the terminal. The only class in this codebase permitted to write to
    # $stdout (see the Lain/TerminalOutput cop, which exempts lib/lain/frontend/).
    #
    # Two duties, kept in one class because they share the same terminal state:
    #
    # 1. {#run} takes the alternate screen so chat state never smears into REPL
    #    scrollback, and drains an injected {Lain::Channel} on a background
    #    thread -- rendering each attributed {Lain::Telemetry} as it arrives. This
    #    is the consumer whose existence keeps the Channel's blocking backpressure
    #    (see Channel's doc) from ever deadlocking a producer.
    # 2. {#render_response} and the prompt's drawing are the synchronous half:
    #    composing the prompt {StdinPump} reads a line at, and printing the
    #    model's finished turn. These do NOT go through the Channel --
    #    Agent#ask already returns the whole Response synchronously, so routing
    #    it through the Channel would buy nothing but a second protocol for the
    #    same information. The Channel exists for things that arrive
    #    concurrently WHILE a call is still running (a bash tool's live stdout);
    #    a finished Response is not that. This class reads nothing: the pump
    #    does, and a note that arrives while it has a prompt drawn is held until
    #    that prompt closes ({Notes}).
    #
    # Deliberately MINIMAL -- an alternate-screen chat surface over
    # `tty-screen`/`tty-cursor`/`pastel`, with stdlib `reline` doing line
    # editing and history. The richer interactive interface is not a bigger TTY
    # or an embedded Ruby console; it is the Neovim frontend, which subscribes
    # to the same Journal. Growth goes there, not here.
    class TTY
      # Raw escapes for the DEC private mode `tput smcup`/`rmcup` uses. tty-cursor
      # has no alternate-screen verb of its own, and pulling in a full terminfo
      # dependency for two escape codes would be a strange trade.
      ALTERNATE_SCREEN_ON = "\e[?1049h"
      ALTERNATE_SCREEN_OFF = "\e[?1049l"

      # What typed-ahead text becomes: a whole line waits for `you>`, and a
      # line the human had not finished is dropped from THIS prompt, with the
      # rest of it held too once they finish it.
      HELD = "held as your next prompt: %s"
      HELD_BESIDE_QUESTION = "that does not answer the question: /inbox lists it, and :LainReply answers it"
      HELD_BESIDE_APPROVAL = "that does not answer the approval: /approve answers it"
      # A reply can be tens of kilobytes on one line; the echo is a reminder, not a copy.
      ECHO_WIDTH = 120
      ANSWERED = "answered the agent's questions"
      NOTED = "note for the agent: "
      NOTE_WAITS = "your note joins your next prompt"
      DISCARDED = "discarded: %s -- finish that line and it is held as your next prompt"

      NO_LAYERS = -> { Mode::LayerSet.empty }

      # The countdown's key source when nothing lends one: no terminal, so the
      # countdown draws a plain line and reads no key.
      module NoKeys
        def self.tty? = false
      end

      # @param channel [Lain::Channel] drained by {#run}'s background thread
      # @param output [#print, #puts, #flush] default $stdout, a StringIO in specs
      # @param input [#tty?, #read_nonblock] the countdown's key source
      #   ({StdinPump.keys}, lent by the one reader of stdin); none by default
      # @param pastel [Pastel] the raw palette, still handed to the nested
      #   collaborators below
      # @param theme [Frontend::Theme] the named style vocabulary this class
      #   renders through -- derived from `pastel:` so an injected disabled
      #   palette stays disabled, and injectable on its own so a caller can
      #   restyle without restating the palette
      # @param prompt_renderer [#call] composes the prompt string from run
      #   state -- `call(text:, theme:) -> String`, newlines allowed. The
      #   default composes nothing, which is what keeps the bytes the line
      #   editor receives identical to the pre-seam prompt. Only the renderer
      #   is injectable, not the {Lain::Frontend::PromptComposer} around it: the theme is this class's
      #   to hand over, and a second one passed in could disagree with it
      # @param history_path [String] durable reline history file, under
      #   {Paths#state_home} by default -- injectable so specs use a tmpdir
      #   instead of touching real XDG state
      # @param clock [#call] monotonic time source for {#render_countdown},
      #   injectable for tests -- the same injected-clock seam {CLI::Shutdown}
      #   uses, so a countdown's remaining seconds are testable without a real
      #   clock tick
      # @param state_path [String] {StatusFeed}'s published state, resolved
      #   through `Lain::ProjectDir` -- the one locator {StatusFeed} and {CLI::Up}
      #   default through too, so the three renderers of one feed cannot name
      #   three different files. Injectable so specs use a tmpdir
      # @param wall_clock [#call] absolute time source for {#prompt}'s warmth
      #   snapshot and for the time {#stamp} puts on a status line,
      #   separate from `clock:` above -- {StatusFeed} publishes an
      #   absolute deadline (wall time), while `clock:` is {RunClock::MONOTONIC}
      #   and answers a different question. There is deliberately no shared
      #   WALL constant to pair with it -- see {RunClock::MONOTONIC}
      # @param layers [#call] answers the chat's {Mode::LayerSet} in force right
      #   now -- read, never kept, so a `/mode` flip reaches the next read (`vi`)
      #   and the next arrival. No layers by default, in which case
      #   {LineEditor} leaves Reline as it found it; a wait on the human rings
      #   unless `quiet` is up, and an informational arrival rings under `notify`
      # @param tmux [#call] takes the note an arrival rings with ({TmuxMessage})
      # @param completion_sources [Completion::Sources] where a `/command` or
      #   `@path` candidate comes from -- injectable so a caller that HAS the
      #   command registry and the skill catalog can hand them over, and so a
      #   spec completes against a fixture tree rather than the real cwd.
      #   Only the sources are injectable, not the {Completion} around them:
      #   the theme and the screen are this class's to hand over
      # @param after [#call] `after.call(delay) { ... }` runs the block once `delay` seconds have
      #   passed; injectable so a spec passes the start delay without waiting for it
      # @param alternate_screen [Boolean] whether {#run} draws on the terminal's
      #   alternate screen; false leaves the answer in the scrollback on exit
      def initialize(channel:, output: $stdout, input: NoKeys, pastel: Pastel.new(enabled: output.tty?),
                     theme: Theme.new(pastel:), prompt_renderer: PromptComposer::Null.new,
                     history_path: File.join(Paths.new.state_home, "history"),
                     clock: RunClock::MONOTONIC,
                     state_path: ProjectDir.new.state_path,
                     wall_clock: -> { Time.now }, layers: NO_LAYERS, tmux: TmuxMessage.new,
                     completion_sources: Completion::Sources.new, alternate_screen: true,
                     after: LongCalls::Timer.new)
        @channel = channel
        @calls = LongCalls.new(after:) { |event| print_decorated(Decorators::ToolCalled.new(event, running: true)) }
        @alternate_screen = alternate_screen
        @output = HangupSafe.new(output)
        @pastel = pastel
        @theme = theme
        build_prompt_stack(prompt_renderer:, history_path:)
        build_writers(input:, clock:, tmux:, layers:)
        @wall_clock = wall_clock
        @warmth = Warmth.new(path: state_path, clock: wall_clock)
        @inbox = inbox_on(output: @output, pastel:, wall_clock:)
        # Built here, CLAIMED in #run: constructing a TTY must not rebind the
        # human's keys. Draws through {Countdown#draw}, the existing owner of
        # writing to the screen while the prompt is live.
        @completion = Completion.new(sources: completion_sources, theme:, screen: @countdown.method(:draw))
      end

      # Non-blocking: render whatever is queued right now and return. The
      # building block {#run}'s background thread polls via #pop; specs call
      # this directly so an assertion needs no thread and no race.
      #
      # @return [Integer] number of events rendered
      def drain_and_render
        events = @channel.drain
        events.each { |event| render(event) }
        events.size
      end

      # ALWAYS gives the terminal back, even on a raising block, because a
      # wedged agent must never strand the human's shell inside chat mode. The
      # Channel is closed here too, defensively, so the background thread is
      # guaranteed to observe the close rather than leak past `run`'s return.
      #
      # Claiming the completion key happens HERE and not in #initialize because
      # it mutates process-global Reline state, and this is the moment lain is
      # entitled to it -- the terminal is ours from here.
      def run
        enter_alternate_screen if @alternate_screen
        Completion.install(@completion, notify: method(:render_warning))
        renderer = Thread.new { render_until_closed }
        yield self
      ensure
        @channel.close unless @channel.closed?
        # Each step runs though another raised, and the first failure is what
        # surfaces: a wedged renderer must not leave the terminal raw.
        settle(-> { renderer&.join }, -> { @calls.clear }, -> { @countdown.stop }, -> { @indicator.stop },
               -> { exit_alternate_screen if @alternate_screen })
      end

      # The prompt as the line editor is handed it: {Warmth}'s cache glyph -- a
      # per-prompt SNAPSHOT of {StatusFeed}'s published deadline, since Reline
      # fixes its prompt string for the whole wait -- then the painted words,
      # composed by {Lain::Frontend::PromptComposer}. Everything the rendering puts ABOVE the
      # editor's line is printed here, because Reline's prompt is one line and
      # it mangles a newline into a literal backslash-n rather than wrapping.
      #
      # A non-tty `output` gets no glyph, gated separately from `@pastel`'s own
      # disabled-when-non-tty styling because the glyph is plain text rather
      # than an escape Pastel would strip.
      #
      # @return [String] the one line the editor draws
      def compose(text)
        @composed = text
        rendering = @composer.compose(styled(text))
        @header = rendering.header
        rendering.editor_line(@output)
      end

      # The open prompt's header composed again, for a key that changed what it
      # says -- the approval key's lighter. Only a header of the same row count
      # is repainted, since the rows it takes are the ones above the prompt.
      #
      # @return [LineEditor::Repaint, nil] nil when nothing above the line changed
      def restyled
        fresh = @composer.compose(styled(@composed)).header
        return nil if @header.nil? || fresh == @header || fresh.size != @header.size

        @header = fresh
        LineEditor::Repaint.new(rows: fresh.size, paint: -> { repaint(fresh) })
      end

      # A prompt with no line editor under it -- a stream that is not a terminal.
      def print_prompt(text)
        @output.print(text)
        @output.flush
      end

      # Bracket a drawn prompt: while the block runs, and while `open` answers
      # that its prompt is still published, a note is held ({Notes}), and the
      # held notes print as the block ends.
      #
      # The completion menu is torn down HERE rather than by the key action that
      # drew it: a menu belongs to the prompt it was drawn under. In an `ensure`
      # because a prompt has THREE exits -- a submitted line, EOF, and the
      # {CLI::PromptBreaker} Interrupt {LineEditor}'s dispatch deliberately lets
      # through, which unwinds straight past a trailing statement.
      def drawing(open, &block)
        @notes.drawing(open, &block)
      ensure
        @completion.clear
      end

      # {History#append}, for the chat's {Intake}, which decides what is kept:
      # the line that reached `you>`, whole, unless it looks like a credential
      # ({Intake::Discretion}). The line editor's in-memory `Reline::HISTORY`
      # is fed by `reline(…, true)` and is not this.
      def remember(line) = @history.append(line)

      # The model's prose is content, not a status line, and is never stamped.
      def stamp(text) = "#{@wall_clock.call.strftime("%H:%M:%S")} #{text}"

      # Whether the `vi` layer is up at this read.
      def vi? = @layers.call.include?(:vi)

      # A line the human typed that was neither a command nor an answer, kept
      # for `you>` ({Intake#hold}) -- said, since a line nobody was told about
      # reads as swallowed.
      def render_held(line) = render_warning(stamp(format(HELD, legible(line))))

      # What the prompt that refused a held line says about itself, said right
      # after {#render_held}.
      def render_note(note) = render_warning(stamp(note))

      # Said after {#render_held} at `command>`, where the human most likely
      # meant the line as an answer.
      def render_held_not_an_answer(question:)
        render_warning(stamp(question ? HELD_BESIDE_QUESTION : HELD_BESIDE_APPROVAL))
      end

      # What the human typed in another pane, said back so the transcript reads as
      # a conversation. One line per row: a bare newline inside a drawn prompt
      # only moves down, and {#render_line} already ends each row correctly.
      def render_prompt_echo(text) = echoed("you> ", text)

      def render_human_note(text) = echoed(NOTED, text)

      def render_note_waiting = render_warning(stamp(NOTE_WAITS))

      def render_answer_echo(lines)
        render_line(:prompt, stamp(ANSWERED))
        lines.each { |line| render_line(:prompt, "  #{legible(line.truncate(ECHO_WIDTH))}") }
      end

      def render_discarded(partial) = render_warning(format(DISCARDED, legible(partial)))

      # A read stopped under a prompt it DREW -- the call decided elsewhere --
      # ends that line in words, when the prompt has any ({ApprovalPolicy::Asked}),
      # asked by message as {Inbox} asks a question for its summary.
      #
      # It runs as a read is being stopped, where a raise -- the terminal gone --
      # would replace the stop that is climbing; so the failure goes to the
      # channel as a {PromptUnclosed} instead, and the stop carries on.
      def close_prompt(text)
        if text.respond_to?(:closed)
          text.closed do |note|
            @notes.close_row(wrapped(@theme.paint(:warning, stamp(note)), raw: true))
          end
        end
      rescue StandardError => e
        report_unclosed(e)
      end

      # A prompt waiting its turn behind another ({Intake#read}) is announced
      # as a summons, when it has words for it ({ApprovalPolicy::Asked}).
      def queue_prompt(text)
        text.queued { |note| render_wait(stamp(note)) } if text.respond_to?(:queued)
      end

      # A waiting prompt that left without drawing says so in a line of its own,
      # having no row to end. Guarded for {#close_prompt}'s reason.
      def drop_prompt(text)
        text.dropped { |note| render_warning(stamp(note)) } if text.respond_to?(:dropped)
      rescue StandardError => e
        report_unclosed(e)
      end

      # Whether a line editor holds the terminal for a prompt right now.
      def prompt_drawn? = @notes.drawn?

      # Render the model's finished turn. Not Channel-sourced -- see the class
      # comment on why a synchronous Response bypasses the Channel entirely.
      def render_response(response)
        @indicator.stop
        markdown = Markdown.segments(response.text, prose: :response)
        render_turn(markdown.paint(@theme), verbatim: Markdown.verbatim_rows(markdown))
      end

      # A command's structured answer. One paint call PER SEGMENT, each under
      # the token that segment named, rather than one call over the whole line
      # -- the difference between "/status shows a warm marker" and "/status is
      # cyan". It closes through {#render_turn}, so a command's answer and a
      # model's turn end the same way BY CONSTRUCTION rather than by two copies
      # that happen to agree.
      def render_renderable(renderable)
        render_turn(renderable.paint(@theme))
      end

      def render_error(message) = render_line(:error, "error: #{message}")

      # Lines lain shows that quote the model's own words are masked; what the
      # human types is not.
      #
      # @param mask [#call] takes text and answers it with secrets masked
      # @return [self]
      def mask_with(mask)
        @mask = mask
        self
      end

      # Surface a question the agent has put to the human (ask_human).
      # Synchronous and Channel-bypassing for the same reason {#render_response}
      # is: the reply-path shows the question and reads the answer inline, a
      # finished exchange rather than a concurrently-arriving stream.
      def render_question(question)
        @indicator.clear
        @output.puts(@theme.paint(:question_label, "the agent asks:"))
        @output.puts(wrapped(@theme.paint(:question, @mask.call(question))))
        @output.flush
      end

      # A question ARRIVES as one line, not as {#render_question}'s modal
      # block -- the human keeps whatever they were doing and drains at their
      # own pace (/inbox here, or the nvim lain://inbox buffer).
      #
      # @param question [Tools::AskHuman::Announcement, String] a whole set
      #   wearing its one-line summary, or one question's bytes
      # @param from [#to_s, nil] who is stuck -- the item's own attribution.
      #   Absent, the note is today's unattributed line rather than a
      #   placeholder standing in for a name nobody supplied.
      #
      # The arrival is a wait on the human, so it rings ({Bell}) unless the
      # `quiet` layer is up.
      #
      # A note held behind a drawn prompt still rings at once: the bell and the
      # tmux message are how the human hears of it while they type.
      def render_arrival(question, from: nil)
        note = @inbox.arrival(question, from:)
        noted do
          @inbox.announce(note)
          @inbox.headlines(question)
        end
        @bell.ring_wait(note)
      end

      # A plain chat's question, whose answer is the next line typed: the
      # arrival says so, and the questions follow it whole, since the prompt
      # after them is where they are answered and a set cut to its first line
      # is one a human cannot answer.
      def render_asked(question, from: nil)
        note = @inbox.arrival(question, from:, pointer: Inbox::BELOW)
        noted do
          @inbox.announce(note)
          @inbox.document(question)
        end
        @bell.ring_wait(note)
      end

      # A line that summons the human rather than informs them -- a cockpit's
      # parked-call note, a review's "a file is waiting" ({CLI::Wiring#told}) --
      # rendered as {#render_warning} renders a note, and rung like an arrival.
      def render_summons(line)
        render_warning(line)
        @bell.ring(line)
      end

      # A line for a gate or a parked call the human must answer: rendered like
      # a summons, but rung unless the `quiet` layer is up.
      def render_wait(line)
        render_warning(line)
        @bell.ring_wait(line)
      end

      # The TTY-only drain. Lists every pending item (sender, age,
      # question), reads ONE answer, and yields it to the block when the human
      # actually typed one -- resolution stays the caller's (AskHuman#reply is
      # the Repl's seam, never this class's). `reader:` is injectable for the
      # same reason the Repl routes replies through the conductor's
      # read_reply: while a countdown ticker owns the bottom line, a bare
      # prompt read would race it for stdin (see exe/lain's approval_surface
      # comment); specs and direct callers get the plain prompt.
      #
      # The item that answer belongs to is yielded BESIDE it: a caller working
      # out which set an answer resolved on its own disagreed with this one the
      # moment the human drained from a prompt that was not the oldest item's.
      # One value names both the document that was printed and the set that gets
      # the answer, so they cannot come apart.
      #
      # @param items [Enumerable<#question>] the pending set to list, each
      #   answering to `#question`, `#from` and `#asked_at`
      # @param reader [#call] reads one line -- the conductor's reply read, so
      #   the answer comes off the rail like every other line
      # @param answering [#question] the item this drain answers -- the oldest
      #   listed by default, which is what `/inbox` at `you>` means, and the
      #   parked item when a reply prompt drains mid-ask
      # @param gesture [String] the line under the document naming what the human
      #   can do here -- {Inbox::TYPED_GESTURE} for a chat with no editor
      # @param held [Array<#epic_slug, #stage, #artifact_digest>] gates a human holds, listed with the command that
      #   answers each; a typed line never answers one
      def drain_inbox(items, reader:, answering: items.first, gesture: Inbox::GESTURE, held: [], &on_answer)
        @inbox.drain(items, reader:, answering:, gesture:, held:, &on_answer)
      end

      # One countdown tick: render remaining time + offered keys on the
      # bottom status line, then make one non-blocking attempt to read a key
      # and forward it to the shutdown coordinator. Called once per tick by
      # the caller's own timer -- this method does no sleeping itself, so an
      # injected clock drives successive calls into successive renders with
      # no real waiting, and ticks keep landing even while no key arrives.
      #
      # The first interactive tick opens the countdown's WINDOW (raw+no-echo
      # terminal mode, ownership of the bottom line); the window stays open
      # across ticks until {#stop_countdown} closes it. Delegates to
      # {Countdown} rather than growing this class -- see its comment for why
      # the split exists.
      #
      # @param deadline [Numeric] absolute time (same clock as the injected
      #   `clock:`) the window closes
      # @param options [Hash] the window's collaborators, passed through whole
      # @option options [#signal] :coordinator required; where a pressed key lands
      # @option options [Hash] :bindings single-char key -> {CLI::Shutdown} input
      #   symbol; defaults to c/w/r
      def render_countdown(deadline:, options:)
        @countdown.render(deadline:, options:)
      end

      # End the countdown window: erase the status line from the bottom of
      # the screen, restore the terminal mode saved when the window opened,
      # and return {#render}'s channel events to the plain no-window path.
      # Idempotent -- the seam shutdown calls when {CLI::Shutdown}'s on_transition
      # reports :running (a cancel) or the window otherwise ends, and {#run}'s
      # ensure calls defensively.
      def stop_countdown
        @countdown.stop
      end

      # The frontend's ONE-LINE note seam, and the palette stays in TTY proper.
      # Callers: a collaborator's degraded-path warning ({History}'s and
      # {Completion}'s `notify:`), the line editor the pump runs, and the run's
      # line to the human ({CLI::Wiring#told}), which is how `request_review`
      # says a file is waiting on them now that no desktop surface does.
      def render_warning(message) = render_line(:warning, message)

      # A settled or failed ask, put through {#render} like any other event,
      # so the bell rings for it.
      def announce(record) = @channel.offer(record)

      private

      # Empty string, never nil, when `output` is not a real terminal or
      # {StatusFeed} has published nothing yet: concatenation with "" is a no-op,
      # so the prompt is byte-identical to one with no warmth glyph.
      def warmth_prefix
        return "" unless @output.tty?

        @warmth.prefix(@pastel)
      end

      # One themed line, printed and flushed -- a forgotten flush is invisible
      # until it is not. {#render_question} is deliberately NOT folded in: it
      # prints two lines under one flush, and routing it through here would cost
      # an extra flush per question.
      def render_line(token, text)
        noted do
          @output.puts(wrapped(@theme.paint(token, text)))
          @output.flush
        end
      end

      def noted(&block)
        @indicator.clear
        @notes.note(&block)
      end

      def styled(text) = "#{warmth_prefix}#{@theme.paint(:prompt, text)}"

      # Raw mode returns no carriage on a newline, and the old prompt rows go
      # with `\e[J` so the editor draws its own beneath.
      def repaint(rows)
        @countdown.writing do
          @output.print("#{rows.map { |row| "\r\e[K#{row}\r\n" }.join}\e[J")
          @output.flush
        end
      end

      # The human's own bytes, said back: a control character they typed ahead
      # -- a Ctrl-D, a paste bracket -- is shown rather than sent to the screen.
      def legible(text) = Utf8.escaped(text)

      def legible_lines(text) = text.split("\n", -1).map { |row| legible(row) }

      def echoed(label, text)
        first, *rest = legible_lines(text)
        render_line(:prompt, stamp("#{label}#{first}"))
        rest.each { |row| render_line(:prompt, "#{" " * stamp(label).length}#{row}") }
      end

      # The background render loop: blocking drain of the Channel so live tool
      # output (a running bash command's stdout) renders as it arrives rather
      # than waiting for a poll tick. {Channel#drain}'s block form pops-until-
      # closed and yields each event, returning once the Channel is closed AND
      # drained -- this thread's only exit.
      def render_until_closed
        @channel.drain { |event| render(event) }
      end

      # Find the decorator that presents this event, or skip one this frontend
      # does not render. The color/format knowledge lives in the decorator.
      #
      # The print routes through {Countdown#print_above} because the countdown
      # owns the bottom line while it is active: the status line steps out of the
      # way, the event prints above, the status line redraws -- never a torn
      # splice. With no countdown active the only line-ending question left is
      # the decorator's own, so its answer travels with its bytes. The guard
      # covers BOTH ways an event can decline to print: no decorator at all, and
      # a decorator that rendered nothing.
      def render(event)
        @indicator.start if working?(event)
        @indicator.stop if event.is_a?(Telemetry::AskSettled)
        track_call(event)
        decorator = Decorators.for(event)
        print_decorated(decorator) if decorator
        ring_for(decorator)
      end

      def track_call(event)
        return unless event.is_a?(Telemetry::ToolCalled)

        event.phase == "start" ? @calls.start(event) : @calls.finish(event)
      end

      def print_decorated(decorator)
        rendered = decorator.render(@theme)
        return if rendered.nil?

        @indicator.clear
        rendered = stamp(rendered) if decorator.stamped?
        @countdown.print_above(fitted(rendered, decorator), line_shaped: decorator.line_shaped?)
      end

      def ring_for(decorator)
        note = decorator.note if decorator.respond_to?(:note)
        @bell.ring(note) if note
      end

      # The mask is read at each print, so {#mask_with} reaches an inbox built before it.
      def inbox_on(output:, pastel:, wall_clock:)
        @mask = :itself.to_proc
        Inbox.new(output:, pastel:, clock: wall_clock, stamp: method(:stamp), fit: method(:wrapped),
                  mask: ->(text) { @mask.call(text) })
      end

      def indicator_on(countdown, clock:)
        Indicator.new(output: Notifier::Drawn.new(countdown), theme: @theme, clock:, tty: @output.tty?)
      end

      def working?(event)
        event.is_a?(Telemetry::RequestSent) && [nil, "agent"].include?(event.requester)
      end

      # A tool's streamed chunk is not a line, and breaking it would put a
      # newline where the command did not.
      def fitted(rendered, decorator)
        return rendered unless decorator.line_shaped?

        wrapped(rendered, verbatim: decorator.respond_to?(:verbatim_rows) ? decorator.verbatim_rows : [])
      end

      # A pipe has no width of its own, and whatever reads it should decide.
      # While a prompt is drawn the terminal is raw and a bare newline only
      # moves down, so the rows are joined the way {Notes} ends its own lines.
      def wrapped(text, raw: @notes.drawn?, verbatim: [])
        return text unless @output.tty?

        Wrap.call(text, width:, eol: raw ? "\r\n" : "\n", verbatim:)
      end

      # How a finished turn ENDS: the already-styled body, the rule beneath it,
      # then flush. One method rather than one copy per renderer, so a change to
      # the ending reaches a model's turn and a command's alike.
      #
      # The leading `::` below is load-bearing: unqualified `TTY::Screen` would
      # resolve `TTY` to this very class, since we are lexically inside a class
      # of the same name.
      def render_turn(styled, verbatim: [])
        @indicator.clear
        @output.puts(wrapped(styled, verbatim:))
        @output.puts(rule)
        @output.flush
      end

      def rule
        @theme.paint(:rule, rule_glyph * width)
      end

      def rule_glyph
        @output.tty? && Encoding.default_external == Encoding::UTF_8 ? "\u2500" : "-"
      end

      # The width of the stream being written. `TTY::Screen` measures stderr,
      # so `lain 2>log` wrapped the transcript at 80 columns; it stays as the
      # fallback for a stream with no window of its own.
      def width
        @output.winsize.last
      rescue NoMethodError, SystemCallError
        ::TTY::Screen.width
      end

      def enter_alternate_screen
        @output.print(ALTERNATE_SCREEN_ON)
        @output.print(::TTY::Cursor.clear_screen)
        @output.flush
      end

      # Exception, not StandardError: an Interrupt or a cancel landing in one step
      # must not leave the terminal raw, and it outranks an ordinary failure.
      def settle(*steps)
        failures = steps.filter_map do |step|
          step.call
          nil
        rescue Exception => e # rubocop:disable Lint/RescueException
          e
        end
        raise failures.find { |failure| !failure.is_a?(StandardError) } || failures.first unless failures.empty?
      end

      def exit_alternate_screen
        @output.print(ALTERNATE_SCREEN_OFF)
        @output.flush
      end
    end

    class TTY
      # Reopened rather than nested in TTY's own class body -- the shutdown.rb
      # idiom, which keeps each body within Metrics/ClassLength instead of
      # loosening it.

      # So a verdict line missing from the screen has a reason somewhere.
      PromptUnclosed = Data.define(:error_class, :message) do
        def initialize(error_class:, message:)
          super(error_class: error_class.to_s.dup.freeze, message: message.to_s.dup.freeze)
        end

        # @param error [StandardError]
        # @return [PromptUnclosed]
        def self.of(error) = new(error_class: error.class.name, message: error.message)
      end

      private

      # Offered, not pushed: the reader is unwinding, and the render thread that
      # drains a full channel may have died with the terminal.
      def report_unclosed(error)
        @channel.offer(PromptUnclosed.of(error))
        nil
      end

      # The two collaborators a drawn prompt uses on either side of the pump's
      # read: compose the prompt string, durably record what was accepted.
      # Placed HERE, beside the collaborators it builds, because this block is
      # where the parts that are not "owning the terminal" live. They share a
      # `notify:` because a degraded collaborator reports through the
      # frontend's one warning line.
      # A notifier writes through the terminal's writer lock, like every other
      # out-of-band write; any other duck is handed on untouched.
      def written_by(countdown, tmux)
        tmux.respond_to?(:bound_to) ? tmux.bound_to(Notifier::Drawn.new(countdown)) : tmux
      end

      def build_prompt_stack(prompt_renderer:, history_path:)
        @composer = PromptComposer.new(theme: @theme, renderer: prompt_renderer, notify: method(:render_warning))
        @history = History.new(path: history_path, notify: method(:render_warning))
      end

      # Everything that writes to the screen from beside the editor, sharing the one
      # {Countdown} so none of them tears the status line.
      def build_writers(input:, clock:, tmux:, layers:)
        @layers = layers
        @countdown = Countdown.new(output: @output, input:, pastel: @pastel, clock:)
        @indicator = indicator_on(@countdown, clock:)
        @bell = Bell.new(output: @output, layers:, tmux: written_by(@countdown, tmux))
        @notes = Notes.new(output: @output, writer: @countdown)
      end

      # Durable history: write-through on each kept line rather
      # than dump-at-exit, so a SIGKILL between prompts loses at most nothing.
      # Durable means close()-durable (the process dying), not fsync-durable --
      # shell history does not warrant an fsync per line.
      #
      # WRITE-ONLY, and that is the whole of what changed: nothing reads this
      # file back. Up-arrow walks `Reline::HISTORY`, which Reline fills from the
      # lines THIS process accepted, so recall is scoped to the session the
      # human is sitting in.
      #
      # The file is not LOADED, because one path (`Paths#state_home`) is shared
      # by every session of every project and `lain up` puts several chat panes
      # on it at once -- so the ring a human walked was a merge of other
      # projects, other days, and the pane next door, ordered by whichever
      # process happened to flush first.
      #
      # It keeps being written because the write is what a project-scoped recall
      # would later read: {Paths#sessions_dir} already partitions by project, so
      # scoping the RECALL is a path argument at one call site. A cockpit's
      # lines are written by the chat, as they reach its `you>`, and not by the
      # pane they were typed in. A command run at `command>` is not kept: prose
      # typed there is held and kept when `you>` takes it, so keeping the
      # `command>` line too would write that prose twice.
      class History
        POINTER_KEY = /\A[0-9a-f]{12}\z/
        POINTER_FILE = /\Apointers-[0-9a-f]{16}\.json(?:\.\d+-[0-9a-f]{16}\.partial)?\z/

        # @param path [String] the durable history file
        # @param notify [#call] renders a degraded-path warning line
        #   ({TTY#render_warning}) -- presentation stays out of this class
        def initialize(path:, notify:)
          @path = path
          @notify = notify
          @writable = true
          @warned = false
        end

        # Append-only, 0600 -- history is a secret-adjacent surface (pasted
        # keys), so the creation mode is passed to open() itself: the file is
        # never readable beyond its owner, not even between an open and a
        # chmod (umask can only remove bits, and 0600 has none it may
        # remove). A failure here (unwritable state dir) degrades to a
        # rendered warning instead of crashing the prompt loop, and only
        # warns once even if every subsequent write keeps failing.
        def append(line)
          return unless @writable

          reclaim_legacy_directory
          FileUtils.mkdir_p(File.dirname(@path))
          File.open(@path, File::WRONLY | File::CREAT | File::APPEND, 0o600) { |f| f.puts(line) }
        rescue SystemCallError => e
          @writable = false
          warn_unavailable(e)
        end

        private

        # Homes first used while the history pointers shared this path hold a directory
        # of them here; it is moved aside only when every entry is a pointer file, and
        # whatever is not recognised is left for the human.
        def reclaim_legacy_directory
          return unless File.directory?(@path)

          keys = legacy_pointer_keys
          keys ? move_pointer_keys(keys) : warn_unavailable(Errno::EISDIR.new(@path))
        rescue SystemCallError => e
          warn_unavailable(e)
        end

        # @return [Array<String>, nil] the key directories, or nil when anything else is there
        def legacy_pointer_keys
          return if File.symlink?(@path)

          keys = Dir.children(@path)
          keys if keys.all? { pointer_key?(File.join(@path, _1)) }
        end

        def pointer_key?(dir)
          File.basename(dir).match?(POINTER_KEY) && !File.symlink?(dir) && File.directory?(dir) &&
            Dir.children(dir).all? { POINTER_FILE.match?(_1) && File.lstat(File.join(dir, _1)).file? }
        end

        def move_pointer_keys(keys)
          target = File.join(File.dirname(@path), "history-pointers")
          FileUtils.mkdir_p(target, mode: 0o700)
          keys.each { move_pointer_files(_1, target) }
          Dir.rmdir(@path)
        end

        # A pointer file is a cache, so the copy a newer launch already wrote wins.
        def move_pointer_files(key, target)
          from = File.join(@path, key)
          FileUtils.mkdir_p(File.join(target, key), mode: 0o700)
          Dir.children(from).each do |name|
            kept = File.join(target, key, name)
            File.exist?(kept) ? File.delete(File.join(from, name)) : File.rename(File.join(from, name), kept)
          end
          Dir.rmdir(from)
        end

        def warn_unavailable(error)
          return if @warned

          @warned = true
          @notify.call("warning: history unavailable (#{error.message})")
        end
      end

      # The cache marker at the prompt. Reads {StatusFeed}'s published state
      # FILE rather than an in-process registry, since StatusFeed and TTY may be
      # different processes -- and reads it through {StatusFeed::Reading}, which
      # is the one place the deadline comparison and the two glyphs live. This
      # class is what is LEFT once that moves out: which palette colour each
      # answer takes, and the fact that "nothing published" draws nothing at all.
      #
      # Re-read on every render, deliberately. The marker a human watches for
      # while idle is the one that has to go cold on its own, and the published
      # HUD string cannot -- it is stamped at publish time, and a publish needs
      # an event.
      class Warmth
        # @param path [String] StatusFeed's published state file
        # @param clock [#call] absolute (wall) time source, injectable so a
        #   spec never races a real deadline comparison
        def initialize(path:, clock:)
          @path = path
          @clock = clock
        end

        # @param pastel [Pastel] presentation stays out of this class, as with
        #   every other TTY collaborator -- callers hand in the palette
        # @return [String] a colored glyph + trailing space, or "" when
        #   nothing has published a deadline yet (no file, or a fresh
        #   StatusFeed whose `cache_deadline` is still `null`) -- callers
        #   never branch on nil, they just concatenate
        def prefix(pastel)
          case StatusFeed::Reading.at(@path).warmth(now: @clock.call)
          when :warm then "#{pastel.green(StatusFeed::Reading::WARM)} "
          when :cold then "#{pastel.dim(StatusFeed::Reading::COLD)} "
          else ""
          end
        end
      end

      # The arrival note and the /inbox drain listing. Presentation only: the
      # reply RESOLUTION stays with the caller's block.
      #
      # A LISTED ROW IS NOT THIS CLASS'S: {Tools::AskHuman::InboxRow} draws it,
      # sender clamp, age and line-break scrub included, and the editor's
      # lain://inbox draws the same one. This surface hands in the instant to
      # age against and paints two columns; nothing else here is a row. That is
      # not the cross-layer reach a comment here once refused -- that was one
      # frontend loading ANOTHER, where this is both frontends reading the row
      # owned by the tool that asks the question, which depends on neither.
      class Inbox
        # Both surfaces, always: which one is live is not a fact this class can
        # hold -- nvim dies mid-session and `/inbox` answers regardless -- so a
        # note naming only one would be wrong the moment the editor came or
        # went. The buffer is named as the editor names it, so it can be typed.
        POINTER = "answer in lain://inbox, or /inbox"

        # A chat with no editor answers a question at its next prompt.
        BELOW = "answer below, or /inbox"

        MAX_HEADLINES = 6

        # The chat pane's share of a gate's lines; the whole text is one /inbox away.
        GATE_LINES = 8

        # What a later gate says in place of the reply instruction the first one printed.
        REPLY_AGAIN = "reply y or n, or a reason"

        # What a human can do HERE, said once above the prompt. The document
        # below renders the same checkboxes the editor ticks and a terminal
        # has no gesture for them, so prose is the only answer this surface
        # takes -- and a row of `- [ ]` with nothing that can tick it is a
        # puzzle nobody should have to solve.
        GESTURE = "type a reply -- ticking boxes is the nvim buffer"

        # The same line for a chat with no editor, where naming a buffer
        # would point at something that does not exist.
        TYPED_GESTURE = "type a reply"

        # Characters of the question the `human>` prompt quotes; the listing above holds the rest.
        ANSWERING_WIDTH = 40

        # Which columns this surface paints, and the whole of what it adds to a
        # shared row. A table rather than a branch per column, so a row drawn
        # here and one drawn in the editor can differ by escape codes and by
        # nothing else.
        COLOURS = { from: :yellow, age: :dim }.freeze

        # @param output [#puts, #flush] where the arrival note and drain listing are written
        # @param pastel [Pastel] presentation stays out of this class, as with
        #   every other TTY collaborator -- callers hand in the palette
        # @param clock [#call] absolute (wall) time for ages, {Warmth}'s seam
        # @param stamp [#call] puts the time on an arrival note
        # @param fit [#call] breaks a printed block to the terminal's width
        # @param mask [#call] masks the model's words before they are printed
        def initialize(output:, pastel:, clock:, stamp:, fit: :itself.to_proc, mask: :itself.to_proc)
          @mask = mask
          @stamp = stamp
          @output = output
          @pastel = pastel
          @clock = clock
          @fit = fit
        end

        # One line, never {TTY#render_question}'s modal block -- and one line
        # whatever the arrival's size, because what is announced is the value's
        # own `#summary`: {Announcement#summary} for a question set, already
        # the row the editor's inbox shows, and
        # {Tools::AskHuman::Handback#summary} for a reply handed back, which is
        # the bound's one-sentence measurement rather than the reply itself.
        #
        # @return [String] the note, unpainted, for whatever else announces it
        def arrival(question, from: nil, pointer: POINTER)
          @mask.call(Tools::AskHuman::InboxRow.one_line("? #{asker(from)}#{summarized(question)}  -- #{pointer}"))
        end

        def announce(note)
          @output.puts(@fit.call(@pastel.yellow(@stamp.call(note))))
          @output.flush
        end

        # A human answering from the chat should not have to open the inbox to
        # learn what was asked.
        def headlines(question)
          return print_gate(question, indent: "  ") if gate?(question)

          shown = shown_lines(question)
          return if shown.empty?

          if listed?(question) && shown.size > MAX_HEADLINES + 1
            shown = shown.first(MAX_HEADLINES) << "... #{shown.size - MAX_HEADLINES} more in /inbox"
          end
          shown.each { |line| @output.puts(@fit.call(@pastel.yellow(@mask.call("  #{line}")))) }
          @output.flush
        end

        # A question set's document, on its own. Only a set's: a reply handed
        # back for being too long answers `document` with that whole reply,
        # which the drain shows on request and an arrival must not print.
        def document(question)
          return print_gate(question) if gate?(question)
          return unless question.is_a?(Tools::AskHuman::Announcement)

          @output.puts(@fit.call(@mask.call(document_for(question, gesture: TYPED_GESTURE).join("\n"))))
          @output.flush
        end

        # List, print the document of the set being answered, read one answer
        # through `reader`, and yield it when the human typed one. An empty
        # inbox says so and never prompts.
        #
        # `answering` is the caller's own object and is not handed back: it
        # already knows which item it named, and a round trip would only offer
        # a second place for the two to disagree.
        def drain(items, reader:, answering:, gesture: GESTURE, held: [])
          return render_empty if items.empty? && held.empty?
          return list_held(held) if items.empty?

          show([*listing(items, answering, gesture), *held_lines(held)])
          answer = accepted(answering, reader)
          yield answer unless answer.empty?
        end

        private

        # Read until the human types something the record can carry. Three
        # outcomes, two of which end the read: nothing typed (""), an answer the
        # record accepts, and a REFUSAL -- a reply past the answer set's byte
        # bound, or bytes that are not UTF-8 -- rendered where they typed it and
        # asked again. Raising instead unwound into the caller's `ensure` and
        # retired the only line the question could be answered through.
        #
        # Lazy, so the first settled line stops the reads; iterative rather than
        # recursive, because a caller that never types anything acceptable is a
        # real caller and each attempt would cost a frame.
        def accepted(answering, reader)
          Enumerator.produce { reader.call(prompt_for(answering)).to_s }
                    .lazy.filter_map { |typed| settled(answering, typed) }.first
        end

        # nil is "ask again", the one value `filter_map` drops. {Blankness}
        # rather than `strip` so this agrees, character for character, with
        # what {Question::AnswerSet} treats as no prose at all: a
        # whitespace-only line used to be yielded, dropped there as blank, and
        # rendered back as a document asserting the human had answered
        # nothing -- a claim they never made, delivered as their reply.
        def settled(answering, typed)
          return "" if Blankness.blank?(typed)

          answered(answering, typed)
        rescue ArgumentError => e
          refuse(e)
          nil
        end

        # A prompt that names its question, so a human reading `human>` after a
        # long listing does not guess which item a typed line will answer.
        def prompt_for(answering)
          from = Tools::AskHuman::InboxRow.sender(answering.from)
          "human> (answering #{from}: #{clipped(summarized(answering.question))}) "
        end

        def clipped(summary)
          one_line = Tools::AskHuman::InboxRow.one_line(summary)
          return one_line if one_line.length <= ANSWERING_WIDTH

          "#{one_line[0, ANSWERING_WIDTH + 1].sub(/\s*\S*\z/, "")} ..."
        end

        def list_held(held) = show(held_lines(held))

        def gate?(question) = question.respond_to?(:gate_kind)

        # The lead is already the arrival note, so what prints is the body and
        # the reply line. The body is capped to what the chat pane can scroll
        # past; the reply line is not, being what a human cannot answer without.
        def print_gate(question, indent: "")
          body = question.preface_lines.drop(1)
          body = [*body.first(GATE_LINES), "... full text in /inbox"] if body.size > GATE_LINES
          lines = [*body, reply_line(question)].map { |line| @fit.call(@pastel.yellow(@mask.call("#{indent}#{line}"))) }
          lines.each { |line| @output.puts(line) }
          @output.flush
          tell_grammar(question)
        end

        def tell_grammar(question)
          @grammar_told = true if question.gate_kind == :gate
        end

        # A wave's reply names issues, so it is said whole every time; only a
        # lone gate's yes-or-no grammar is worth telling once.
        def reply_line(question) = grammar_told_for?(question) ? REPLY_AGAIN : question.reply

        def grammar_told_for?(question) = @grammar_told && question.gate_kind == :gate

        def show(lines)
          @output.puts(@fit.call(lines.join("\n")))
          @output.flush
        end

        def held_lines(held)
          held.map do |gate|
            "held gate #{gate.epic_slug} #{gate.stage}: lain epic approve|deny #{gate.artifact_digest}"
          end
        end

        def refuse(error)
          @output.puts(@fit.call(@pastel.yellow("that reply cannot be recorded -- #{error.message}")))
          @output.flush
        end

        def render_empty
          @output.puts(@pastel.dim("(no questions pending)"))
          @output.flush
        end

        # Every pending item as one line, then the document of the ONE item
        # this drain answers -- never a document per item. The drain reads
        # exactly one answer, so a document for any other set would show a
        # human the questions their reply is not going to answer, which is the
        # one thing a reply surface must never do.
        #
        # ONE clock read for the whole listing: two rows of one drain aged
        # against two moments is the same defect, one surface down, that
        # sharing the row closes between surfaces.
        def listing(items, answering, gesture)
          now = @clock.call
          [*items.map { |item| line_for(item, now) }, *document_for(answering.question, gesture:)]
        end

        # The block below the listing, asked OF the value rather than
        # assembled here: a question set renders the same markdown the editor
        # opens it in, so the two surfaces show one document rather than two
        # renderings that can disagree, and a handback of the human's own
        # oversized reply renders that reply -- which is where "shown their own
        # text again" is served, the one-line row above being the wrong place
        # for it. Type-tested for the set alone, this drew nothing at all for a
        # handback, so `/inbox` offered a confirmation with nothing to confirm.
        #
        # A bare String on this seam has no document, which is a documented
        # case rather than an oversight.
        def document_for(question, gesture: GESTURE)
          return [] unless question.respond_to?(:document)

          ["", question.document.chomp, "", @pastel.dim(gesture)]
        end

        # A typed reply answers the WHOLE set in prose, and the caller resolves
        # with that value's own rendering -- byte-identical to the editor's `:w`
        # path, so the model cannot tell which surface a prose answer came from.
        # The human's words are blockquoted there, so nothing they type can forge
        # the grammar.
        #
        # A question carrying no set answers with the line as typed, still held
        # to what the record can hold: an answer that cannot be written reaches
        # the Store and raises THERE, one frame past every surface that could
        # have let the human retype it.
        def answered(item, answer)
          question = item.question
          return Question::Rules.prose(answer, "a typed reply") unless question.is_a?(Tools::AskHuman::Announcement)

          Question::AnswerSet.new(questions: question.set, text: answer).render
        end

        # Sender and age lead so a glance answers "who is stuck, and for how
        # long" before the question itself is read. One line per item, which
        # is the summary's job and not the bytes': for a LONE question those
        # bytes are the body verbatim, so a question with a table in it was a
        # five-line row that buried the item under it and then repeated,
        # verbatim, in the document below.
        #
        # The line itself is {Tools::AskHuman::InboxRow}'s, and so is the scrub
        # that keeps it to one terminal line -- this surface hands in the
        # instant to age against and paints two of the three columns.
        def line_for(item, now)
          Tools::AskHuman::InboxRow
            .at(from: item.from, summary: summarized(item.question), asked_at: item.asked_at, now:)
            .drawn { |column, text| painted(column, text) }
        end

        def painted(column, text)
          colour = COLOURS[column]
          colour ? @pastel.public_send(colour, text) : text
        end

        # An {Announcement}'s BYTES are a lone question's body verbatim -- a
        # table or a fenced diff, deliberately, because the document below
        # renders them -- so every one-line surface reads the summary it
        # derived instead. Bounded there, never re-clamped here.
        #
        # Asked by MESSAGE, not by class, and the class test is what broke:
        # {Tools::AskHuman::Handback} is a String subclass too, and its bytes
        # are the measurement followed by the entire oversized reply. Passed
        # through as a bare String it printed 64 KiB -- or 5 MiB -- as one
        # unwrapped terminal line, where the same seam clamps a 5,000-byte
        # {Announcement} to under 200. A genuinely bare String is still its own
        # summary: that is what a caller announcing prose meant.
        def summarized(question)
          return "#{question.set.size} questions" if listed?(question)

          question.respond_to?(:summary) ? question.summary : question
        end

        def shown_lines(question)
          return question.headlines if listed?(question)
          return [] unless question.is_a?(Tools::AskHuman::Announcement)

          # One line is already the note itself, so a body line would only repeat it.
          lines = question.split(/\R/).map { |line| Tools::AskHuman::InboxRow.one_line(line) }
          lines.size > 1 ? lines : []
        end

        def listed?(question) = question.is_a?(Tools::AskHuman::Announcement) && question.set.size > 1

        # "" for an arrival nobody attributed, so the note concatenates back to
        # the unattributed line rather than branching on a missing name.
        def asker(from)
          name = Tools::AskHuman::InboxRow.sender(from)
          name.empty? ? "" : "#{name} "
        end
      end

      # The terminal's bell and tmux's message for what arrives for the human.
      # Informational arrivals ring only while the `notify` layer is up; a wait
      # on the human rings unless the `quiet` layer is. No desktop notifier
      # exists, and this is not one.
      class Bell
        BEL = "\a"

        # @param output [#print, #flush] the terminal the arrival was written to
        # @param layers [#call] answers the {Mode::LayerSet} in force, at each arrival
        # @param tmux [#call] takes the note ({TmuxMessage})
        def initialize(output:, layers:, tmux:)
          @output = output
          @layers = layers
          @tmux = tmux
        end

        def ring(note)
          sound(note) if @layers.call.include?(:notify)
        end

        def ring_wait(note)
          sound(note) unless @layers.call.include?(:quiet)
        end

        private

        def sound(note)
          @output.print(BEL)
          @output.flush
          @tmux.call(note)
        end
      end

      # `tmux display-message` with an arrival's note, against the server the
      # chat itself runs under: its own `$TMUX`, handed on by name, so the note
      # reaches the human's tmux and no other. Outside tmux it runs nothing.
      #
      # Off the caller's stack and under a timeout, because the caller is an
      # arrival being rendered, and a tmux that is wedged or slow to answer
      # must cost the human the message and never the render. Every failure is
      # swallowed for the same reason: by then the note is on the screen and
      # the bell has rung.
      #
      # tmux expands a message as a FORMAT -- `#(...)` runs a shell command and
      # `%` goes through strftime -- and a note carries model-written text, so
      # both are escaped into literals. `display-message -l` would say the same,
      # but not every tmux a chat runs under knows the flag.
      class TmuxMessage
        TIMEOUT = 2

        # A status line's worth; tmux cuts a message at the client's width anyway.
        LIMIT = 200

        SESSION = %w[TMUX TMUX_PANE].freeze

        # @param env [#[], #slice] the chat process's environment
        # @param shell_out [#call] builds the command, `Shell::Out.new`'s shape
        # @param background [#call] runs the block off the caller's stack
        def initialize(env: ENV, shell_out: Shell::Out.public_method(:new),
                       background: Thread.public_method(:new))
          @env = env
          @shell_out = shell_out
          @background = background
        end

        def call(note)
          return if @env["TMUX"].to_s.empty?

          @background.call { display(note) }
          nil
        end

        private

        # The escaping happens here, under the rescue, rather than before the
        # hand-off: a caller such as `request_review` counts its line to the
        # human as delivered only once the call returns.
        def display(note)
          @shell_out.call("tmux", "display-message", literal(note), environment: @env.slice(*SESSION),
                                                                    timeout: TIMEOUT).run_command
        rescue StandardError
          nil
        end

        # Scrubbed first: a note can carry a file name, whose bytes nothing
        # promises are UTF-8, and every pattern below raises on invalid ones.
        def literal(note)
          Utf8.escaped(note.to_s.scrub[0, LIMIT]).gsub("#", "##").gsub("%", "%%")
        end
      end

      # The notes that arrive while a prompt is drawn: HELD, and printed in the
      # order they arrived the moment that prompt closes, before the next one
      # draws. A note never interrupts the line editor's read, so what the human
      # is typing -- its text, its cursor, vi's mode -- is never touched and the
      # prompt never torn. The live surface for an arrival is the input pane.
      #
      # Two notes print at once rather than wait. One from inside the read
      # itself -- a sweep in the pre-input hook, a key action -- is the editor's
      # own, returned by hand because a newline in raw mode does not return the
      # carriage. One for a prompt already withdrawn is its closing line
      # ({#close_row}), printed by a reader that is unwinding.
      class Notes
        # A prompt being drawn: whether it is still published, and the fiber
        # whose read draws it.
        Drawn = Struct.new(:open, :reader)

        # No prompt drawn: nothing holds a note, and nothing holds the terminal raw.
        UNDRAWN = Drawn.new(-> { false }, nil).freeze

        # A prompt left drawn while a fleet keeps arriving holds the newest this
        # many, and says how many older ones went.
        LIMIT = 200
        DROPPED = "%d earlier notes were dropped while the prompt was drawn"

        # @param output [#print] the terminal
        # @param writer [#writing] the one writer lock the countdown and the
        #   completion menu share
        def initialize(output:, writer:)
          @output = output
          @writer = writer
          @guard = Mutex.new
          @held = []
          @dropped = 0
          @drawn = UNDRAWN
          @row_open = false
          @typed_over = false
        end

        # A read that returns has ended its own row. One stopped under a prompt
        # withdrawn with no closing words has not, so the notes it held start a
        # row of their own -- and so does the next prompt, when words typed at
        # the stopped one are still on that row. An empty one is drawn over.
        def drawing(open)
          end_typed_row
          @guard.synchronize do
            @drawn = Drawn.new(open, Fiber.current)
            @row_open = true
          end
          yield.tap { @guard.synchronize { @row_open = false } }
        ensure
          @guard.synchronize do
            @drawn = UNDRAWN
            @typed_over = @row_open && LineEditor.typed?
          end
          flush
        end

        def drawn? = @guard.synchronize { !@drawn.equal?(UNDRAWN) }

        # The closing line of a prompt whose read is still unwinding: the row
        # the prompt drew is ended first, so it stays in the scrollback, and
        # the line ends its own row, so the chat's next output does not join it.
        # Written raw rather than through {#note}, whose newline leaves the
        # cursor a row down but not yet returned. It never waits behind a held
        # prompt: it is the unwinding reader's own line.
        def close_row(line)
          open = @guard.synchronize { @row_open.tap { @row_open = false } }
          @writer.writing do
            @output.print("#{"\r\n" if open}#{line}\r\n")
            @output.flush
          end
        end

        # @return [void]
        def note(&print)
          return if @guard.synchronize { holding?.tap { |held| hold(print) if held } }

          flush
          write(&print)
        end

        private

        def holding? = !@drawn.reader.equal?(Fiber.current) && @drawn.open.call

        # Written as the next prompt opens rather than as the stopped one
        # unwinds, where a write could wait on the lock with the stop climbing.
        def end_typed_row
          typed = @guard.synchronize { (@typed_over && @row_open).tap { @typed_over = false } }
          @writer.writing { @output.print("\r\n") } if typed
        end

        def hold(print)
          @held.push(print)
          @dropped += @held.shift([@held.size - LIMIT, 0].max).size
        end

        def flush
          row_open, dropped, held = @guard.synchronize do
            [@row_open && !@held.empty?, @dropped.tap { @dropped = 0 }, @held.shift(@held.size)]
          end
          return if held.empty?

          @writer.writing { @output.print("\r\n") } if row_open
          write { @output.puts(format(DROPPED, dropped)) } if dropped.positive?
          held.each { |print| write(&print) }
        end

        def write
          raw = @guard.synchronize { !@drawn.equal?(UNDRAWN) }
          @writer.writing do
            yield
            @output.print("\r") if raw
          end
          # The editor's own note, from inside its read, comes before the prompt
          # draws on the row after it.
          @guard.synchronize { @row_open = false unless @drawn.reader.equal?(Fiber.current) }
        end
      end

      # Renders the status line, owns the bottom of the screen while active, and
      # forwards offered keys to the shutdown coordinator. Nested rather than its
      # own file: this collaborator has no life outside a TTY.
      class Countdown
        DEFAULT_BINDINGS = { "c" => :cancel, "w" => :extend, "r" => :wait_responses, "s" => :stop }.freeze
        LABELS = { cancel: "cancel", extend: "wait longer", wait_responses: "respond then exit",
                   stop: "stop this ask" }.freeze

        def initialize(output:, input:, pastel:, clock:)
          @output = output
          @input = input
          @pastel = pastel
          @clock = clock
          # Serializes the channel-drain thread's prints against countdown
          # ticks, so the two can never interleave torn writes to @output.
          @lock = Mutex.new
          @line = nil
          @window_open = false
          @saved_mode = nil
        end

        # @param deadline [Numeric] absolute time, same clock as `clock:`
        # @param options [Hash] the window's collaborators, passed through whole
        # @option options [#signal] :coordinator required; where a pressed key lands
        # @option options [Hash] :bindings single-char key -> input symbol;
        #   defaults to {DEFAULT_BINDINGS}
        def render(deadline:, options:)
          bindings = options.fetch(:bindings, DEFAULT_BINDINGS)
          line = status_line(deadline, bindings)

          interactive? ? render_tty(line) : render_plain(line)
          dispatch_key(options.fetch(:coordinator), bindings) if interactive?
        end

        # Close the window: erase the status line (erase, never redraw -- the
        # countdown must leave no trace), give the terminal its saved mode
        # back, and deactivate so {#print_above} returns to the plain path.
        # Idempotent: stopping a window that never opened (plain mode, or a
        # double stop) writes and restores nothing.
        def stop
          @lock.synchronize do
            close_window if @window_open
          end
        end

        # {TTY#render}'s seam: print a channel event's bytes without tearing
        # the status line. While a countdown is active it steps off the
        # bottom line, the event prints above (given its own line ending),
        # and the status line redraws; otherwise the decorator's own answer
        # decides whether the bytes get terminated.
        #
        # @param rendered [String] the decorator's bytes
        # @param line_shaped [Boolean] the decorator's answer to whether those
        #   bytes are a whole line. Required rather than defaulted: a caller
        #   that has not asked is exactly the caller this guard was filed against.
        def print_above(rendered, line_shaped:)
          writing do
            active? ? above(rendered) : plain(rendered, line_shaped)
            @output.flush
          end
        end

        # The one writer lock, for a write that is not bytes this class knows
        # the shape of: a note ({TTY::Notes}).
        def writing(&block) = @lock.synchronize(&block)

        # Bytes straight to the screen, under the SAME lock {#print_above}
        # holds. The completion menu draws through here rather than
        # inventing a lock of its own: a menu, a countdown tick and a channel
        # event all write to one terminal while the prompt is live, and two
        # locks over one stream is two locks that can interleave a torn write.
        # No status-line dance, because the menu carries its own cursor
        # discipline (save / step down / clear below / restore) and asks this
        # class for nothing but serialization.
        def draw(bytes)
          @lock.synchronize do
            @output.print(bytes)
            @output.flush
          end
        end

        private

        def active? = !@line.nil?

        # Unconditionally terminated, for BOTH decorators: the fresh row here
        # is the redrawn STATUS LINE's need, not the content's, and it is
        # equally needed after a mid-line tool chunk. Asking the decorator here
        # would land the bold status line inside such a chunk.
        def above(rendered)
          @output.print(::TTY::Cursor.clear_line)
          @output.print(rendered)
          terminate(rendered)
          @output.print(@pastel.bold(@line))
        end

        # No status line to protect, so the newline is the decorator's question
        # rather than the terminal's -- and a tool chunk answering no keeps its
        # bytes exactly where the command put them.
        def plain(rendered, line_shaped)
          @output.print(rendered)
          terminate(rendered) if line_shaped
        end

        def terminate(rendered)
          @output.puts unless rendered.end_with?("\n")
        end

        # Both output and input must be real terminals: escapes drawn on a
        # non-terminal output are noise, and single-key reads off a non-terminal
        # input read whatever this process's stdin actually is -- a pipe, a
        # redirect -- rather than an interactive choice.
        def interactive?
          @output.tty? && @input.respond_to?(:tty?) && @input.tty?
        end

        # The label fallback is deliberate: a custom binding to an action
        # LABELS does not know renders as the action's own name rather than
        # raising -- a missing label must not take down the shutdown UI at
        # the one moment it exists to serve, and the symbol name is legible.
        def status_line(deadline, bindings)
          remaining = [(deadline - @clock.call).ceil, 0].max
          offered = bindings.map { |key, action| "[#{key}] #{LABELS.fetch(action, action.to_s)}" }.join("  ")
          "closing in #{remaining}s -- #{offered}"
        end

        def render_tty(line)
          @lock.synchronize do
            open_window
            @output.print(::TTY::Cursor.clear_line)
            @output.print(@pastel.bold(line))
            @output.flush
            @line = line
          end
        end

        # The window opens once, on the first interactive tick: raw+no-echo for
        # the WHOLE window, not a per-read bracket -- a keystroke landing between
        # per-tick brackets would be cooked and ECHO would bleed it onto the
        # status line until the next tick wiped it, caught by a PTY probe. The
        # mode in force is saved so {#stop} can put it back.
        def open_window
          return if @window_open

          @window_open = true
          enter_raw
        end

        def close_window
          erase_status_line
        ensure
          @line = nil
          @window_open = false
          restore_mode
        end

        def erase_status_line
          return if @line.nil?

          @output.print(::TTY::Cursor.clear_line)
          @output.flush
        end

        # A spec's StringIO has no console (`raw!`); it already returns bytes
        # without line buffering or echo, so it needs no mode at all.
        def enter_raw
          return unless @input.respond_to?(:raw!)

          @saved_mode = @input.console_mode
          @input.raw!(intr: true)
        end

        # EIO from the ioctl can only be the terminal's hangup; the mode is still attempted.
        def restore_mode
          @input.console_mode = @saved_mode unless @saved_mode.nil?
        rescue Errno::EIO
          nil
        ensure
          @saved_mode = nil
        end

        # Non-tty output has no bottom line to own: one plain line, no
        # escapes, and {#active?} stays false so a channel event never tries
        # to clear/redraw a line that was never drawn with cursor control.
        def render_plain(line)
          @lock.synchronize do
            @output.puts(line)
            @output.flush
          end
        end

        # Burst policy: at most one key per tick, fired the tick it is read;
        # conflicting inputs across ticks (an extend after a cancel) are the
        # coordinator's problem, and {CLI::Shutdown}'s state machine already
        # tolerates any input in any state.
        def dispatch_key(coordinator, bindings)
          key = read_key
          return unless key

          action = bindings[key]
          coordinator.signal(action) if action
        end

        # One non-blocking attempt to read a single key. The terminal is
        # already raw for the whole window (see {#open_window}), so this is
        # just the read; keys register without Enter and never echo.
        def read_key
          @input.read_nonblock(1)
        rescue IO::WaitReadable, EOFError
          nil
        end
      end
    end
  end
end
