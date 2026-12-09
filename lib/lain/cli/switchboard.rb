# frozen_string_literal: true

require "active_support"
require "active_support/core_ext/module/delegation"
require "delegate"
require "pathname"

module Lain
  module CLI
    # The live switches a session's commands flip:
    #
    # * ONE {Approval::Parked::PolicySwitch} the Gate holds for the whole session --
    #   a mode flip re-binds the delegate inside it, Gate stays
    #   construction-fixed. An attended session's {Approval::Parked::Queue} is the
    #   parked list `/approve` drains, and the {Approval::Escalation} ladder
    #   OVER it is what `ask` approval resolves to, so the deterministic rungs
    #   answer first and the queue is where a call lands when they abstain. An
    #   unattended one wires NO queue ({#approvals} is nil then).
    # * ONE {Context::ModelSwitch} the main agent's Context reads at render
    #   time -- `/model` writes it, {#graft} installs it.
    # * ONE {Mode::Switch} holding the session's scope, approval and layers --
    #   `/mode` writes it, the prompt and the HUD read it.
    #
    # The toolset is not among them. A mode never changes what the model is
    # shown, so the run's one set is what {#toolset} answers for its whole life
    # and the tool block a prompt cache keys on never moves under a flip.
    #
    # Nothing here re-states what a mode MEANS. This class picks the starting
    # {Mode}; {Mode::Resolution} answers the gate policy that mode implies, for
    # the starting mode and for every flip after it.
    #
    # Every switch journals its flips to the SAME journal approval decisions
    # land in: on a study bench "who flipped what, when" is evidence.
    class Switchboard
      # All three slots live HERE rather than in {Wiring} for a mechanical
      # reason: each needs the run's `journal:`, and Wiring's only source for
      # one is `chronicle.record_journal`, which OPENS a file per call
      # (/dev/null under --no-journal). This class resolves that journal
      # exactly once and builds all of them over it.
      #
      # `ladder` and `sensitivity` sit beside the switches without being ones:
      # neither has a writer at all, so exposing them hands out the reading --
      # which rungs are in force in what order, which paths this session gates
      # -- and no authority. `ladder` is never nil and never a different KIND
      # of thing (a session with nobody to ask gets an {Approval::Escalation}
      # of one refusing {Unattended} rung), so no caller writes
      # `if board.ladder`. `sensitivity` is read off {#guard_inputs} by the
      # gate {ToolGuard} builds for the parent and for every child: ONE policy,
      # so the two cannot disagree.
      #
      # `ledger` is the opposite kind of slot: deliberately mutable run state,
      # where the reading IS the authority to release. It is exposed because
      # the masking arm and the approval arm must hold the SAME one, and two
      # half-wirings would give the run two ledgers and a release control that
      # silently releases nothing. Constructed for a queueless session too: the
      # approval level decides who is asked, not whether the run has somewhere to
      # record an answer.
      attr_reader :approvals, :ladder, :policy_switch, :model_switch, :mode_switch, :toolset, :judge, :sandbox_policy

      # Who a mode the session STARTED in is attributed to: the command line
      # that launched it, which no surface of the running session can be.
      LAUNCH_SURFACE = "launch"

      # Who a flip of the approval key is attributed to.
      KEY_SURFACE = "key"

      # Where the approval key moves each level. It never lands on `bypass`: a
      # key pressed by accident must not hand the run approval nobody judges.
      APPROVAL_CYCLE = { ask: :auto, auto: :ask, bypass: :ask }.freeze

      # The wiring entry: resolves the journal the chronicle carries, then
      # builds the switches over it.
      #
      # `toolset:` is the run's capability set, held for the whole session.
      #
      # `rules:` and `sensitivity:` are two vocabularies and never one. `rules:`
      # is APPROVAL -- remembered answers about call SHAPES, which grant. The
      # other is the PATH classifier, which restricts and grants nothing.
      # Neither may be passed where the other is expected.
      #
      # @param chronicle [#record_journal] the run's chronicle; its journal is
      #   what the switches record onto
      # @param options [Hash] the CLI's parsed surface flags
      # @param model [String] the model in force until the first /model
      # @param toolset [Lain::Toolset] the run's capability set
      # @param rules [Enumerable<Approval::Rule>] the deterministic rung's rules,
      #   which for a live session are the remembered answers of the project's
      #   trusted config
      # @param sensitivity [#gates?] which PATHS this session gates, built by
      #   {CLI::Wiring} over the resolved {Project} and that project's
      #   `sensitivity` table. Defaulted to the same Null `new` defaults to,
      #   so the direct-construction seams a spec drives are unchanged
      # @param approving [#call] composes the rules rung's chain, on `new`'s terms
      # @param classifiers [#call] the triage rung's `cwd -> #classify` factory,
      #   on `new`'s terms
      # @param verdict [#call] the triage rung's shell verdict, on `new`'s terms
      # @param spike [#acquire, #reminder, #release] where plan scope leases, on `new`'s terms
      # @param test_layout [Middleware::GuardTestLayout::Run] the session's
      #   one test layout run. REQUIRED here: a chat with no layout decision
      #   behind it is a mis-wire, not a default
      # @param middleware [Config::Middleware] what the chat's config.rb files
      #   registered, whose tool members run ahead of every guard
      # @param approval_timeout [Numeric] seconds an unanswered call waits before `silence` settles it
      # @param silence [Approval::Silence::Hold, Approval::Silence::Deny] what an unanswered call
      #   settles as; {Approval::Silence::DEFAULT} by default
      # @param judge [#call] what `auto` approval asks first, on `new`'s terms.
      #   REQUIRED here, as `test_layout:` is: defaulted, a real chat's `auto`
      #   would quietly hand every call to a human
      # @param display [#<<] told each call the judge approves; the run's display channel
      # @param arms [Arms] the bench arms; `judge_facts` decides whether the judge is told the facts,
      #   and `judge_denials` what a judge's deny does
      # @param request [#call] `context -> Approval::Judge::Request or nil`, what a judged call was made
      #   for; read only under `--judge-facts request`
      # @param secrets [Sensitivity::Secrets::Source] the launch's child environment and the history the project's
      #   sensitive paths hold, which the result masker and the live display read; the process default by default
      # @param denied_tools [Enumerable<String>] the tools the trusted config refuses with `deny_tool`; none by default
      # @param stops [Tripwire::Stops, Tripwire::Stops::None] who the tripwire stopped, which every tool
      #   stack refuses or holds; no one by default
      # @param masks [Approval::Judgement::Masking, Approval::Judgement::Unmasked] the workspace sandbox a call
      #   the judge approves runs under; the toolset's to say, since the arm alone does not build the sandbox
      # @param memo [Approval::JudgeMemo, Approval::JudgeMemo::Off] the judge's approvals this session, which every
      #   judged rung settles an exact repeat by; none by default
      # @param containment [Confine::Sandbox::Containment, Confine::Sandbox::Containment::Deferred]
      #   whether the toolset's bash can run a call that reads
      #   secrets contained, which the queue's rows say and a plain approval needs; unstated by default
      # @param fresh [Shell::Executable::Fresh, Shell::Executable::Fresh::Unmarked] the lineage the sandbox reads,
      #   whose unread command bars a build every tool stack would otherwise run without its grant; none by default
      # @param resolver [#for] the run's one resolver, which a call's disclosure asks whether `ls` is the system's;
      #   one that trusts no program by default
      # @param child_env [Exec::ChildEnv] what a bash child is handed, whose env the script route reads; the
      #   process default by default
      # @param park_ids [#call] what names each park the queue admits; random by default, since a resumed
      #   session shares its file with the last
      # @param sandbox_grants [Sandbox::Grants, Sandbox::Grants::None] what the project was granted to leave its
      #   sandbox for; none by default
      # @param sandbox_boundary [Boolean] whether bash runs in the sandbox, so its decision gates bash in every
      #   ladder; false by default
      # @param paths [Paths] the chat's, whose state home and runtime dir hold what output may name
      # @param human [Human] who answers this session, built once by the chat from
      #   its launch flags. Required: a default would hand a headless caller a
      #   queue nobody drains
      # @option options [String] :approval the session starts at this approval
      #   level, the only flag this entry reads off `options`
      # @return [Switchboard]
      def self.for(chronicle:, options:, model:, toolset:, test_layout:, judge:, human:, rules: [],
                   approving: REMEMBERED,
                   sensitivity: Sensitivity::Policy::Null.instance,
                   classifiers: Approval::Escalation::Triage::AnyPath.new,
                   verdict: Lain::Shell::Verdict.new, spike: Scoping::NOWHERE, middleware: Config::Middleware.empty,
                   approval_timeout: Approval::Parked::Queue::DEFAULT_TIMEOUT, display: Channel::Null.instance, arms: Arms::OFF,
                   request: Approval::Judge::Unrequested, secrets: Sensitivity::Secrets::Source::DEFAULT,
                   denied_tools: Set[].freeze, stops: Tripwire::Stops::None,
                   masks: Approval::Judgement::Unmasked, silence: Approval::Silence::DEFAULT,
                   memo: Approval::JudgeMemo.off, containment: Confine::Sandbox::Containment::NONE,
                   fresh: Shell::Executable::Fresh::Unmarked,
                   child_env: Exec::ChildEnv::DEFAULT, park_ids: Approval::Parked::Queue::RANDOM_PARKS,
                   resolver: Shell::Executable::Resolver::NULL,
                   sandbox_grants: Lain::Sandbox::Grants::NONE, sandbox_boundary: false, paths: Paths.new)
        new(journal: chronicle.record_journal, model:, toolset:, rules:, approving:, sensitivity:, classifiers:,
            verdict:, test_layout:, spike:, middleware:, approval_timeout:, silence:, judge:, display:, arms:,
            request:, secrets:, denied_tools:, stops:, masks:, memo:, containment:, fresh:, child_env:,
            park_ids:, resolver:, sandbox_grants:, sandbox_boundary:, paths:, human:,
            # A resumed session starts at the launch flag's approval, not its last recorded mode.
            attended: !human.ladder_refuses?, approval: options.fetch(:approval, :ask))
      end

      # The rules rung's chain when nothing composes one: the remembered
      # answers alone, whatever factory a worker is judged by.
      REMEMBERED = ->(rules, _classifiers) { rules }

      # The judge of a board nobody handed one. It settles nothing, so `auto`
      # hands every call down to whoever `ask` would have asked, and no model
      # approves anything on a board that was never given a model to ask.
      DEFERRING = ->(**) { :defer }

      # What the tool stack is built over, as ONE value, every member of
      # {ToolGuard::Inputs}: the ledger, the approval queue, the path policy,
      # the session's one test layout run, the gate's one policy switch and the
      # policy each worker is asked through, what a refused call is reported as,
      # the bar on automatic output, the scope, the configured middleware, the
      # secrets source, the denied tools, the tripwire's stops, the approval
      # mode and the answers dirs. The parent's stack and every child's read it, so they hold one of
      # each and say an absence once.
      attr_reader :guard_inputs

      # @return [Sensitivity::Display] the chat's live mask, over the child
      #   environment its result masker is built from
      def live_display = Sensitivity::Display.new(secrets: guard_inputs.secrets)

      delegate :ledger, :sensitivity, :test_layout, :secrets, :known_paths, to: :guard_inputs

      # @return [Sensitivity::LineMask] what the chat's tool-call lines are masked with, built once
      def line_mask = @line_mask ||= Sensitivity::LineMask.new(secrets:, known_paths:)

      # @param journal [#record] where flips and approval decisions land
      # @param model [String] the model in force until the first /model
      # @param toolset [Lain::Toolset] the run's capability set, which the
      #   rules rung reads a call's tier off. Required, with no empty-set
      #   default: a board built without one would show the model no tools at
      #   all, and a forgotten collaborator must be an ArgumentError here, not a
      #   mystery one turn on.
      # @param rules [Enumerable<Approval::Rule>] consulted by the ladder's
      #   deterministic `rules` rung, ahead of the queue and ahead of any human.
      #   EMPTY by default, which abstains on everything: filling it is
      #   {CLI::Wiring::BoardBuild}'s decision, from a config {Project::Trust}
      #   has let run.
      # @param approving [#call] `(rules, classifiers) -> rules`, the chain the
      #   rules rung consults over a factory: {REMEMBERED} by default, and
      #   {CLI::Wiring::BoardBuild.approving} in a real chat, which appends the
      #   rule that can approve a command. Handed over as a composition rather
      #   than a composed chain, because a leased worker's chain is composed
      #   again over the factory its own checkout answers.
      # @param sensitivity [#gates?] which PATHS this session gates, whatever
      #   the tool's own tier. {Sensitivity::Policy::Null} by default, so a
      #   session that resolved no project root behaves byte-for-byte as it did
      #   before this axis existed.
      # @param classifiers [#call] `cwd -> #classify`, the factory the ladder's
      #   triage rung anchors a bash argv on. THE THIRD VOCABULARY on this
      #   board, and its resemblance to `sensitivity:` is a trap: that one is
      #   the run's path BOUNDARY, asked `gates?` about a path a tool already
      #   resolved; this one is asked for a FRESH classifier per gated command,
      #   because a command names its own working directory.
      #   {Approval::Escalation::Triage::AnyPath} by default, which protects
      #   nothing. {CLI::Wiring::BoardBuild::Classifiers} is what a real chat
      #   passes, and board_build_spec asserts that IDENTITY rather than the
      #   behaviour: dropping the argument at the one call site restores this
      #   default and disarms the rung with a fully green suite, which is how
      #   the argv check came to be dead for two chunks.
      # @param verdict [#call] `String -> Shell::Verdict::Decision`, the
      #   session's ONE shell verdict, handed on to the ladder's triage rung.
      #   THE SAME INSTANCE {Lain::Tools::Bash} chooses its arm with: {Wiring}
      #   builds it from the project's `shell` table and gives it to the
      #   toolset and to this board, so the verdict a record names and the
      #   verdict a command ran under are one object rather than two agreeing
      #   parses. Its exclusion table is also the only thing on this ladder
      #   that can DENY on the model's own words.
      #
      #   Every approval level consults it: `ask`, `auto` and `bypass` share
      #   the deterministic rungs and differ only below them, so the exclusion
      #   table denies under `/mode bypass` exactly as it does under `ask`. An
      #   unattended session's `ask` is the one-rung {Unattended} ladder below,
      #   which refuses without asking this rung anything.
      #
      #   Defaults to a verdict restricting no program, so a board built
      #   without a project behaves as it did before the table existed.
      # @param attended [Boolean] whether anyone can decide this session's
      #   gated calls. {.for} answers it from {Human#ladder_refuses?}, and false
      #   answers "who decides a gated call" with "nobody can, so refuse" --
      #   see {#seed} for why refusing beats the two alternatives. Spelled
      #   positively, so no reader has to un-negate it twice.
      # @param test_layout [Middleware::GuardTestLayout::Run] as on {.for};
      #   a board of its own that declares no layout by default, so the
      #   direct-construction seams a spec drives enforce nothing
      # @param approval [Symbol, String] the approval level the session starts at
      # @param layers [Array<Symbol>] the mode layers the session starts with,
      #   in the starting scope and approval
      # @param spike [#acquire, #reminder, #release] where `/mode plan` leases
      #   the directory the session is confined to: a spike worktree, or a
      #   scratch directory outside git. {Scoping::NOWHERE} by default, which
      #   refuses, so a board built with no project behind it cannot enter plan
      #   scope
      # @param middleware [Config::Middleware] as on {.for}; none by default
      # @param approval_timeout [Numeric] as on {.for}
      # @param silence [Approval::Silence::Hold, Approval::Silence::Deny] as on {.for}
      # @param judge [#call] the `Approval::Judge` `auto` approval asks before
      #   anyone else. {DEFERRING} by default, so a board built with no model
      #   behind it parks under `auto` exactly as under `ask`
      # @param display [#<<] as on {.for}
      # @param arms [Arms] as on {.for}; every arm off by default
      # @param request [#call] as on {.for}; none by default
      # @param secrets [Sensitivity::Secrets::Source] as on {.for}; the process default by default
      # @param denied_tools [Enumerable<String>] as on {.for}; none by default
      # @param stops [Tripwire::Stops, Tripwire::Stops::None] as on {.for}; no one by default
      # @param masks [Approval::Judgement::Masking, Approval::Judgement::Unmasked] as on {.for}; none by default
      # @param memo [Approval::JudgeMemo, Approval::JudgeMemo::Off] as on {.for}; none by default
      # @param containment [Confine::Sandbox::Containment, Confine::Sandbox::Containment::Deferred]
      #   as on {.for}; unstated by default
      # @param fresh [Shell::Executable::Fresh, Shell::Executable::Fresh::Unmarked] as on {.for}; none by default
      # @param resolver [#for] as on {.for}
      # @param child_env [Exec::ChildEnv] as on {.for}; the process default by default
      # @param park_ids [#call] as on {.for}
      # @param sandbox_grants [Sandbox::Grants, Sandbox::Grants::None] as on {.for}; none by default
      # @param sandbox_boundary [Boolean] as on {.for}; false by default
      # @param paths [Paths] the chat's, as on {.for}
      # @param human [Human] who answers this session, as on {.for}; the sandbox policy reads whether a leave is
      #   judged, parked for the phone or refused
      def initialize(journal:, model:, toolset:, rules: [], approving: REMEMBERED,
                     sensitivity: Sensitivity::Policy::Null.instance,
                     classifiers: Approval::Escalation::Triage::AnyPath.new,
                     verdict: Lain::Shell::Verdict.new, test_layout: Middleware::GuardTestLayout::Run.undeclared,
                     attended: true, approval: :ask, layers: [], spike: Scoping::NOWHERE, middleware: Config::Middleware.empty,
                     approval_timeout: Approval::Parked::Queue::DEFAULT_TIMEOUT, judge: DEFERRING,
                     display: Channel::Null.instance, arms: Arms::OFF, request: Approval::Judge::Unrequested,
                     secrets: Sensitivity::Secrets::Source::DEFAULT, denied_tools: Set[].freeze,
                     stops: Tripwire::Stops::None, masks: Approval::Judgement::Unmasked,
                     silence: Approval::Silence::DEFAULT, memo: Approval::JudgeMemo.off,
                     containment: Confine::Sandbox::Containment::NONE, fresh: Shell::Executable::Fresh::Unmarked,
                     child_env: Exec::ChildEnv::DEFAULT, park_ids: Approval::Parked::Queue::RANDOM_PARKS,
                     resolver: Shell::Executable::Resolver::NULL,
                     sandbox_grants: Lain::Sandbox::Grants::NONE, sandbox_boundary: false, paths: Paths.new,
                     human: Human.new(kind: :terminal))
        @child_env = child_env
        @attended = attended
        @journal = journal
        @spike = spike
        hold_ladder_parts(rules:, approving:, classifiers:, verdict:, judge:, sensitivity:, arms:, request:, memo:,
                          masks:, display:, containment:, sandbox_grants:, sandbox_boundary:, human:, paths:)
        # A parked call has to be answered by somebody, and a queue with no
        # drain is a wait, not a decision.
        @approvals = queue_over(sensitivity, approval_timeout, silence, containment, park_ids) if @attended
        @toolset = toolset
        @model_switch = Context::ModelSwitch.new(model, journal:)
        seed(Mode.new(approval:, layers:))
        # After the seed, which is what makes the policy switch it carries.
        @guard_inputs = ToolGuard::Inputs.new(ledger: @ledger, approvals: @approvals, sensitivity:, test_layout:,
                                              policy: @policy_switch, policy_for: method(:policy_for), denial:,
                                              bar: Middleware::WithholdAutomaticOutput::Bar.new, scope: @scoping,
                                              middleware:, secrets:, denied_tools:, stops:, mode: @mode_switch, fresh:,
                                              resolver:, paths:, known_paths: @known_paths, readable: Sandbox::Readable.over(masks).including(*sensitivity.read_roots))
      end

      # The main agent's context grafted over the live model slot -- the ONLY
      # context that gets it; a subagent renders its role's own.
      def graft(context) = context.with_model(@model_switch)

      # The session a flip into plan scope confines, and a flip out of it
      # releases. Bound rather than built here, for {#bind_snapshots}' reason.
      #
      # @param session [Session]
      # @return [self]
      def bind_session(session)
        @scoping.bind_session(session)
        self
      end

      # The {Agent::SnapshotSlot} the Agent's deliveries write through, or
      # {Agent::SnapshotSlot::Unbound} until the agent build binds one.
      attr_reader :snapshots

      # The snapshot scope every mode writes under, which is what the agent
      # build fills the slot with. The slot falls back to the write-set scope on
      # its own when the shadow store fails, so no mode has to choose it.
      SNAPSHOT_SCOPE = :shadow_git

      def snapshot_scope = SNAPSHOT_SCOPE

      # The slot the Agent's deliveries read, handed to `/undo` through
      # {#surface_kwargs}. Bound rather than built here: it needs the project
      # root, which the board's own build never sees.
      #
      # @param slot [Agent::SnapshotSlot]
      # @return [self]
      def bind_snapshots(slot)
        @snapshots = slot
        @scoping.bind_snapshots(slot)
        self
      end

      # The run's quit closer: a plan-scope spike nothing would come back for
      # is given back, so no branch or locked worktree outlives the session.
      #
      # @return [String] the quit line: what became of the spike's branch and
      #   worktree, or of the scratch directory; "" outside plan, or when
      #   nothing is left to say
      def give_back = @mode_switch.give_back

      # This board's contribution to the {Command::Surface}: the two switches a
      # command WRITES, plus /approve's inline drain prompt over the SAME
      # conductor-routed reader the Repl's watch surface uses (see
      # Repl::ApprovalSurfaces#approval_surface's WHY).
      #
      # {#policy_switch} is deliberately NOT among them. It is DERIVED --
      # {#apply} writes it as the consequence of the mode flip `mode_switch`
      # carries -- so handing it to the command surface would put two writers
      # on one slot, which is what `/mode` exists to avoid.
      #
      # `ledger` rides along because `/survey` projects a corpus through the
      # region model, and a command holding a ledger of its own would show
      # `<redacted:N>` for regions this run has already released. `snapshots`
      # does because `/undo` must read the log the Agent's deliveries feed.
      #
      # `sensitivity` is the same argument about the OTHER half of that command:
      # it walks a tree, and docs/devs/architecture.md's "The secret boundary" says why
      # "the same rules" is not the claim -- the claim is the same OBJECT. It is
      # SNAPSHOTTED here, on the terms {ToolGuard.path_filter} states for its
      # own snapshot, including what has to change should the slot ever become
      # re-bindable.
      def surface_kwargs(conductor:)
        { model_switch:, mode_switch:, ledger:, sensitivity:, snapshots:, secrets: guard_inputs.secrets,
          approval_prompt: prompt(conductor:) }
      end

      # The gate policy a worker's calls are asked through. A worker no lease
      # cut a checkout for is judged where the parent is, by the policy switch
      # itself. A leased one is judged by ladders built over the factory its
      # checkout answers -- the triage rung and the rules chain over the SAME
      # one, so the two cannot place a word in different trees -- and at
      # whatever approval level the session is at when it asks. The queue, the
      # journal and the remembered answers are the board's.
      #
      # @param worker_env [WorkerEnv] the environment the worker runs in
      # @return [#rule]
      def policy_for(worker_env)
        classifiers = @classifiers.for(worker_env)
        return @policy_switch if classifiers.equal?(@classifiers)

        Leased.new(ladders: { checkout: ladders(classifiers, worker_env),
                              plan: plan_ladders(classifiers, worker_env.checkout, written_hold(worker_env)) },
                   mode_switch: @mode_switch)
      end

      # The gate policy a leased worker is asked through: the ladder for the
      # scope and approval level the session is at NOW, out of the ladders
      # built over that worker's factory. It resolves the mode per call rather
      # than holding a ladder, so a flip reaches a child that was built before it.
      Leased = Data.define(:ladders, :mode_switch) do
        def call(effect, context) = rule(effect, context).allow?

        def rule(effect, context) = current.rule(effect, context)

        # @param cell [Sensitivity::Bounds::Cell] one agent's bounds, which its spawner grows as it leases
        # @return [Approval::Held] these ladders as that agent asks through them
        def holding(cell) = Approval::Held.new(self, cell)

        # @return [Approval::Escalation] the ladder in force, on
        #   {Approval::Parked::PolicySwitch#current}'s terms
        def current
          mode = mode_switch.current
          Mode::Resolution.for(mode:, ladders: ladders.fetch(mode.scope.name)).gate_policy
        end
      end

      # Asks the judge about a turn's gated calls together, but only while the approval level is `auto`.
      #
      # @return [Approval::JudgePrefetch]
      def judge_prefetch
        @judge_prefetch ||= Approval::JudgePrefetch.new(inquire: method(:judge_inquiry), journal: @journal,
                                                        auto: -> { @mode_switch.current.approval.name == :auto })
      end

      # The approval key's flip, journaled and applied as a `/mode` flip is,
      # with the scope and the layers left where they are.
      #
      # @param surface [String] who pressed it, for the journal
      # @return [Mode] the mode in force after it
      def cycle_approval(surface:)
        @mode_switch.flip(surface:) { |current| current.with(approval: APPROVAL_CYCLE.fetch(current.approval.name)) }
      end

      # Writes the mode the session launched in, once the session header is
      # down. A second call writes nothing.
      #
      # @return [self]
      def journal_launch
        @launch.call
        @launch = -> {}
        self
      end

      private

      # What a refused call is REPORTED as, which is a different question from
      # who refused it and is why it is not the policy's to answer. It rides
      # {#guard_inputs}, so the parent's gate and every child's report a
      # refusal in the same words. A String and nothing else, on {#ladder}'s
      # terms.
      #
      # It covers every refusal but a FINAL one. A triage or rules deny was
      # decided by the session's own rules before anyone could be asked, and
      # {Middleware::Gate::FINAL} reports it with its reason whatever this
      # sentence says.
      #
      # An attended session keeps the default: a human was asked and said no,
      # so trying again later, or differently, is a real move. An UNATTENDED
      # one must not borrow that sentence. `approval denied for tool "bash"` is
      # byte-identical to the human's no, and a model that reads it as one will
      # retry a call nobody can approve, for the whole run. So the unattended
      # denial says what is true -- nobody was asked, nobody can be, this will
      # not change -- and then what to do instead, on
      # {Tools::AskHuman::Unattended}'s rule: a refusal that only says "no"
      # invites the same call again.
      def denial
        return Middleware::Gate::DENIAL if @attended

        "no approval is possible for tool %<name>s: this session was started with --non-interactive, " \
          "so no human is attached and nothing can approve a gated call. This is not somebody answering " \
          "no -- retrying will fail the same way every time. Do what you can without this tool, or stop " \
          "and say what it was for."
      end

      # What every ladder is built from, held before the seed builds them. The
      # judge and the policy among them are why: every judged rung, the leased
      # workers' included, is built over these two, so `auto` judges alike
      # wherever a call is asked, and a judge's deny is handled alike in each.
      def hold_ladder_parts(rules:, approving:, classifiers:, verdict:, judge:, sensitivity:, arms:, request:, memo:,
                            masks:, display:, containment:, sandbox_grants:, sandbox_boundary:, human:, paths:)
        hold_sandbox_policy(sandbox_grants, sandbox_boundary, sensitivity, human)
        hold_judge_parts(judge, arms, request, memo, Sensitivity::KnownPaths.of(paths, root: sensitivity.root))
        @masks = masks
        @display = display
        @containment = containment
        @rules = rules.to_a.freeze
        @approving = approving
        @classifiers = classifiers
        @verdict = verdict
        @sensitivity = sensitivity
        # The run's one, held before the seed, since a ladder replays a human's file releases from it.
        @ledger = Sensitivity::Ledger.new
      end

      # The known paths are the read guard's too, so the judge masks a call over the same directories and root.
      def hold_judge_parts(judge, arms, request, memo, known_paths)
        @judge = judge
        @memo = memo
        @judge_facts = arms.judge_facts?
        @denials = Approval::DenialBreaker.for(arms.judge_denials)
        @request = arms.judge_requests? ? request : Approval::Judge::Unrequested
        @known_paths = known_paths
      end

      # One rung for the run, so every ladder, a leased worker's included, reads the one grant store.
      def hold_sandbox_policy(grants, boundary, sensitivity, human)
        @sandbox_boundary = boundary
        @sandbox_policy = Lain::Sandbox::Policy.new(grants:, sensitivity:,
                                                    asking: method(:leave_asking), human:, journal: @journal)
      end

      # The starting mode's resolution seeds the policy slot DIRECTLY rather
      # than through {#apply}, because construction journals no policy: every
      # session starts at the same approval level.
      #
      # CONSTRUCTION ORDER: every ladder is built FIRST, ONCE, before the
      # first {#resolve} -- they are what the approval levels resolve TO, and a
      # flip that selects the ladder already in force is then the identical
      # object, which is how the policy switch sees that nothing moved.
      def seed(initial)
        @snapshots = ::Lain::Agent::SnapshotSlot::Unbound
        @ladders = ladders(@classifiers)
        @ladder = @ladders.fetch(:ask)
        @scoping = Scoping.new(spike: @spike, ladders: @ladders, plan_ladders: method(:spike_ladders))
        @policy_switch = Approval::Parked::PolicySwitch.new(resolve(initial, @ladders).gate_policy, journal: @journal)
        @mode_switch = BoundSwitch.new(launched(initial), scoping: @scoping, resolve: method(:resolve),
                                                          apply: method(:apply))
      end

      # Every approval level's ladder over one classifier factory, the triage
      # rung and the rules chain each built over it.
      def ladders(classifiers, worker_env = nil)
        triage = Approval::Escalation::Triage.new(sensitivity: classifiers, verdict: @verdict, policy: @sensitivity)
        rules = @approving.call(@rules, classifiers)
        { ask: build_ladder(triage:, rules:),
          auto: judged_ladder(triage:, rules:, classifiers:, written: written_hold(worker_env)),
          bypass: bypass_ladder(triage:, rules:, worker_env:) }.freeze
      end

      # The written hold is moot here: plan's bottom sends every bash call to a human before the judged rung,
      # and a file tool runs no code.
      def spike_ladders(env) = plan_ladders(@classifiers.for(env), env.checkout, written_hold(env))

      # Every approval level's ladder under plan scope, over the factory of the
      # directory the session is confined to. Triage is the same, and the rules
      # rung is the same but for one thing: a remembered answer is about a
      # command's shape in the checkout and knows nothing of the spike, so it
      # may still refuse a command but never approve one, and the confinement
      # rule is the only approver a command has ({DeniesOnly}). What differs
      # below them is the bottom, where a command nothing confined goes to a
      # human at any level ({Unconfinable}).
      def plan_ladders(classifiers, root, written = written_hold)
        triage = Approval::Escalation::Triage.new(sensitivity: classifiers, verdict: @verdict, policy: @sensitivity)
        rules = @approving.call(@rules.map { |rule| DeniesOnly.new(rule) }, classifiers)
        asking = attended_asking || Unattended.new
        { ask: confined_ladder("plan ask", triage:, rules:, asking:, otherwise: asking, root:),
          auto: confined_ladder("plan auto", triage:, rules:, asking:, otherwise: judged(classifiers, written), root:),
          bypass: confined_ladder("plan bypass", triage:, rules:, asking:, root:,
                                                 otherwise: RunLaterHold.new(
                                                   asking:, sensitivity: @sensitivity,
                                                   otherwise: Approval::Escalation::Bypass.new
                                                 )) }.freeze
      end

      def confined_ladder(label, triage:, rules:, asking:, otherwise:, root:)
        bottom = Unconfinable.new(asking:, otherwise:, root:)
        Approval::Escalation.new([*deciding(triage, rules), bottom],
                                 journal: @journal, label:, containment: @containment, asking: uncontained_asking,
                                 tools: @toolset)
      end

      # The deterministic rungs. Under the sandbox a remembered allow must not answer before its decision does, so
      # the rules are consulted twice: ahead of it only to refuse.
      def deciding(triage, rules) = [triage, *boundary_rungs, rules_rung(rules)]

      def boundary_rungs
        @sandbox_boundary ? [rules_rung(@rules.map { DeniesOnly.new(_1) }), @sandbox_policy] : []
      end

      def rules_rung(rules) = Approval::Escalation::Rules.new(rules:, tools: @toolset, faults:)

      # A leave only a human may answer, asked of the queue once there is one: the rung is built before it.
      def leave_asking(effect, context)
        (attended_asking || Lain::Sandbox::Policy::Unasked).call(effect, context)
      end

      def faults = Approval::Escalation::Faults.new(@journal)

      # Over the path policy's own file facts, so a remembered denial lands where the gate's paths do.
      def queue_over(sensitivity, timeout, silence, containment, park_ids)
        Approval::Parked::Queue.new(journal: @journal, timeout:, home: sensitivity.home,
                                    file_facts: sensitivity.file_facts, silence:, containment:, verdict: @verdict,
                                    mask: method(:face_mask), park_ids:)
      end

      # Display has no text-level mask, so this goes straight to the TextMask it wraps, over the same secrets.
      def face_mask(text, context)
        Sensitivity::TextMask.text(text, secrets: guard_inputs.secrets.for(context))
      end

      # Every launch journals the mode it started in: the session header
      # carries no flags, and the status line and a bench reader fold the mode
      # off the journal alone, so an unrecorded start would read as silence on
      # the HUD (auto's lighter, not ask's) and as UNRECORDED to a comparison.
      # Deferred to {#journal_launch}, because the board is built before the
      # session header and the header must stay a session file's first record.
      def launched(initial)
        Mode::Switch.new(initial, journal: @journal).tap do |switch|
          @launch = -> { switch.journal_start(surface: LAUNCH_SURFACE) }
        end
      end

      # What `ask` approval resolves to is the LADDER, not the bare queue.
      # The queue is still the parked list `/approve` drains and still the
      # bottom rung; the deterministic rungs simply get asked first, so a call
      # the session has already decided about never reaches a human.
      #
      # It is TOTAL -- both arms answer an {Approval::Escalation}, never nil. A
      # session with nobody to ask gets a ladder of ONE {Unattended} rung, and the two
      # rejected alternatives are why it refuses. Approving would be `bypass`
      # approval under another name, granted to a run the operator never said
      # that about. Parking is worse than it looks -- the call waits on a queue
      # no surface drains until the fail-closed timeout denies it anyway, so
      # the outcome is identical and the run spends the wait first.
      #
      # A rung rather than the flat {Middleware::Gate::DenyAll} that stood
      # here before, for two reasons. {Mode::Resolution} refuses a nil `queue:`
      # outright, and a `|| DenyAll` here made that guard unreachable on the
      # only production path -- worse than never having written it, because a
      # reader finds a guard that looks like it covers the case. And DenyAll
      # holds no journal, so an unattended run's refusals were written down
      # nowhere at all; a ladder journals every rung it consults, which is what
      # makes an unattended arm's denials comparable with an attended arm's.
      #
      # It is still NOT a quiet change of mode: the mode stays what it says,
      # the capability set is untouched, and only the gate's answer changes.
      #
      # The unattended arm builds no triage rung at all, which is why the
      # session's verdict and its exclusion table reach nothing here: refusing
      # everything is already stricter than any table could be.
      def build_ladder(triage:, rules:)
        unless @approvals
          return Approval::Escalation.new([Unattended.new], journal: @journal, label: "ask",
                                                            containment: @containment, tools: @toolset)
        end

        asking = releasing(surfaces)
        Approval::Escalation.new([*deciding(triage, rules), asking], journal: @journal, label: "ask",
                                                                     containment: @containment, asking:,
                                                                     tools: @toolset)
      end

      # `auto` approval's ladder: the deterministic rungs, then the judge. An
      # unattended session keeps both rungs here, unlike its `ask`, because a
      # judge can still approve what they leave open; only what the judge does
      # not settle is refused.
      def judged_ladder(triage:, rules:, classifiers:, written:)
        Approval::Escalation.new(
          [*deciding(triage, rules), unreplayed(judged(classifiers, written))],
          journal: @journal, label: "auto", containment: @containment, asking: uncontained_asking, tools: @toolset
        )
      end

      def unreplayed(rung)
        @sandbox_boundary ? Lain::Sandbox::Policy::Unreplayed.new(rung, policy: @sandbox_policy) : rung
      end

      def judged(classifiers, written)
        asking = attended_asking || Approval::Judged::Unattended.new
        built = Approval::Judged.new(judge: @judge, policy: @sensitivity, asking:, journal: @journal,
                                     display: @display, facts: facts_over(classifiers, faults:), request: @request,
                                     denials: @denials, masks: @masks, memo: @memo, allows: remembered_allows,
                                     prefetch: judge_prefetch, script: script_over(classifiers, faults:),
                                     preview: Approval::Judged::Builders.new(facts: facts_over(classifiers),
                                                                             script: script_over(classifiers)),
                                     written:, known: @known_paths)
        @previewing ||= built
        @approvals ? built : ReadingThrough.new(built, home: @sensitivity.home)
      end

      # With nobody attached, the judge must not vouch for code the run wrote, so such a call is refused as a
      # leased run with no chat refuses it; with a human, the judge may still weigh it and park what it doubts.
      def written_hold(worker_env = nil)
        @approvals ? Approval::Judgement::Vouched : Approval::Judgement::Unvouched.new(written_runs(worker_env))
      end

      # Asked only where nobody is attached. A leased worker's or a spike's checkout is cut after the chat starts,
      # so what was written there is read by the lease's own clock, begun as its ladders are built, never by the
      # chat's.
      def written_runs(worker_env) = worker_env ? runs_in_lease(worker_env) : method(:runs_in_chat)

      # Built on first use rather than with the ladders, which come before the inputs that hold the chat's lineage.
      def runs_in_chat(effect, context)
        @runs_in_chat ||= ToolGuard::WrittenRuns.new(fresh: guard_inputs.fresh, resolver: guard_inputs.resolver,
                                                     home: @sensitivity.home)
        @runs_in_chat.call(effect, context)
      end

      def runs_in_lease(worker_env)
        fresh = written_in_lease(worker_env)
        ToolGuard::WrittenRuns.new(fresh:, resolver: Shell::Executable::Resolver.new(root: worker_env.checkout, fresh:),
                                   home: @sensitivity.home)
      end

      def written_in_lease(worker_env)
        own = ToolGuard::LEASES.for(worker_env)
        root = @sensitivity.root
        root ? WrittenInLease.new(own:, parent: guard_inputs.fresh, checkout: worker_env.checkout, root:) : own
      end

      # Only the session's own rung is asked ahead of a turn: it is built first, and a leased worker's resolves
      # its programs through another PATH, so what it would ask is not what this one would.
      # The context it is asked in is the one the stack builds for the gate, disclosure included, so the
      # request it describes is the one the call's turn makes.
      def judge_inquiry(effect, context)
        return nil if effect.name == "bash" && @sandbox_boundary &&
                      !@sandbox_policy.judged_leave?(effect, Lain::CallContext.current, context)

        context = @sandbox_policy.below(effect, context) if @sandbox_boundary
        carried = effect.name == "bash" ? preview_parse.carry(effect, context).last : context
        @previewing.inquiry(effect, carried)
      end

      def preview_parse
        @preview_parse ||= Middleware::ParsedCommand.new(home: @sensitivity.home,
                                                         scan: Approval::Disclosure::Scanner.over(@sensitivity),
                                                         resolver: @guard_inputs.resolver)
      end

      # With no queue no human answered, so nothing stands to be replayed.
      def remembered_allows
        @approvals ? Approval::RememberedAllow.new(queue: @approvals, ledger: @ledger) : Approval::RememberedAllow::None
      end

      # Over the ladder's own factory, so a leased worker's stages resolve
      # through its PATH and checkout as its rules rung's do.
      # `told` is where a stage that cannot be resolved is reported; a preview of the call's facts leaves it out.
      def facts_over(classifiers, **told)
        return Approval::Judge::Facts::Off unless @judge_facts

        Approval::Judge::Facts::Resolving.new(verdict: @verdict, stages: classifiers, **told)
      end

      # Built whatever the facts arm says, because the judge reads a short quoted script's body
      # itself; the judged rung weighs one only where the workspace masks hold what it runs.
      def script_over(classifiers, **told)
        Approval::Judge::Facts::Scripted.new(stages: classifiers, received: @child_env.method(:received), **told)
      end

      # `bypass` approval's ladder, built for attended and unattended sessions
      # alike: the triage and rules rungs still decide first, and nobody is
      # asked but about a call that reads secrets the box cannot contain or a
      # file tool's write to a file that runs later. With nobody attached, a
      # call that runs code the run wrote, or whose code lain cannot read, is
      # refused, as under `auto`.
      def bypass_ladder(triage:, rules:, worker_env:)
        bottom = RunLaterHold.new(asking: attended_asking || Unattended.new, sensitivity: @sensitivity,
                                  otherwise: bypass_bottom(worker_env))
        Approval::Escalation.new([*deciding(triage, rules), bottom],
                                 journal: @journal, label: "bypass", containment: @containment,
                                 asking: uncontained_asking, tools: @toolset)
      end

      def bypass_bottom(worker_env)
        bypass = Approval::Escalation::Bypass.new
        return bypass if @approvals

        WrittenHold.new(runs: written_runs(worker_env), home: @sensitivity.home, otherwise: bypass)
      end

      def attended_asking
        @approvals && (@attended_asking ||= releasing(surfaces))
      end

      def releasing(asking) = Approval::Escalation::Releasing.new(asking, ledger: @ledger)

      def surfaces
        return Approval::Escalation::Surfaces.new(@approvals) unless @sandbox_boundary

        Lain::Sandbox::Policy::Answers.new(@approvals, policy: @sandbox_policy)
      end

      def uncontained_asking = attended_asking || Approval::Escalation::Uncontained.new(@containment)

      # A mode as this session's live collaborators, out of the ladders the
      # scope it is entering stands on. Pure, and it raises before anything moves.
      def resolve(mode, ladders) = Mode::Resolution.for(mode:, ladders:)

      # What a flip DOES. The gate policy goes through the ONE PolicySwitch
      # every surface writes, so a transcript reads as a single policy history
      # and the last flip wins whichever surface made it.
      def apply(resolution, surface:)
        @policy_switch.switch(resolution.gate_policy, surface:)
      end

      def prompt(conductor:)
        Frontend::ApprovalPolicy.new(reader: ->(question) { conductor.read_reply(question) })
      end

      # The {Mode::Switch} the command surface writes, decorated so a flip does
      # something. The doing is one ordering, and the order is the contract:
      #
      #   move     -- a flip into plan scope leases its directory; nothing else
      #               touches the disk
      #   resolve  -- pure, and raises here if the mode cannot be bound at all
      #   switch   -- the flip is journaled and the slot moves
      #   commit   -- the session, its snapshots and its scope follow
      #   apply    -- the gate policy follows it
      #
      # Resolving before the record keeps a refused flip out of the journal
      # entirely: the Journal never records a mode the session then failed to
      # enter, and a lease taken for a flip that never landed is released. The
      # converse -- that the harness is never in a mode the Journal missed --
      # holds because the record commits: a live view failing after the record
      # landed is raised only once the gate has followed.
      #
      # A decorator rather than a hook on {Mode::Switch} because the switch is
      # a delegating VALUE -- nothing about "what a session re-binds when its
      # mode changes" is its question.
      class BoundSwitch
        delegate :current, :scope, :approval, :layers, :describe, to: :@switch

        def initialize(switch, scoping:, resolve:, apply:)
          @switch = switch
          @scoping = scoping
          @resolve = resolve
          @apply = apply
          @lock = Thread::Mutex.new
        end

        def switch(mode, surface:) = @lock.synchronize { switched(mode, surface:) }

        # The mode the block makes of the one in force, read and flipped under
        # one lock: the approval key flips from the input socket's thread while
        # `/mode` flips from the chat's fiber, and two unserialized flips both
        # read the same mode and break the journal's chain of records.
        #
        # A live view failing after a record landed does not stop the apply:
        # the mode record committed the flip, so the gate follows it before the
        # failure is raised.
        def flip(surface:)
          @lock.synchronize { switched(yield(@switch.current), surface:) }
        end

        # What the last flip's scope move said: the words giving a spike back
        # left, and nothing for every other flip.
        def said = @said || ""

        # Under the flip lock, so the give-back never lands inside a flip
        # half done.
        def give_back = @lock.synchronize { @scoping.give_back }

        private

        def switched(mode, surface:)
          move = @scoping.move(mode.scope)
          resolution, recorded = recorded(move, mode, surface)
          failures = [recorded, JournalTee.landed { @apply.call(resolution, surface:) }].compact
          raise failures.first unless failures.empty?

          @switch.current
        end

        # `ensure`, so a cancelled flip gives its lease back too.
        def recorded(move, mode, surface)
          resolution = @resolve.call(mode, move.ladders)
          landed = JournalTee.landed { @switch.switch(mode, surface:) }
          @said = move.commit
          [resolution, landed]
        ensure
          move.abandon
        end
      end

      # Where the session's scope stands, and the one place it moves. A flip
      # into plan leases a directory from the spike, and only once the flip is
      # recorded does the session run there: its worker env and reminders
      # ({Session#rescope}) and its snapshots root at the lease. A flip out
      # gives the lease back, and the gc's retention rules decide what stays.
      class Scoping
        # The session of a board no agent build has bound one to, which is
        # refused before a lease is taken for it.
        module Unbound; end

        # The spike of a board built with no project behind it.
        NOWHERE = Class.new do
          def acquire = raise(Error, "plan scope needs a project to cut a spike from, and this board has none")
        end.new.freeze

        UNBOUND = "no session is bound to this board to confine"

        # The spike of a board whose scope was given back at quit.
        GIVEN_BACK = Class.new do
          def acquire = raise(Error, "this session has quit and given its plan scope back")
        end.new.freeze

        # The checkout scope, and the ladders the board was built with.
        Home = Data.define(:ladders) do
          def plan? = false

          def scope = ::Lain::Session::Unconfined
        end

        # A leased plan scope and the ladders it is judged by.
        Held = Data.define(:lease, :confined, :ladders) do
          def plan? = true

          def scope = confined
        end

        # One flip's movement of the scope, undone unless it was committed.
        # Committing answers what the move has to say.
        class Move
          attr_reader :ladders

          def initialize(ladders:, commit: -> { "" }, abandon: -> {})
            @ladders = ladders
            @commit = commit
            @abandon = abandon
            @committed = false
          end

          def commit
            @committed = true
            @commit.call
          end

          def abandon
            @abandon.call unless @committed
          end
        end

        # @param spike [#acquire, #reminder] as on {Switchboard#initialize}
        # @param ladders [Hash{Symbol => #rule}] the checkout's, by approval level
        # @param plan_ladders [#call] `worker_env -> ladders`, under plan scope
        def initialize(spike:, ladders:, plan_ladders:)
          @spike = spike
          @plan_ladders = plan_ladders
          @home = Home.new(ladders:)
          @state = @home
          @session = Unbound
          @snapshots = ::Lain::Agent::SnapshotSlot::Unbound
        end

        def bind_session(session)
          @session = session
        end

        # @return [Session::Unconfined, Session::Confined] the scope in force
        def current = @state.scope

        # The root the snapshots return to when the scope is lifted.
        def bind_snapshots(slot)
          @snapshots = slot
          @home_root = slot.root
        end

        # @param scope [Mode::Scope] the scope the flip moves to
        # @return [Move]
        # @raise [Mode::Scope::Unavailable] entering plan when no spike can be
        #   set up, or no session is bound to confine
        def move(scope)
          planned = scope.name == :plan
          return Move.new(ladders: @state.ladders) if planned == @state.plan?

          planned ? entering : Move.new(ladders: @home.ladders, commit: -> { leave })
        end

        # Gives a held spike back with its uncommitted work, and closes the
        # scoping: the mode still reads plan after the quit, so a later flip
        # into plan is refused rather than cutting a spike nothing gives back.
        #
        # @return [String] what became of the held spike; "" when none is held
        def give_back
          @state.plan? ? leave(discard: true) : ""
        ensure
          @spike = GIVEN_BACK
        end

        private

        # Any failure from the lease on is the scope being unavailable, and a
        # lease already taken is given back before it says so.
        def entering
          raise ::Lain::Mode::Scope::Unavailable, unavailable(UNBOUND) if @session.equal?(Unbound)

          lease = @spike.acquire
          held = held(lease)
          Move.new(ladders: held.ladders, commit: -> { enter(held) }, abandon: -> { @spike.release(lease) })
        rescue StandardError => e
          @spike.release(lease) if lease
          raise if e.is_a?(::Lain::Mode::Scope::Unavailable)

          raise ::Lain::Mode::Scope::Unavailable, unavailable(e.message)
        end

        def held(lease)
          env = lease.worker_env
          confined = ::Lain::Session::Confined.new(worker_env: env, reminder: @spike.reminder(lease))
          Held.new(lease:, confined:, ladders: @plan_ladders.call(env))
        end

        def unavailable(why) = "plan scope could not be entered: #{why}"

        def enter(held)
          @state = held
          @session.rescope(held.confined)
          @snapshots.rebind(root: held.confined.root)
          ""
        end

        def leave(discard: false)
          held = @state
          @state = @home
          @session.rescope(::Lain::Session::Unconfined)
          @snapshots.rebind(root: @home_root)
          @spike.release(held.lease, discard:)
        end
      end

      # A remembered answer under plan scope: it may still refuse a command, but
      # its allow is withheld, since it names a command's shape in the checkout
      # and says nothing of whether the command stays in the spike. Every other
      # tool's answer stands.
      class DeniesOnly < Approval::Rule
        def initialize(rule)
          @rule = rule
          super()
          freeze
        end

        def name = @rule.name

        def decide(call)
          decision = @rule.decide(call)
          return decision unless decision&.allow? && Unconfinable::COMMANDS.include?(call.tool_name)

          nil
        end
      end

      # The bottom rung under plan scope. A command no rung above approved --
      # none proved its words confined to the scope's directory -- goes to a
      # human whatever the approval level, and nothing automatic may decide it:
      # the directory confines only what is written into it by name, and this
      # command's words may name anything. Every other call reaches the level's
      # own bottom.
      #
      # The wording rides the ruling, so the record says why a command under
      # `bypass` waited for a person.
      class Unconfinable
        NAME = "plan_scope"

        COMMANDS = Approval::Escalation::Triage::COMMAND_TOOLS

        UNCONFINED = "plan scope cannot confine this command to %<root>s, so a human decides it whatever the " \
                     "approval level"

        # A context barring automatic approval, so the park is a person's alone.
        class HumansOnly < SimpleDelegator
          def automatic_approval_barred? = true
        end

        def initialize(asking:, otherwise:, root:)
          @asking = asking
          @otherwise = otherwise
          @root = root
          @because = format(UNCONFINED, root:)
          freeze
        end

        def name = NAME

        # @param cell [Sensitivity::Bounds::Cell] one agent's bounds, which its spawner grows as it leases
        # @return [Unconfinable] this rung over the level's bottom as that agent judges it
        def holding(cell)
          return self unless @otherwise.respond_to?(:holding)

          self.class.new(asking: @asking, otherwise: @otherwise.holding(cell), root: @root)
        end

        def call(effect, context)
          return @otherwise.call(effect, context) unless COMMANDS.include?(effect.name)

          ruling = @asking.call(effect, HumansOnly.new(context))
          ruling.with(reason: "#{@because} -- #{ruling.reason}")
        end
      end

      # The bottom of `bypass`: a file tool's write to a file that runs later as the human goes to a human, as it
      # does under `ask` and `auto`, so the file tools are no easier a route than a shell the sandbox refuses.
      # Named as the rung it wraps, so a ladder's rung names read the same.
      class RunLaterHold
        ASKED = "approval is bypass, and a write to a file that runs later is asked of a human"

        # @param asking [#call] the human's queue, or the refusing rung of a session with nobody to ask
        # @param sensitivity [#runs_later?] the session's path policy
        # @param otherwise [#call, #name] the bottom every other call reaches
        def initialize(asking:, sensitivity:, otherwise:)
          @asking = asking
          @sensitivity = sensitivity
          @otherwise = otherwise
          freeze
        end

        def name = @otherwise.name

        def call(effect, context)
          return @otherwise.call(effect, context) unless holds?(effect, context)

          ruling = @asking.call(effect, Approval::Escalation::Noted.new(Unconfinable::HumansOnly.new(context), ASKED))
          ruling.with(reason: "#{ASKED} -- #{ruling.reason}")
        end

        private

        def holds?(effect, context)
          @sensitivity.runs_later?(effect, cwd: ::Lain::Session.cwd_of(context),
                                           within: ::Lain::Sensitivity::Policy.base_of(context))
        end
      end

      # A lease is cut from what its parent committed, so a file the parent's run wrote arrives before the lease's
      # own clock starts and would read as one the lease came with. A path in the lease counts as written when the
      # lease wrote it, or when the parent's lineage wrote the file at the same name in the parent's repository.
      # A lease is a worktree of the whole repository while a `.lain/` marker can root the project below its top,
      # so a name is matched from the nearest `.git` at or above the root, found without asking git, whose offset
      # to the root the lease holds too; a `.git` farther up, such as a dotfiles repository in the home, is not it.
      class WrittenInLease
        # @param own [#fresh?] what the lease wrote since its clock began
        # @param parent [#fresh?] what the parent run wrote, under its root
        # @param checkout [String] absolute; the lease
        # @param root [String] absolute; the parent's root
        # @param stat [Shell::Executable::Stat]
        def initialize(own:, parent:, checkout:, root:, stat: Shell::Executable::Stat.new)
          @own = own
          @parent = parent
          @stat = stat
          @checkouts = [checkout, stat.real(checkout)].uniq.freeze
          @top = top_of(root, checkout)
          freeze
        end

        # @param path [String] absolute
        # @return [Boolean]
        def fresh?(path) = @own.fresh?(path) || in_parent(path).any? { @parent.fresh?(_1) }

        # Whether every freshness that calls the path fresh has vetted it, so a config that one of them never read
        # stays written.
        #
        # @param path [String] absolute
        # @return [Boolean]
        def vetted?(path)
          (!@own.fresh?(path) || @own.vetted?(path)) &&
            in_parent(path).all? { !@parent.fresh?(_1) || @parent.vetted?(_1) }
        end

        private

        def top_of(root, checkout)
          Pathname.new(root).ascend.map(&:to_s).find do |top|
            File.exist?(File.join(top, Project::Resolver::GIT_ENTRY)) &&
              File.directory?(File.join(checkout, root.delete_prefix(top)))
          end || root
        end

        def in_parent(path)
          [path, @stat.real(path)].uniq.product(@checkouts)
                                  .select { |candidate, checkout| Landing.under?(candidate, checkout) }
                                  .map { |candidate, checkout| File.join(@top, candidate.delete_prefix(checkout)) }
        end
      end

      # Above `bypass` with nobody attached: bypass has no judge for {Approval::Judgement::Unvouched} to hold, so a
      # call that runs code the run wrote is refused here, in the words an unattended `auto` run gives the model.
      # A command whose words lain cannot name is refused too, as `auto` never hands one to its judge and a
      # leased run with no chat refuses one. Named as the rung it wraps, so a ladder's rung names read the same.
      class WrittenHold
        # @param runs [#call] `(effect, context) -> ToolGuard::WrittenRuns::Runs`
        # @param home [String, nil] what a `~` in a command names
        # @param otherwise [#call, #name] the bottom every other call reaches
        def initialize(runs:, home:, otherwise:)
          @runs = runs
          @home = home
          @otherwise = otherwise
          freeze
        end

        def name = @otherwise.name

        def call(effect, context)
          held = Approval::Judgement::Unvouched.of(runs(effect, context), unreadable: true)
          held ? held.refusal(rung: name) : @otherwise.call(effect, context)
        end

        private

        def runs(effect, context)
          return @runs.call(effect, context) unless effect.name == "bash"

          opaque?(effect, context) ? ToolGuard::WrittenRuns::UNKNOWN : @runs.call(effect, context)
        end

        def opaque?(effect, context)
          read = Approval::Judgement::ReadThrough.of(effect, context, home: @home)
          Middleware::ParsedCommand.named_in(effect, read, home: @home).opaque?
        end
      end

      # The judged rung with nobody attached, asked about the command each wrapper runs in place
      # ({Approval::Judgement::ReadThrough}), so a headless `timeout 600 cargo test` is judged as `cargo test`.
      class ReadingThrough
        # @param rung [Approval::Judged]
        # @param home [String, nil] what a `~` in a command names
        def initialize(rung, home:)
          @rung = rung
          @home = home
          freeze
        end

        def name = @rung.name

        # @param cell [Sensitivity::Bounds::Cell] one agent's bounds
        # @return [ReadingThrough] over the rung as that agent asks through it
        def holding(cell) = self.class.new(@rung.holding(cell), home: @home)

        def call(effect, context)
          @rung.call(effect, Approval::Judgement::ReadThrough.of(effect, context, home: @home))
        end
      end

      # The whole ladder of a session with nobody to ask: one rung, refusing.
      #
      # A RUNG rather than a policy standing beside the ladder, so `#ladder`
      # answers the same kind of thing on both arms and the refusal lands in
      # the journal like every other rung's ruling ({#build_ladder} has the
      # rest). It names itself rather than borrowing {Escalation::LADDER},
      # because a reader tallying denials by rung must be able to tell "this
      # run had no human" from "the rungs ran out".
      #
      # What the MODEL is told is {Switchboard#denial}'s question, one layer up
      # at the Gate.
      class Unattended
        NAME = "unattended"
        BECAUSE = "no human is attached to this session, so no rung can ask anybody and nothing can approve"

        # Frozen on {Approval::Escalation::Triage}'s terms: a rung holds no
        # state, and a ladder is a value.
        def initialize = freeze

        def name = NAME

        def call(_effect, _context) = Approval::Escalation::Ruling.deny(rung: NAME, because: BECAUSE)
      end
    end
  end
end
