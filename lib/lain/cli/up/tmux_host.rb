# frozen_string_literal: true

require "json"

module Lain
  module CLI
    class Up
      # The cockpit as a tmux session: one window holding the editor, the chat over its input
      # pane, the session-scoped HUD, and the attach that hands the launching shell over to it.
      #
      # Every method that can find something worth telling the operator returns it as a list of
      # warnings, so {Up} owns the order they are said in.
      class TmuxHost
        HERDR_NAME = /\AHERDR_\w+/

        # The launch report is where a human reads what herdr would not answer.
        WarningNotes = Data.define(:warnings) do
          def puts(note) = warnings << note
        end

        # @param session [String] the tmux session the cockpit lives in
        # @param socket [String, nil] tmux's `-L`; the default socket when nil
        # @param cwd [String] the directory every pane is pinned to
        # @param shell_out_factory [#call] `Shell::Out.new`, or a double
        # @param corpse_grace [Float] how long {PaneCorpse} keeps asking whether a pane died
        def initialize(session:, socket:, cwd:, shell_out_factory:, corpse_grace: PaneCorpse::GRACE)
          @corpse_grace = corpse_grace
          @session = session
          @cwd = cwd
          @shell_out_factory = shell_out_factory
          @tmux = Tmux.new(socket:, shell_out_factory:)
          @surface = TmuxSurface.new(socket:, shell_out_factory:)
          @panes = Panes.new(tmux: @tmux, session:, window: chat_target)
        end

        # @return [String] the session's name
        def name = @session

        # @return [String]
        def kind = "tmux session"

        # @return [void]
        # @raise [TmuxUnavailable] tmux is missing, older than 3.5, or its banner cannot be read
        def require_usable = @tmux.require_supported_version

        # Tolerates a nonzero exit: "no such session" is the expected,
        # non-error answer that sends a launch to {#build}. `has-session` creates no server.
        #
        # @return [Boolean]
        def reattach? = Shell::Out.ok?(@tmux.run("has-session", "-t", target))

        # @return [Array<String>] the flag that puts a later `lain up` on this socket
        def up_words = @tmux.socket_words

        # `switch-client` when the CALLING shell is itself an attached tmux client, plain
        # `attach` otherwise. The branch has to happen BEFORE exec rather than be caught after:
        # tmux refuses a nested `attach`, and by then `Kernel.exec` has already replaced the
        # process, so the refusal comes out raw past any rescue.
        #
        # Known gap: `switch-client` only reaches a session on the SAME server the caller is
        # attached to, so `lain up --socket other` from inside a different tmux server is
        # unhandled.
        #
        # @param nested [Boolean] true when the calling shell is itself an attached tmux client
        # @return [Array<String>] argv for Kernel.exec
        def attach_argv(nested:) = @tmux.argv(nested ? "switch-client" : "attach", "-t", target)

        # The window is opened EMPTY, carrying tmux's own default shell, so `keep_failed_pane`
        # has somewhere to land BEFORE any pane runs a command that can die -- see that method
        # for the bug this closes.
        #
        # `-c` on the plain window too, not only the cockpit's two panes: a `--no-nvim` session
        # inheriting tmux's default-path would run its chat wherever the tmux SERVER was
        # started, a different project from the one `lain up PATH` names and the one the HUD
        # reads.
        #
        # `-x`/`-y` for {DETACHED_WIDTH}'s reason: every pane below opens while the session is
        # still detached, so the size stated here is what the split and nvim's own layout are
        # computed against.
        #
        # The window's own pane is asked for its id as it is opened, because that is the only
        # moment it is unambiguously THE pane: everything below targets an id rather than the
        # window, which tmux would resolve to whichever pane is active by then.
        #
        # @param layout [Host::Layout]
        # @return [Array<String>] warnings
        # @raise [TmuxUnavailable]
        def build(layout)
          first = @tmux.act("new-session", "-d", "-s", @session, "-n", CHAT_WINDOW, "-c", @cwd,
                            "-x", DETACHED_WIDTH.to_s, "-y", DETACHED_HEIGHT.to_s,
                            "-P", "-F", PANE_ID, environment: herdr_unsets).stdout.strip
          remove_herdr_from_session
          keep_failed_pane
          record_resume_command(layout.resume_words)
          missing_key_warnings(layout.provider_keys).tap { build_panes(layout, first) }
        end

        # Reattaching rebuilds nothing, so all it owes is the missing-editor warning and a
        # re-assert of the two things a session carries rather than a pane: a session
        # `lain up` did not create, or created before either of them did, still earns its
        # corpse and its seating.
        #
        # @param editor_wanted [Boolean] whether this launch asked for the editor pane
        # @return [Array<String>] warnings
        def reattach(editor_wanted:)
          warnings = [*editorless_warning(editor_wanted), *ended_chat_warning]
          keep_failed_pane
          @panes.rearm
          warnings
        end

        # @param hud [Hud] the status-right composition and its refresh interval
        # @return [Array<String>] warnings
        def configure(hud)
          set_option("status-right", hud.status_right)
          set_option("status-right-length", "120")
          set_option("status-interval", hud.interval.to_s)
          @tmux.act("set-window-option", "-t", chat_target, "monitor-bell", "on")
          set_option("mouse", "on")
          @tmux.act("set-window-option", "-t", chat_target, "pane-border-status", "top")
          @panes.title
          extended_keys_warnings
        end

        # Rewritten on every launch, so a reattach from another pane or a plain terminal never
        # leaves the chat reporting to a pane the human no longer sits in. A nested launch
        # inherits the OUTER client's HERDR_*, so it neither records nor clears; a stale record
        # is safe because the resolver asks herdr who holds the pane. A pane an agent holds is
        # not recorded, so the chat never reports over it.
        #
        # @param env [Hash{String=>String}] the launching process's environment
        # @param nested [Boolean] the caller's own answer to "am I an attached tmux client"
        # @return [Array<String>] warnings
        def record_caller(env, nested:)
          return [] if nested

          warnings = []
          herdr = free_herdr_pane(env, warnings)
          if herdr
            @tmux.act("set-option", "-t", target, Herdr::Target::OPTION, herdr.to_option)
          else
            @tmux.run("set-option", "-u", "-t", target, Herdr::Target::OPTION)
          end
          warnings
        end

        # The chat is probed BEFORE the input pane, always, whether or not the chat turns out
        # to be dead: an operator who lost both panes at once has to be told about both.
        # Both are nil by ABSENCE on the reattach path, since {#build} is the only writer.
        #
        # @return [Array(String, String)] what the chat and the input pane died of, each nil when alive
        def pane_deaths = [@corpse&.call, @input_corpse&.call]

        private

        # Stored only at creation: a reattach carries its own flags, not the ones the cockpit was built with.
        def record_resume_command(words)
          @tmux.act("set-option", "-t", target, Herdr::Reporter::CockpitSession::OPTION, JSON.generate(words))
        end

        # Checked after `new-session` because a server lain just started takes
        # this shell's environment, and only an older one can be missing the key.
        def missing_key_warnings(held)
          @surface.missing_from_global_environment(held).map do |name|
            "the chat pane will not see #{name}: the running tmux server's environment lacks it -- " \
              "run `tmux set-environment -g #{name} \"$#{name}\"` and retry"
          end
        end

        # `lain up` builds a WORKING session or none at all. Splitting
        # `new-session` from the command it used to carry is what made that
        # something to keep on purpose: a failure in between strands a session
        # called `lain` whose chat window is a bare login shell, and since
        # {#configure} never ran, the retry finds it, reports "reattaching"
        # with NO warnings, and drops the operator at a shell prompt.
        #
        # Scoped to AFTER the window exists, deliberately: a `new-session` that
        # failed because another `lain up` just took the name must never be
        # answered by killing THEIR session.
        #
        # EVERY PANE IS SPLIT BEFORE ANY PANE IS GIVEN A COMMAND, and the chat's
        # is given last. `remain-on-exit failed` REMOVES a pane that exits 0, so
        # while the chat ran before the split that hangs off it, a chat that
        # exited cleanly during start-up (`lain up -- --help`) took the pane the
        # input pane was about to split from: measured five times, four raised a
        # raw `can't find pane` out of tmux past {ChatDied}'s written sentence,
        # and the fifth won the race and attached the operator to a lone input
        # pane waiting forever for a chat that had gone. A login shell cannot
        # vanish in between.
        #
        # {PaneCorpse} starts its clock HERE for both panes. For the chat that
        # is its spawn, exactly; the input pane was spawned earlier, so its
        # grace is already partly spent and it only ever waits less.
        def build_panes(layout, first)
          editor = layout.editor ? first : Panes::NO_EDITOR
          chat = layout.editor ? split_chat_pane(first) : first
          input = spawn_input_pane(chat, layout.input.call)
          @panes.record(chat:, input:, editor:)
          run_editor(first, layout.editor.call) if layout.editor
          run_chat(chat, layout)
          # Where the human types is where the cursor belongs, stated rather than
          # left to the order the panes happened to be made in.
          @tmux.act("select-pane", "-t", input)
          watch_panes(chat:, input:)
        rescue StandardError
          @tmux.run("kill-session", "-t", target)
          raise
        end

        # The chat pane holds its screen on ANY exit, not just a failing one:
        # that is what lets a chat which exited 0 be QUOTED rather than found
        # missing, and {Panes::RELEASE_CHAT} hands it back to the window's own
        # `failed` the moment a human attaches. Best-effort, `keep_failed_pane`'s
        # rule -- a tmux without pane-scoped options must lose the diagnostic
        # rather than the cockpit.
        def run_chat(chat, layout)
          @tmux.run("set-option", "-p", "-t", chat, "remain-on-exit", "on")
          @tmux.act("set-option", "-t", target, ChatRestart::FRESH, layout.fresh_chat.call)
          @tmux.act("respawn-pane", "-k", "-t", chat, "-c", @cwd, layout.chat.call)
        end

        # Two corpses, and only one of them refuses. Nothing to attach TO is a
        # refusal; a cockpit with no keyboard is a sentence, because the
        # transcript is still worth reading and the human can still kill the
        # session from outside.
        def watch_panes(chat:, input:)
          @corpse = PaneCorpse.watching(tmux: @tmux, target: chat, session: @session,
                                        noun: "chat", consequence: "so this did not attach",
                                        grace: @corpse_grace)
          @input_corpse = PaneCorpse.watching(tmux: @tmux, target: input, session: @session, noun: "input",
                                              consequence: "so this cockpit has no keyboard -- a chat reading " \
                                                           "its human from a pane reads no stdin of its own",
                                              grace: @corpse_grace)
        end

        # Split off the CHAT pane rather than the window, which is what puts it
        # under the transcript instead of under the whole cockpit: a window
        # split would run the full width and take its rows from the editor too.
        #
        # @return [String] the input pane's id
        def spawn_input_pane(chat, command)
          @tmux.act("split-window", "-v", "-l", INPUT_PANE_HEIGHT.to_s, "-t", chat, "-c", @cwd,
                    "-P", "-F", PANE_ID, command).stdout.strip
        end

        # Opened EMPTY, carrying tmux's default shell, for {#build_panes}'s
        # reason: the pane the input pane splits from must be one that cannot
        # exit on its own. Its command arrives on {#run_chat}'s respawn.
        #
        # @return [String] the chat pane's id
        def split_chat_pane(first)
          @tmux.act("split-window", "-h", "-t", first, "-c", @cwd, "-P", "-F", PANE_ID).stdout.strip
        end

        # Every pane pinned to ONE cwd with tmux's -c and the editor handed ONE
        # socket, so the convention cannot silently diverge between the editor
        # and the chat that attaches to it.
        def run_editor(editor, command)
          @tmux.act("respawn-pane", "-k", "-t", editor, "-c", @cwd, command)
        end

        # Reattaching with --nvim: {#build} never ran, so a window with no
        # EDITOR pane means the request is being ignored, and degraded is never
        # silent. Asked of {Panes} rather than of the pane count, which answers
        # two for a plain chat over its input pane as readily as for half a
        # cockpit.
        def editorless_warning(editor_wanted)
          return [] unless editor_wanted && !@panes.editor?

          ["session '#{@session}' already exists without the nvim pane -- reattaching as-is " \
           "(kill the session and re-run `lain up --nvim` for the cockpit, or attach plain)"]
        end

        def ended_chat_warning
          return [] unless @panes.chat_ended?

          ["session '#{@session}' has no live chat pane -- the chat has ended and this reattach " \
           "shows what it left; `#{@tmux.argv("kill-session", "-t", @session).join(" ")}` starts fresh"]
        end

        # A server started by this launch takes the client's environment, which is the process's
        # own, so the names come from ENV rather than from the caller's `env`. Every pane under it
        # would otherwise inherit the herdr identity of whatever pane started lain.
        def herdr_unsets = ENV.keys.grep(HERDR_NAME).to_h { |name| [name, nil] }

        # A server already running keeps what its first client had, and a pane copies it. Marking the
        # names removed on THIS session only leaves the global environment, and so the human's own
        # windows, alone; every lain pane starts after this (the chat and editor are respawned and
        # the input pane is a split), so none inherits it.
        def remove_herdr_from_session
          held = @tmux.run("show-environment", "-g").stdout.lines.filter_map { |line| line[HERDR_NAME] }
          held.each { |name| @tmux.act("set-environment", "-t", target, "-r", name) }
        end

        # TMUX is dropped so the resolver reads HERDR_* itself rather than a recorded option.
        def free_herdr_pane(env, warnings)
          Herdr::Target::Resolver.new(env: env.except("TMUX"), interactive: true, shell_out: @shell_out_factory,
                                      notes: WarningNotes.new(warnings)).current
        end

        # tmux scopes extended-keys to the server, so this change is server-wide.
        def extended_keys_warnings
          return [] unless @tmux.run("show-options", "-sv", "extended-keys").stdout.strip == "off"

          @tmux.act("set-option", "-s", "extended-keys", "on")
          ["set the tmux server option extended-keys on (server-wide; tmux has no session scope for it)"]
        end

        # A chat pane that dies takes its error message with it, and when it is
        # the session's only pane it takes the window, the session and the tmux
        # SERVER too -- so a perfectly clear refusal reaches the operator as a
        # terminal that blinks once and returns to the shell. That is how the
        # 2026-08-06 "starts and immediately crashes" report looked from outside,
        # with the cause legible only from a probe socket with remain-on-exit
        # forced on.
        #
        # WHEN this is written is the whole of it, because tmux reads the option
        # at pane-DEATH time. As the LAST thing {#configure} did, four tmux
        # invocations after the pane was already running chat, the fastest crashes
        # -- exactly the ones it was written for -- died into a window with no
        # option yet, and `up` then failed on its next tmux call with "no server
        # running" instead of leaving a corpse to read. Measured 9 losses in 20
        # forced repeats. tmux offers no creation-time flag for a window option
        # and, since 2.9, no scope between the window and the user's GLOBALS,
        # which `lain up` does not write -- so {#build} opens the window
        # bare and respawns the command into it.
        #
        # That replaces the party running the race rather than narrowing it: what
        # sits in the pane for the ~17-26ms in between is the user's LOGIN SHELL,
        # and a pathological `default-command` that exits there still takes pane
        # to window to session to server. Small, real, and not retired by the fix.
        #
        # `failed` and not `on`, so a clean exit still closes the pane and this
        # only holds the screen when there is something to read.
        #
        # `run`, not `act` -- best-effort ON PURPOSE, because `failed` needs tmux
        # >= 3.2 and failing `lain up` outright on an older tmux would trade a
        # working cockpit for a diagnostic nicety. The degrade is exact on
        # `2.6 <= v < 3.2`; below 2.6 it is not, since {#run_chat}'s
        # `respawn-pane -c` did not exist yet and goes through `act`. That is also
        # why this stays its OWN invocation rather than being chained onto
        # {#build}'s with tmux's `;`, which would close the race just as
        # tightly: tmux aborts a command list at the first failure, so an older
        # tmux would be left with a half-created session AND a raise out of
        # `act`.
        def keep_failed_pane = @tmux.run("set-window-option", "-t", chat_target, "remain-on-exit", "failed")

        def chat_target = "=#{@session}:#{CHAT_WINDOW}"

        # `=` matches the session name exactly, not as a prefix; the colon stops set-option reading it as a pane.
        def target = "=#{@session}:"

        def set_option(name, value) = @tmux.act("set-option", "-t", target, name, value)
      end
    end
  end
end
