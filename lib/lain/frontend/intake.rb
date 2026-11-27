# frozen_string_literal: true

require "async"

module Lain
  module Frontend
    # The way a typed human line reaches a chat, and so the one place its record
    # is kept; an nvim C-g compose is the exception, settled by the compose
    # buffer and recorded as its marker. The chat PUBLISHES a prompt when it wants a line and waits here;
    # a producer -- the in-process {StdinPump}, the input pane's socket, or
    # anything else that can see what was published -- answers with a line
    # stamped with the generation it was typed at. Signals skip the queue and
    # reach the routed sink at once, as an OS signal would.
    #
    # ONE RULE replaces the typeahead guards that grew around a shared stdin: a
    # line whose generation predates the prompt it arrives at was begun before
    # that prompt was drawn, so it is HELD and is never the answer to a prompt a
    # run waits on. A held line becomes the next `you>` line once the prompts
    # ahead of it close. A prompt that answers nothing -- `you>`, `command>` --
    # takes such a line, because what the human typed ahead of it is what they
    # reached for.
    #
    # Readers are served one at a time, in the order they asked, so two prompts
    # are never drawn over each other -- with one exception, for an answer a run
    # waits on: it goes ahead of any `you>` still waiting, and it takes the
    # terminal from a drawn `you>` its producers say nothing was typed at, which
    # is published again once the answers ahead of it close. Otherwise a chat at
    # rest would show a parked call only when the human next pressed Enter. A
    # reader that must wait is told to the screen, and so is one that leaves
    # without its prompt ever being published. A producer is TOLD when a prompt is
    # published or withdrawn, and waits rather than asks. Shared across threads
    # and fibers alike: the state sits under a mutex that is never held across a
    # wait.
    #
    # HISTORY IS KEPT HERE, as a line leaves for `you>`, because no producer
    # sees what this object does: which prompt a line finally answered, and the
    # whole of it. An answer a run waited on is never kept; a line read at
    # `command>` or a countdown is kept only if it is held and reaches `you>`,
    # so it is kept once. The writing is the injected `history:`'s, which is why
    # nothing here opens a file.
    class Intake
      # `countdown` is the shutdown window drawn as a prompt, for a producer
      # that is not at the chat's own terminal: it answers with one of the
      # prompt's `keys` as a {Signal}, never with a line.
      KINDS = %i[you human approval command countdown].freeze

      # The kinds a run is parked on.
      ANSWERS = %i[human approval].freeze

      # The kinds a producer draws a line editor at, so the only ones a Ctrl-C can take a typed line back from.
      LINE_KINDS = %i[you command].freeze

      # The one kind whose lines are history: what a recall at `you>` puts back.
      RECALLED = :you

      # {CLI::Shutdown}'s inputs a producer may send.
      SIGNALS = %i[sigint sigterm sigquit cancel extend wait_responses stop].freeze

      # The line that is not a line. While an ask is in flight the prompt in
      # front of the human belongs to whatever that ask parked on, so typing is
      # a producer's only way to reach the run -- and a line typed there is
      # either that prompt's answer or held for later, neither of which stops
      # anything. So this one leaves as a {Signal} instead, landing where an OS
      # signal lands.
      #
      # Two exceptions, and both are "there is no ask to stop": `you>`, which
      # is read only between asks, and a sink with nothing supervised behind
      # it -- a slash command driving its own work. In both it stays an
      # ordinary line, answering the prompt or run at once as a control
      # command, and the command of that name is what tells the human nothing
      # was running.
      STOP = "/stop"

      Prompt = Data.define(:kind, :text, :header, :keys, :generation, :parts)

      Parts = Data.define(:lead, :call, :reasons, :tail) do
        def frame = { "parts" => to_h.transform_keys(&:to_s) }
      end

      # A prompt with no structure: nothing for a pane to fit, nothing on the wire.
      module NoParts
        def self.frame = {}
      end
      # The names a line's producer signs an approval with, so a journal tells the pane from the editor.
      LINE_EDITOR = "line_editor"
      INPUT_PANE = "input_pane"

      Line = Data.define(:text, :generation, :producer)
      Signal = Data.define(:name)
      Eof = Data.define

      # The rail with nothing published. Generation 0 is before every prompt.
      # `closed` is the sentence of a prompt another surface decided as it was
      # withdrawn, and empty otherwise, so a producer reads one value either way.
      Withdrawn = Data.define(:closed) do
        def generation = 0
        def kind = nil
        def text = ""
        def header = ""
        def keys = {}
      end

      Unpublished = Withdrawn.new(closed: "")

      # The rail nobody is watching: holds and closings are told to no one.
      module Unseen
        def self.render_held(_text) = nil
        def self.render_note(_text) = nil
        def self.render_human_note(_text) = nil
        def self.close_prompt(_text) = nil
        def self.queue_prompt(_text) = nil
        def self.drop_prompt(_text) = nil
      end

      # The rail that keeps no history: a pane's local mirror, whose lines are
      # kept by the chat they are sent on to, and a chat nobody types into.
      module Unrecorded
        def self.remember(_line) = nil
      end

      # So no caller asks whether a command probe was wired.
      module NoCommands
        def self.disposition(text) = Disposition.new(kind: :hold, said: text)
        def self.run_now(_text) = nil
        def self.attend(_task) = Unattended
      end

      # What a producer stops when no command probe was wired to drain for it.
      module Unattended
        def self.stop = nil
      end

      UNCYCLED = -> {}

      # Keyed by the outcome the sender is told, so the chat's note and the sender's reply cannot disagree.
      TURNED_AWAY = { repeat: "lain queue: that review is already offered",
                      crowded: "lain queue: a review is already offered, so this one was dropped" }.freeze
      private_constant :TURNED_AWAY

      # An answer, including the answer nobody gave -- a `nil` text -- which is
      # why "not yet" needs a value of its own, and why a line that ended the
      # drawing it came from is told apart from one that did not.
      Heard = Data.define(:text)
      REDRAWN = Object.new.freeze
      STILL_DRAWN = Object.new.freeze
      STEPPED_ASIDE = Object.new.freeze

      # Sent through the queue a waiting offer reads, so every line typed before
      # the offer ended is judged first; and the answer nobody gave the offer.
      OFFER_ENDED = Object.new.freeze
      class OfferEnded < StandardError
      end

      # What an answer's reader sends the `you>` it takes the terminal from,
      # naming the drawing it meant: one that reaches a later prompt is stale.
      Preempt = Data.define(:generation)

      # One reader's place in line: the prompt it asks, whether it had to wait,
      # and whether its prompt was ever published.
      Turn = Struct.new(:gate, :kind, :text, :waited, :published) do
        def answer? = ANSWERS.include?(kind)
      end
      private_constant :Heard, :REDRAWN, :STILL_DRAWN, :STEPPED_ASIDE, :OFFER_ENDED, :OfferEnded, :Preempt, :Turn

      # @param screen [#render_held, #render_note, #render_human_note, #close_prompt, #queue_prompt, #drop_prompt]
      #   where the human is told a line was held and why its prompt refused it, or that it went to the agent as a
      #   note, where a withdrawn prompt's line is ended, and where a prompt waiting its turn is announced and,
      #   leaving unpublished, said to have gone
      # @param history [#remember] takes each line that reaches `you>`, whole --
      #   {Discretion} in a chat someone types into
      # @param notes [#take?] offered each line that arrives with nothing published, before it is held
      # @param on_cycle [#call] what the approval key does, called on the producer's own stack
      # @param held [HeldLines] the lines kept for `you>`
      # @param commands [#disposition, #run_now] asked about each line that arrives with nothing published;
      #   `run_now` answers nil when it could not run the line, which is then held
      def initialize(screen: Unseen, history: Unrecorded, notes: CLI::HumanNotes::Null, on_cycle: UNCYCLED,
                     commands: NoCommands, held: HeldLines.new)
        @screen = screen
        @history = history
        @notes = notes
        @commands = commands
        @on_cycle = on_cycle
        @inbound = Thread::Queue.new
        @lock = Thread::Mutex.new
        @turns = []
        @held = held
        @producers = {}
        @published = Unpublished
        @generation = 0
        @sink = CLI::Signals::NULL
        @offered = nil
        @offers_ended = false
      end

      # A producer's value. A signal is delivered on the producer's stack; a
      # line or an end of stream waits for the reader whose prompt it answers.
      def <<(value)
        stop = Signal.new(name: :stop)
        sent = lifts?(value) ? stop : value
        say_dropped(@held.clear) if sent == stop && @sink.ask_in_flight?
        sent.is_a?(Signal) ? @sink.signal(sent.name) : deliver(sent)
        self
      end

      # The approval key, pressed at a producer. Neither a line nor a {Signal}:
      # a signal ends in {CLI::Shutdown}'s closed table and is dropped between
      # asks, and a line answers a prompt or is held for one, while the key
      # acts at once at `you>`, at a parked call's `[y/N]` and with no prompt.
      #
      # A flip that fails is said rather than raised: it runs on the line
      # editor's key loop or on a socket's reader, and neither may die of it.
      #
      # @return [nil]
      def cycle
        @on_cycle.call
        nil
      rescue StandardError => e
        @screen.render_note("approval did not change: #{e.message}")
        nil
      end

      # Where a signal from a producer lands -- {CLI::Signals}' sink duck, routed
      # alongside the OS traps.
      def route(sink)
        @sink = sink
        self
      end

      # The prompt a producer should be drawing now, or {Unpublished}.
      def published = @lock.synchronize { @published }

      # {#published}, read without the lock, for a signal trap: a Mutex raises
      # in trap context, and one reference read cannot be torn.
      def glimpse = @published

      def open?(prompt) = published.generation == prompt.generation

      # Whether a producer's value leaves the rail as a stop signal rather than
      # as a line ({STOP}). Producers ask before acting on a `/stop` early, so
      # one the rail would only hold keeps its place among the lines typed.
      #
      # Read off what is published rather than off the line's own generation:
      # the question is what the human is looking at, and a `/stop` typed
      # anywhere but `you>` was typed while an ask held the terminal ({STOP}).
      # The sink is asked too, because a line lifted with no ask behind it
      # lands in {CLI::Signals::Null} and is gone -- neither the answer, nor
      # held, nor said -- which is worse than any prompt's refusal of it.
      #
      # Every read here is lock-free ({#glimpse}, not {#published}), so a real
      # `Signal.trap` body calling `#<<` is safe whatever the conjuncts'
      # order.
      def lifts?(value)
        value.is_a?(Line) && value.text.strip == STOP && glimpse.kind != :you && @sink.ask_in_flight?
      end

      # A producer, which is asked what was typed while nothing was drawn and
      # whether anything has been typed at a prompt it draws (`untouched?`,
      # `typed?`), given back a draft for its `you>` line (`keep`), and
      # told whenever what is published changes. It says when it has opened a
      # read at a prompt ({#opened}).
      #
      # @return [Thread::SizedQueue] popped to wait for the next change; one
      #   waiting change stands for any number, so a slow producer never falls
      #   behind a burst of them
      def attach(producer)
        told = Thread::SizedQueue.new(1)
        @lock.synchronize { @producers[producer] = told }
        told
      end

      def detach(producer) = @lock.synchronize { @producers.delete(producer) }

      # Asks every producer for what was typed with no prompt drawn -- a standing
      # goal drives turns with none open -- so it is held before the next turn.
      def gather = @lock.synchronize { @producers.keys }.each(&:sweep)

      # Keep a line for `you>`, and say so: a line nobody was told about reads as
      # swallowed. A control command is acted on instead, because by the time
      # `you>` returns what it would act on is gone; a note is not, since a line
      # held here was refused by a prompt and is not an aside to the agent.
      def hold(text)
        placed?(text, CLI::HumanNotes::Null) || keep(text)
      end

      # The held lines in the order typed, left held.
      def held_lines = @held.texts

      # {#held_lines} with where and when each was typed.
      def held_entries = @held.entries

      def clear_held = @held.clear

      # A producer on threads of its own has the chat's reactor drain the commands it queues.
      #
      # @param task [Async::Task] the conversation's
      # @return [#stop]
      def attend(task) = @commands.attend(task)

      # A producer that holds lines itself asks first, so a line this settles is never also held.
      #
      # @return [Boolean] false when the line is to be held, which this leaves to the caller
      def settled?(text) = placed?(text, @notes)

      # The oldest held line, taken for `you>`, or nil.
      def take_held = recalled(held_line)

      # A producer's word that its read at `prompt` has opened. Until then it
      # cannot say nothing was typed there, so an answer that arrived as `you>`
      # came back -- the second of two calls parked together is asked the
      # instant the first is answered -- waited behind it; it takes the
      # terminal now.
      def opened(prompt)
        waiting = @lock.synchronize { @turns.first&.kind == :you && @turns.drop(1).any?(&:answer?) }
        preempt(prompt) if waiting && prompt.kind == :you && open?(prompt) && untouched?(prompt)
        nil
      end

      # A Ctrl-C over words typed at the prompt the signal arrived at takes the
      # line back: the prompt is withdrawn, which ends the producer's read, and
      # drawn again empty. The generation is checked so a late signal never
      # clears a prompt the human did not see.
      #
      # @param arrived [#name, #generation] the signal and the prompt generation it arrived at
      # @return [Symbol] `:cleared`, or `:passed` when the signal is still the caller's to route
      def interrupt(arrived)
        prompt = published
        return :passed unless arrived.name == :sigint && prompt.generation == arrived.generation
        return :passed unless LINE_KINDS.include?(prompt.kind) && typed?(prompt)

        @lock.synchronize { @producers.keys }.each(&:discard_draft)
        preempt(prompt)
        :cleared
      end

      # Wait for this reader's turn, publish its prompt, and answer with the line
      # typed at it, or nil when the stream ended under it.
      #
      # @param kind [Symbol] one of {KINDS}
      # @param text [String] the prompt's words; an object that also answers
      #   `takes?(line)` refuses a line it is not an answer to, and one that
      #   answers `closed` ends its own line when it is withdrawn
      # @param header [String] what a producer draws above the prompt's line
      # @param keys [Hash] single keys a producer may answer a `countdown` with,
      #   each naming one of {SIGNALS}
      # @yieldparam answer [String, nil] given before this reader leaves the line, so a line the block holds is
      #   there for the prompt behind it
      # @return [String, nil] the answer, or the block's value when one is given
      def read(kind, text, header: "", keys: {})
        turn = Turn.new(Thread::Queue.new, kind, text, false, false)
        enter(turn)
        asked = Prompt.new(kind:, text: text.respond_to?(:stamped) ? text.stamped : text, header:, keys:, generation: 0,
                           parts: text.respond_to?(:parts) ? text.parts : NoParts)
        answer = kind == RECALLED ? recalled(held_line || answered(turn, asked, text)) : answered(turn, asked, text)
        block_given? ? yield(answer) : answer
      ensure
        unwinding do
          leave(turn)
          @screen.drop_prompt(text) if turn.waited && !turn.published
        end
      end

      # A queued review, asked as a run asks the human: behind any answer
      # already waiting, and taking the terminal from an untouched `you>`.
      # Blocks until the human answers, so the caller gives it a thread.
      #
      # One offer at a time: a second, or the same one again, is dropped
      # with a note rather than queued behind a prompt the human may ignore.
      #
      # @param request [#review_line, #to_h] a {Review::Queue::Request}
      # @yieldparam outcome [Symbol] `:held`, `:crowded` or `:repeat`, given once the chat decides and before
      #   a held offer waits on the human, so a sender learns it without waiting for the answer
      # @return [Symbol, nil] `:taken` when Enter sent the line on as if typed, `:dropped` at `x` or Ctrl-D, and
      #   nil when the offer was turned away or ended by {#end_offer} with no answer
      # @raise [Review::Queue::Request::Refused] when the line cannot be rebuilt, before anything is shown or yielded
      def offer(request, &decided)
        outcome = @lock.synchronize { admitted(request) }
        return if outcome == :ended
        return turned_away(outcome, &decided) unless outcome == :held

        begin
          offered = Offer.new(request.review_line)
          yield :held if block_given?
          asked(offered)
        rescue OfferEnded
          nil
        ensure
          @lock.synchronize { @offered = nil }
        end
      end

      # How long a stopping chat waits for its offers to end once told to. An
      # ended offer leaves at once; one still building its line can never be
      # shown after the end, so waiting longer buys nothing.
      OFFERS_END = 2

      # Ends the offer in front of the human, and refuses any later one, for a
      # chat that is stopping. A line already typed is judged first, so an
      # answer given just before the end still counts and an offer never
      # answered says so: killing its reader could not tell the two apart.
      #
      # @return [nil]
      def end_offer
        @lock.synchronize do
          @offers_ended = true
          asking = @turns.find { |turn| turn.text.is_a?(Offer) }
          (@turns.first.equal?(asking) ? @inbound : asking.gate).push(OFFER_ENDED) if asking
        end
        nil
      end

      private

      def admitted(request)
        return :ended if @offers_ended
        return @offered == request.to_h ? :repeat : :crowded if @offered

        @offered = request.to_h
        :held
      end

      def turned_away(outcome)
        @screen.render_note(TURNED_AWAY.fetch(outcome))
        yield outcome if block_given?
        nil
      end

      # Settled before the reader leaves the line, so the draft and the opened
      # line are both in place when the `you>` behind the offer comes back.
      def asked(offered)
        read(:human, offered) do |answer|
          redraft(offered.draft) unless offered.draft.empty?
          decided(offered, answer)
        end
      end

      def decided(offered, answer)
        return if answer.equal?(OFFER_ENDED)

        offered.opened(answer) { |line| @held.keep(line, kind: :offer) } ? :taken : :dropped
      end

      def redraft(text) = @lock.synchronize { @producers.keys }.each { |producer| producer.keep(text) }

      # With nothing published no reader is waiting, and a queued line would sit
      # unseen until some later prompt: the chat looks for held lines instead.
      def deliver(sent)
        return @inbound.push(sent) unless unread?(sent)

        settled?(sent.text) || keep(sent.text)
      end

      def placed?(text, notes)
        disposition = Disposition.of(text, notes:, commands: @commands)
        case disposition.kind
        when :note
          @screen.render_human_note(text)
          true
        when :refuse
          @screen.render_note(disposition.said)
          true
        when :control then @commands.run_now(text)
        else false
        end
      end

      # A word typed at an answer prompt is asked again in place, so it is recalled from history rather than
      # held; a `/`-line is held, since it is meant for `you>`.
      def refused(text, line, answering: false)
        text.respond_to?(:withhold) ? text.withhold(line) : retain(line, answering)
        text.refusing(line) { |note| @screen.render_note(note) } if text.respond_to?(:refusing)
      end

      def retain(line, answering) = answering && !line.lstrip.start_with?("/") ? @history.remember(line) : keep(line)

      def keep(text)
        @lock.synchronize { @held.keep(text, kind: @published.kind) }
        @screen.render_held(text)
      end

      def say_dropped(texts)
        texts.each { |text| @history.remember(text) }
        @screen.render_note(HeldLines.dropped(texts.size)) unless texts.empty?
      end

      def unread?(value) = value.is_a?(Line) && glimpse.kind.nil?

      def held_line = @held.take

      def recalled(line)
        @history.remember(line) unless line.nil?
        line
      end

      # The prompt's line is ended HERE, as the reader stops, and not by the
      # producer once it notices: a reader is stopped from inside another
      # fiber's unwind, and anything that yields there lets the chat write past
      # the prompt before its closing words.
      def answered(turn, asked, text)
        turn.published = true
        prompt = publish(asked)
        text.drawn if text.respond_to?(:drawn)
        heard = Enumerator.produce do
          judged = judge(prompt, text, @inbound.pop)
          judged = back_from_aside(turn, prompt) if judged.equal?(STEPPED_ASIDE)
          prompt = publish(asked) if judged.equal?(REDRAWN)
          judged
        end
        heard.lazy.grep(Heard).first.text
      ensure
        unwinding do
          withdraw(prompt, decision(text))
          @screen.close_prompt(text)
        end
      end

      # A reader is often stopped from a task of its own beneath the one being
      # stopped ({CLI::Conductor#read_reply}), and that outer task stops it
      # AGAIN as it finishes. A closing line that waits for the writer lock
      # yields in between, and the second stop landed inside the write: the
      # prompt's line never ended. Async defers one stop here, not two, which is
      # why {ApprovalPolicy} stops its reader only while it is still running.
      def unwinding(&block)
        task = Async::Task.current?
        task ? task.defer_cancel(&block) : yield
      end

      # A line the prompt cannot take is held. One that ENDED this prompt's
      # drawing -- typed at it, or begun before an answer's prompt drew -- means
      # the prompt is published again under a fresh generation, so it opens
      # again empty. One typed at a prompt that has since gone ended nothing that
      # is drawn now, and the drawing carries on.
      def judge(prompt, text, value)
        return text.is_a?(Offer) ? Heard.new(text: OFFER_ENDED) : STILL_DRAWN if value.equal?(OFFER_ENDED)
        return Heard.new(text: nil) if value.is_a?(Eof)
        return value.generation == prompt.generation ? STEPPED_ASIDE : STILL_DRAWN if value.is_a?(Preempt)
        return Heard.new(text: value.answer) if answers?(prompt, text, value)

        unless placed?(value.text, CLI::HumanNotes::Null)
          refused(text, value.text, answering: prompt.answer? && value.generation == prompt.generation)
        end
        stale?(prompt, value) ? STILL_DRAWN : REDRAWN
      end

      def answers?(prompt, text, line)
        typed_at_it = line.generation == prompt.generation || (line.generation.zero? && !prompt.answer?)
        typed_at_it && (!text.respond_to?(:takes?) || text.takes?(line.text))
      end

      # Typed at an earlier prompt that did not take it, where an answer's
      # prompt would have held a line begun before it drew.
      def stale?(prompt, line) = !prompt.answer? && line.generation.positive? && line.generation < prompt.generation

      def publish(asked)
        published = @lock.synchronize { @published = asked.with(generation: @generation += 1) }
        tell
        published
      end

      def withdraw(prompt, closed = "")
        @lock.synchronize { @published = Withdrawn.new(closed: String.new(closed).freeze) if @published == prompt }
        tell
      end

      def decision(text)
        sentence = +""
        text.decision { |said| sentence = said } if text.respond_to?(:decision)
        sentence
      end

      def tell = @lock.synchronize { @producers.values }.each { |told| nudge(told) }

      # Never blocks: a change already waiting says everything a second would.
      def nudge(told)
        told.push(true, true)
      rescue ThreadError
        nil
      end

      # The head reads, the rest wait on their own gate until it is theirs. A
      # prompt repeating one already in line -- `/approve` asking about the call
      # the watcher asks about -- is one arrival for the human, not two.
      def enter(turn)
        ahead = @lock.synchronize { line_up(turn) }
        return if ahead.empty?

        turn.waited = true
        announced = ahead.any? { |waiting| about(waiting.text) == about(turn.text) }
        @screen.queue_prompt(turn.text) unless (turn.answer? && preempted?(ahead)) || announced
        raise OfferEnded if turn.gate.pop.equal?(OFFER_ENDED)
      end

      # What a prompt is ABOUT -- the parked call, for a `[y/N]` -- so two
      # readers asking about one call announce it once, and two calls that read
      # identically still announce twice. A prompt that says nothing is its own
      # subject.
      def about(text) = text.respond_to?(:about) ? text.about : text

      # An answer goes ahead of every `you>` still waiting; anything else joins the end.
      def line_up(turn)
        raise OfferEnded if @offers_ended && turn.text.is_a?(Offer)

        at = (turn.answer? && @turns.each_index.find { |i| i.positive? && @turns[i].kind == :you }) || @turns.size
        @turns.insert(at, turn).take(at)
      end

      # Only the head is ahead, it is a drawn `you>`, and every producer drawing
      # it says nothing has been typed there. The head is told through the queue
      # it is reading, which is the one thing it is waiting on.
      def preempted?(ahead)
        prompt = published
        return false unless ahead.size == 1 && ahead.first.kind == :you && prompt.kind == :you && untouched?(prompt)

        preempt(prompt)
        true
      end

      # A key the human types between the producer saying nothing was typed and
      # the `you>` read being stopped may be dropped with that read, a window
      # well under a millisecond. It is never an answer: the prompt taking the
      # terminal sweeps what was typed before it drew.
      def preempt(prompt) = @inbound.push(Preempt.new(generation: prompt.generation))

      def untouched?(prompt)
        producers = @lock.synchronize { @producers.keys }
        !producers.empty? && producers.all? { |producer| producer.untouched?(prompt) }
      end

      def typed?(prompt)
        @lock.synchronize { @producers.keys }.any? { |producer| producer.typed?(prompt) }
      end

      # The preempted `you>` withdraws, gives the head to the answers now ahead
      # of it, and waits for them to close. A line held meanwhile -- a `/`-line
      # typed at the `[y/N]` -- was typed before anything typed at `you>` once it
      # is back, so it is the answer; otherwise `you>` is published again.
      def back_from_aside(turn, prompt)
        withdraw(prompt)
        @lock.synchronize do
          @turns.delete_if { |waiting| waiting.equal?(turn) }
          @turns.insert(@turns.index { |waiting| !waiting.answer? } || @turns.size, turn)
          @turns.first.gate.push(true)
        end
        turn.gate.pop
        held = held_line
        held ? Heard.new(text: held) : REDRAWN
      end

      def leave(turn)
        @lock.synchronize do
          head = @turns.first.equal?(turn)
          @turns.delete_if { |waiting| waiting.equal?(turn) }
          @turns.first&.gate&.push(true) if head
        end
      end
    end

    class Intake
      # Reopened for the values' validation, since a constant defined inside a
      # `Data.define` block belongs to the enclosing class instead.
      class Prompt
        def initialize(kind:, text:, generation:, header: "", keys: {}, parts: NoParts)
          raise ArgumentError, "#{kind.inspect} is not a prompt kind (#{KINDS.join(", ")})" unless KINDS.include?(kind)

          super(kind:, text: String.new(text).freeze, header: String.new(header).freeze,
                keys: keys.to_h { |key, name| [String.new(key.to_s).freeze, name.to_sym] }.freeze, generation:, parts:)
        end

        def answer? = ANSWERS.include?(kind)
      end

      # The pieces of an approval prompt a pane fits to its rows; `text` stays
      # the one joined string every other reader takes.
      class Parts
        def initialize(lead:, call:, reasons:, tail:)
          super(lead: String.new(lead).freeze, call: String.new(call).freeze,
                reasons: reasons.map { String.new(_1.to_s).freeze }.freeze, tail: String.new(tail).freeze)
        end
      end

      # What was typed, the generation of the prompt drawn when typing began, and which producer sent it.
      class Line
        def initialize(text:, generation:, producer: LINE_EDITOR)
          super(text: String.new(text).freeze, generation:, producer:)
        end

        def answer = Typed.new(text, producer:)
      end

      # An answer that remembers which producer typed it, so a reader that signs a decision need not be told twice.
      class Typed < String
        attr_reader :producer

        def initialize(text, producer:)
          super(text)
          @producer = producer
          freeze
        end
      end

      # A {CLI::Shutdown} input, by name.
      class Signal
        def initialize(name:)
          raise ArgumentError, "#{name.inspect} is not a signal (#{SIGNALS.join(", ")})" unless SIGNALS.include?(name)

          super
        end
      end
    end
  end
end
