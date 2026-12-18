# frozen_string_literal: true

require "delegate"

module Lain
  module CLI
    class Wiring
      # What capabilities a run holds, and how a child inherits them.
      #
      # The set is layered, and the layering is the policy. {BaseTools} is the
      # capability floor, and it is ALSO the union a child attenuates from --
      # the same `base` is what {Skill::RoleSpawn} and {Tools::Subagent} are
      # handed, while `ask_human`, {Tools::RunSkill} and the epic's own tools
      # are appended AFTER, main-agent-only.
      #
      # Two of those are main-agent-only because the CONVERSATION is: a child
      # must not render a skill scaffold back into a conversation that is not
      # the one the human is having, and {Tools::RequestReview} PARKS holding
      # an artifact's baton, which belongs to the epic the human is watching. A
      # child MAY ask the human; what it must not inherit is the PARENT's
      # asker -- whose questions would be attributed to the parent's chain and
      # whose promise the parent's {AskHuman::Outstanding} holds -- so the
      # floor carries none and {Tools::Subagent::ChildBuilder} enrols one per
      # child on the run's {Askers}, over the child's own handle.
      #
      # {#role_spawn} and {#docent} are readable only once {#build} has
      # run, because they are things the build DISCOVERS rather than things it
      # is told.
      class ToolsetBuild
        UNWRAPPED = "bash runs in a container lain does not confine"
        UNSANDBOXED = "bash is not sandboxed"
        SANDBOX_BOUNDARY = "the workspace sandbox"

        # The role the chat's own subagent spawns, named ONCE: what it may do
        # (its `only`-set, through {Backend#spawn_policy}) and what a human is
        # told it is (its arrival note) are two readings of one fact, and two
        # literals is how they drift.
        RESEARCHER = :researcher

        # The role the epic's Subagent grants and the one its children take.
        # The orchestrator runs a whole plan in ONE ask, so the default
        # 25-iteration ceiling would cut it off mid-plan.
        ISSUE_ORCHESTRATOR = :issue_orchestrator
        IMPLEMENTER = :dev

        # The role a reviewing child takes: it reads and searches the code it
        # judges, and holds nothing that writes or reaches the network.
        REVIEWER = :reviewer_code

        # The orchestrator, and one level of children under it: the room the
        # epic's spawn is held to, since no agent stands above it.
        EPIC_ROOM = Lain::Tools::Subagent::Holder.at(2)

        # The repl-phase role-spawn seam a role/skill line folds through, and the
        # docent ANSWERER -- both nil until {#build}. An answerer and not a {Review::Docent} because a
        # docent is keyed to a changeset and a thread pane, and neither exists at
        # toolset-build time. What a RUN holds is the capability to spawn the
        # role.
        attr_reader :role_spawn, :docent

        # The run's spawn checkouts, which keep a stopped child's lease live
        # until the conductor closes them at the end of the run.
        attr_reader :spawn_leases

        # Refuses a spawn while the checkout holds work git has not recorded,
        # and stays that way for every spawner descended from it.
        class CommittedOnly < SimpleDelegator
          REFUSAL = "subagent spawn refused: commit your work first; the reviewer reads the committed tip " \
                    "(untracked files count)"

          def initialize(spawner, isolation)
            super(spawner)
            @isolation = isolation
          end

          def call(input, invocation) = uncommitted? ? Lain::Tool::Result.error(REFUSAL) : super

          def descend(**) = self.class.new(__getobj__.descend(**), @isolation)

          private

          # A git that cannot answer counts as uncommitted: unknown must not read as clean.
          def uncommitted?
            root = @isolation.repo_root
            registry = Lain::Isolation::Worktree::Registry.new(
              repo_root: File.expand_path(root), shell_out_factory: Lain::Shell::Out.public_method(:new)
            )
            registry.uncommitted?(root)
          rescue StandardError
            true
          end
        end

        # @return [Lain::CLI::Arms] the bench arms the run was started with
        attr_reader :arms

        # The run's ONE {Lain::Attachment::Store}, readable from construction
        # rather than from {#build}: it is a place, not a discovery.
        #
        # Its home is {Lain::CLI::Wiring#attachments}, which INJECTS it here and
        # composes the same object into the model phase. It is not built here,
        # and the reason is ordering: the model stack is assembled through
        # `build_agent`, a seam three specs drive before any toolset exists, so a
        # phase that reached through this build for the store could only be
        # assembled after one. What matters either way is that there is ONE
        # object -- the tool that puts an attachment's bytes there and the
        # request stage that reads them back must address one directory, and a
        # second construction site is how those two come to address two while
        # every spec passes. The default below is for a caller constructing this
        # build directly, a spec in practice.
        #
        # @return [Lain::Attachment::Store]
        attr_reader :attachments

        # The run's collaborators, each INJECTED rather than resolved here for
        # one reason: a second construction site would be a second answer to a
        # question the run may only have one answer to -- which spool round
        # trips tee into, which skill tree /help read, which epic a chat is in,
        # what mode the session is in, who is holding a parked question.
        #
        # @param backend [Backend] the run's provider/model choice ({CLI::Backend}) --
        #   read here for `backend.context` (the child seam's context factory) and
        #   `backend.spawn_policy` (the researcher role-spawn's `only`-set)
        # @param provider [Provider] the run's ONE spooled provider ({Wiring} builds
        #   the only other one), so both construction sites agree on which spool
        #   round trips tee into
        # @param chronicle [Chronicle] read once for `chronicle.observer`, folded
        #   into the one spawn {Lain::Tools::Subagent::Seam} both child seams
        #   travel over
        # @param options [Hash] the parsed CLI options
        # @param supervisor [Supervisor] the supervisor a spawned actor adopts
        #   its isolation lease from and runs under ({Tools::Subagent#supervisor})
        # @param parent [#call] a thunk reading the live parent Timeline --
        #   the subagent tool reads the head at SPAWN time, so this must stay
        #   late-bound.
        # @param journal [#<<] the session record {Wiring} hands down
        #   ({Chronicle#durable_journal}), and two kinds of record ride it from
        #   here: the spawn seam's own -- leases, bounded answers, refusals --
        #   and the record {Lain::Tools::Bash} writes of which arm each shell
        #   command ran on, which {BaseTools} takes as its own keyword. A
        #   child's lifecycle is not among them: it reaches the record through
        #   `chronicle.observer`, and a child Agent's own usage is kept out of
        #   it ({Tools::Subagent::ChildBuilder}). Kept in the spawn seam
        #   and read back off it rather than also held in an ivar here: the
        #   {Tools::Subagent::Seam} member is this same object, and a second
        #   holder would be a second thing to keep in step.
        # @param library [Skill::Library] the run's ONE skill library -- required, not
        #   defaulted, so nothing here can silently disagree with /help's read of
        #   the same tree
        # @param epic [EpicMount, EpicMount::NoEpic] the finished epic capability --
        #   which epic a chat is in is not this object's question, so a chat outside
        #   one hands over {EpicMount::NoEpic} and nothing below ever asks
        # @param switchboard [#call] a thunk over the run's live {Switchboard} --
        #   the board does not exist yet at construction (the construction cycle
        #   the comment above explains). The live thunk reads nil until
        #   {Wiring#build_agent} has run and is left to raise `NoMethodError`
        #   rather than falling back: a fallback would silently ungate a real
        #   session if the assembly order ever changed. REQUIRED and undefaulted:
        #   the ungated stand-in it once defaulted to would have let a build
        #   assembled without a board gate nothing and say nothing about it.
        # @param askers [Wiring::Askers] the run's ONE {Wiring::Askers} -- who may ask
        #   the human, where an arrival goes, and the directory an answer routes back
        #   through; rides the spawn seam so a child can enrol its own asker
        #   ({Wiring::Askers#enrol}, which also hands back the registration whoever
        #   owns that child's lifetime must `deregister`). REQUIRED and
        #   undefaulted, for `switchboard:`'s reason: a build wired to no queue
        #   parks every human question a child asks.
        # @param isolation [#acquire] the run's ONE {Lain::Isolation} backend, the
        #   same instance {Wiring} hands the {Lain::Supervisor}. Injected rather
        #   than resolved here: a second resolution of one `--isolation` flag is
        #   a second allocator over one project, and neither can see the other's
        #   claims. Defaults to the shared-process baseline for the
        #   direct-construction seams the specs drive, matching what a chat
        #   started without the flag really gets.
        # @param root [String] the PROJECT's root, handed down by {Wiring} -- this
        #   object holds no Project. Read only to resolve `exec` below; a container
        #   MOUNTS it, so a chat started in a subdirectory (or under `--root PATH`)
        #   still shows its commands the project they belong to. REQUIRED rather
        #   than defaulting to `Dir.pwd`, on `spec/lain/project/root_defaults_spec.rb`'s
        #   argument.
        # @param exec [#call] the {Lain::Exec} backend {Lain::Tools::Bash}
        #   becomes a process through. Resolved HERE rather than in {Wiring},
        #   because which transport a capability uses is a fact about the
        #   TOOLSET; injectable all the same, which is what lets a spec pin a
        #   backend the box cannot run. It resolves at CONSTRUCTION, so an
        #   unrecognized `--exec` refuses before {Chronicle#start} pins the
        #   session header -- the refusal-before-journal ordering
        #   {Wiring#fleet_isolation} keeps.
        # @param attachments [Lain::Attachment::Store] where bytes a turn must not
        #   carry are kept, keyed by the PROJECT rather than the session so a
        #   resumed chat and a fork resolve the digests the first one wrote.
        #   Handed over by {Lain::CLI::Wiring#attachments} on every production
        #   path, which is the one that also composes it into the model phase;
        #   defaulted so a spec can drive this build against a tmpdir of its own.
        # @param verdict [#call] `String -> Shell::Verdict::Decision`, the
        #   session's ONE shell verdict, threaded to {BaseTools} and no
        #   further. NOT resolved here, where `exec:` is, and the difference is
        #   the point: which transport a capability uses is a fact about the
        #   TOOLSET, while which programs a project has ruled out is a fact
        #   about the PROJECT -- and the approval ladder consults the same
        #   object. So {Wiring} builds it above both branches and hands the one
        #   instance down each. The default restricts nothing, on
        #   {BaseTools.build}'s note.
        # @param agent [#call, nil] a thunk resolving to the live chat Agent,
        #   late-bound for `parent:`'s exact reason: the Agent is built AFTER the
        #   Toolset it is handed. Read for its cumulative {Lain::Usage} by the
        #   main-agent-only {Lain::Tools::SessionUsage}, and for its room by
        #   every child it spawns ({Lain::Tools::Subagent::Holder.of}). nil for
        #   the direct-construction seams, whose children are held to
        #   {Lain::Tools::Subagent::Holder::ROOT}, and deliberately NOT a usage
        #   of {Lain::Usage.zero} -- an unwired build reporting zero tokens is
        #   indistinguishable from an honest fresh run, which is the exact defect
        #   that tool exists to remove.
        # @param handback [Wiring::Handback] how a child's work comes home: the
        #   run's ONE handoff, the same one {Wiring} hands the {Supervisor}.
        #   Defaults to one that only releases, for the direct-construction
        #   seams the specs drive.
        # @param session [Lain::Session] the chat's own, whose held compaction
        #   cuts an :inherit child renders as they stand at its spawn. The Null
        #   session holds none, so a build handed none spawns as it always did.
        # @param middleware [Lain::Config::Middleware] the configured registrations
        #   every child's model and turn stacks start with.
        # @param display [#<<] the transcript's channel, where a child's written
        #   files are told under its role
        # @param paths [Lain::Paths] the state home the epic gate's session
        #   journals are read from
        # @param config [Lain::Config] `.lain/config.rb`, which names each epic
        #   stage's gate policy and the variables `exec` passes to every child
        # @param resolver [#for] the run's ONE {Lain::Shell::Executable::Resolver}, handed to
        #   {BaseTools} so every bash tool, a child's included, names its stages by it
        # @param arms [Lain::CLI::Arms] the bench arms the run was started with
        # @param notes [Lain::Journal::Held] what the box lacks, held for {#record_opened}
        # @param fence [String] the lain-fence binary, read once for the probe and the launcher alike
        # @param probe [Lain::Confine::Probe] what the box offers; runs nothing unless confine is reader or
        #   workspace (the default)
        # @param fresh [#fresh?] the lineage's freshness, which a linter granted by name must pass; by
        #   default every file counts as fresh, so no linter is granted
        # @param seen [#call] answers the chat's {Lain::Sandbox::SeenHosts}, which first contact with a host reads
        # @param call_sources [Lain::CallContext::Sources] where a call's grants and marks are read from, which the
        #   spawn seam hands every child
        # @param tell [#call] `(from:, text:)`, posts a note to the chat's live mailbox, where the model learns of
        #   a human's late answer about a host
        # @param sandbox_gh [Hash] `gh_runner:`, what a sandboxed gh is run by on the host, and
        #   `gh_account:`, the account name the questions about it give; empty gives the sandbox no gh
        # @param human [Lain::CLI::Human] who answers the run; outside the sandbox a phone's run runs only
        #   what a human approved, traced. Required, so a caller that forgets it is loud rather than unconfined
        # @option options [String] :exec the transport the `exec:` default
        #   resolves, with `:exec_image` the only other keys this class reads.
        #   `--auto-approve` is not among them: it seeds the mode's layer on
        #   {Switchboard.for}, and the surface here reads that layer. Last,
        #   after every `@param`, because yard-lint fixes that order.
        def initialize(backend:, provider:, chronicle:, options:, supervisor:, parent:, journal:, library:, epic:,
                       root:, switchboard:, askers:, paths:, config:, human:, agent: nil,
                       session: Lain::Session::Null.instance,
                       verdict: Lain::Shell::Verdict.new, isolation: Lain::Isolation::Null.new,
                       handback: Handback.none, attachments: Lain::Attachment::Store.for(root:),
                       middleware: Lain::Config::Middleware.empty, display: Lain::Channel::Null.instance,
                       # A spec convenience: production passes the launch's own backend.
                       exec: ExecBackend.resolve(options[:exec],
                                                 image: options[:exec_image], root:,
                                                 child_env: Lain::Exec::ChildEnv.from(ENV, pass: config.env_pass)),
                       arms: Lain::CLI::Arms::OFF, resolver: Lain::Shell::Executable::Resolver::NULL,
                       notes: Lain::Journal::Held.new, fence: Lain::Confine::Bwrap.fence_binary,
                       probe: Lain::Confine::Probe.new(fence:, journal: notes), fresh: Lain::Confine::Profiles::Unread,
                       seen: -> { Lain::Sandbox::SeenHosts.unknown }, tell: ->(**) {}, sandbox_gh: {},
                       call_sources: Lain::CallContext::Sources::NULL)
          @arms = arms
          @library = library
          @backend = backend
          @attachments = attachments
          @root = root
          bash_inputs(exec:, verdict:, resolver:, fence:, probe:, notes:, fresh:, human:, seen:, tell:, sandbox_gh:)
          @epic = epic
          @in_chat = { chronicle:, root:, paths:, config: }.freeze
          @askers = askers
          @usage = agent && -> { agent.call&.spent&.usage }
          @switchboard = switchboard
          @seam = spawn_seam(backend:, provider:, parent:, journal:, supervisor:, switchboard:, chronicle:,
                             isolation:, handback:, middleware:, display:).with(**held_by(agent), call_sources:)
          @session = session
          @parent_view = parent_view(backend, session)
        end

        # The board's layout run, read when asked because the board is built
        # after this build. The epic driver declares its test targets to it,
        # so the guard in every child's stack sees them.
        #
        # @return [Lain::Middleware::GuardTestLayout::Run]
        def test_layout = @switchboard.call.guard_inputs.test_layout

        # The run's toolset: the capability floor, plus the child seams and the
        # main-agent-only tools.
        #
        # @param recorder [Lain::Memory::Recorder] the ONE recorder backing
        #   the memory tools for the whole session
        # @param ask_human [Lain::Tools::AskHuman] the reply seam
        #   {Wiring} wired, appended here rather than built here -- the Repl's
        #   replier fiber parks on the same object
        # @param stops [Array<Lain::Telemetry::ChildStopped>] the children a
        #   resumed session left stopped, for the chat's subagent tool to resume
        # @return [Lain::Toolset]
        #
        # A build is a session starting, so it is where the spills an earlier
        # session left are swept.
        def build(recorder, ask_human:, stops: [])
          spill.sweep
          base = capability_floor(recorder)
          @floor = children_floor(base)
          @role_spawn = role_spawn_seam(@floor)
          @docent = Lain::Review::Docent::Answerer.new(spawn: @role_spawn)
          submitter = EpicSubmit.in_chat(**@in_chat, asker: ask_human, role_spawn: @role_spawn)
          Lain::Toolset.new(base.to_a + [chat_subagent(@floor).restore(stops), ask_human, run_skill, session_usage] +
                            epic.tools(submitter:, critique: document_critique))
        end

        # A document critique over the chat's own role spawn, read late so the
        # window book, journal and session are the live ones when a review runs.
        def document_critique
          lambda do |subject:, instructions:|
            Lain::Review::Critique.new(
              subject:, spawn: @role_spawn, window: backend.context_window, journal: seam.journal,
              slots: library.slots, instructions:, model: review_model,
              checkouts: Lain::Review::Critique::Documents::ReadRoots.new(root: subject.root,
                                                                          worker_env: @session.worker_env)
            ).call
          end
        end

        # Nil when the configured model is the author's, so the author's own runs fresh.
        def review_model
          author = seam.context_factory.call.model
          chosen = @in_chat.fetch(:config).review.choose(author:).model
          chosen unless chosen == author
        end

        # The one Subagent that grants {ISSUE_ORCHESTRATOR}: the floor {#build}
        # made plus the two names only it holds, so no other spawn can build
        # the role. Launched as an actor, so its lifecycle reaches the journal
        # the fleet reads.
        #
        # Its seam is the run's own bar two members: the tool stack its children
        # run behind, copied only to change who the gate is told is asking, and
        # the lane the orchestrator's children lease from and hand back through.
        # That lane is the ISSUE's, and both halves are required: a default
        # would be the chat's, and a child's work would come home onto the
        # chat's branch with no gate in front of it.
        #
        # @param isolation [#acquire, #base] where the orchestrator's children
        #   lease, cut from the issue's own branch
        # @param handoff [#reclaim, #surrender] how their work comes back into
        #   the issue's checkout
        # @param lane [String] prefixes the children's worker ids, so their
        #   anchors cannot meet another lane's in the repository every
        #   worktree shares; e.g. `issue.<slug>.<id>`, refused when git would
        #   not accept it in a ref
        # @param issue_id [String] the issue the orchestrator carries, which its
        #   reviewer's reads are recorded under
        # @param epic_slug [String] the epic that issue is in
        # @return [Lain::Tools::Subagent]
        # @raise [Lain::Isolation::Leases::Lane::Refused]
        def epic_subagent(isolation:, handoff:, lane:, issue_id:, epic_slug:)
          raise Lain::Error, "the epic Subagent spawns over the floor #build makes; build the toolset first" if
            @floor.nil?

          issue = seam.with(isolation: issue_leases(isolation, handoff, lane), holder: EPIC_ROOM)
          Lain::Tools::Subagent.new(seam: issue,
                                    toolset: orchestrating(issue, isolation, reviewed_as(epic_slug, issue_id),
                                                           supervisor: seam.supervisor),
                                    policy: backend.spawn_policy(ISSUE_ORCHESTRATOR), budget: orchestrator_budget,
                                    persona: persona(ISSUE_ORCHESTRATOR), mode: :actor,
                                    announces_as: orchestrator, answer:, kept: Lain::Tools::Subagent::Unkept.on(@units),
                                    model: roles.choice_for(ISSUE_ORCHESTRATOR))
        end

        # Journals what the box lacks and starts the sandbox's mask classification, when there is a
        # sandbox. Separate from {#build}: a session file's first record is its header, which pins the
        # toolset, and the classification reads the board's policy, which {Wiring} builds after it.
        #
        # @return [self]
        def record_opened
          @notes.release(seam.journal)
          @sandbox&.prime
          @unit.start
          self
        end

        # Stops what {#record_opened} started, once the chat is over.
        #
        # @param crash [Exception, nil] what is unwinding past the chat
        # @return [void]
        def stop_boundary(crash = nil) = @unit.stop(crash)

        # What the board reads of the bash this built: the workspace sandbox's masks, but only where the
        # sandbox wraps bash, since a container is never wrapped and a box that cannot build the sandbox
        # runs bash unconfined; and whether a plain approval of a call that reads secrets can run it
        # contained.
        #
        # @return [Hash{Symbol=>Object}] `masks:`, an {Approval::Judgement::Masking},
        #   {Approval::Judgement::Unmasked} or {Lain::Sandbox::Hidden}, `containment:`, a {Confine::Sandbox::Containment}
        #   or its {Confine::Sandbox::Containment::Deferred}, and what the sandbox's decision gates bash by:
        #   `sandbox_grants:`, the unit's, and `sandbox_boundary:`; and `blocking:`, the units of the chat's leases,
        #   which a commit of a lease's lockfile is asked of
        def board_inputs
          { masks: board_masks, containment:, sandbox_grants:, sandbox_boundary: boundary_local?, blocking: }
        end

        # Apart from {#board_inputs}, which builds the masks and the containment too: this is read at every call.
        #
        # @return [Lain::Sandbox::Grants, Lain::Sandbox::Grants::None] the chat unit's
        def sandbox_grants = @unit.grants

        # @return [Lain::Sandbox::Units, Lain::Sandbox::Units::None] what holds the packages of each lease's checkout,
        #   which a landing is asked of; none where bash is in no sandbox
        def blocking = @units || Lain::Sandbox::Units::NONE

        private

        def board_masks
          return @unit.hidden if boundary_local?

          @arms.workspace? && wrapped? ? Approval::Judgement::Masking.new(@masks) : Approval::Judgement::Unmasked
        end

        # The chat's unit is read at each call, since #boundary makes it after this.
        def sandbox_units
          boundary_local? ? Lain::Sandbox::Units.new(chat: -> { @unit }) : Lain::Sandbox::Units::NONE
        end

        # The one test for "bash runs in a Sandbox::Exec". A box with a gap refuses or runs bash bare, so the board
        # must take the unsandboxed path there, not trust a sandbox that is not holding the call.
        def boundary_local? = @arms.sandbox_boundary? && @exec.is_a?(Lain::Exec::Local) && @gap.nil?

        def boundary_containment
          Lain::Confine::Sandbox::Containment::Deferred.new(
            off: true, unmasks: ->(root) { Lain::Confine::Profiles.readable(@masks.masks, root || @root) }
          ) { Lain::Confine::Sandbox::Containment.sandboxed(SANDBOX_BOUNDARY) }
        end

        # A container is never wrapped, so it never contains a call. The classes arm names no confinement
        # yet leaves bash unsandboxed, so it is said apart from --confine off.
        def containment
          return boundary_containment if boundary_local?
          return Lain::Confine::Sandbox::Containment.off(UNSANDBOXED) if @arms.classes? && !@arms.sandboxed?
          return Lain::Confine::Sandbox::Containment::OFF unless @arms.sandboxed?
          return Lain::Confine::Sandbox::Containment.unable(UNWRAPPED) unless @sandbox

          @sandbox.containment
        end

        def wrapped? = !@confined.nil? && !@confined.equal?(@exec)

        attr_reader :backend, :library, :seam, :epic, :askers

        def bash_inputs(exec:, verdict:, resolver:, fence:, probe:, notes:, fresh:, human:, seen:, tell:, sandbox_gh:)
          @unit = Lain::Sandbox::Unit::NONE
          @chat_unit = { seen:, tell:, **sandbox_gh }.freeze
          @human = human
          @fresh = fresh
          @fence = fence
          @probe = probe
          @notes = notes
          @exec = exec
          @verdict = verdict
          @resolver = resolver
          @units = sandbox_units
        end

        # The floor, and the session-wide objects that reach it: where a command
        # becomes a process, which programs the project ruled out, and where the
        # bash tool's record of the arm it chose lands. The journal is read off
        # the spawn seam because {Tools::Subagent::Seam} is a Data that stores
        # what it was given -- the member IS the object handed to this
        # constructor, so a second ivar would be a second thing to keep in step.
        def capability_floor(recorder)
          exec = bash_exec
          Lain::Toolset.new(BaseTools.build(recorder, exec:, verdict: @verdict, journal: seam.journal,
                                                      resolver: @resolver, spill:, units: @units,
                                                      admission: web_admission,
                                                      search: Lain::Config.search(root: @root,
                                                                                  paths: @in_chat.fetch(:paths))))
        end

        # What a child attenuates from: the floor and the reads only a role names. The chat reaches
        # another ref through bash, so its own set, and the request every recording pins, stay as they were.
        def children_floor(base) = Lain::Toolset.new(base.to_a + [Lain::Tools::GitShow.new])

        def bash_exec = Lain::Exec::Priming.over(bounded(@exec), snapshots:)

        def bounded(exec)
          return boundary_exec(exec) if @arms.sandbox_boundary?

          @arms.sandboxed? ? confined(exec) : exec
        end

        def boundary_exec(exec)
          case exec
          when Lain::Exec::Local then boundary(exec)
          when Lain::Exec::Docker then contained(exec)
          else exec
          end
        end

        def boundary(inner)
          paths = @in_chat.fetch(:paths)
          @masks = mask_list(-> { @switchboard.call.sensitivity.taint })
          @gap = Lain::Sandbox::Gap.of(@probe)
          @unit = chat_unit(paths) unless @gap
          Lain::Sandbox::Exec.new(inner:, units: @units, gap: @gap, host_ask:,
                                  secrets: method(:secrets_lent))
        end

        # The chat unit's own floor and first contact, read once the unit exists: it is made with the bash exec.
        def web_admission = (Lain::Tools::WebFetch::Admission.of(@unit) if boundary_local?)

        def chat_unit(paths)
          Lain::Sandbox::Unit.for_chat(root: @root, paths:, journal: seam.journal, home: paths.home,
                                       sensitivity: -> { @switchboard.call.guard_inputs.sensitivity },
                                       probe: @probe, env_pass: @in_chat.fetch(:config).env_pass,
                                       board: -> { @switchboard.call }, sources: @seam.call_sources, **@chat_unit)
        end

        # What the bash tool's own row masks, so the call's worker env is masked here as there.
        def secrets_lent(env)
          worker = Lain::WorkerEnv.new(cwd: @root, env:)
          @switchboard.call.guard_inputs.secrets.for(Struct.new(:worker_env).new(worker))
        end

        # A phone cannot say that a call runs unsandboxed, so only a terminal's human is asked.
        def host_ask
          return unless @gap && @human.answers_at_terminal? && Lain::Config.host_ask?(paths: @in_chat.fetch(:paths))

          ->(sentence, digest) { @switchboard.call.approvals&.ask_decision(unsandboxed_decision(sentence, digest)) }
        end

        def unsandboxed_decision(sentence, digest)
          Lain::Approval::Parked::Queue::Decision.new(requester: Lain::Approval::Parked::Queue.identity_for,
                                                      kind: "unsandboxed", summary: sentence,
                                                      digest:)
        end

        # The board's slot, read at each call: the board is built after this toolset.
        def snapshots = -> { @switchboard.call.snapshots }

        def confined(exec)
          case exec
          when Lain::Exec::Local then sandboxed(exec)
          when Lain::Exec::Docker then contained(exec)
          else exec
          end
        end

        def contained(exec)
          @notes << Lain::Telemetry::CapabilityDegraded.new(capability: :container, requirer: self.class.name,
                                                            provider: "docker")
          exec
        end

        def sandboxed(inner)
          taint = -> { @switchboard.call.sensitivity.taint }
          @masks = masks = mask_list(taint)
          @sandbox = confine_over(masks, taint)
          @confined = @sandbox.wrap(inner, requirer: self.class.name)
        end

        # The queue that takes a failed contained run back is the board's, which is built after the toolset.
        def confine_over(masks, taint)
          Lain::Confine::Sandbox.new(root: @root, home: @in_chat.fetch(:paths).home, masks:, probe: @probe,
                                     fence: @fence, journal: seam.journal, notes: @notes, fresh: @fresh, taint:,
                                     secrets: -> { @switchboard.call.secrets }, snapshots:, workspace: @arms.workspace?,
                                     phone_answered: @human.answers_remotely?,
                                     ran: lambda { |request, capture|
                                       @switchboard.call.approvals&.finished(request, capture)
                                     })
        end

        def mask_list(taint)
          Lain::Confine::MaskList.new(root: @root, policy: -> { @switchboard.call.sensitivity }, taint:,
                                      journal: seam.journal)
        end

        # The session model's own capabilities, memoized because the probe is a
        # round trip and the model does not change within a run. Read from
        # `seam.provider` rather than a second ivar, the same argument
        # {#capability_floor} makes for reading `seam.journal`.
        #
        # @return [Lain::Provider::ModelCapabilities]
        def model_capabilities
          @model_capabilities ||= seam.provider.model_capabilities(backend.model)
        end

        # The ONE {Lain::Tools::Subagent::Seam} every child spawn is built
        # over. The board arrives as a thunk, because {Tools::Subagent::Seam} is
        # a frozen `Data` built ONCE, here, while the run's {Switchboard} does
        # not exist yet: the board requires the base `toolset:` that {#build}
        # RETURNS, so asking for it here is a construction cycle. The tool guard
        # ({CLI::ToolGuard::Spawned}) reads it once per child, as the child is
        # built, gate included -- so a `/mode` flip reaches the child's next
        # gated call through the policy switch it already holds.
        #
        # `isolation:` is the run's ONE backend, INJECTED -- the same instance
        # {Wiring} hands the {Supervisor}, never a second resolution of the same
        # flag. Two backends over one project each allocate from per-instance
        # state, so they cannot refuse each other's checkout paths and a service
        # pool without a worker key in it hands one slot out twice; the reason
        # in full is on {Wiring#fleet_isolation}. It is wrapped HERE, and here
        # only, in the {Lain::Isolation::Leases} that owns the spawn
        # lane's worker-id sequence -- one per seam, which is one per run, which
        # is what makes a nested spawn and a sibling fan-out draw from the same
        # count. The backend arrives already journalled, nearest the concrete,
        # and nothing here wraps it again. The same Leases is where the run's
        # handoff reaches a child, so every lease on the spawn lane ends in it.
        #
        # `tool_middleware:` is the parent's own stack, over the same thunk, and
        # `attachments:` the run's ONE store -- the seam carries it so a
        # grandchild inherits the same directory verbatim, and so a child's model
        # stack resolves a picture the parent's tool wrote rather than sending its
        # address as if it were one. `before_effect:` primes the run's snapshot
        # slot and then syncs the session record, as the main agent's does, so a
        # child's records are durable before its side effects run.
        def spawn_seam(backend:, provider:, parent:, journal:, supervisor:, switchboard:, chronicle:, isolation:,
                       handback:, middleware:, display:)
          Lain::Tools::Subagent::Seam.new(provider:, context_factory: -> { backend.context }, parent:,
                                          context_window: backend.context_window,
                                          tool_middleware: guard(chronicle, switchboard),
                                          journal:, telemetry: chronicle.instrumentation.journal,
                                          display_channel: display,
                                          attachments: @attachments, middleware:,
                                          twins: Lain::Tools::Subagent::Lineage::Twins.new,
                                          supervisor:, observer: chronicle.observer, askers:,
                                          scope: CLI::ToolGuard::BoardScope.new(board: switchboard),
                                          isolation: spawn_leases_over(isolation, handback),
                                          before_effect: Lain::Agent::SnapshotSlot.before_effect(
                                            -> { switchboard.call.snapshots }
                                          ).with(->(**) { chronicle.sync }))
        end

        def spawn_leases_over(isolation, handback)
          @spawn_leases = Isolation::Leases.new(backend: isolation, handoff: handback.handoff, sync: handback.sync,
                                                units: @units, before_restore: ToolGuard::LEASES.method(:start))
        end

        # The stack {Wiring#backing} mounts in the parent's tool phase, built again
        # for each child over the same board and the same chronicle: one region
        # ledger, one approval queue, one filter, one layout, one gate policy and
        # one refusal sentence for the whole run. The board thunk is read when a
        # child is built, so a board still nil then raises rather than handing
        # the child a stack over nothing. The child's environment says where its
        # writes land.
        #
        # The child's gate is the privilege-inversion guard: a child gated over
        # anything but its parent's policy could do what its parent must ask to
        # do. It cannot be, because the child's gate comes from the builder that
        # makes the parent's, over the same board.
        def guard(chronicle, switchboard)
          ToolGuard::Spawned.new(chronicle:, board: switchboard)
        end

        # One seam serves every role: role, policy and persona are chosen PER
        # CALL from the parsed role name and context mode, so what is fixed
        # here is only what they all share. The researcher is placed as the
        # chat's `subagent` tool places it, so a role skill cannot reach past
        # its kept lease either.
        def role_spawn_seam(base)
          placed = { RESEARCHER => Lain::Skill::RoleSpawn::Placed.new(seam:, kept: research_leases) }
          Lain::Skill::RoleSpawn.new(seam:, toolset: base, slots: library.slots, compaction: @parent_view, placed:,
                                     worker_env: @session.method(:worker_env), answer:,
                                     roles:, toolchain:, budget: @in_chat.fetch(:config).budget,
                                     units: @units)
        end

        # The chat's held cuts, read by a child at its spawn, over a Source of
        # the run's own arm. The provider is read when a child is built, which
        # is after the run's provider is settled.
        def parent_view(backend, session)
          source = -> { backend.child_compaction_source(cache_profile: seam.provider.cache_profile) }
          arm = Lain::Compaction::Source::Collapse.new(name: backend.compaction.strategy).name
          Lain::Tools::Subagent::ParentView.new(session:, arm:, source:)
        end

        # The in-agent composition primitive: it renders a skill's scaffold
        # back to the SAME agent as a tool_result -- a continuation, not a
        # spawn. Built off the run's ONE library ({Skill::Library#renderer}),
        # so it and the repl's ReplMiddleware compose the same pair
        # #role_spawn_seam frames children with rather than reading the project
        # tree twice more under a claim of "loaded once".
        def run_skill = Lain::Tools::RunSkill.new(renderer: library.renderer)

        # Main-agent-only, and appended HERE rather than added to {BaseTools}:
        # the floor is what a subagent role attenuates FROM, built once and
        # shared, so a thunk over the chat's Agent placed there would make
        # every child report its PARENT's spend as its own.
        #
        # The usage thunk's `&.` is NOT a coalesce: it lets the thunk RETURN nil so
        # {Lain::Tools::SessionUsage}'s own `|| raise(Unwired)` fires and the model
        # sees an intelligible sentence instead of `undefined method 'usage' for
        # nil`. Nothing is invented either way -- `Lain::Usage.zero` is truthy, so
        # a run that has spent nothing still reports zero and cannot be confused
        # with an unassigned slot.
        def session_usage = Lain::Tools::SessionUsage.new(usage: @usage)

        # The chat's room, and its account, that each child it spawns is granted from and settles into.
        def held_by(agent)
          return { holder: Lain::Tools::Subagent::Holder::ROOT } unless agent

          { holder: Lain::Tools::Subagent::Holder.of(agent), spend: -> { agent.call.spend },
            command: -> { agent.call.command }, known_paths: -> { @switchboard.call.known_paths } }
        end

        # The chat's one subagent tool: the researcher, and a reviewer that reads the
        # working tree and the session's read roots with no lease of its own.
        def chat_subagent(base)
          Lain::Tools::Subagent::Choice.new(RESEARCHER => research_subagent(base), REVIEWER => spawner(REVIEWER, seam))
        end

        # The chat default: an attenuated read-only child (schema posture,
        # depth 1), whose :spawn/:message lineage events the observer routes
        # into the session record. `announces_as:` is the human-facing half of
        # the same name -- the tool stays "subagent" because that is what the
        # model calls, so an arrival note says "researcher" instead.
        def research_subagent(base)
          Lain::Tools::Subagent.new(seam:, toolset: base, policy: backend.spawn_policy(RESEARCHER),
                                    persona: persona(RESEARCHER), announces_as: RESEARCHER.to_s,
                                    budget: role_budget(RESEARCHER), kept: research_leases,
                                    answer:, model: roles.choice_for(RESEARCHER))
        end

        # Its kept lease names a checkout, so its own stack holds it there
        # ({ToolGuard.child_stack}): outside plan the board confines nothing.
        # Related directories are read off the board when a child is spawned,
        # since the board is built after this toolset.
        def research_leases
          related = ->(dir) { @switchboard.call.guard_inputs.sensitivity.in_related_tree?(dir) }
          Lain::Tools::Subagent::Kept.new(root: @root, paths: @in_chat.fetch(:paths), related:,
                                          journal: seam.journal, units: @units)
        end

        # The floor plus the three names only the orchestrator holds: one spawner
        # over both roles it fans work out to, the renderer that puts the
        # plan's skill in front of it, and the mailbox.
        def orchestrating(issue, isolation, review, supervisor:)
          actors = -> { supervisor.live.map(&:actor).grep(Lain::Tools::Subagent::Actor) }
          mailbox = Lain::Tools::SendMessage.new(live: actors)
          Lain::Toolset.new(@floor.to_a + [spawning(issue, isolation, review), run_skill, mailbox])
        end

        # The one spawner the orchestrator holds, offering both roles it fans
        # work out to. Which one a child takes is the orchestrator's choice per
        # call; that the set is these two is not.
        def spawning(issue, isolation, review)
          reviewed = answer.with(reviewing: review)
          Lain::Tools::Subagent::Choice.new(
            IMPLEMENTER => spawner(IMPLEMENTER, issue),
            REVIEWER => reviewing(spawner(REVIEWER, issue, answer: reviewed), isolation)
          )
        end

        def reviewed_as(epic_slug, issue_id) = Lain::Tools::Subagent::Reviewing.new(epic_slug:, issue_id:)

        # A reviewer is cut from the committed tip, so work the orchestrator has
        # not committed is invisible to it and would be reviewed as absent.
        def reviewing(spawner, isolation)
          return spawner unless isolation.respond_to?(:repo_root)

          CommittedOnly.new(spawner, isolation)
        end

        # Descended into the orchestrator's union, so its child gets what the
        # orchestrator has left, and attenuates from the floor, which holds no
        # spawner. Over the issue's seam, so it leases where the orchestrator's
        # children must.
        def spawner(role, issue, answer: self.answer)
          Lain::Tools::Subagent.new(seam: issue, toolset: @floor,
                                    policy: backend.spawn_policy(role), persona: persona(role), announces_as: role.to_s,
                                    budget: role_budget(role), answer:, model: roles.choice_for(role),
                                    kept: Lain::Tools::Subagent::Unkept.on(@units))
        end

        # Read once, so a refusal in either config file stops the launch rather than a later spawn.
        def roles = @roles ||= Lain::Config.roles(root: @root, paths: @in_chat.fetch(:paths))

        # Every spawner keeps an answer that stays over the ceiling in the
        # project's answers dir, which a leased parent's guard lets it read.
        def answer = Lain::Tools::Subagent::Answer.new(spill:)

        # The project's one spill, shared by every tool that keeps an oversized result.
        def spill = @spill ||= Lain::Tool::Spill.new(dir: Lain::Tool::Spill.home(@in_chat.fetch(:paths), @root))

        # The ceilings come from the configured table, so a `budget` override
        # reaches every child and the table stays the one source.
        def role_budget(role) = Lain::Role::Catalog.fetch(role).budget(table: @in_chat.fetch(:config).budget)

        def orchestrator_budget
          Lain::Budget.ceilings(iterations: @in_chat.fetch(:config).budget.iterations(role: ISSUE_ORCHESTRATOR))
        end

        # What a child is told it is, in its own system prompt: the same role
        # its capabilities were attenuated to, so the two cannot disagree.
        def persona(role)
          Lain::Role::Persona.new(role: Lain::Role::Catalog.fetch(role), slots: library.slots, toolchain:)
        end

        # Rendered when a child is spawned, once the board exists, so a file
        # the policy withholds from the model stays out of the card.
        def toolchain
          withheld = ->(path) { !@switchboard.call.sensitivity.classify(path).ordinary? }
          Lain::Prompt::Toolchain.new(root: @root, layout: -> { test_layout.layout }, withheld:)
        end

        # One worker sequence per epic Subagent, numbered in the issue's own
        # lane, and a self-sync onto the issue's branch, which is the base the
        # children are cut from.
        def issue_leases(isolation, handoff, lane)
          Lain::Isolation::Leases.new(backend: isolation, handoff:, before_restore: ToolGuard::LEASES.method(:start),
                                      sync: Lain::Isolation::SelfSync.new(base: isolation.base),
                                      lane: Lain::Isolation::Leases::Lane.named(lane), units: @units)
        end

        # Named with its role, so its spawn record carries one: the next attempt's brief finds the
        # orchestrator's record by it, and every other spawn in its lane is a different agent's.
        def orchestrator = Lain::Requester.new(name: ISSUE_ORCHESTRATOR.to_s, role: ISSUE_ORCHESTRATOR.to_s)
      end
    end
  end
end
