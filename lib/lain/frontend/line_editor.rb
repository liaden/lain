# frozen_string_literal: true

require "delegate"
require "reline"

module Lain
  module Frontend
    # lain's whole Reline layer: which line-editor method gets called, how the
    # editor is configured, and the seam other code registers key actions
    # through. One file, because they are one question, and answering it in
    # three places is how the answers drift.
    #
    # Named LineEditor and not Reline, the file included: a constant
    # `Lain::Frontend::Reline` would shadow the stdlib `::Reline` for every file
    # lexically inside `module Lain::Frontend`, so {TTY}'s `Reline::HISTORY`
    # would silently resolve here instead. The file is named for the constant
    # and not for the gem this unit is about, so that a loader can find one from
    # the other.
    #
    # Configuration goes through `Reline.core.config` and NEVER through the
    # human's ~/.inputrc. lain is a guest in someone's terminal: it may ask
    # this process's line editor for vi mode, and it may not edit a file the
    # user owns and every other Readline program in their shell also reads.
    #
    # KNOWN LIMITATION, verified against reline 0.6.3: in vi COMMAND mode
    # Reline's `ed_newline` calls `finish` directly without consulting
    # readmultiline's block (its own source comment there reads "should check
    # confirm_multiline_termination to finish?"). So:
    #
    #   The continuation rule applies in emacs mode and in vi INSERT mode --
    #   where a human types. In vi COMMAND mode, Enter submits the buffer
    #   whether or not the line ends in a backslash.
    #
    # Arguably correct rather than broken -- Enter in vi command mode means
    # "execute" -- so it is taught contextually the first time it bites (see
    # {VI_COMMAND_CAVEAT}) rather than announced at startup. Not worked around:
    # the workaround is rebinding Enter in the vi_command keymap, a second method
    # on a stdlib class and a deeper coupling than this seam is allowed.
    #
    # Key actions are unaffected and fire in all three keymaps.
    class LineEditor
      # A line ending in a backslash continues; anything else submits.
      # `readmultiline`'s block IS the predicate -- there is no second place
      # where submission is decided.
      #
      # No escape-of-escape: two backslashes still end in a backslash, so the
      # line still continues. IRB's alternative -- asking whether the buffer
      # parses as complete Ruby -- means nothing for prose, and a rule the human
      # can state in one sentence beats a heuristic they cannot.
      CONTINUATION = "\\"
      CONTINUED_LINE = "#{CONTINUATION}\n".freeze

      # The method Reline dispatches a lain-bound key to. Reline binds keys to
      # METHOD NAMES on Reline::LineEditor, never to Procs (see its
      # #wrap_method_call: `respond_to?(sym, true)`, then `method(sym)`), so
      # the seam has to be a method on a stdlib class. Exactly one, defined at
      # the bottom of this file, reaching handlers through {Registry}.
      ACTION = :lain_key_action

      # What terminals send for Shift+Enter, which Reline would otherwise
      # swallow whole as an unknown escape sequence: CSI-u and xterm's
      # modifyOtherKeys. Alt+Enter (ESC CR) is Reline's own newline key in emacs and
      # vi insert only; vi command mode needs it bound here.
      NEWLINE_MODES = %i[emacs vi_insert vi_command].freeze
      NEWLINE_SEQUENCES = ["\e[13;2u", "\e[27;2;13~", "\e\r"].map { |sequence| sequence.bytes.freeze }.freeze

      # xterm's modifyOtherKeys: tmux sends Shift+Enter as a distinct key only
      # to a program that asked, and the reset hands the next program its plain CR.
      KEY_REPORTING_ON = "\e[>4;1m"
      KEY_REPORTING_OFF = "\e[>4;0m"

      # Reline's own indicators are "(cmd)"/"(ins)"; lain's bracketed form
      # matches {TTY::Countdown}'s "[c] cancel", so the two pieces of
      # bottom-of-screen furniture read as one interface rather than two.
      COMMAND_INDICATOR = "[cmd]"
      INSERT_INDICATOR = "[ins]"

      # Taught at the moment it is useful rather than announced at every session
      # start. Not a startup banner: this is a design DIFFERENCE, not a fault,
      # and a line printed every session about behaviour the human cannot change
      # is how a codebase teaches its user to skim past the warnings that DO
      # matter.
      VI_COMMAND_CAVEAT =
        "note: that line ended in a backslash but was submitted anyway -- vi command mode " \
        "submits on Enter without applying the continuation rule (a Reline limitation). " \
        "The rule works in vi insert mode."

      # What a key action returns to have the rows above the prompt painted
      # again: `paint` writes `rows` whole rows, and the prompt and the buffer
      # are drawn afresh beneath them.
      Repaint = Data.define(:rows, :paint)

      # Raised rather than shadowing. A key silently stolen from the line
      # editor -- or from another lain action -- is a defect the human finds
      # only when a key they have muscle memory for stops doing what it did.
      class KeyTaken < Lain::Error; end

      class << self
        def registry = @registry ||= Registry.new

        # Whether the read open now holds nothing typed. Meaningful only inside
        # a read, once Reline has emptied its buffer for it (the pre-input hook
        # {.before_first_draw} installs): between reads the buffer still holds
        # the last line accepted. Never on a dumb gate, which reads the terminal
        # cooked: what the human is typing sits in the kernel's line, where the
        # buffer cannot see it.
        def untouched? = !::Reline::IOGate.dumb? && ::Reline.core.line_editor.whole_buffer.empty?

        # Whether the read open now holds typed words. Not `!untouched?`: a dumb
        # gate can say neither, and here it must answer no, so a Ctrl-C at its
        # prompt still reaches the chat. A line Enter has accepted is no draft
        # though its buffer is not yet emptied: a Ctrl-C behind it must not
        # withdraw what the human sent.
        def typed?
          return false if ::Reline::IOGate.dumb?

          editor = ::Reline.core.line_editor
          !editor.finished? && !editor.whole_buffer.empty?
        end

        # The words typed in the open read, as the next read can be started
        # from; a paste when they span lines, since no prompt takes a pasted
        # line end for Enter.
        def draft
          return "" unless typed?

          text = ::Reline.core.line_editor.whole_buffer
          text.include?("\n") ? "\e[200~#{text}\e[201~" : text
        end

        # A withdrawal carries typed words to the next read, so a Ctrl-C that
        # means to lose them has to take them out first.
        def discard_draft
          ::Reline.core.line_editor.reset_line unless ::Reline::IOGate.dumb?
          nil
        end

        # How many screen rows of the open read sit above its cursor, so a
        # caller can wipe the whole read and not only the cursor's row. A dumb
        # gate draws none: the kernel echoes its line.
        def rows_above_cursor
          return 0 if ::Reline::IOGate.dumb?

          editor = ::Reline.core.line_editor
          editor.wrapped_cursor_position.last - editor.screen_scroll_top
        end

        # Every byte the next read would take, taken now and read as nothing:
        # what the human typed before a prompt drew. Through Reline's own gate,
        # because the kernel is not the only place such bytes wait: Reline asks
        # the terminal where its cursor is as a read opens and keeps whatever
        # else it read meanwhile for that read. Raw for the sweep, which is what
        # hands over a line the human has not finished.
        #
        # A dumb gate asks no such question and keeps nothing back, but its
        # `getc` never returns on an empty terminal, so `input` is swept
        # beneath it instead -- `IO#raw`'s block puts the cooked mode back on
        # every way out.
        def typed_ahead(input)
          gate = ::Reline::IOGate
          return beneath(input) if gate.dumb?

          gate.with_raw_input { Enumerator.produce { gate.getc(0) }.take_while(&:itself).pack("C*") }
        end

        # Runs the block's read with `hook` called once Reline has asked where
        # the cursor is and before the prompt first draws -- the last moment a
        # byte can arrive that the human cannot have typed at the prompt. Put
        # back afterwards, so a read that is not an answer never runs it.
        def before_first_draw(hook)
          previous = ::Reline.pre_input_hook
          ::Reline.pre_input_hook = hook
          yield
        ensure
          ::Reline.pre_input_hook = previous
        end

        # Runs the block's reads with `handler` as the terminal's INT trap. Reline
        # traps INT for a read to a flag only its key loop acts on, so a read
        # stopped before that loop looked would take the Ctrl-C with it.
        def on_interrupt(handler)
          previous = @interrupt
          @interrupt = handler
          yield
        ensure
          @interrupt = previous
        end

        # Called once Reline's own trap is in place; its `finalize` restores
        # the trap it found, however the read ends.
        def claim_interrupt
          handler = @interrupt
          Signal.trap("INT") { handler.call } if handler
        end

        # Reline installs its gate's default keys (history arrows, bracketed
        # paste) only in the same lazy branch that reads inputrc, so any early
        # read has to install them too or they are skipped for good.
        #
        # A gate default that begins with a key lain binds (the emacs C-x C-x
        # under lain's C-x) would make that key a prefix, so it would wait out
        # Reline's key-sequence timeout instead of firing; those are dropped.
        # `claiming` names byte sequences about to be bound.
        def load_inputrc(claiming: [])
          config = ::Reline.core.config
          install_gate_defaults(config, claiming) unless config.loaded?
          bind_newlines(config)
        end

        # Register `handler` on `name`, a key written the way a human writes it
        # ("C-g", "S-Tab"). The handler is called with the whole buffer typed
        # so far and returns either replacement text or nil; see {Registry}.
        def bind(name, &handler) = registry.bind(name, &handler)

        def bound?(name) = registry.bound?(name)

        # Who holds `name` against {.bind}, or nil: the answer {.bind} refuses on.
        def claim_on(name) = registry.claim_on(name)

        # The bytes a terminal sends for `name`.
        def keystroke(name) = registry.sequence_for(name)

        def unbind_all = registry.clear

        private

        def install_gate_defaults(config, claiming)
          config.read
          ::Reline.core.io_gate.set_default_key_bindings(
            SinglesOnly.new(config, registry.claimed_sequences + claiming)
          )
        end

        def bind_newlines(config)
          NEWLINE_MODES.each do |keymap|
            NEWLINE_SEQUENCES.each do |sequence|
              config.add_default_key_binding_by_keymap(keymap, sequence, :key_newline)
            end
          end
        end

        def beneath(input)
          return "" unless input.respond_to?(:raw)

          input.raw(intr: true) { chunks(input).join }
        end

        def chunks(input)
          Enumerator.produce { input.read_nonblock(4096, exception: false) }.take_while { |chunk| chunk.is_a?(String) }
        end
      end

      # @param vi_mode [#call] answers whether to ask this process's line editor
      #   for vi mode, and is asked at every read, because the `vi` mode layer
      #   goes up and down mid-session. Until it first answers true this class
      #   touches neither the editing mode nor the mode indicator, so an
      #   unconfigured lain leaves Reline exactly as it found it ({EditingMode}).
      # @param notify [#call] renders a warning line ({TTY#render_warning}), so
      #   presentation stays out of this class. It configures the process-wide
      #   {Registry}, because there is one line editor per process and
      #   pretending otherwise would be a fiction.
      def initialize(vi_mode: EditingMode::NEVER, notify: SILENT)
        @editing_mode = EditingMode.new(vi_mode)
        @notify = Reporter.new(notify)
        @warned_about_vi = false
      end

      # @param prompt [String] the composed prompt line
      # @param answer [Boolean] whether the prompt asks a question, so a pasted block draws it once
      # @return [String, nil] the message with continuation markers removed, or
      #   nil at EOF (Ctrl-D / closed input)
      def read(prompt, answer: false)
        configure
        # Installed for the duration of THIS read and taken down after, because
        # a read is the only window a key action can fire in. Installed
        # globally, a second LineEditor's construction silently disarmed the
        # first one's notifier.
        self.class.registry.reporting_to(@notify) do
          reporting_shift_enter do
            buffer = keeping_keys { reading(prompt, answer:) { readmultiline(prompt) } }
            buffer && accept(buffer)
          end
        end
      end

      # `readmultiline` hands its block the whole buffer WITH a trailing
      # newline, which is why the trim is here and not at the call site.
      #
      # `delete_suffix("\n")` and not `chomp`: chomp would also strip a lone
      # "\r", making this half of the rule CRLF-tolerant while
      # {#join_continuations} stayed LF-only, so a continuation marker could be
      # honoured by one and left in the message by the other. Reline normalises
      # CRLF away itself (`insert_multiline_text` gsubs /\r\n?/), so LF-exact on
      # both sides is both correct and symmetric.
      def submit?(buffer) = !buffer.delete_suffix("\n").end_with?(CONTINUATION)

      # The marker is syntax, not content: the backslash the human typed to
      # continue is dropped, and the newline it continued over is kept.
      def join_continuations(buffer) = buffer.gsub(CONTINUED_LINE, "\n")

      private

      # A buffer arriving still ending in a continuation marker means the
      # predicate was never consulted, and vi command mode's `ed_newline` --
      # which calls `finish` directly -- is the only way that happens, so this
      # signal cannot false-positive. The marker stays in the message: silently
      # deleting a character the human typed would be worse than the note.
      def accept(buffer)
        warn_about_vi_command_mode unless submit?(buffer)
        join_continuations(buffer)
      end

      # Reline draws its prompt on every row of a multi-line buffer; a block
      # pasted at an approval would then read as several questions.
      def reading(prompt, answer:)
        previous = ::Reline.prompt_proc
        ::Reline.prompt_proc = ->(rows) { [prompt, *[""] * (rows.size - 1)] } if answer
        yield
      ensure
        ::Reline.prompt_proc = previous
      end

      def readmultiline(prompt) = ::Reline.readmultiline(prompt, true) { |pending| submit?(pending) }

      def keeping_keys(&block) = InputPane::Uncooked.new($stdin).keeping_keys(&block)

      def reporting_shift_enter
        terminal = ::Reline.core.output
        terminal.write(KEY_REPORTING_ON) if terminal.tty?
        yield
      ensure
        reset_key_reporting(terminal)
      end

      # A dead terminal must not replace the exception the read is already unwinding with.
      def reset_key_reporting(terminal)
        terminal.write(KEY_REPORTING_OFF) if terminal&.tty?
      rescue SystemCallError, IOError
        nil
      end

      def configure
        config = ::Reline.core.config
        # Reline reads inputrc lazily, INSIDE readmultiline, on the first
        # prompt only. Forcing that read here -- before lain's own settings
        # land -- is what makes `vi_mode: true` mean it: otherwise an inputrc naming
        # an editing mode would overwrite the mode lain was asked for, and for
        # the session's first prompt alone, which is worse than either answer
        # applied consistently. Read, never written.
        self.class.load_inputrc
        @editing_mode.apply(config)
      end

      # Once per session, not once per occurrence: the point is to explain the
      # surprise the first time it happens, not to keep scoring it.
      def warn_about_vi_command_mode
        return if @warned_about_vi

        @warned_about_vi = true
        @notify.call(VI_COMMAND_CAVEAT)
      end
    end

    class LineEditor
      # Hands a gate the config to install its defaults into, minus any
      # default that begins with a whole key lain owns outright.
      class SinglesOnly < SimpleDelegator
        def initialize(config, owned)
          super(config)
          @owned = owned
        end

        def add_default_key_binding_by_keymap(keymap, keystroke, target)
          return if @owned.any? { |key| keystroke.size > key.size && keystroke.first(key.size) == key }

          __getobj__.add_default_key_binding_by_keymap(keymap, keystroke, target)
        end
      end

      # Wraps the frontend's warning seam so a notifier that itself fails can
      # never escape into Reline's input loop. There is nowhere left to report
      # a failure to report, and the prompt has to outlive both of them.
      class Reporter
        def initialize(notify)
          @notify = notify
        end

        def call(message)
          @notify.call(message)
        rescue StandardError
          nil
        end
      end

      # Which editing mode a read opens in, as the `vi` layer goes up and down.
      #
      # Raising it remembers the settings in force at that read -- the inputrc's
      # choice once {LineEditor#configure} has read it, or Reline's own default
      # -- and lowering it writes exactly those back. So the only mode this
      # object ever restores is one the session was already in, and a session
      # that never raises the layer is never written to at all.
      class EditingMode
        NEVER = -> { false }

        # Everything raising the layer writes, read back under the same names.
        Settings = Data.define(:editing_mode, :show_mode_in_prompt, :vi_cmd_mode_string, :vi_ins_mode_string) do
          # `Config#editing_mode` answers the keymap rather than its name, so
          # the name is found by asking which one is in force.
          def self.of(config)
            new(editing_mode: KEYMAPS.find { |name| config.editing_mode_is?(name) },
                show_mode_in_prompt: config.show_mode_in_prompt,
                vi_cmd_mode_string: -config.vi_cmd_mode_string.to_s,
                vi_ins_mode_string: -config.vi_ins_mode_string.to_s)
          end

          def onto(config) = to_h.each { |setting, value| config.public_send(:"#{setting}=", value) }
        end

        KEYMAPS = %i[emacs vi_insert vi_command].freeze

        VI = Settings.new(editing_mode: :vi_insert, show_mode_in_prompt: true,
                          vi_cmd_mode_string: COMMAND_INDICATOR, vi_ins_mode_string: INSERT_INDICATOR)

        # What there is to hand back while the layer has not been raised.
        module Untouched
          def self.onto(_config) = nil
        end

        # @param raised [#call] answers whether the `vi` layer is up right now
        def initialize(raised)
          @raised = raised
          @before = Untouched
        end

        def apply(config) = @raised.call ? raise_vi(config) : lower_vi(config)

        private

        def raise_vi(config)
          @before = Settings.of(config) if @before.equal?(Untouched)
          VI.onto(config)
        end

        def lower_vi(config)
          @before.onto(config)
          @before = Untouched
        end
      end
    end

    class LineEditor
      # Reline offers no hook after it installs its traps, so the method is
      # wrapped: the one point where a claim cannot be early and overwritten, or
      # late and leave a drawn prompt unclaimed.
      module Claimed
        def set_signal_handlers
          super
          LineEditor.claim_interrupt
        end
      end
    end

    class LineEditor
      # Reopened rather than nested in the class body above -- the tty.rb idiom,
      # which keeps each body inside Metrics/ClassLength instead of loosening it.

      # The process-global key-action registry. Global because everything
      # beneath it already is: Reline is a singleton, its config owns the
      # keymaps, and the method a key dispatches to is a method on the
      # Reline::LineEditor CLASS. A per-instance registry would be a fiction
      # over shared state, and the first two callers to register would fight.
      class Registry
        # Reline's binding for a single byte, per keymap. lain binds into ALL THREE and
        # refuses any key any one of them genuinely claims.
        #
        # vi_insert must be among them even though it binds C-g and C-x to
        # `ed_insert`: `set editing-mode vi` in a human's inputrc makes vi_insert
        # the ACTIVE keymap at lain's DEFAULT setting, with `vi_mode:` never
        # touched, so a key bound only into emacs and vi_command routed to
        # `ed_insert` and echoed a literal control character into the message
        # instead of running. Measured on a real machine.
        #
        # It is also the consistent reading of {NOT_A_CLAIM}: if self-insert does
        # not count as the user's binding when asking whether a key is free, it
        # cannot count as a reason to refuse to bind there. Nothing is taken from
        # the human -- vi_insert keeps `ed_quoted_insert` on C-v.
        KEYMAPS = {
          emacs: ::Reline::KeyActor::EMACS_MAPPING,
          vi_insert: ::Reline::KeyActor::VI_INSERT_MAPPING,
          vi_command: ::Reline::KeyActor::VI_COMMAND_MAPPING
        }.freeze

        # What a live keymap entry may say without meaning "this key is taken".
        #
        # ACTION: {#clear} leaves Reline routing to it, so counting it would
        # make a rebind after unbind_all refuse itself.
        #
        # :ed_insert: self-insert is the ABSENCE of a binding expressed as one.
        # That single reading does both jobs this class needs, and they are the
        # same job seen from two sides:
        #
        #   - binding INTO vi_insert takes nothing from the human, because a key
        #     that only self-inserts was never doing anything for them (hence
        #     vi_insert's presence in KEYMAPS above);
        #   - a self-inserting entry in the live table is not a prior claim, so
        #     lain may bind over it. Without this, a human whose inputrc selects
        #     vi mode meets vi_insert's catch-all -- every one of C-a..C-z reads
        #     as :ed_insert -- and lain refuses to bind any key at all.
        #
        # The asymmetry is deliberate: an inputrc saying `"\C-g": self-insert`
        # reports :self_insert, which is NOT in this list and so DOES raise
        # KeyTaken. Someone who names a key in their inputrc has spoken about it.
        #
        # :completion_journey_up is the ANSI gate's own default for Shift+Tab,
        # and it moves only through Reline's autocompletion menu, which lain
        # never turns on: the key does nothing for the human until lain binds it.
        #
        # :complete is Tab's default, and it does nothing while lain sets no completion_proc.
        NOT_A_CLAIM = [nil, ACTION, :ed_insert, :completion_journey_up, :complete].freeze

        # "C-g" and "c-G" name the same key, as do "S-Tab" and "s-tab";
        # nothing else names a key at all. Deliberately narrow -- a name lain
        # cannot translate must fail loudly rather than register a binding that
        # can never fire.
        CONTROL_NAME = /\AC-([a-z])\z/i
        NAMED_SEQUENCES = { "s-tab" => "\e[Z".bytes.freeze, "tab" => [9].freeze }.freeze

        # @return [Boolean] whether {#bind} can translate this key name
        def self.name?(name) = CONTROL_NAME.match?(name.to_s) || NAMED_SEQUENCES.key?(name.to_s.downcase)

        def initialize
          @handlers = {}
          @notify = Reporter.new(SILENT)
        end

        def bind(name, &handler)
          raise ArgumentError, "#{name}: a key action needs a handler" unless handler

          sequence = sequence_for(name)
          LineEditor.load_inputrc(claiming: [sequence])
          claim = claimed_by(sequence)
          raise KeyTaken, "#{name} is already bound by #{claim}" if claim

          # Keymaps FIRST. A handler stored before the routing exists leaves
          # `bound?` answering true for a key that goes nowhere -- a
          # registration that reports success and can never fire.
          KEYMAPS.each_key { |keymap| ::Reline.core.config.add_default_key_binding_by_keymap(keymap, sequence, ACTION) }
          @handlers[sequence] = handler
          verify_routing(name, sequence)
          name
        end

        def bound?(name) = @handlers.key?(sequence_for(name))

        def claim_on(name)
          sequence = sequence_for(name)
          LineEditor.load_inputrc(claiming: [sequence])
          claimed_by(sequence) unless @handlers.key?(sequence)
        end

        def claimed_sequences = @handlers.keys

        # Drops lain's handlers. It does NOT return the keys to Reline: the
        # keymap entry still routes to ACTION, where dispatch finds no handler
        # and does nothing. Harmless, and {#claimed_by} knows not to count
        # lain's own leftover routing as a claim.
        def clear = @handlers.clear

        # The notifier belongs to a read, not to a process -- see
        # {LineEditor#read}.
        def reporting_to(notify)
          previous = @notify
          @notify = notify
          yield
        ensure
          @notify = previous
        end

        # Runs ON Reline's input loop, so a handler must never block: a blocking
        # one is uninterruptible by SIGINT. For the duration of a read Reline
        # re-traps INT to its own flag-setter (line_editor.rb:207), and lain's
        # own Proc is stashed as @old_trap and reached only from
        # `handle_interrupted`, which runs on this very loop. TERM and QUIT are
        # NOT re-trapped, so those still break out via the watcher's
        # Thread#raise; SIGINT is the one that wedges, and the one a human will
        # reach for.
        #
        # @return [String, nil] replacement text, or nil to leave the buffer be
        def dispatch(key, buffer)
          handler = @handlers[sequence_of(key)]
          handler && replacement_from(handler.call(buffer))
        rescue StandardError => e
          # A handler is other code running inside the line editor: its failure
          # costs the human a keystroke and must never cost them the prompt.
          # Anything that is NOT a StandardError -- an Interrupt from
          # {CLI::PromptBreaker}, a SignalException -- goes straight through,
          # because those are how a prompt is meant to end.
          @notify.call("warning: key action failed (#{e.class}: #{e.message})")
          nil
        end

        def sequence_for(name)
          letter = CONTROL_NAME.match(name.to_s)&.captures&.first
          return [letter.downcase.ord - "a".ord + 1] if letter

          NAMED_SEQUENCES.fetch(name.to_s.downcase) do
            raise ArgumentError, %(#{name} is not a key name such as "C-g" or "S-Tab")
          end
        end

        private

        # THE conversion this seam lives or dies by. Reline indexes its keymaps
        # by byte sequence but hands a bound method `key.char`, which
        # key_stroke.rb:55 builds as
        # `matched_bytes.pack('c*').force_encoding(@encoding)` -- a STRING, "\a"
        # for C-g and "\e[Z" for Shift+Tab. Keying the registry on the raw
        # argument produces a seam that registers happily, routes correctly,
        # fires, and then silently matches no handler. Integer is accepted too,
        # for a caller reaching in directly or a future Reline.
        def sequence_of(key) = key.is_a?(Integer) ? [key] : key.to_s.bytes

        def replacement_from(result)
          return nil unless result
          return result if result.is_a?(String) || result.is_a?(Repaint)

          raise TypeError, "a key action returns replacement text, a Repaint or nil, got #{result.class}"
        end

        # Who already owns this key, or nil. Three sources, and the third is
        # easy to miss: `Config#key_bindings` is
        # `Composite([oneshot, additional[mode], default[mode]])`, and inputrc
        # populates `additional`, which OUTRANKS the default table lain writes
        # to. Verified: with `"\C-g": abort` in an inputrc, key_bindings.get([7])
        # is :abort while EMACS_MAPPING[7] is still nil, so a key that looks free
        # in the MAPPING constants can be taken by the human.
        def claimed_by(sequence)
          return "lain" if @handlers.key?(sequence)

          keymap, mapping = KEYMAPS.find { |_, table| !NOT_A_CLAIM.include?(mapped(table, sequence)) }
          return "the line editor in the #{keymap} keymap (as #{mapped(mapping, sequence)})" if keymap

          inputrc = inputrc_binding(sequence)
          inputrc && "the user's inputrc (as #{inputrc})"
        end

        # The MAPPING constants are indexed by single byte, so a longer
        # sequence is never in one; the live table below still sees it.
        def mapped(table, sequence) = sequence.size == 1 ? table[sequence.first] : nil

        # THE guard against a bind that succeeds and hands back a key which does
        # nothing. Writing into every keymap is necessary and not sufficient:
        # what decides whether a key works is the keymap in force, so ask.
        def verify_routing(name, sequence)
          routed = active_binding(sequence)
          return if routed == ACTION

          @handlers.delete(sequence)
          raise KeyTaken, "#{name} did not take: the active keymap routes it to #{routed.inspect}"
        end

        # The live table for the CURRENT editing mode -- the one that will
        # actually be in force, which is not necessarily the one lain asked
        # for: an inputrc `set editing-mode vi` selects it before lain looks.
        def active_binding(sequence)
          LineEditor.load_inputrc
          ::Reline.core.config.key_bindings.get(sequence)
        end

        # See NOT_A_CLAIM for the bindings that read as taken and are not.
        def inputrc_binding(sequence)
          bound = active_binding(sequence)
          bound unless NOT_A_CLAIM.include?(bound)
        end
      end
    end
  end
end

# The methods lain adds to a stdlib class or wraps there, and the only place anything here
# reaches into Reline's editor at all. There is no Proc-shaped alternative --
# Reline dispatches a key to a method name (see {Lain::Frontend::LineEditor::ACTION}).
#
# Private, matching Reline's own actions (`private def ed_newline`): the
# dispatcher looks it up with `respond_to?(sym, true)`, so a private method is
# reachable without adding to a stdlib class's public surface.
Reline::LineEditor.class_eval do
  private

  def lain_key_action(key)
    replacement = Lain::Frontend::LineEditor.registry.dispatch(key, whole_buffer)
    return if replacement.nil?
    return lain_repaint(replacement) if replacement.is_a?(Lain::Frontend::LineEditor::Repaint)

    # Reline has no single verb for "replace the whole buffer": set_current_line
    # reaches only the cursor's own line, and delete_text with no arguments
    # drops exactly one line per call. Calling it once per line clears the
    # buffer from ANY cursor position and leaves Reline to keep @line_index and
    # @byte_pointer consistent -- which is why this seam owns none of Reline's
    # ivars, only three of its public methods.
    (whole_buffer.count("\n") + 1).times { delete_text }
    insert_multiline_text(replacement)
  end

  # Reline's own `ed_clear_screen` move, and the one place this seam touches
  # its rendered-screen state: the rows above are written afresh from the
  # prompt's first row up, and the cache is dropped so the render that follows
  # every key draws the prompt and the buffer whole beneath them. Rows the
  # screen has already scrolled away are left alone, and so is everything when
  # a Reline release has moved that state: a header left stale costs less than
  # the read.
  def lain_repaint(repaint)
    base_y, cursor_y = begin
      [@rendered_screen.base_y, @rendered_screen.cursor_y]
    rescue NoMethodError
      nil
    end
    return if base_y.nil? || base_y < repaint.rows || !respond_to?(:clear_rendered_screen_cache, true)

    Reline::IOGate.move_cursor_up(cursor_y + repaint.rows)
    Reline::IOGate.move_cursor_column(0)
    repaint.paint.call
    clear_rendered_screen_cache
  end
end
Reline::LineEditor.prepend(Lain::Frontend::LineEditor::Claimed)
