# frozen_string_literal: true

require "active_support/core_ext/module/delegation"
require "delegate"

module Lain
  module CLI
    # The chat-assembly responsibility, lifted out of the Thor class the way Repl
    # was: a chat's Agent -- toolset, subagent, approval gate, provider spool and
    # the ask_human reply seam -- is its own job. It hands back the built Agent
    # and exposes the asker/question pair so #run_chat can give the Repl the
    # reply path this object wired.
    #
    # Five collaborators that lived in their own files under `wiring/` are back
    # in this body, and the record of why is worth stating exactly rather than
    # generously. ONE of them -- the agent build -- named a
    # `Metrics/ClassLength` budget outright as the reason it left, and that is
    # the extraction a counter really drove. The other four named no second
    # responsibility at all: they were single-caller shards, each reached from
    # exactly one line of this class, and each bought about a line against the
    # thirty-odd it occupied in a reader's scroll, because the cop DISCOUNTS a
    # nested body. A file is not a seam, so they came home when nothing was
    # left arguing for them.
    #
    # {BaseTools} is the one exception to "reached from this class": its caller
    # is {ToolsetBuild}, which builds the floor once for the parent and again
    # for every child. It stays a module here for that reason, not for a cop's.
    #
    # What stayed out stayed for a reason that is not a counter. {ToolsetBuild}
    # is constructed from three further sites in `cli/epic_driver/factory.rb`.
    # {Askers} holds live `Async::Queue` state. {BoardBuild} turns a project's
    # config into authorities -- which tables GRANT, which RESTRICT, and what
    # each costs when one will not parse -- and that is a different job from
    # assembling a chat.
    #
    # Still unnamed: the object {#assemble_surface} wants. Neither obvious seam
    # takes it -- #assemble_surface cannot leave, because `wiring_spec.rb`
    # drives it directly to assert the switchboard memo is set by the time the
    # surface is assembled; #run cannot, because it orchestrates this class's
    # own assembly steps, so an object holding it would have to be handed this
    # one, which is a god-object handle.
    class Wiring
      # The capability policy every chat runs under -- see {#journal_degradation}
      # for why `:strict`, the only other member of {Capability::Policy::NAMES},
      # cannot be the value here.
      DEGRADE = :degrade

      Handback = Data.define(:handoff, :sync)

      # How a worker's work comes home on the chat path: the
      # {Isolation::MergeCoordinator::Handoff} a one-shot child's lease ends in,
      # queueing its commits for the working branch -- the same
      # one the {Supervisor} surrenders a crashed actor through, so the two
      # lanes cannot hand work back to different places -- and the
      # {Isolation::Checked} sync that runs the project's fast checks, then the
      # {Isolation::SelfSync} that rebases a child onto the working branch,
      # before that handback runs. {Wiring#handback} builds it.
      #
      # Reopened rather than declared in a `Data.define ... do` block: a
      # constant there is lexically scoped to the enclosing class.
      class Handback
        # The sync defaults to nothing, which is what a handoff with no
        # working branch needs.
        def initialize(handoff:, sync: Isolation::SelfSync::Null) = super

        def self.none = new(handoff: Isolation::WorkerHandoff::Null)
      end

      # The chat's capability floor -- the tier-1 structured tools plus tier-3
      # bash -- before the subagent and the ask_human reply seam layer on. The
      # union a subagent role attenuates FROM is exactly this list, so it is
      # built once and shared.
      #
      # A module rather than one of this class's own methods because
      # {ToolsetBuild} calls it: the floor is built once for the parent and
      # again for every child, from an object that is not this one.
      module BaseTools
        module_function

        # @param recorder [Lain::Memory::Recorder] the ONE recorder backing the
        #   memory tools for the whole session
        # @param exec [#call] the {Lain::Exec} backend {Lain::Tools::Bash}
        #   becomes a process through -- `--exec`, resolved by
        #   {Lain::CLI::ExecBackend} at the site that knows the project's root.
        #   Defaulted rather than required so the callers that only want the
        #   floor's SHAPE stay byte-identical to before the flag existed.
        # @param verdict [#call] `String -> Shell::Verdict::Decision`, the
        #   session's ONE shell verdict -- the object {Lain::Tools::Bash} picks
        #   its arm with AND the object the approval ladder's triage rung
        #   judges with. {Lain::CLI::Wiring} builds it from the project's
        #   `shell` table and hands the same instance to both. {Wiring#verdict}
        #   is where that sharing is stated and where the memo that makes it
        #   true lives; this parameter is the tool's end of it.
        #
        #   The default restricts no program, so a floor built with no session
        #   -- `bash_spec` constructs the tool alone, and
        #   {Lain::Tools::Subagent} runs an ungated handler -- is unchanged.
        #   Sharing the instance is an INJECTION and never a dependency: the
        #   tool must stay correct with nobody above it. The default is written
        #   in the signature rather than in a constant, so a caller that brings
        #   none still gets its own.
        #
        #   == A DENY MOVES THE COMMAND ONTO THE LESS CONSTRAINED ARM
        #
        #   Stated here because this is where the verdict reaches the object
        #   that picks the arm, and a reader reasoning about arms will not
        #   think to look at a Switchboard keyword. `Tools::Bash#perform` is
        #   `decision.allow? ? decision.term : input.command`, so `deny` and
        #   `abstain` are one branch to it. MEASURED, through the real tool
        #   over a recording backend:
        #
        #     no table          curl http://example.com  allow  [["curl","http://example.com"]]
        #     exclude = ["curl"] curl http://example.com  deny   "curl http://example.com"
        #
        #   So excluding a program takes it OFF the reconstructed argv this
        #   layer exists to produce and onto `sh -c` -- more shell, not less,
        #   for the one program the project named. Attended sessions never see
        #   it, because the ladder's triage rung denies before the tool is
        #   reached. The two postures that DO reach the tool are exactly the
        #   two that skip the ladder: `/mode bypass`, whose gate policy is
        #   {Middleware::Gate::ApproveAll}, and a child of a run with no chat,
        #   whose gate {CLI::ToolGuard.detached} builds over the same class.
        #
        #   NOT a defect this card may fix: what a deny should MEAN at the tool
        #   -- refuse outright, or run as a term anyway -- is a design question
        #   about the tool's contract rather than about the wiring, and the
        #   answer changes `Tools::Bash`. Named instead as the NEXT RUNG on the
        #   "what reaches a shell" axis, whose position today is "understood
        #   commands run as reconstructed argv; everything else through `sh
        #   -c`": the rung after it is a deny that does not fall through to the
        #   string arm.
        # @param journal [#<<] the session's journal, where {Lain::Tools::Bash}
        #   writes the {Lain::Telemetry::Exec} record of every call,
        #   and the write tools the {Lain::Telemetry::FileWritten} of every
        #   write. A child's tools are these same instances, so its writes land
        #   here too.
        #   Handed down by {Lain::CLI::Wiring::ToolsetBuild}, which holds the
        #   run's one journal already. Null by default for the same reason
        #   `verdict:` is permissive by default -- a floor built with no session
        #   behind it must still work -- and, for the same reason, the default is
        #   what a spec has to drive PAST rather than through, or arm selection
        #   would go unrecorded in every real session while looking wired here.
        # @param search [Lain::SearchRules] the project's `search` table: ignored
        #   paths the file tools still read, and the walk limits. Empty by default
        #   for the headless callers, which run over lain's own state.
        # @param resolver [#for] names what each stage of a bash call runs; the null
        #   one resolves nothing, for a floor built with no session
        # @param spill [Lain::Tool::Spill, Lain::Tool::Spill::Null] where bash and
        #   web_fetch keep a result over the ceiling; the null one keeps nothing
        # @param units [Lain::Sandbox::Units] the sandbox units of the chat's leases, which the write
        #   tools ask to hold a lease's checkout still while they write it
        # @param admission [Lain::Tools::WebFetch::Admission, nil] what web_fetch asks of each host it reaches; nil
        #   resolves it and holds it to the address floor alone
        def build(recorder, exec: Lain::Exec::Local.new, verdict: Lain::Shell::Verdict.new,
                  journal: Lain::Channel::Null.instance, search: Lain::SearchRules.empty,
                  resolver: Lain::Shell::Executable::Resolver::NULL, spill: Lain::Tool::Spill::Null,
                  units: Lain::Sandbox::Units::NONE, admission: nil)
          walking = { walk_limit: search.limit, include: search.include }
          [Lain::Tools::ReadFile.new, Lain::Tools::ListFiles.new(**walking), Lain::Tools::Glob.new(**walking),
           Lain::Tools::Grep.new(**walking),
           Lain::Tools::EditFile.new(journal:, units:), Lain::Tools::WriteFile.new(journal:, units:),
           Lain::Tools::TodoWrite.new,
           Lain::Tools::MemoryWrite.new(recorder:, author: Lain::Memory::Author.chat),
           Lain::Tools::MemoryRead.new(index: recorder),
           Lain::Tools::Bash.new(exec:, verdict:, journal:, resolver:, spill:),
           Lain::Tools::WebFetch.new(spill:, admission:), Lain::Tools::WebSearch.new,
           Lain::Tools::AstDump.new, Lain::Tools::TestPattern.new, Lain::Tools::AstSearch.new(**walking),
           Lain::Tools::FileSymbols.new]
        end
      end

      attr_reader :ask_human, :askers, :supervisor, :conductor, :command_surface, :project, :arms

      # {ToolsetBuild}'s discoveries, not this object's state. `blocking` is asked at each landing, since the build that
      # holds the leases' units is made after the handback.
      delegate :role_spawn, :blocking, to: :toolset_build

      # The arrival queue the Repl's replier parks on, and the routing table an
      # answer names its set through.
      delegate :questions, :directory, to: :askers

      # The parked-approval queue, nil under --non-interactive.
      def approvals = @switchboard&.approvals

      # The run's ONE line to the human at the terminal, late for {#replies}'
      # reason and read the same way: the frontend is built in #run, strictly
      # AFTER the toolset, so what is handed downward is this thunk and the slot
      # behind it is read at CALL time.
      #
      # It is the seam `request_review` hands a waiting file over on, and it is
      # now the ONLY one -- production wires no editor (`EpicMount#request_review`
      # says why), so a review nobody is told about parks on an unbounded await
      # with nothing anywhere naming the file. Public for the reason the notifier
      # reader it replaces was public: a spec asking what a wired chat can say to
      # a human asks the object rather than reaching past it.
      def told = ->(text) { @human_line.call(text) }

      # "Did it finish what it was asked", as a process exit status. Complete
      # before a Repl exists: a run that refused during assembly reports through
      # the raise, not through this.
      def exit_status = @repl ? @repl.exit_status : Repl::Outcome::COMPLETED

      # Nothing to stop when the run raised before its toolset was built.
      #
      # @param crash [Exception, nil] what is unwinding past the chat
      # @return [void]
      def stop_boundary(crash = nil) = @toolset_build&.stop_boundary(crash)

      # The opt-in triage surface for parked reads carrying sensitive regions --
      # nil under `--secret-oracle off`, so the default run spawns no extra
      # fiber. {SecretOracle} has why nothing here chooses the oracle's
      # provider. The journal is resolved ONCE and shared by the oracle and the
      # surface.
      #
      # @param backend [Backend] the run's flag resolution
      # @return [Approval::Parked::SecretSurface, nil]
      # @raise [Oracle::SecretRead::NotAGateway] when the cloud judge's gateway does not prove itself
      def secret_surface(backend)
        return nil unless @secret_oracle.on?

        @secret_surface ||= Approval::Parked::SecretSurface.new(
          oracle: @secret_oracle.tier(backend, goal_journal), journal: goal_journal, notice: told,
          path_gate: Approval::Parked::PathGate.new(@switchboard.sensitivity)
        )
      end

      # The frozen {Command::Env} the run's {Command::Surface} assembled once.
      def command_env = @command_surface.env

      # The `herdr:` (its `tty_factory`) and `conductor_opener:` keywords are #run's
      # construction seams: a spec hands in a StringIO-backed TTY factory or a
      # recording opener and drives #run itself -- no send(:build_repl), no
      # instance_variable_set.
      #
      # Every argument is tagged because ONE of them had to be: yard-lint wants
      # an `@option` beside an options hash, and rubocop-yard then demands a
      # `@param` for each remaining argument, in that order.
      #
      # @param options [Hash] the parsed CLI options
      # @param chronicle [Chronicle] the run's session file and its journal
      # @param status_feed [StatusFeed] what the tmux HUD reads
      # @param run_clock [RunClock] the RUN's clock, built by {ChatLaunch}
      # @param project [Project] where this run's writes belong and where it is
      #   being run FROM -- {ChatLaunch} resolves it once and passes it here, so
      #   the five collaborators below take one answer rather than each asking
      #   `Dir.pwd` its own version of the question
      # @param paths [Paths] the state home the default posture's shadow
      #   snapshot store lives under; a spec running tool turns hands in a
      #   throwaway one
      # @param herdr [HerdrBinding, HerdrBinding::Null] #run's TTY seam and the chat's focus; a spec hands in
      #   a Null over a StringIO-backed terminal factory
      # @param conductor_opener [#call] #run's Conductor seam
      # @param stdin [IO] what an attended chat's {Frontend::StdinPump} reads;
      #   a spec hands in the lines its human types
      # @param arms [Arms] the bench arms the run runs; {ChatLaunch} lays the
      #   typed flags over a resumed session's recorded arms
      # @param agent_states [AgentStates::Tracker, nil] the chat's tracker when a tee feeds it; its
      #   notices then replace the notifier's own immediate sequence and feed entry
      # @param registration [Daemon::Registration, Daemon::Registration::Null] the chat's place in the
      #   daemon's session list, held open by the conversation
      # @param human [Human] who answers the run, read once by {ChatLaunch} so the record it opens, the
      #   board and the sandbox take one answer. Required: a default would read the flags a second time
      # @option options [String] :prompt the first question, seeded from --prompt
      # @option options [Numeric] :grace seconds a first Ctrl-C grants a run
      # @option options [String] :isolation the backend a fleet leases workers from
      def initialize(options:, chronicle:, status_feed:, human:, run_clock: Lain::RunClock.new, paths: Lain::Paths.new,
                     project: Project::Resolver.default_project, herdr: HerdrBinding::Null.new,
                     conductor_opener: Lain::CLI::Conductor.public_method(:open), agent_states: nil,
                     stdin: Lain::Frontend::StdinPump.process_input, arms: CLI::Arms.from(options),
                     registration: ::Lain::Daemon::Registration::Null.new)
        @options = options
        @human = human
        @registration = registration
        @agent_states = agent_states
        @secret_oracle = SecretOracle.new(options)
        @arms = arms
        @chronicle = chronicle
        @status_feed = status_feed
        @run_clock = run_clock
        @paths = paths
        @project = project
        @herdr = herdr
        @conductor_opener = conductor_opener
        @stdin = stdin
        # Nobody is looking at anything until #run builds a frontend, and that
        # is the honest value for the window -- not a stand-in for one.
        @human_line = @notice = SILENT
      end

      # Assemble the run's collaborators over the now-open chronicle and hand off
      # to the frontend. The conductor slot is set BEFORE the repl blocks, so the
      # exe's ensure can close it even when the repl raises mid-run.
      #
      # Human input has ONE rail: the terminal draws on it, the conductor reads
      # from it, and the pump -- for a chat someone is at -- is what feeds it.
      def run(backend:, resumed:, nvim:, lines: [], shown: -> {}, &notice)
        # Set BEFORE anything builds the memory store: a `memory_write` that
        # waits on another chat in this project must be able to say who it is
        # waiting on, and this is the seam a startup notice already travels.
        @notice = notice || SILENT
        recorder, session = run_state(resumed)
        agent = wire_agent(recorder:, session:, backend:, resumed:, views: nvim, notice:)
        startup = [*resumed&.notices, *memory_notices(recorder, resumed), *@observers.notices, *backend.startup_notices]
        tty = open_terminal(agent, notice, [*startup, *lines], backend, shown)
        @rail = IntakeBuild.rail(tty:, human: human_input, notes:, on_cycle: approval_key,
                                 surface: -> { @command_surface })
        @conductor = open_conductor(tty, @rail)
        @conductor.guard do |signals|
          build_repl(tty:, agent:, backend:, input: input_for(@rail, tty))
            .run(**editor_seams(nvim, agent, session, signals), first_prompt: @options[:prompt])
        end
      end

      # The run's shutdown coordinator, and the one place a user prompt is
      # answered -- so it is where {RunClock#record_input} lands. The clock it
      # records on must be the instance the StatusFeed publishes, or the
      # published `idle` never resets; this class only passes on what
      # {ChatLaunch} built.
      #
      # Its close gives back the checkouts the chat's stopped children kept.
      def open_conductor(tty, rail)
        @conductor_opener.call(tty:, chronicle:, rail:, grace: @options[:grace], supervisor:, run_clock:,
                               countdown: Conductor::RailCountdown.where(rail:, socketed: human_input.socket_name),
                               stops: Conductor::Stops.new(@toolset_build.spawn_leases, @switchboard, tty:),
                               attended: @human.answers_at_terminal?)
      end

      # @param resumed [#recorder, #session, nil] the resumed chat, nil when fresh
      # @return [Array(Lain::Memory::Recorder, Lain::Session)] the view, and the journaled session
      def run_state(resumed) = run_state_source.run_state(resumed)

      # @param recorder [Lain::Memory::Recorder] the run's view
      # @param resumed [#recorder, nil] nil when fresh
      # @return [Array<String>]
      def memory_notices(recorder, resumed) = run_state_source.memory_notices(recorder, resumed)

      # The main chat's host-side context, at the PROJECT's cwd rather than at
      # whatever `Dir.pwd` was when the default was computed. Deliberately not a
      # leased environment -- see #fleet_isolation: the user's own edits belong
      # in the user's own tree.
      def chat_env = Lain::WorkerEnv.default.with(cwd: project.cwd)

      def wire_agent(recorder:, session:, backend:, channel: self.channel, resumed: nil, views: nil, notice: nil)
        # The run's ONE display Channel, in a slot because #run hands the same
        # one to the TTY after this returns. It is not a journal: the TTY skips
        # every record it does not render, so collaborators that record are
        # handed {#durable_journal} instead.
        @channel = channel
        parent = -> { @agent.timeline }
        @supervisor = supervise
        @ask_human = wire_askers(parent)
        @observers = register_observers(resumed)
        toolset = build_toolset(recorder, backend:, parent:, ask_human: @ask_human, session:, notice:,
                                          stops: resumed&.stops || [])
        # Resolved BEFORE the record opens, and the statement order IS the
        # guarantee -- see #switchboard for what can refuse here and why a
        # refusal must land ahead of the header.
        switchboard(backend, toolset)
        chronicle.start(toolset:, resumed:, **Header.new(project, @paths, @epic_mount).fields(backend, toolset, arms))
        @toolset_build.record_opened
        @switchboard.journal_launch
        # ASSIGNED to an ivar, not merely returned: the `parent` thunk above and
        # the usage thunk #build_toolset passes both read this slot at CALL time.
        # Left as a bare return expression it stays nil forever -- the caller's
        # local is a different scope -- so the first ask_human question, the
        # first subagent spawn and the first session_usage call all raise
        # NoMethodError on nil.
        #
        # ONE agent per Wiring, and the slot is why that must stay true. Calling
        # #wire_agent twice on the same instance RETARGETS the first agent's
        # thunks at the second, so agent one answers with agent two's Timeline
        # and tokens: not a crash, a silently wrong number -- the exact failure
        # `session_usage` exists to remove. The `agent = nil` local this replaced
        # kept two calls apart by accident of scoping; the slot does not, and no
        # caller relies on it. The guard is one `raise unless @agent.nil?` here,
        # which holds ClassLength but puts this method over Metrics/AbcSize, so
        # it is owed together with the extraction this class asks for -- whoever
        # pays that debt must bring the guard with it.
        @agent = build_agent(toolset:, channel: judging.watching(channel), session:, backend:, resumed:, views:)
      end

      private

      def register_observers(resumed)
        Observers.register(chronicle:, paths:, project:, resumed:, arms:, say: told, build: method(:toolset_build))
      end

      # The process's one GitHub account and the runner over it, built when first asked, while `.lain/config.rb` holds
      # the bytes the launch trusted.
      def gh_site = @gh_site ||= GhSite.new(root: project.root, paths: @paths, notes: @herdr.notes)

      attr_reader :options, :chronicle, :run_clock, :paths

      def terminal_keywords(agent, notice)
        { channel:, input: Lain::Frontend::StdinPump.keys(@stdin), prompt_renderer: prompt_renderer(agent, notice),
          layers: @switchboard.mode_switch.method(:layers), alternate_screen: human_input.alternate_screen?,
          tmux: attention.notifier, completion_sources: Frontend::Completion::Sources.new(skills: typed_names),
          **Frontend::Theme.on_stdout(paths: @paths).terminal }
      end

      def attention = @attention ||= Attention.for(@agent_states, @switchboard, root:, paths:, herdr: @herdr)

      # An Enumerator, so the names are read when completion is first asked, after the command surface exists.
      def typed_names = Enumerator.new { |names| command_names.each { |name| names << name } }

      # The countdown reads its keys through the pump's terminal, so stdin keeps
      # its one reader.
      def open_terminal(agent, notice, startup, backend, shown)
        @skill_catalog = backend.library.catalog
        @herdr.tty_factory.call(**terminal_keywords(agent, notice)).then do |tty|
          @human_line = tty.method(:render_wait)
          startup.each(&(human_input.pane? ? tty.method(:render_warning) : notice))
          screened = human_input.alternate_screen? && Lain::Frontend::StdinPump.terminal?(@stdin)
          screened ? ScreenNotices.new(tty, startup, shown:) : tty.tap { shown.call }
        end
      end

      # The alternate screen wipes what was said before it opened, so a startup
      # notice is said again once the screen is up.
      class ScreenNotices < SimpleDelegator
        def initialize(tty, lines, shown:)
          super(tty)
          @lines = lines.dup
          @shown = shown
          @open = false
        end

        def run
          __getobj__.run do |screen|
            @open = true
            @lines.each { |line| screen.render_warning(line) }
            @shown.call
            yield screen
          end
        end

        # A warning given before the screen opens -- the line editor refusing
        # the approval key as the pump starts -- would be wiped with it.
        def render_warning(line) = @open ? __getobj__.render_warning(line) : @lines << line
      end

      def approval_key = -> { @switchboard.cycle_approval(surface: Switchboard::KEY_SURFACE) }

      def input_for(rail, tty)
        InputProducer.new(human: human_input, attended: @human.answers_at_terminal?,
                          cockpit: options[:nvim] ? true : false, stdin: @stdin, notes:, paths: @paths, root:,
                          pending: Lain::Review::Queue::Pending.new(paths: @paths),
                          status_feed: @status_feed, switchboard: @switchboard, commands: method(:command_names),
                          registration: @registration)
                     .call(rail, tty)
      end

      def human_input
        @human_input ||= HumanInput.new(input: options[:input], attended: @human.answers_at_terminal?,
                                        stdin: @stdin, paths: @paths, cwd: project.cwd)
      end

      # Lazily: the command surface is assembled after the producer is built,
      # and a pane asks only once it has connected. A skill is typed as a command,
      # so it is listed with them. Through the bound registry's own registry,
      # because what the Repl holds is the set curried over the session's Env and
      # the names belong to the set, not to the currying.
      def command_names
        bound = @command_surface&.commands
        [*bound&.registry&.map { |command| command.name.to_s }, *@skill_catalog&.names&.map(&:to_s)]
      end

      def editor_seams(nvim, agent, session, hangups)
        EditorSeams.new(nvim:, agent:, session:, hangups:, epic: epic_status, mount: epic_mount, feed: @status_feed,
                        forks: Sessions::Forks.source(chronicle, paths: @paths, project:)).to_h
      end

      # The backend a run leases every worker's WorkerEnv from -- the actors a
      # {Supervisor} adopts AND the children a model dispatches, which
      # {ToolsetBuild} is handed this same instance for. The main chat's Session
      # is built on `WorkerEnv.default` deliberately, because the user's own
      # edits belong in the user's own tree.
      #
      # MEMOIZED, and the sharing is not an optimization. Every consumer keys
      # its resources on a worker id and allocates from per-INSTANCE state: a
      # {Isolation::Worktree}'s `@leased` Set and Monitor serialize one object,
      # so two backends cannot refuse each other's checkout paths, and a
      # service pool that allocates without a worker key in it hands the same
      # slot out twice. `.lain/services.rb` is read once for the reason
      # `IsolationBackend#services` gives about a file edited mid-resolution.
      #
      # It takes NO argument, and that is the memo's own honesty: a `journal:`
      # parameter would be honoured on the first call and silently discarded on
      # every later one, so the signature would promise a choice the object does
      # not offer. Its leases go to {#durable_journal}, which is the chronicle's to answer.
      #
      # A launch has already refused a bad flag by now, in
      # {ChatLaunch#refuse_isolation!}, before the session record exists.
      #
      # The root is the {Project}'s, not `Dir.pwd`: it is what
      # `.lain/services.rb` is read from and where the repository search starts,
      # so a run from a subdirectory declares the services its PROJECT
      # declares. The cwd is the project's too, so a child that works in place
      # (the judge, a role skill) runs where {#chat_env} runs the chat.
      def fleet_isolation
        @fleet_isolation ||=
          IsolationBackend.resolve(options[:isolation], root:, journal: durable_journal, cwd: project.cwd)
      end

      # The run's ONE display Channel, opened with the state the session is built over,
      # so the session's step changes and the terminal share it. A read before #run opens it early.
      def channel = @channel || run_state_source.display

      # Where a collaborator's records go when nothing live folds them -- the
      # isolation leases, the handback, the supervisor's reaps and drain, the
      # bash tool's arm and the spawn seam's refusals. The session file itself,
      # never the tee: a record routed through the tee reaches {StatusFeed} and
      # {FleetWindows}, which count what they are handed.
      def durable_journal = chronicle.durable_journal

      # The PROJECT's root, which is what every collaborator below is handed:
      # never `Dir.pwd`, so a chat started in a subdirectory still resolves
      # against the project it belongs to.
      def root = project.root

      # Built on first use, which is after #run has set the notice seam the
      # store reports through.
      def run_state_source
        @run_state_source ||= RunState.new(root:, paths: @paths, notice: @notice, chat_env:, chronicle:)
      end

      # The run's ONE {Lain::Attachment::Store}, keyed to the PROJECT for
      # {RunState#project_memory}'s reason and memoized for the same one: two consumers
      # reach for it from opposite ends -- the tool that puts a screenshot's
      # bytes there, and the model stage that reads them back on the way to the
      # wire -- and a second construction site is how those two come to address
      # two directories while every spec passes.
      #
      # Born here rather than inside {ToolsetBuild}, which is where it began: the
      # model phase needs it too, and a phase that reached through the toolset
      # build for it could only be assembled after one, which is an ordering the
      # assembly seams do not otherwise have.
      def attachments = @attachments ||= Lain::Attachment::Store.for(root:, paths: @paths)

      # Assembled HERE because this is the only object holding the live Agent,
      # the run's RunClock and the StatusFeed at once -- the three things a
      # prompt format writes against. A malformed config reports through the same
      # startup-notice seam a resumed chat's notices use, which is why the block
      # is threaded down.
      #
      # `mode: @switchboard.mode_switch` is the ivar, not the private
      # `#switchboard` method: by the time #run calls this, #wire_agent has
      # already memoized it, and reaching for the live slot directly is what
      # makes a later `/mode` flip show at the very next prompt -- the whole
      # point of handing the RunState a switch rather than a snapshotted Mode.
      def prompt_renderer(agent, notice)
        state = Frontend::PromptComposer::RunState.new(agent:, clock: run_clock, status_feed: @status_feed,
                                                       mode: @switchboard.mode_switch)
        Frontend::PromptComposer.renderer(state:, notify: notice || SILENT)
      end

      # The seam `spec/lain/cli_spec.rb` drives, which is what pins `session:` as
      # required: a defaulted fresh Session would silently mis-wire memory. It
      # takes the resume RESULT rather than a `timeline:` lifted off it --
      # reading `resumed&.timeline` at the caller cost #wire_agent the one
      # branch that put it over AbcSize.
      def build_agent(toolset:, channel:, session:, backend:, resumed: nil, views: nil)
        board = switchboard(backend, toolset).tap { backend.attach(_1, channel, spend: Lain::Budget::Shared.new) }
        agent_over(board:, channel:, session:, backend:, timeline: resumed&.timeline, views:).tap { resumed&.seed(_1) }
      end

      # What the Agent is built FROM: the provider the run talks to, the
      # compaction wiring hung off it, the instrumentation stack, and the
      # executor the tool stack ends in.
      #
      # The board ARRIVES as an argument rather than being resolved here, and
      # that is load-bearing: {#switchboard} is memoized at its ONE call site,
      # and {#approvals}, the command surface and the board thunk every
      # subagent's tool stack is built over all read that memo afterwards. A second resolution
      # down here would leave all three reading a different board -- or nil.
      #
      # The Agent's ONE Toolset is the board's, not the caller's, because a
      # `/mode` flip changes the live slot without rebuilding anything: its
      # runner resolves each call against it once, and the gate and the Live
      # executor both judge that one resolution. `views:` exists
      # because a streamed tool's bytes are a view, not a record, so the
      # executor writes them to the TTY Channel AND the editor's -- never to
      # the journal, which already holds them in the turn's tool_result.
      #
      # The `tap` gives the turn middleware's thunk a live agent binding. It is
      # ASSIGNED, not merely returned: the thunk is built before the Agent it
      # reads, so left as a bare return expression the local stays nil forever
      # and the first turn raises NoMethodError on it.
      def agent_over(board:, channel:, session:, backend:, timeline: nil, views: nil)
        agent = nil
        Lain::Agent.new(toolset: board.toolset, context: board.graft(backend.context),
                        handler: live_handler(board, channel, views), session:,
                        timeline:, request_override: Lain::Agent::RequestOverride.new, # ResendBridge's slot
                        round_budget: Lain::Tool::RoundBudget.window, **sourced,
                        budget: backend.ceilings.with(depth: 1), # one level of children below the chat
                        **shown(board, channel), mailbox: notes.mailbox, judge_prefetch: board.judge_prefetch,
                        **snapshotting(board, session:, journal: chronicle.record_journal, channel:),
                        **backing(backend, channel, -> { agent.timeline }, board:)).tap { |built| agent = built }
      end

      def live_handler(board, channel, views)
        Effect::Handler::Live.new(channel: LiveViews.tool_output(channel, views), display: board.live_display)
      end

      # The observers are asked, not read as the ivar: it is nil until the chat has registered them.
      def sourced = { call_sources: observers.call_sources }

      def shown(board, channel) = { display: channel, line_mask: board.line_mask, workspace: epic_mount.workspace }

      # Built while the agent is, so the agent is read at each line.
      def notes
        @notes ||= Lain::CLI::HumanNotes.new(
          mailbox: Lain::Context::Mailbox::Live.new(recipient: Lain::EventLog::ChainWriter.method(:correlation_of),
                                                    observer: chronicle.observer),
          in_flight: -> { @agent&.working? }
        )
      end

      # The slot is born here and handed to the board, because the board is the
      # one object a `/mode` flip goes through: a flip into plan scope roots it
      # at the spike, and the session it was handed first runs there. The
      # board's own build is not where it can be born: that runs before any
      # root reaches it. The root is the PROJECT's, where every snapshot is
      # rooted until then, and `paths:` the state home a shadow snapshot scope
      # keeps its store in. The agent's before-effect hook primes it, then
      # syncs the record, so a degraded prime's record is durable before the
      # call runs. That order covers every tool but bash, whose exec primes
      # later, by its profile (`Exec::Priming`); its prime's record waits for
      # the next sync point.
      def snapshotting(board, session:, journal:, channel:)
        slot = Lain::Agent::SnapshotSlot.new(root:, scope: board.snapshot_scope, paths: @paths, journal:, channel:)
        board.bind_session(session).bind_snapshots(slot)
        { snapshot_slot: slot, before_effect: slot.before_effect.with(->(**) { chronicle.sync }) }
      end

      # The provider, and the compaction wiring hung off it -- the per-turn
      # Context source, the eager-summary observer, and the journal tee that
      # feeds the source the cache-read counts the render seam cannot see
      # ({CompactionMount}). One method, because the mount must reference THE
      # ONE provider the run talks to: {Compaction::Cold} compares idle time
      # against that provider's own cache TTL, so a second construction would
      # be a second answer.
      #
      # The mount is deliberately NOT memoized. Every piece of run state it
      # hands over is memoized in {Backend}, which is loud about a differing
      # rebind ({Backend::Rebound}); the mount is a pure assembler over those,
      # so a memo here would only add a second place for a stale collaborator
      # to hide. `board:` reaches {ToolGuard}, which builds the whole tool stack
      # over the board's one set of inputs -- so this agent releases into the
      # run's one region ledger, and its gate asks the run's one policy, rather
      # than a second nobody reads. The stack's order is a security posture,
      # and {ToolGuard} is where it is stated.
      def backing(backend, channel, timeline, board:)
        provider = spooled_provider(backend, channel:)
        journal_degradation(backend.context, provider, journal: chronicle.record_journal)
        mount = CompactionMount.new(backend:, provider:, chronicle:, channel:)
        # The run's ONE window book, the same instance the compaction source
        # and the StatusFeed divide by, so the REPL prompt's `ctx` segment and
        # the state feed cannot report two occupancies for one turn.
        #
        # The ANSWER inside it is refreshable and the trigger lives here,
        # OUTSIDE the book: {Middleware::ResolveWindow} re-resolves once per
        # turn until the answer is authoritative. The book has no clock and no
        # turn count, and one that re-resolved per READ would let a single
        # turn's three readers see three windows.
        window = backend.context_window
        telemetry = mount.instrumentation
        # `turn_landed` is the chat agent's alone, because a child shares the response log its provider spools into.
        { provider:, context_window: window, turn_landed: -> { chronicle.turn_landed },
          accounting: books(telemetry, backend),
          instrumentation: telemetry.with(tool_middleware: ToolGuard.stack(chronicle, board),
                                          turn_middleware: turn_phase(timeline, window, backend.middleware),
                                          model_middleware: model_phase(telemetry, backend.middleware)) }
      end

      # The chat's usage lands where its turns do, and counts against the run's one shared spend.
      def books(telemetry, backend) = Agent::Accounting.new(journal: telemetry.journal, spend: backend.attachment.spend)

      # The model stack, with the request budget OUTERMOST, so the refusal it
      # translates is the one every other member has already let pass. Composed
      # here rather than inside {Chronicle.instrumentation}, which has no model
      # stack at all under --no-journal, and a refused prompt is no less
      # refused for going unrecorded. Its record goes to the record journal --
      # the tee in a cockpit -- because the {StatusFeed} takes its reading. It
      # asks the run's compaction source whether compaction is a move to offer.
      #
      # The attachment resolver is INNERMOST, one hop from the provider and
      # downstream of the chronicle's own `request_sent`: the record keeps the
      # address, which is the whole saving, and the wire gets the bytes, which is
      # what the model needs. Composed here for the budget's own reason -- under
      # --no-journal there is no model stack in the instrumentation for an
      # `insert_after` to anchor on, and a picture is no less needed for going
      # unrecorded. Over the run's ONE store (#attachments), the same object the
      # toolset's tools write into: the tool that writes the bytes and the stage
      # that reads them back must address one directory.
      def model_phase(telemetry, configured)
        budget = Middleware::RequestBudget.new(journal: chronicle.record_journal, compaction: telemetry.pipeline_source)
        Middleware::Stack.new([*configured.members(:model), budget, *telemetry.model_middleware.to_a,
                               Middleware::ResolveAttachments.new(attachments:)])
      end

      # The turn stack, with the window refresh OUTERMOST -- ahead of the
      # chronicle's own members, because re-resolving a denominator is not part
      # of the turn a journal records, and everything downstream that reads a
      # window must see the refreshed one. A {Middleware::Stack}, because the
      # ordering is the footgun and a Stack is the shape that stays inspectable.
      def turn_phase(timeline, window, configured)
        Middleware::Stack.new([*configured.members(:turn), *TurnPhase.members(window, notes.mailbox, -> { @agent }),
                               *chronicle.turn_middleware(timeline).to_a])
      end

      # WRITE what this run's Context asks for that its Provider cannot give --
      # one `capability_degraded` record per missing capability, once per
      # session. {Capability::Policy} shipped with a record type, an emitter and
      # a reader and NO caller: twelve POC journals carried zero such records
      # while {Context::CacheBreakpoints} required `:prompt_caching` from an
      # ollama provider that does not declare it, and {Compare} refuses to
      # compare runs whose degraded sets differ -- so the gap made incomparable
      # runs look comparable.
      #
      # Named for the WRITE, not the negotiation: {Capability::Policy#resolve}
      # does hand back a {Capability::DegradedSet} and it is dropped here
      # deliberately, because nothing in a live chat consumes one ({Compare} and
      # {Bench::Session::Loader} rebuild it from the journal, which is the
      # durable answer).
      #
      # `:degrade` is the ONLY policy that may be wired here.
      # `Policy::Strict#handle_missing` calls {Provider#require!}, which raises
      # {Provider::Unsupported} -- so `:strict` would kill every ollama chat at
      # turn one. A constant is the honest shape until someone asks for a flag.
      #
      # Session-scoped, not per-turn: {Bench::Session::Loader#degraded} folds
      # these to a set, so a per-turn emission would flood the record with
      # nothing downstream complaining.
      #
      # @param context [#requires] the Context this run renders through
      # @param provider [#supports?] the ONE provider this run talks to
      # @param journal [#<<] where each record lands -- the run's own, and a
      #   Journal rather than the Chronicle that resolves it, so this depends
      #   on the one message it sends (`Policy.for`'s own `journal:` keyword)
      #   and a spec can hand it a StringIO-backed {Lain::Journal} without
      #   constructing a Chronicle
      def journal_degradation(context, provider, journal:)
        Lain::Capability::Policy.for(DEGRADE, journal:).resolve(context, provider)
      end

      # Both provider construction sites tee their round trips into the
      # chronicle's response spool. `channel:` is the live TTY Channel for the
      # MAIN agent (stream_started reaches the frontend); a subagent leaves the
      # Null default, since its stream is not rendered and only the spool tee
      # matters there.
      def spooled_provider(backend, channel: Lain::Channel::Null.instance)
        backend.provider(spool: chronicle.spool, channel:)
      end

      # The run's ask-the-human seam, and the parent agent's own asker off it.
      # The registration that comes back is dropped ON PURPOSE: this asker is
      # routable for exactly as long as the run. A CHILD's must be kept and
      # deregistered on the lease that reaps it -- see {Askers::Enrolled}.
      def wire_askers(parent)
        @askers = Askers.new(observer: chronicle.observer, human: @human, journal: chronicle.record_journal,
                             epic_slug: -> { epic_mount.slug if epic_mount.mounted? })
        @askers.enrol(parent, agent: Lain::Requester.main.label).asker
      end

      # What a chat can DO and what a child inherits is {ToolsetBuild}'s
      # question. Held, not just called, because #role_spawn delegates to
      # what the build discovered.
      attr_reader :toolset_build

      # The epic mount resolves to `EpicMount` or its NoEpic, which is why
      # nothing here or in the build asks whether there is one. The bindings
      # thunk is late for a sharper reason than the `parent` one above:
      # {HumanReplies} is built in #build_repl, strictly AFTER this, so the tool
      # reads the thunk at CALL time -- and it closes over an IVAR rather than a
      # local, which is what makes it actually late.
      #
      # The askers seam is the run's ONE ask-the-human seam. A child that asks
      # must announce onto the queue the human is already draining and register
      # in the directory their answer is routed through; a second one built down
      # there would be a second answer to "who is holding this question".
      #
      # The root is the PROJECT's, and here that is sharper than elsewhere:
      # {ToolsetBuild} resolves `--exec` from it and a container MOUNTS what that
      # resolves, so `Dir.pwd` would mount whichever subdirectory the shell
      # happened to be in, leaving every path above it missing INSIDE the
      # container while it still resolves outside one.
      def build_toolset(recorder, backend:, parent:, ask_human:, session: Lain::Session::Null.instance, notice: nil,
                        stops: [])
        @toolset_build = ToolsetBuild.new(backend:, provider: spooled_provider(backend), session:,
                                          chronicle:, options:, root:, agent: -> { @agent }, askers: @askers,
                                          supervisor: @supervisor, parent:, library: backend.library,
                                          switchboard: -> { @switchboard }, journal: durable_journal,
                                          verdict:, isolation: fleet_isolation, exec: exec_backend.backend,
                                          handback:, epic: epic_mount(notice),
                                          attachments:, middleware: backend.middleware, paths: @paths,
                                          display: @channel, config:, arms:, human: @human, **lineage_reads)
        @toolset_build.build(recorder, ask_human:, stops:)
      end

      def lineage_reads
        { resolver: exec_resolver, **observers.lineage_reads, tell: notes.mailbox.method(:post), **gh_site.sandbox_gh }
      end

      # Memoized: the toolset's exec and the resolver must come from one build.
      def exec_backend
        @exec_backend ||= ExecBackend.launch(options, env_pass: config.env_pass, root:, journal: durable_journal,
                                                      paths: @paths, notice: @notice)
      end

      # Memoized: the bash tool and the approval ladder must resolve by one instance.
      def exec_resolver = @exec_resolver ||= exec_backend.resolver(fresh: observers.fresh)

      # Total before #wire_agent has registered the real ones. Fails closed: with
      # no lineage read, a never-fresh answer would let a rewritten file pass as
      # untouched, so every path answers fresh.
      def observers
        @observers ||= Observers.new(fresh: Lain::Shell::Executable::Fresh.unknown(
          Lain::Error.new("wire_agent has not registered the lineage"), journal: Lain::Channel::Null.instance
        ))
      end

      # The reactor above the Agent that un-refuses model-dispatched actors,
      # run by the exe under a chat-level reactor that outlives asks. It leases
      # from the fleet's one backend and surrenders a crashed actor through the
      # run's one handoff.
      #
      # Its units are read at each adoption rather than taken now: {ToolsetBuild} makes them, and is built with
      # this supervisor. A reordering would have to build the exec and the chat's unit first, which need the
      # toolset's own inputs, so the read is late instead.
      def supervise
        units = Lain::Sandbox::Units::Deferred.new { @toolset_build&.blocking || Lain::Sandbox::Units::NONE }
        Lain::Supervisor.new(journal: durable_journal, isolation: fleet_isolation, handoff: handback.handoff, units:)
      end

      # How a worker's work comes home, built ONCE and handed to both lanes --
      # the {Supervisor}'s crashed actors and {ToolsetBuild}'s one-shot children
      # -- so the two cannot hand work back to different places.
      #
      # Built from the fleet's isolation, which names the working branch, and
      # from the project's `isolation` table, which names the merge strategy
      # and the rebase retries. With no branch named no checkout was cut, so
      # nothing is synced and the handoff only releases: a handback run over the
      # chat's own tree would read the human's work as a worker's.
      #
      # @return [Handback]
      def handback
        @handback ||= begin
          base = fleet_isolation.base
          base.name.empty? ? Handback.none : handback_over(base, config.isolation)
        end
      end

      # The repository a handback anchors into is the backend's OWN -- the same
      # one it cut worker checkouts from -- never a root re-derived here, which
      # could disagree with it under GIT_CEILING_DIRECTORIES.
      def handback_over(base, settings)
        strategy = Isolation::MergeStrategy.from(settings)
        sync = Isolation::SelfSync.new(base:, strategy:, retries: settings.rebase_retries)
        checks = Isolation::Checked.configured(base:, layout: Config.test_layout(root:, paths: @paths), settings:)
        handoff = Isolation::MergeCoordinator::Handoff.over(repo_root: fleet_isolation.repo_root, branch: base.name,
                                                            journal: durable_journal, blocking: -> { blocking })
        Handback.new(handoff:, sync: Isolation::Checked.new(checks:, sync:))
      end

      def judging = @judging ||= Judging.new(arms:, chronicle:, config:, paths: @paths, build: -> { @toolset_build })

      # `.lain/config.rb`, evaluated once per chat start, so the epic mount, the
      # gate submitter, the board and the isolation settings read the same file.
      def config = @config ||= Config.load(root:, paths: @paths)

      # Which epic this chat is seated in, resolved ONCE and read twice: the
      # toolset takes the mount's tools, and an attached editor's lain://status
      # takes its slug. One mount rather than two because `EpicMount` builds the
      # one {Epic::Review} per slug, and a second mount would be a second guard
      # over one journal.
      #
      # The splat of `ReviewSeams` is what turns the changeset half of
      # `request_review` on. Passing only the bindings keyword left
      # `changesets:` and `surface:` nil, so the implementation stage refused in
      # every real process -- invisible to any spec, because a threaded but
      # never injected seam looks identical to an absent one.
      #
      # The root is the PROJECT's, so a chat started in `services/ingest` mounts
      # the epic its project declares rather than whichever the working
      # directory happened to name.
      #
      # @param notice [#call, nil] told why a mount was abandoned; heard by the
      #   FIRST call only, which is the toolset build's
      # @return [EpicMount, EpicMount::NoEpic]
      def epic_mount(notice = nil)
        @epic_mount ||= EpicMount.for(chronicle:, options:, notice:, told:, root:, config:,
                                      bindings: replies, **ReviewSeams.for(replies, root:))
      end

      # What lain://status draws. `EpicMount::NoEpic` answers only `tools` and `mounted?` --
      # which epic this is has no honest null -- so the CLI's null becomes the
      # frontend's here, once. The fold reads the same root and default state
      # home the mount resolved against, so the buffer folds the epic the mount
      # found.
      #
      # @return [Frontend::Neovim::StatusView::Mounted, Frontend::Neovim::StatusView::Unmounted]
      def epic_status
        return Frontend::Neovim::StatusView::Unmounted unless epic_mount.mounted?

        PlanningBuild.mounted(slug: epic_mount.slug, root:, paths: @paths)
      end

      # The run's ONE live {HumanReplies}, late: it is built in #build_repl,
      # strictly AFTER the toolset, so every seam that needs it takes this same
      # thunk and reads it at CALL time. Closing over an IVAR rather than a local
      # is what makes it actually late.
      def replies = -> { @replies }

      # The board owns Gate's policy behind the ONE PolicySwitch, writing it
      # itself as the derived consequence of a `/mode` flip; Gate stays
      # construction-fixed. Memoized because #wire_agent resolves it and
      # {#agent_over} is handed what came back.
      #
      # #wire_agent calls this BEFORE `chronicle.start`, and that ordering is a
      # requirement, not a reading order: everything below can REFUSE
      # ({BoardBuild} reads this root's approval table and compiles its
      # sensitivity one), while `#start` writes the session
      # header -- so a refusal after it leaves a record on disk for a chat that
      # never ran. {#fleet_isolation} keeps the same ordering for the same reason.
      #
      # The toolset passed here is the BASE set every posture resolves from:
      # attenuation is monotone, so leaving `plan` must rebuild from what the
      # session was built with and never from what the previous posture left
      # behind. What comes back as `board.toolset` is the live slot the Agent and
      # its executor hold, so a `/mode` flip changes the rendered schema without
      # rebuilding either.
      #
      # What the path boundary is built FROM is {BoardBuild}'s question. Until
      # that module existed the board took the constructor's
      # {Lain::Sensitivity::Policy::Null} default, so `gates?` answered false for
      # every path in every real chat and the whole axis was dark.
      def switchboard(backend, toolset)
        @switchboard ||= BoardBuild.for(chronicle:, judge: judging.source(backend),
                                        model: backend.model, middleware: backend.middleware, display: @channel,
                                        options:, human: @human, resolver: exec_resolver, worker_env: chat_env,
                                        stops: observers.stops, toolset:, project:, verdict:, config:, paths: @paths,
                                        arms:, fresh: observers.fresh, **chat_reads)
      end

      # A chat assembled with no toolset build, as a spec's, leaves the board its defaults.
      def chat_reads = { request: heard, child_env: exec_backend.child_env, **@toolset_build&.board_inputs }

      # What the judge is told the human asked for under `--judge-facts request`. One for the run,
      # because the board reads it and the Repl, built after the board, writes it.
      def heard = @heard ||= Lain::Approval::Judge::Heard.new

      # The session's ONE {Lain::Shell::Verdict}, and the memo is the whole
      # mechanism. #build_toolset gives it to the bash tool and #switchboard
      # gives it to the approval ladder's triage rung, so the gate and the tool
      # hold the same frozen, pure object: two holders of one instance compute
      # the identical Decision from the identical String, which makes "the
      # journalled verdict is the verdict the tool acted on" true by
      # construction and leaves nothing to be carried -- or forged -- between
      # them. Built HERE because the toolset is finished before the board
      # exists, so neither branch can build it for the other.
      #
      # Reached first from #build_toolset, which is ahead of `chronicle.start`:
      # the same refusal-before-journal ordering #switchboard keeps, and it
      # matters because a config that will not load refuses the launch.
      def verdict = @verdict ||= BoardBuild.shell_verdict(project:, paths: @paths, home: chat_env.env["HOME"])

      # What the drain is handed is the DIRECTORY, not the run's one asker:
      # "which asker holds the set this answer names" is a question only the
      # directory can answer, and asking the parent's asker instead is how a
      # child's question becomes unanswerable. The {HumanReplies} drain is built
      # HERE rather than inside Repl so the Env's replies reader and the Repl's
      # collaborator are one object.
      def build_repl(tty:, agent:, backend:, input:)
        @replies = HumanReplies.new(tty:, conductor: @conductor, ask_human: directory, questions:, goal: goal_driver,
                                    held_gates: EpicQueue.new(paths: @paths, root:).method(:held_gates))
        @command_surface = assemble_surface(agent:, library: backend.library, window: backend.context_window,
                                            endpoint: chat_endpoint(backend), middleware: backend.middleware,
                                            profile: backend.run_profile)
        # Bound rather than injected: the registry is built FROM this object, so
        # no constructor ordering exists in which HumanReplies could take one.
        # Both prompts then dispatch through the one bound registry, which is
        # what makes a command behave the same at `you> ` and at `human> `.
        @replies.bind_commands(@command_surface.commands)
        # Held, not merely returned: #exit_status asks the Repl what the
        # conversation reached, and the exe reads that after #run has returned.
        @repl = repl_over(agent:, tty:, backend:, input:)
      end

      def repl_over(agent:, tty:, backend:, input:)
        Repl.new(agent:, tty:, replies: @replies, chronicle: @chronicle, conductor: @conductor, approvals:,
                 supervisor:, middleware: @command_surface.middleware, attended: @human.answers_at_terminal?,
                 commands: @command_surface.commands, remote: remote_surface,
                 secret_surface: secret_surface(backend), goal_driver:, input:,
                 echo_input: human_input.pane?, notes:,
                 idle: idle_compaction(agent:, backend:), notices: attention.notices, heard:,
                 registration: @registration)
      end

      def remote_surface
        Approval::RemoteSurface.for(relay: Config.remote(paths: @paths)[:relay], paths: @paths, root:,
                                    queue: approvals, registration: @registration, replies: @replies,
                                    secrets: @switchboard.secrets, journal: durable_journal)
      end

      # The same route compaction's own diagnostics take, so a fault lands on the
      # operator's screen and never in the conversation.
      def idle_compaction(agent:, backend:)
        sink = Sink::IOAdapter.new(channel, tool_use_id: "lain:idle-compaction", stream: :stderr)
        Repl::IdleCompaction.for(backend.compaction_schedule, agent:, sink:)
      end

      # Its own method because it is a DIFFERENT unnamed object, which the
      # duplication says out loud: `approvals`, `goal_driver` and `supervisor`
      # are each read twice across this method and #build_repl, once for the
      # Surface and once for the Repl, because both are built from the same six
      # collaborators this class holds -- the repeated parameter list that named
      # {ToolsetBuild}, showing up again. The follow-ups in
      # planning/archive/chunk-review-missing-objects.md carry it. Hoisting the
      # duplicate reads into locals would hide the tell without naming the
      # object.
      def assemble_surface(agent:, library:, window:, endpoint:, middleware:, profile:)
        Command::Surface.new(agent:, replies: @replies, supervisor:, role_spawn:, approvals:, goal_driver:, library:,
                             window:, chronicle: @chronicle, status_feed: @status_feed, root: project.root,
                             cwd: project.cwd, middleware:, rail: @rail, herdr: @herdr, profile:,
                             paths: @paths, gh_account: gh_site.account,
                             epic: EpicDriver::Seams.new(mount: epic_mount, paths: @paths, journal: durable_journal,
                                                         toolset_build:, asker: @ask_human, conductor: @conductor,
                                                         endpoint:),
                             **@switchboard.surface_kwargs(conductor: @conductor))
      end

      # WHERE THIS CHAT'S MODELS RUN, which is all the epic driver needs of
      # them. What it derives from this is LOOPBACK-ONLY, because
      # {Provider::Admission::Endpoint.local?} is what reads it and that answers
      # for this machine rather than for one server: a chat aimed at another box
      # on the LAN carries the hosted width and thrashes exactly as the
      # predicate's own header says it will.
      #
      # THE PROVIDER IS WHO IS ASKED, never the Backend. {Backend}'s own default
      # base answers ollama's loopback for an anthropic run too -- honest only
      # under the `ollama_chat?` guard its one caller keeps -- so a wiring that
      # read it would have every hosted epic run carrying half as many issues
      # for a reason nothing in the output names. A provider answers for itself.
      #
      # The provider built here is a THROWAWAY, deliberately, for the reason
      # {Backend::WindowBook} gives at its own: the run's one provider is built
      # inside #backing and is not this object's to hold, and what is wanted
      # back is a String.
      def chat_endpoint(backend) = backend.provider.admission_endpoint

      # Memoized, so the surface, the Repl and the editor's `:LainGoalOff` reach
      # ONE instance. Its layer reads the board's switch late, since the board is
      # built with the agent and this can be asked for first.
      def goal_driver
        @goal_driver ||= GoalDriver.new(journal: goal_journal, quiescent: -> { quiescent? },
                                        layer: GoalDriver::Layer.new(-> { @switchboard.mode_switch }))
      end

      # A record a live view may fold, so the tee-following reader. Under
      # --no-journal it answers the null device {Chronicle::Null} opens once.
      def goal_journal = chronicle.record_journal

      # Both observable halves of "do not drive while the fleet is unquiet": a
      # parked approval, and a human question waiting for an answer. The inbox
      # half is safe to read because {HumanReplies} is built in #build_repl
      # before the driver, so the slot is set by the time a poll can run.
      def quiescent? = (approvals.nil? || approvals.each.all?(&:decided?)) && !@replies.pending?
    end
  end
end
