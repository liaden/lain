# frozen_string_literal: true

require "active_support/concern"
require "active_support/core_ext/module/delegation"

module Lain
  module Tools
    # The one field every model-facing spawner's input carries, and the words
    # the model reads it by. Included by {Subagent::Input} and
    # {Subagent::Choice::Input}.
    #
    # A Concern, not a shared superclass, because the two are SIBLINGS rather
    # than a specialisation of one another: Choice's input adds `role` BESIDE
    # this field without refining anything about it, and neither owns the other.
    # Inheriting one from the other would also make the enclosing tool's
    # identity look like a subtype of the other tool's, which it is not.
    #
    # Why it is shared at all: a rendered schema's BYTES are the prompt-cache
    # key. Two spawners describing the same field in different words cost a
    # cache miss on every call they appear in, and the difference reads exactly
    # like a deliberate schema change to anyone diffing two runs -- so an
    # improvement made to one and not the other is both a regression and an
    # invisible one. One spelling, one place to improve it.
    module Tasked
      extend ActiveSupport::Concern

      # Model-facing, and per {Tool::Input.field} the highest-leverage words in
      # the schema.
      TASK = "The task for the subagent to carry out on its own."

      # Not required in the schema, because a resume carries on a task already given; the input
      # that includes this refuses a call with neither.
      included do
        field :prompt, :string, description: TASK
      end
    end

    class Subagent < Tool # rubocop:disable Style/Documentation -- doc lives on the reopen below; see .rubocop.yml's note
      # What the model calls a spawner, whatever roles it offers. NOT the same
      # word as {CLI::FleetWindows::FALLBACK_ROLE}, which happens to spell it the same:
      # that names who a HUMAN is told is asking, the axis `announces_as` keeps
      # separate from this one on purpose.
      NAME = "subagent"

      # The task, and an optional name. Prefix strategy, attenuation posture and `only`-set are
      # construction-time config, so what a subagent may do is never a per-call
      # decision the model negotiates.
      class Input < Tool::Input
        include Tasked

        NAME_LIMIT = 24

        # Checked by hand rather than `format:`, which would put the Ruby-only
        # `\A..\z` anchors into the schema as a JSON Schema pattern.
        field :name, :string, description: "A short bare word the human sees in place of your role label when this " \
                                           "child asks to run something. Optional; one-shot spawns only."
        validates :name, length: { maximum: NAME_LIMIT }, allow_nil: true
        validates_each(:name, allow_nil: true) do |input, attribute, value|
          unless Requester::NAME.match?(value)
            input.errors.add(attribute, "must be one bare word of letters, digits, _ or -")
          end
        end

        field :resume, :string, description: "The label a stopped subagent was given. It carries on from where it " \
                                             "stopped, so pass no prompt, name or extends."
        field :iterations, :integer, description: "How many iterations the subagent may run, or how many more on a " \
                                                  "resume. The role's own ceiling bounds it. Not for actors."
        validates :prompt, presence: true, unless: :resuming?
        validates :iterations, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true

        def resuming? = !resume.nil?
      end

      input_model Input

      # Closed and loud: a mode outside this set raises at construction.
      MODES = %i[one_shot actor].freeze

      attr_reader :name

      # The {Seam} this tool spawns over, and the union a child attenuates FROM.
      # Exposed so the bench asks the capability layering directly rather than
      # reaching two deep into {ChildBuilder}'s private ivars for it.
      attr_reader :seam

      def attenuates_from = @builder.toolset

      # What a spawn from this tool is granted, read by whoever grants a role
      # rather than by the spawn: the policy its child is attenuated by, and
      # the ceilings its role asks for, which the holder's room then clamps.
      def policy = @builder.policy

      def budget = @builder.budget

      # `:one_shot` runs a child to a single result within one dispatch;
      # `:actor` launches a long-lived {Actor} fiber whose outputs reach the
      # parent as mailbox events instead. `log` is the append-only read-side
      # {Lineage} writes every event to -- the actor's mailbox folds it, and
      # one-shot defaults to {Log::Null} because nothing folds its stream.
      # Spawn collaborators arrive as one `seam:`; the loose keywords they used
      # to be land in `**spawn_over`, which {Seam.resolve} makes the same value of.
      #
      # `announces_as` is what a HUMAN is told is asking when this spawn's child
      # puts a question to them, and defaults to `name` because for most spawns
      # they are the same word. A separate keyword rather than a rename: `name`
      # is the model-facing tool name, so renaming it would change the rendered
      # schema bytes. It may be a {Requester}, whose role and skill then reach
      # the fleet row beside the name.
      #
      # `compaction` is the {ParentView} a child reads its parent's held cuts
      # through. It is not copied by {#descend}: a grandchild's parent is the
      # child, whose session this view does not read.
      #
      # `kept` gives each child a directory of its own, kept after it ends
      # ({Kept}), and adds `extends` to the input; not copied by {#descend}
      # either, since a grandchild works where its parent was put.
      #
      # `lend` is what each child may read outside the project, see {#lend_reads}.
      #
      # `sleeper` is the clock a child waits on at a usage limit, one-shot or actor.
      def initialize(toolset:, policy:, seam: nil, budget: Budget.ceilings,
                     name: NAME, announces_as: name, mode: :one_shot,
                     log: Log::Null, persona: Role::Persona::Null, model: ModelChoice::Null,
                     answer: ANSWER, compaction: ParentView::None, kept: Unkept, lend: NoLend,
                     sleeper: Agent::QuotaWait::Sleeper.new, **spawn_over)
        super()
        @sleeper = sleeper
        @seam = Seam.resolve(seam, **spawn_over)
        @announces_as = Requester.of(announces_as)
        raise ArgumentError, %("lain" is the root's name, not a child's) if @announces_as.label == "lain"

        @answer = answer
        @kept = kept
        @builder = ChildBuilder.new(seam: @seam, toolset:, policy:, budget:, persona:, model:,
                                    name: @announces_as.label, compaction:, payer: @announces_as, lend:)
        seed_config(name, mode, log)
      end

      # Per instance, since only a spawner that gives its child a place of its
      # own takes `extends`.
      def input_model = @kept.input_model

      # A brief has to name files the way the child resolves them, and the two kinds of child differ:
      # {Sensitivity::Policy.cut} reads a leased checkout as the child's own, while {Kept::PROJECT}
      # sends a researcher to the project by absolute path.
      CHECKOUT = " A leased implementing or review subagent works in its own checkout, cut from the " \
                 "committed tip, not in yours: name files relative to its working directory, never by " \
                 "your absolute path, and commit a spec before it can read it. A researcher works in a " \
                 "scratch directory of its own and reads project files by absolute path."

      def description
        "Spawns a subagent to carry out `prompt` on its own, with its own tools " \
          "and its own conversation, and returns only its final answer. Use it to " \
          "fan out a self-contained subtask without spending your context on the " \
          "steps it takes to get there.#{CHECKOUT}#{child_tools_note}"
      end

      # Empty for an unattenuated child, whose tools are the whole union and so
      # not worth listing. Derived from the policy alone, so the description's
      # bytes (a cache key) cannot vary between renders.
      def child_tools_note
        only = policy.only
        return "" if only.empty?

        note = " The subagent can use only these tools: #{only.join(", ")}."
        return note if only.include?("bash")

        "#{note} It cannot run commands: run any command yourself and pass the output in `prompt`."
      end

      # Each child runs a SEPARATE Timeline over the SHARED, Monitor-guarded,
      # content-addressed Store, so parallel commits neither race nor reorder
      # gate 2 (which orders the parent's returned blocks, not Store insertion).
      # The spawn path itself is re-entrant: see {#spawn_one_shot}, which threads
      # records through LOCALS across the child's IO yield point.
      def parallel_safe? = true

      # Run one prompt to a single final result, synchronously, WITHOUT the
      # model-facing dispatch -- the direct entry {Skill::RoleSpawn} drives.
      # Rides the same {#spawn_one_shot} machinery {#perform} does, so records
      # land in @last_* identically and the floor returns the same is_error
      # result, emitting no event and touching no Store. One-shot only: the
      # actor lifecycle needs the Supervisor reactor {#perform} adopts onto,
      # which a synchronous caller here does not hold.
      def run(prompt)
        admitted(@builder) { |builder| spawn_one_shot(prompt, builder:) }
      end

      # Fan `prompts` out as sibling children, staggered: sibling 1 is
      # dispatched alone and the rest release the instant its first token
      # arrives, so N cache-siblings pay one template WRITE and N-1 READs
      # instead of N cold prefills. The observer each unit threads is what
      # {Lain::Agent#ask} forwards down the child's provider round trip, so the gate
      # opens on the CHILD's real stream-start, not a simulated one; the
      # releases -- `:stream_started`, or the `:degraded` valve for a child that
      # never streams -- land in this tool's journal.
      #
      # ECONOMIC PRECONDITION: staggering only pays under a `SiblingTemplate`
      # prefix policy, where the siblings share a byte-identical cache prefix so
      # sibling 1's write turns the rest into reads. Under `:fresh` or
      # `:inherit` the siblings share no writable prefix, so gating on sibling
      # 1's first token buys nothing and merely serializes that first token's
      # latency ahead of the rest -- a pure loss. The caller owns the policy, so
      # this is a usage contract, not a guard here: fan a NON-template arm out
      # through the {Agent::ToolRunner} gather path instead. That gather path is
      # also what the model takes when it fans several `subagent` calls out in
      # one turn; this method is the gated, orchestrator-driven arm.
      #
      # The ceilings are honored per unit: a fan-out with no room refuses each
      # sibling and, firing no stream-start, releases the rest on degrade.
      #
      # @param prompts [Array<String>]
      # @return [Array<Tool::Result>]
      def fan_out(prompts)
        width = Lain.live(@seam.holder).meet(budget).width
        started, refused = width ? [prompts.take(width), prompts.drop(width)] : [prompts, []]
        units = started.map do |prompt|
          lambda do |on_stream_started:|
            admitted(@builder) { |builder| spawn_one_shot(prompt, on_stream_started:, builder:) }
          end
        end
        Stagger.new(journal:).call(units) + refused.map { |prompt| too_wide(prompt, width) }
      end

      # Launch a long-lived {Actor} over a freshly built child, and return its
      # handle. The fiber spawns on the CURRENT task, so the caller must hold a
      # reactor that outlives the parent's asks -- an orchestration Sync/Async
      # above the Agent, or the {Supervisor} task {#perform} adopts onto.
      #
      # `worker_env` has no default: an actor handed none would run its tools
      # in the process's own directory, the tree the run was started in. An
      # adopter hands it the environment its lease was cut with. `sleeper` is
      # the clock the actor waits on at a usage limit.
      #
      # @raise [Lain::Budget::Ceilings::Unrunnable] when the holder has no room for a child
      def launch_actor(prompt, worker_env:, parent: parent_timeline, sleeper: @sleeper)
        # Per launch: the floor note has no lifecycle exemption, so an
        # actor-mode sibling under the floor is reported too.
        policy.prefix.journal_floor(journal)
        # The actor holds its child's asker registration because it holds the
        # child's LIFETIME: `Supervisor#stop` farewells every row, so a
        # `deregister` there rides the same lease teardown that reaps the fiber.
        # {ChildBuilder::Child} owns the case where no actor comes out at all.
        # The spawn is written before the child is built, so the child's
        # payments, progress and inbox can name it as a one-shot's do.
        builder = granted(@builder)
        releasing(builder.reservation) do
          Lineage::OneShot.new(lineage, parent, consumed: telemetry, journal:).recording do |record|
            spawn = record.spawned(prompt, lifecycle: StatusFeed::SpawnLifecycle::LAUNCHED)
            launched_over(spawn, prompt, worker_env, record, builder, sleeper:).tap { record.launched }
          end
        end
      end

      # A nested copy of this tool, for a child's union: same {Seam} and config,
      # rebinding the seam's parent handle to the CHILD so the grandchild's
      # lineage names the child's head, and its escalation road to the CHILD's
      # OWN ({ChildBuilder#config}) so a grandchild's question relays through
      # the child rather than skipping it. Its holder becomes the CHILD, so a
      # grandchild is clamped to what the child has left, never to what this
      # tool's own holder had. Public only for {ChildBuilder}, which is not a
      # Subagent, so `protected` can no longer say "only the spawn machinery".
      def descend(parent:, escalation:, holder:, bounds: NO_BOUNDS, spend: Budget::Shared::Null, lend: NoLend)
        config = @builder.config(parent:, escalation:, holder:, bounds:, spend:, lend:)
        self.class.new(**config, name: @name, announces_as: @announces_as, mode: @mode, log: @log, answer: @answer,
                                 sleeper: @sleeper)
      end

      # A copy of this spawner lending `paths` read-only to every agent it spawns, and on through the spawners
      # each one holds, beside the bounds its own stack cuts it. A path {Sensitivity::Bounds::Lending} refuses is
      # not lent, and its refusal is journaled once for the whole subtree.
      #
      # @param paths [Array<String>] absolute; files or directories outside the project
      # @return [Subagent]
      def lend_reads(paths)
        builder = @builder.lending(Lend.new([*@builder.lend.paths, *paths], journal: @seam.journal))
        dup.tap { _1.building_with(builder) }
      end

      # Told by the {Choice} that offers it, so a stop tells the parent which role to resume under.
      #
      # @param role [String] the role this spawner is offered as
      # @return [self]
      def offered_as(role)
        @stops = Stops.new(role:, journal:, lasting: lasting?)
        self
      end

      # Holds again the children a closed or abandoned run left stopped, so the parent can
      # resume them.
      #
      # @param restored [Array<Telemetry::ChildStopped>] read off the run's record
      # @return [self]
      def restore(restored)
        @stops.restore(restored) { |stop| restored_stop(stop) }
        self
      end

      protected

      def building_with(builder) = @builder = builder

      # A model-dispatched `:actor` is refused UNLESS a running {Supervisor} is
      # wired: Agent#ask's per-call Sync owns any fiber a tool dispatch spawns,
      # so a bare perform-launched actor would park as ask's own child and
      # structured concurrency would never let ask return -- the loop wedges,
      # outer reactor or not. The Supervisor's reactor task is the fiber home
      # that outlives the ask. Like a child with no room, the refusal emits no
      # event and touches no Store.
      def perform(input, _invocation)
        return resumed(input) if input.resuming?

        admitted(builder_for(input.name), spawn_budget(input)) { |builder| dispatched(input, builder) }
      end

      private

      def dispatched(input, builder)
        return adopt_actor(input) if @mode == :actor

        spawn_one_shot(input.prompt, lease: kept_lease(input), builder:, announced: announced_as(input.name),
                                     stops: @stops)
      end

      # The stopped child is taken only once it has room to run, so a resume refused for room can
      # be asked again.
      def resumed(input)
        stopped = resumable(input)
        lease = relet(stopped)
        admitted(stopped.builder, spawn_budget(input)) do |builder|
          @stops.take(stopped.label)
          resuming(stopped, lease, builder)
        end
      end

      # A snapshot that will not go back starts no child, so the stop stays held for a retry.
      def resuming(stopped, lease, builder)
        spawn_one_shot(stopped.prompt, lease:, builder:, announced: stopped.announced, opening: stopped, stops: @stops)
      rescue Isolation::Leases::Unrestored
        @stops.give_back(stopped)
        raise
      end

      def resumable(input)
        if input.prompt || input.name || input.attributes["extends"]
          invalid!("a resume carries on the child's own task, name and directory, so it takes no prompt, name " \
                   "or extends")
        end
        @stops.fetch(input.resume, parent: EventLog::ChainWriter.correlation_of(parent_timeline)) do |held|
          invalid!(Stops.unknown(input.resume, held))
        end
      end

      # The role's ceiling bounds what a spawn or a resume asks for, since a resume is a fresh run of the same role.
      def spawn_budget(input) = budget.with(iterations: [input.iterations, budget.iterations].compact.min)

      def relet(stopped)
        stopped.relet
      rescue Kept::Refused => e
        invalid!(e.message)
      end

      # The Supervisor runs {#launch_actor} under its own reactor task, so the
      # fiber persists past this dispatch. The result carries the actor's
      # address -- its :spawn digest, the stable name a caller tells it by.
      def adopt_actor(input)
        invalid!("a name applies only to a one-shot spawn") if input.name
        invalid!("iterations applies only to a one-shot spawn") if input.iterations
        return actor_refused unless supervisor.running?

        prompt = input.prompt

        # The supervisor acquires this worker's isolation lease and hands its
        # WorkerEnv down, so the actor's child resolves cwd/env against it.
        actor = supervisor.adopt(role: @name) { |worker_env| launch_actor(prompt, worker_env:) }
        Tool::Result.ok("actor launched: #{actor.address}")
      end

      def launched_over(spawn, prompt, worker_env, record, builder, sleeper:)
        progress = reporting(spawn, prompt, nil, @announces_as, builder)
        child = record.built(build_child(record.parent, worker_env, task: prompt, progress:, builder:))
        child.launched do |agent, registration, tools, held|
          Actor.new(agent:, registration:, lineage:, parent: record.parent, journal:, answer: @answer, sleeper:,
                    reservation: held, worker: Isolation::SelfSync.worker(agent, tools:)).launch(prompt, spawn:)
        end
      end

      # Every exit that brought out no actor gives the grant back, a cancel
      # included; once the child held it, the release is a no-op, since a
      # reservation settles once.
      def releasing(reservation)
        actor = nil
        actor = yield
      ensure
        reservation.release unless actor
      end

      # Re-entrant by construction: the record rides a {Lineage::OneShot} held
      # in a LOCAL across the child's IO yield, so a sibling fan-out task
      # resuming mid-flight cannot make a completion name the wrong spawn or
      # child. The record IS the pair of events, and a reader watches them
      # through the seam's `observer:`.
      #
      # THE LEASE COMES FIRST, and the :spawn is written under it: a refused
      # acquire leaves no record of a child that never existed, and the
      # refusal is what the parent is given. Every spawn written is ended --
      # by its answer, or by the `failed` or `stopped` completion
      # {Lineage::OneShot#recording} writes on the way out.
      #
      # WHAT THE RECORD MEANS ON A BOUNDED SPAWN, since two fields change sense
      # and nothing else says so: the :message's `body["result"]` holds what the
      # parent was GIVEN, which is the child's own summary or the floor sentence
      # rather than the answer it first produced; and `"final"` names the head
      # AFTER the summarizing ask, because that ask is a real turn on the
      # child's Timeline. The full original answer is not lost -- it is a turn
      # on that Timeline, reachable from `"final"`.
      #
      # WHILE THE SEAM'S SCOPE CONFINES, the child is lent the scope's
      # environment in place of a lease, and its session is confined to the
      # same scope: under plan, a child's writes land in the spike. Read here,
      # where every one-shot spawn passes -- a tool call, a role skill, a
      # fan-out -- and once, so the lease and the session agree.
      def spawn_one_shot(prompt, on_stream_started: nil, lease: @kept.lease_for(nil), builder: @builder,
                         announced: @announces_as, opening: Fresh.new(prompt:), stops: Stops::None)
        # Per spawn, not per tool, so a fan-out's record shows WHICH spawns
        # ran un-cacheable.
        policy.prefix.journal_floor(journal)
        scope = @seam.scope.current
        Lineage::OneShot.new(lineage, parent_timeline, consumed: telemetry, journal:).recording do |record|
          held = leased(record, prompt, scope:, lease:, on_stream_started:, builder:, announced:, opening:, stops:)
          Tool::Result.ok(finished(record, held).text)
        end
      end

      # The key a remembered denial is held under stays the wired one: a name
      # the model picks for itself must not buy a fresh slate of denials.
      def builder_for(label)
        label.nil? ? @builder : @builder.named(labelled(label))
      end

      def announced_as(label) = label.nil? ? @announces_as : labelled(label)

      def labelled(label)
        Requester.new(name: @announces_as.name, label:, role: @announces_as.name, skill: @announces_as.skill)
      end

      # The input is checked before any record is written, so a refused
      # `extends` reads as an invalid call and no child ever existed.
      def kept_lease(input)
        @kept.lease_for(input.attributes["extends"])
      rescue Kept::Refused => e
        invalid!(e.message)
      end

      # A child the scope did not lend to -- one its caller lent a checkout of
      # its own -- keeps that checkout, so its session is not the scope's.
      #
      # What a stop keeps for a resume is the scope and lease as lent here, so a resumed
      # researcher goes back to the directory it stopped in; a leased checkout is kept live.
      def leased(record, prompt, scope:, lease:, on_stream_started:, builder:, announced:, opening:, stops:)
        scope, lent = lending(scope, lease)
        lent.hold(@name, journal:) do |worker_env, sync, worker, keep = Isolation::Leases::KEEP_NOTHING,
                                        origin = Isolation::Leases::NO_CUT|
          leased_to_child(worker_env)
          spawn = record.spawned(prompt, resumed: opening.resumed)
          progress = reporting(spawn, prompt, worker, announced, builder)
          child = build_child(record.parent, worker_env, scope, progress:, task: prompt, builder:, opening:)
          stopped = Stopped.new(label: announced.label, spawn: spawn.digest, head: nil, prompt:, builder:,
                                announced:, scope:, lease:, parent: EventLog::ChainWriter.correlation_of(record.parent))
          run_child(record.built(child), briefed(opening, worker_env), sync,
                    on_stream_started:, record:, stopping: stops.keeping(stopped, keep), origin:)
        end
      end

      def briefed(opening, worker_env) = opening.briefed(@answer.reviewing.briefing(worker_env.checkout))

      # The parent reads what it leased, so it can review the tree its child
      # handed back; a child never reads a sibling's, which its own bounds cut apart.
      #
      # The lease stays in the cell after the handback, since reading what the
      # child left is what a parent does next.
      def leased_to_child(worker_env)
        dir = worker_env.checkout
        Lain.live(@seam.bounds).swap { _1.with_child(dir) } if dir
      end

      # Under plan the board lends its spike instead, since it refuses a write in any lease outside it.
      def lending(scope, lease)
        lent = scope.lend(isolation)
        return [scope, lent] unless lent.equal?(isolation)

        own = lease.call
        lent = own.lend(isolation)
        [lent.equal?(isolation) ? Session::Unconfined : own, lent]
      end

      # The live views' half of the same dispatch. It goes out under the lease
      # and after the :spawn, which is what lets the row name both the worker
      # the child's writes land in and the spawn a watcher addresses it by.
      def reporting(spawn, prompt, worker, announced, builder)
        Progress.new(spawn: spawn.digest, tee: telemetry, ceiling: builder.budget.iterations)
                .dispatched(who: announced, task: prompt, worker:)
      end

      # The answer, with what the lease's handback owes the parent folded in,
      # recorded as what the parent was given.
      def finished(record, held)
        timeline, response = held.value
        record.finished(timeline, held.delivered(response))
      end

      # `ask` seeds the prompt as the child's first user turn: fresh starts it
      # as a root, inherit starts it on the parent's head (an O(1) fork).
      #
      # Every one-shot dispatch runs in a leased environment, and the lease is
      # taken UNCONDITIONALLY: {Isolation::Null} hands back {WorkerEnv.default}
      # and reclaims nothing, so an unisolated run is the run it always was and
      # there is no `if isolation` here to get the sense of backwards. The
      # ACTOR path does not come through here -- {Supervisor#adopt} acquires
      # that lease and hands its env to {#launch_actor}, and leasing twice for
      # one worker would be two checkouts where the operator asked for one.
      #
      # The journal is the SEAM's, read through the same delegator every other
      # record on this path uses, so the lease lifecycle cannot end up writing
      # to a different channel than the spawn it belongs to.
      #
      # The answer is bounded HERE, inside the block, for two reasons that
      # agree. It is the only place the child AGENT is in scope -- `answered`
      # hands back its Timeline, not itself -- and the summarizing ask has to
      # run while the child is still alive, under this lease and this
      # registration. It also leaves the `@last_*` write sequence untouched: a
      # second ask yields at the yield point this method ALREADY had, so no new
      # suspension appears between here and the one place those ivars are set.
      #
      # The self-sync runs HERE too, after the answer and before the lease's
      # reclaim, for the reason the bounding does: a conflicted rebase is put
      # to the child that made the commits, and only this block still holds
      # it live. A child that raised never reaches it, and its lease syncs the
      # checkout with nobody to ask before surrendering it.
      def run_child(child, opening, sync, on_stream_started:, record:, stopping:, origin:)
        child.answered do |agent, tools|
          waiting = record.quota_wait(agent, sleeper: @sleeper, journal:, on_stream_started:)
          answered = refusing_malformed(asked(waiting, opening, agent, on_stream_started, stopping))
          @answer.bounded(agent, answered, journal:, origin:).tap { sync.call(Isolation::SelfSync.worker(agent, tools:)) }
        end
      end

      # A usage limit is waited out and the child resumed, as an actor's is, so a one-shot child
      # does not end its parent's run on a limit that resets within the window.
      #
      # Only the child's own run is rescued: a ceiling hit later, in the
      # self-sync ask, follows a complete answer and must not read as a stop.
      #
      # An interrupt has no parent left to tell, so its stop is only kept and
      # recorded, for a run that resumes it later.
      def asked(waiting, opening, agent, on_stream_started, stopping)
        waiting.call { opening.run(agent, on_stream_started) }
      rescue Budget::Exceeded => e
        raise Budget::Exceeded.new(@answer.partial(agent, stopped_message(e, agent, stopping)), kind: e.kind)
      rescue StandardError => e
        raise e unless Agent::StopReason.transport?(e)

        raise e.exception(offering_resume(e.message, agent, stopping, :transport))
      rescue Async::Stop
        stopping.call(agent.timeline.head_digest, :interrupted)
        raise
      end

      # Of the ceilings, only the iteration one is offered a resume: more iterations are what a resume grants.
      def stopped_message(error, agent, stopping)
        return error.message unless error.kind == :iterations

        offering_resume(error.message, agent, stopping, :iterations)
      end

      def offering_resume(message, agent, stopping, reason)
        [message, stopping.call(agent.timeline.head_digest, reason)].reject(&:empty?).join("\n\n")
      end

      # The stop as the restarted run can resume it: a kept directory reopened under the
      # confinement it had, any other in a fresh checkout cut from what the stopped one held,
      # since a run that never closed may have left that one for a reaper.
      def restored_stop(stop)
        Stopped.new(label: stop.label, spawn: stop.spawn, head: stop.head, prompt: stop.task, builder: @builder,
                    announced: @announces_as, parent: stop.parent,
                    scope: stop.kept ? @kept.reopened(stop.lease_path, cwd: stop.cwd) : Session::Unconfined,
                    lease: -> { Stops::Lending.new(leases: isolation.restoring(stop.snapshot)) })
      end

      # Checked before the bounding, so an envelope too large to deliver is not
      # first handed back to the child to summarize.
      #
      # The parent is told the same reading the pane prints, from {Response#failure}.
      def refusing_malformed(response)
        failure = response.failure
        return response unless failure&.withholds_text?

        raise MalformedAnswer, failure.message
      end

      def build_child(parent, worker_env, scope = @seam.scope.current, progress: Progress::Null, task: nil,
                      builder: @builder, opening: Fresh.new(prompt: task))
        builder.build(parent, worker_env:, scope:, progress:, task:, opening:)
      end

      # Checked before any record is written, so a spawn with no room leaves
      # no :spawn behind, and the model is told which room ran out.
      def admitted(builder, ceilings = budget)
        child = granted(builder, ceilings)
      rescue Budget::Ceilings::Unrunnable => e
        Tool::Result.error("subagent spawn refused: #{e.message}. Do the task yourself instead.")
      else
        begin
          yield child
        ensure
          child.reservation.release
        end
      end

      # @raise [Lain::Budget::Ceilings::Unrunnable] when the holder has no room for a child
      def granted(builder, ceilings = budget)
        builder.granting(Lain.live(@seam.spend).reserve { Lain.live(@seam.holder).attenuate(ceilings) })
      end

      def too_wide(prompt, width)
        Tool::Result.error("subagent spawn refused: the width ceiling is #{width} children at once, so this " \
                           "prompt was not started: #{prompt}")
      end

      # {Lineage} writes the :spawn and :message events; the causal-edge and
      # correlation-join reasoning lives there. Memoized rather than built in
      # #initialize only to keep the wiring point within its Metrics budget.
      # Late construction is safe, but no longer because Lineage is pure -- it
      # now carries the adoption count that keeps two live actors' addresses
      # apart. It is safe because this memo is the ONE Lineage a Subagent ever
      # has, so every actor it launches counts off the same sequence; a second
      # Subagent would be a second count.
      #
      # Every {Lineage} event, an actor's lifecycle included, reaches the record
      # through the observer alone. In a chat that is the scribe, which writes
      # it as a {Telemetry::Message} and routes it through the tee to
      # {StatusFeed}'s fleet field; the seam's journal is the same session file,
      # so writing the event there too would record every transition twice.
      def lineage
        @lineage ||= Lineage.new(policy:, log: @log, observer:, lane: isolation.lane.name, twins: @seam.twins,
                                 role: @announces_as.role)
      end

      # Mode fails loudly here: a mistyped mode must not silently fall through
      # to one-shot.
      def seed_config(name, mode, log)
        @name = name
        @mode = MODES.include?(mode.to_sym) ? mode.to_sym : raise(ArgumentError, "bad subagent mode #{mode.inspect}")
        @log = log
        @stops = Stops.new(journal:, lasting: lasting?)
      end

      # Only the run's own spawner is there to resume a stop after the run ends.
      def lasting? = @seam.escalation == [AskHuman::HUMAN]

      def actor_refused
        Tool::Result.error("actor mode cannot be launched from a tool call: a long-lived actor needs " \
                           "the OM-6 supervisor reactor; launch it programmatically via #launch_actor")
      end

      # The parent Timeline, live: the toolset is built before the Agent, so
      # the exe wiring hands a `-> { agent.timeline }` that {Lain.live} calls
      # at the instant of this read rather than at construction.
      def parent_timeline = Lain.live(@seam.parent)

      # The seam's collaborators, passed through untouched -- only
      # {#parent_timeline} needs the thunk-or-value reading above.
      delegate :journal, :telemetry, :observer, :supervisor, :isolation, to: :@seam
    end

    # A subagent as an ordinary tool: possessing it is the authorization to
    # spawn a child Agent whose only trace in the parent's Timeline is its final
    # result, returned as an ordinary `tool_result`. The lineage events, the
    # shared-Store/separate-Timeline split and the transitive ceiling are in
    # docs/devs/architecture.md, "Subagent, Supervisor, and isolation".
    #
    # `Seam#parent` is a live HANDLE (a Timeline, or a `-> Timeline` thunk since
    # the toolset is built before the Agent) -- the one collaborator the render
    # chain cannot supply, because the parent head is only known at the instant
    # of the call. The shared Store rides ON that handle rather than being
    # injected beside it, so the two can never silently desync.
    #
    # The dispatch duck stays the Session a tool receives, which this tool does
    # not read: everything it needs was injected, so the ToolRunner and the
    # Session interface are untouched.
    #
    # {ChildBuilder} owns what a child IS; this class decides WHEN one may spawn
    # -- depth, mode, supervisor presence. On the ceiling, the half worth
    # restating here: a descended copy takes `min(its own, this one - 1)`, so
    # decrementing terminates the chain and `min` keeps a descendant's tighter
    # ceiling from being RAISED, which would be capability escalation.
    class Subagent < Tool
      # Reopened rather than nested mid-body: the split keeps each class body
      # within Metrics/ClassLength instead of loosening it.

      # ONE frozen object, not a fresh `ChainWriter::Null.new` per default:
      # Data's `==` is member-wise, so a per-default instance made
      # `Seam.new(**three) == Seam.new(**three)` FALSE -- a value whose equality
      # depends on which member the caller let default. Sharing is safe because
      # it holds no state.
      #
      # It lives on {Subagent}, not inside the `Data.define` block: a constant
      # written in that block lands in the ENCLOSING module rather than on the
      # Data class, and the block's own constant lookup is lexical from here.
      NO_OBSERVER = EventLog::ChainWriter::Null.new.freeze

      # A spawn seam handed something other than a builder of a child's tool
      # stack. Named, and raised where the seam is built: the likeliest wrong
      # value is a stack or a lone middleware, and both answer `call`, so
      # unrefused they would fail only at the first spawn, deep inside it.
      class NotABuilder < ArgumentError; end

      # A one-shot child whose turn its provider read as malformed -- a tool
      # call written as prose, or a reply that said nothing at all -- has not
      # answered, whatever its text says. It is raised rather than returned so
      # the spawn ends the way every other child that did not answer ends: a
      # `failed` completion naming this class and carrying no "result", which is
      # what keeps it out of every reader of finished work, and an error result
      # for the parent. Which reading it was travels in the message.
      class MalformedAnswer < Error; end

      # The ask-the-human seam a spawn was never taught about: there is no
      # queue and no desktop for a question to reach, at ANY depth an
      # escalation might relay through, so it enrols an {AskHuman::Unattended}
      # rather than a bare {AskHuman} -- the refusal a spawn under it gets is
      # immediate and names why, instead of writing a Q that parks forever
      # with nobody able to see it. The registration stays
      # {AskHuman::Directory::Unheld}: nothing is ever outstanding to route an
      # answer back to.
      #
      # A chat wires the run's own askers, and this is what a spawn seam built
      # outside one gets. {CLI::EpicSubmit::Adjudication} NAMES it
      # rather than taking it from the {Seam} default, because there it is the
      # honest configuration: that command runs out of chat, so its children
      # really do have no queue and no directory anywhere -- which is what
      # {AskHuman::Unattended::NO_MAILBOX} states and why that wording exists.
      # A chat seam getting it by default is the case {Seam#initialize} says is
      # still open.
      #
      # It duplicates what {CLI::Wiring::Askers} would enrol rather than naming
      # that class: a spawn asks for an enrolment, not for the CLI's way of
      # making one.
      #
      # A module rather than an instance, for {NO_OBSERVER}'s equality reason.
      module NoAskers
        # The same two halves {CLI::Wiring::Askers::Enrolled} carries: the
        # child's own asker, and what its lifetime owner `deregister`s.
        Enrolled = Data.define(:asker, :registration)

        # `**` and not `agent:`, because there is nobody to name an asker TO.
        # `text: AskHuman::Unattended::NO_MAILBOX` rather than the class
        # default: this seam was never wired to a queue, which is not what
        # `--non-interactive` means, so the DEFAULT wording (accurate for
        # {CLI::Wiring::Askers#asker_over}'s own case) would state a false
        # reason here.
        def self.enrol(parent, **)
          asker = AskHuman::Unattended.new(parent:, text: AskHuman::Unattended::NO_MAILBOX)
          Enrolled.new(asker:, registration: AskHuman::Directory::Unheld)
        end

        def self.inspect = "Lain::Tools::Subagent::NoAskers"
        def self.to_s = inspect
      end

      # The ceiling one child answer may occupy in the parent's context, in
      # bytes: roughly 4,000 tokens of prose, which is Anthropic's whole minimum
      # cacheable prefix. An answer past it is no longer a result the parent
      # reads alongside its own work -- it IS the parent's turn. And a parent
      # cannot drop a tool_result, so one oversized answer pins occupancy with
      # nothing compactable underneath it, which is the shape a live session was
      # measured stuck in.
      #
      # A FIXED figure, where the thing it protects is not: the harness knows
      # the live window through {ContextWindow}, and 16 KiB is ~2% of a 200k
      # window but about a third of the 8k one a local model is driven at. A
      # window-relative ceiling is the better answer and needs the model in
      # scope here, which a spawn does not have; until then this is deliberately
      # the conservative end, and `bounds:` is injectable for an arm that wants
      # its own.
      ANSWER_BOUND = Tool::Bounds::Artifact.new(limit: 16 * 1024)

      # The one turn past its ceiling a child gets to write its handoff; the main chat gets none.
      GRACE_TURNS = 1

      # How much of a failure's own message may ride into a refusal sentence and
      # an NDJSON line, its notice included. An exception message is unbounded
      # and is written by whatever raised: a provider error carrying a response
      # body, a `JSON::ParserError` echoing its document, a `NoMethodError`
      # inspecting a large receiver. {Epic::Gate::Adjudicator}'s `note` clamps
      # for this reason and at this size -- the head is where the diagnosis is,
      # and the rest is kept in the spill when there is one.
      MAX_FAILURE_REASON = 500

      # Where a parent can go instead when no summary could be delivered.
      # {Tool::Bounds::Artifact#message} refuses to build a refusal without
      # one -- advice naming nowhere to go leaves the model to re-issue the
      # same call and be refused identically.
      NARROWER_ASKS = ["spawn one subagent per part of the task",
                       "ask it for the specific finding you need"].freeze

      # That a child's answer did not fit ("answer_bounded" on the wire):
      # `outcome` is `summarized` when the child's own summary was delivered,
      # `spilled` when the answer was kept in a file at `path` instead, and
      # `floor` when neither could be, with `reason` naming which of the
      # several ways that happened. Journaled for {Tool::SpawnPolicy}'s floor-note
      # reason, which this sits two lines away from at both spawn sites: a
      # decision this consequential must not be legible ONLY as English inside a
      # result the model consumes, or "how often does bounding fire, and how
      # often does it floor" costs a grep over prose.
      AnswerBounded = Data.define(:size, :limit, :outcome, :reason, :path) do
        include Telemetry::Journalable

        # `-@` and not `#freeze`, because interpolation hands back a MUTABLE
        # String and a record must stay `Ractor.shareable?`.
        def initialize(size:, limit:, outcome:, reason: "", path: "")
          super(size:, limit:, outcome: -outcome.to_s, reason: -reason.to_s, path: -path.to_s)
        end
      end

      # The blank line between the sections of a partial report.
      SECTION_GAP = 2

      # The tools whose arguments say what a stopped child looked for.
      SEARCH_TOOLS = %w[grep glob list_files].freeze

      # How {Tools::Bash} opens the result of a command that exited 0.
      CLEAN_EXIT = "exit status: 0\n"

      # A child reviewing one issue's implementation: its reads are journaled
      # under the epic, the issue and the commit its checkout was cut from,
      # which is what the gate reads them back by.
      Reviewing = Data.define(:epic_slug, :issue_id) do
        def initialize(epic_slug:, issue_id:) = super(epic_slug: -epic_slug.to_s, issue_id: -issue_id.to_s)

        # A lease cut from no commit names nothing a gate could match the review to.
        def record(answer, agent, origin, journal)
          return if origin.base.nil?

          journal << Telemetry::ReviewerReads.new(epic_slug:, issue_id:, sha: origin.base, reads: answer.reads(agent))
        end

        def briefing(dir) = dir.nil? ? "" : Changes.new(epic_slug).text(dir)
      end

      # The files an issue's branch changed over its epic's, as the reviewer is told them. The epic's tip is
      # resolved to a sha first, in the checkout and then upstream, because a clone lain cut keeps no refs of
      # its own and reads upstream's objects through alternates.
      class Changes
        CAP = 50

        UNAVAILABLE = "The change list is unavailable: git could not compare this checkout with the epic's branch."

        # @param epic_slug [String]
        def initialize(epic_slug) = @epic_slug = epic_slug

        # @param dir [String] the reviewer's checkout
        # @return [String] empty when nothing changed
        def text(dir)
          git = Isolation::Checkout.of(dir)
          tip = tip_of(git) || tip_of(upstream_of(dir))
          shell = tip && git.run("diff", "--numstat", "-z", "-M", "#{tip}...HEAD")
          return UNAVAILABLE unless shell && Shell::Out.ok?(shell)

          listed(shell.stdout.split("\0"))
        end

        private

        def tip_of(git)
          return unless git

          shell = git.run("rev-parse", "--verify", "--quiet", "refs/heads/#{Isolation::WorkingBranch.epic_name(@epic_slug)}^{commit}")
          shell.stdout.strip if Shell::Out.ok?(shell)
        end

        def upstream_of(dir)
          upstream = Isolation::Clone::Guard.upstream(dir)
          Isolation::Checkout.of(upstream) if upstream
        end

        def listed(tokens)
          lines = entries(tokens)
          return "" if lines.empty?

          shown = lines.first(CAP)
          shown << "and #{lines.size - CAP} more files" if lines.size > CAP
          "These are the files in the change under review:\n#{shown.join("\n")}"
        end

        # A rename is `added removed NUL old NUL new`, any other `added removed path`.
        def entries(tokens)
          lines = []
          lines << counted(tokens) until tokens.empty?
          lines
        end

        def counted(tokens)
          added, removed, path = tokens.shift.split("\t", 3)
          path = "#{tokens.shift} -> #{tokens.shift}" if path.empty?
          added == "-" ? "#{path} (binary)" : "#{path} (+#{added} -#{removed})"
        end
      end

      # A null {Reviewing}, so an answer never asks whether its child reviews anything.
      module Unreviewed
        def self.record(*) = nil
        def self.briefing(*) = ""
      end

      # A child's answer, kept under {ANSWER_BOUND} by asking the CHILD to
      # summarize it. Its context already holds the answer, so that ask is the
      # cheapest summarizer available and the only one that cannot mistake what
      # the answer meant. Neither shape {Tool::Bounds} offers fits alone here:
      # truncating leaves an answer that reads complete and is wrong, and
      # refusing outright throws away work the run has already paid for.
      #
      # Everything it hands back is a real {Response} -- the child's own, with
      # its text replaced -- never a stand-in that answers only `text`. That
      # keeps `stop_reason`, `usage`, `model` and `id` intact for whoever reads
      # the record, keeps the value `Ractor.shareable?` (an interpolated String
      # on a bare Data is not), and leaves {ChildBuilder::Child#answered}'s
      # documented `[timeline, response]` seam a single type.
      #
      # An answer whose summary is still over the ceiling is kept whole by
      # `spill` and handed back as a pointer, for the same two reasons.
      #
      # `reviewing` records what a reviewer read before it answered; a child
      # that reviews no issue records nothing.
      Answer = Data.define(:bounds, :spill, :reviewing) do
        def initialize(bounds: ANSWER_BOUND, spill: Tool::Spill::Null, reviewing: Unreviewed)
          super
        end

        # @param agent [#ask, #timeline] the child that gave the answer, still live
        # @param response [Response] what it answered
        # @param journal [#<<] where the bounding decision is recorded
        # @param origin [Isolation::Lease::Origin] what the child's checkout was cut from
        # @return [Response] the response itself when it fits, else the same
        #   response carrying what the parent is given instead
        def bounded(agent, response, journal: Channel::Null.instance, origin: Isolation::Leases::NO_CUT)
          reviewing.record(self, agent, origin, journal)
          size = response.text.bytesize
          return response if bounds.admits?(size)

          condensed(agent, response, size, journal)
        end

        # The same class is raised with this message, so the lifecycle still
        # records the ceiling as the failure.
        #
        # @param agent [#timeline] the child that was stopped
        # @param message [String] the ceiling's own message, kept first
        # @return [String] the message, the reads that succeeded, the searches
        #   run and the last text block, within the answer's byte bound
        def partial(agent, message)
          events = agent.timeline.to_a
          text = clipped(last_text(events), bounds.limit - message.bytesize - SECTION_GAP)
          room = bounds.limit - [message, text].sum(&:bytesize) - (SECTION_GAP * 3)
          [message, *lists(events, room), text].reject(&:empty?).join("\n\n")
        end

        # A bash command is listed whole, once, when it names a path and exits 0: not every
        # word it names is a file, so it is not split into them.
        #
        # @param agent [#timeline] the child
        # @return [Array<String>] each file a read_file opened, then each such command
        def reads(agent)
          blocks = agent.timeline.to_a.flat_map(&:content)
          calls = blocks.select { |b| b["type"] == "tool_use" }
          read_paths(calls, failed_ids(blocks)) + named_commands(calls, exited_clean(blocks))
        end

        private

        def lists(events, room)
          blocks = events.flat_map(&:content)
          calls = blocks.select { |b| b["type"] == "tool_use" }
          reads = section("Files it read before stopping", read_paths(calls, failed_ids(blocks)), room)
          [reads, section("Searches it ran", search_lines(calls), room - reads.bytesize - SECTION_GAP)]
        end

        def failed_ids(blocks)
          blocks.select { |b| b["type"] == "tool_result" && b["is_error"] }.to_set { |b| b["tool_use_id"] }
        end

        def arguments(call) = call["input"].is_a?(Hash) ? call["input"] : {}

        def read_paths(calls, failed)
          calls.select { |c| c["name"] == "read_file" && !failed.include?(c["id"]) }
               .filter_map { |c| arguments(c)["path"] }.grep(String).uniq
        end

        def exited_clean(blocks)
          blocks.select { |b| b["type"] == "tool_result" && !b["is_error"] && result_text(b).start_with?(CLEAN_EXIT) }
                .to_set { |b| b["tool_use_id"] }
        end

        def result_text(block) = Array(block["content"]).map { |part| part.is_a?(Hash) ? part["text"] : part }.join

        def named_commands(calls, clean)
          calls.select { |c| c["name"] == "bash" && clean.include?(c["id"]) }
               .filter_map { |c| arguments(c)["command"] }.grep(String).select { |command| names_a_file?(command) }.uniq
        end

        # The cwd only places the paths, and only whether there are any is read.
        def names_a_file?(command)
          Shell::Named.of(command, cwd: "/", home: nil).paths.any? { |path| !path.directory && !path.git }
        end

        def search_lines(calls)
          calls.select { |c| SEARCH_TOOLS.include?(c["name"]) }.filter_map do |c|
            args = arguments(c).slice("pattern", "path").values.map(&:to_s)
            "#{c["name"]} #{args.join(" in ")}" unless args.empty?
          end.uniq
        end

        # Lines are kept from the front while they fit, leaving room for the
        # "and N more" line that says the list was cut.
        def section(title, lines, room)
          reserve = "\n- and #{lines.size} more".bytesize
          base = title.bytesize + 1
          return "" if lines.empty? || base + reserve > room

          fits = fitting(lines, room - base - reserve)
          kept = lines.first(fits).map { |line| "- #{line}" }
          kept << "- and #{lines.size - fits} more" if fits < lines.size
          "#{title}:\n#{kept.join("\n")}"
        end

        def fitting(lines, room)
          lines.each_with_object([0]) { |line, sums| sums << (sums.last + "\n- #{line}".bytesize) }
               .drop(1).count { |size| size <= room }
        end

        def clipped(text, room) = text.byteslice(0, [room, 0].max).scrub("")

        def last_text(events)
          blocks = events.select { |e| e.role.to_s == "assistant" }.flat_map(&:content)
          text = blocks.reverse.find { |b| b["type"] == "text" && !b["text"].to_s.strip.empty? }
          text ? "Its last text block:\n#{text["text"]}" : ""
        end

        # ONE further ask, never a loop: a child whose summary is ALSO over the
        # ceiling has shown it will not shrink, and asking again would spend
        # another turn to learn the same thing. Note that one ASK is not one
        # provider call -- the child holds tools and its loop re-seeds its
        # iteration count, so the ask is a whole agentic run under the lease
        # this dispatch is still holding.
        #
        # `StandardError` and not the budget alone: a 429, a 529 or a socket
        # reset from the second ask would otherwise escape and destroy an answer
        # the run has already paid for -- on the one-shot path the completion
        # would record a failed child in place of the answer, and on the actor
        # path the raise lands in `@failure`, so no settled note ever reaches
        # the parent's mailbox. {Lain::Agent}'s own torn-turn rule is the governing
        # one: work that was paid for stays in the record rather than vanishing
        # with the raise. `Async::Stop` is not a StandardError, so cancellation
        # still flows past this untouched.
        def condensed(agent, response, size, journal)
          summary = agent.ask(request(size))
          reason = undeliverable(summary)
          return summarized(response, summary, size, journal) if reason.nil?

          spilled(response, size, reason, journal, summary: finished_summary(summary))
        rescue StandardError => e
          spilled(response, size, "the summarizing ask itself failed -- #{failure(e)}", journal)
        end

        def finished_summary(summary) = (summary.text unless summary.text.empty? || summary.failure)

        # The class leads because it stays diagnostic when the message is cut,
        # and the message is cut because it is written by whatever raised and
        # lands in both a model-facing sentence and a journal line.
        def failure(error) = clamped("#{error.class}: #{error.message}")

        # A cut reason says it was cut, how much of how much it shows, and
        # where the whole is, so its head never reads as the whole of it.
        def clamped(reason)
          size = reason.bytesize
          return reason if size <= MAX_FAILURE_REASON

          outcomes = Tool::Spill::Outcomes.new(kept: ->(paths) { [paths.first, nil] },
                                               unwritable: ->(why) { [nil, why] }, unkept: -> { [nil, nil] })
          path, unkept = spill.keep(reason, nil, outcomes)
          Tool::Bounds::Spilled.new(limit: MAX_FAILURE_REASON, spill:)
                               .handback(head: reason, size:, kept: size, path:, unkept:)
        end

        # Why this summary cannot be delivered, or nil when it can. Ways a second
        # ask succeeds and still has nothing to deliver, each of which would
        # otherwise be published UNDER A NOTE PROMISING A SUMMARY: an empty
        # answer, any failing stop reason, and a summary still over the ceiling.
        # The stop reason is read at all because a sentence cut off mid-word is
        # precisely the silent truncation this whole path exists to avoid, "I
        # decline." labelled as a summary tells the parent the decline IS the
        # answer it asked for, and a prose tool call so labelled hands the
        # parent an envelope as though it were the child's findings. The
        # response's own failure supplies the words, so a new failing reason
        # floors without an edit here.
        def undeliverable(summary)
          text = summary.text
          return "it answered nothing when asked" if text.empty?
          return summary.failure.message if summary.failure
          return if bounds.admits?(text.bytesize)

          "the summary was #{text.bytesize} #{bounds.unit}, over the ceiling too"
        end

        # The parent is TOLD what it is holding. "Shorter than it might have
        # been" and "the child's whole answer" are different claims, and a
        # reader acting on the second while the first is true is the failure
        # this line exists to prevent.
        #
        # So the ceiling governs the SUMMARY, not the delivery: one number then
        # means one thing in the decision and in the sentence a reader is given,
        # at the cost of the note's own hundred-odd bytes riding on top. A
        # summary at exactly the ceiling therefore delivers slightly over it,
        # and a spawn chain compounds that once per hop -- which is the trade,
        # stated, rather than a measurement that quietly disagrees with itself.
        def summarized(response, summary, size, journal)
          journal << AnswerBounded.new(size:, limit: bounds.limit, outcome: :summarized)
          delivered(response, "[summarized by the subagent itself: its full answer was #{size} " \
                              "#{bounds.unit}, over the ceiling of #{bounds.limit}]\n#{summary.text}")
        end

        # The pointer names each file kept and its size and says none of it
        # is shown, so a parent cannot mistake it for the answer itself.
        def spilled(response, size, reason, journal, summary: nil)
          outcomes = Tool::Spill::Outcomes.new(
            kept: ->(paths) { pointed(response, size, reason, paths, journal) },
            unwritable: ->(why) { floor(response, size, unspilled(reason, why), journal) },
            unkept: -> { floor(response, size, reason, journal) }
          )
          spill.keep(response.text, summary, outcomes)
        end

        def pointed(response, size, reason, paths, journal)
          journal << AnswerBounded.new(size:, limit: bounds.limit, outcome: :spilled, reason:, path: paths.first)
          delivered(response, pointer(size, reason, *paths))
        end

        # read_file windows by line and refuses a line over its own limit, so
        # an answer written as one long line is reachable only by bytes.
        def pointer(size, reason, answer, summary = nil)
          kept = ["its full answer, #{size} #{bounds.unit}, is in #{answer}"]
          kept << "its own summary, #{File.size(summary)} #{bounds.unit}, is in #{summary}" if summary
          "[the subagent's answer was over the ceiling of #{bounds.limit} #{bounds.unit} and could not be " \
            "summarized under it (#{reason}), so #{summary ? "neither is" : "it is not"} shown here: " \
            "#{kept.join("; ")}. read_file reads a slice by line, from an offset for a limit of lines; it " \
            "refuses a line over #{ReadFile::LINE_LIMIT} bytes, so take such a line by bytes with bash " \
            "instead: tail -c +START FILE | head -c COUNT.]"
        end

        def unspilled(reason, why) = "#{reason}; keeping it in a file failed too -- #{clamped(why)}"

        # No summary could be delivered, so none is promised. The sentence is
        # {Tool::Bounds::Artifact}'s own refusal: it names the size and the
        # ceiling, says WHICH way the summarizing failed, and offers somewhere
        # to go.
        #
        # `#message`'s SIGNATURE takes no content, which is what keeps the
        # answer's own bytes out. It is not what keeps this sentence bounded:
        # `subject:` is prose {Tool::Bounds} states it deliberately does not
        # police, and `reason` is the one part of it that is not a fixed string.
        # So every reason reaching here is bounded before it arrives -- four
        # are literals, a fifth is a literal plus a byte count, the sixth is
        # clamped by {#failure}, and the seventh is one of those six plus a
        # spill failure clamped by {#unspilled}. A floor that blew through the
        # ceiling it enforces would be the exact hazard {Tool::Bounds.ceiling}
        # names: a message that echoes its argument hands the model the bytes
        # a refusal exists to withhold.
        def floor(response, size, reason, journal)
          journal << AnswerBounded.new(size:, limit: bounds.limit, outcome: :floor, reason:)
          delivered(response, bounds.message(subject: "the subagent's answer, which could not be " \
                                                      "summarized (#{reason})", size:, narrower: NARROWER_ASKS))
        end

        # The child's own Response, carrying what the parent is given in place
        # of the text it gave. `Data#with` re-runs {Response}'s own constructor,
        # so the content comes back normalized and deeply frozen.
        def delivered(response, text) = response.with(content: [{ "type" => "text", "text" => text }])

        # The child is told the size, the ceiling and what to keep: a bare
        # "shorten it" invites a summary of the narration rather than of the
        # findings, which is the half the parent spawned it for.
        def request(size)
          "Your answer was #{size} #{bounds.unit}, over this harness's ceiling of #{bounds.limit} for a " \
            "subagent's answer, so it was not delivered to the agent that spawned you. Answer again under " \
            "that ceiling: keep every conclusion and every fact you were asked for, and drop the narration " \
            "of how you reached them. Reply with that shorter answer alone."
        end
      end

      # ONE shared, frozen collaborator, not a fresh one per spawn: it holds
      # the ceiling and a spill that keeps nothing, so there is no per-spawn
      # state for one to carry. The default a tool takes, and injectable past it.
      ANSWER = Answer.new

      # Where a one-shot child starts: a new conversation over its task.
      Fresh = Data.define(:prompt) do
        def base(prefix, parent) = prefix.base_timeline(parent:, store: parent.store)
        def run(agent, on_stream_started) = agent.ask(prompt, on_stream_started:)
        def resumed = nil
        def briefed(text) = text.empty? ? self : with(prompt: "#{prompt}\n\n#{text}")
      end

      # A one-shot child that stopped before it answered, kept so a resume can carry it on: the head
      # it stopped at, the spawn it ran under, and what it was built and lent with. Its conversation
      # is already on the shared Store, so a resume sends nothing of it again.
      Stopped = Data.define(:label, :spawn, :head, :prompt, :builder, :announced, :scope, :lease, :parent) do
        def base(_prefix, parent) = Dag::Factory.timeline(head_digest: head, store: parent.store)
        def run(agent, on_stream_started) = agent.run(on_stream_started:)
        def resumed = self
        def briefed(_text) = self

        # A kept directory is lent again; any other child leases as a fresh spawn would.
        #
        # @raise [Kept::Refused] when the kept directory is gone
        def relet = scope.respond_to?(:relet) ? scope.relet : lease
      end

      # One model-facing spawner over several roles, the role named PER CALL
      # from a set fixed where this is built. {Subagent} fixes one role at
      # construction, which is what keeps a capability out of the model's
      # hands; here the set is still fixed there, and the only thing the model
      # chooses is which of them to spend -- so an orchestrator can hand the
      # implementing to a child that writes and the reviewing to one that
      # cannot, without either being a role the model invented.
      #
      # The roles ride the schema as an enum, so the model is shown exactly the
      # set a call may name, and a name outside it comes back as an ordinary
      # is_error result rather than a raise.
      class Choice < Tool
        # The task, and which role is to carry it out. Both are the model's to
        # write; which roles exist is not. {Tasked} comes first so `prompt`
        # still precedes `role` in the rendered schema.
        class Input < Subagent::Input
          field :role, :string, required: true,
                                description: "Which of the roles on offer the subagent takes."
        end

        input_model Input

        # The ceiling a child's answer is held to is the chosen spawner's own,
        # named here because that answer passes through this tool untouched.
        ANSWER_BOUND = Subagent::ANSWER_BOUND

        # @param spawners [Hash{#to_s => Subagent}] one spawner per role on offer
        def initialize(spawners)
          super()
          @spawners = spawners.to_h { |role, spawner| [role.to_s, spawner] }.freeze
          @spawners.each { |role, spawner| spawner.offered_as(role) }
        end

        # The model calls this "subagent" whatever roles it offers, so a role
        # added or dropped never changes the tool's name in a rendered schema.
        def name = Subagent::NAME

        def description
          "Spawns a subagent in the role you name (#{roles.join(" or ")}) to carry out `prompt` on " \
            "its own, with that role's tools and its own conversation, and returns only its final " \
            "answer. Use it to fan out a self-contained subtask to the role that fits it: research, " \
            "implementing or review.#{CHECKOUT}#{role_tools_note}"
        end

        # Every member attenuates from the same floor.
        def attenuates_from = @spawners.each_value.first.attenuates_from

        # The first member's seam; another member's can differ in the requester its tools ask under.
        def seam = @spawners.each_value.first.seam

        def input_model = @spawners.each_value.any? { |spawner| keeps?(spawner) } ? Keeping : Input

        # @return [Array<String>] the roles on offer, in the order they were given
        def roles = @spawners.keys

        # @param role [#to_s] one of {#roles}
        # @return [Subagent] that role's spawner
        def [](role) = @spawners.fetch(role.to_s)

        def input_schema
          schema = super
          role = schema.fetch("properties").fetch("role").merge("enum" => roles)
          schema.merge("properties" => schema.fetch("properties").merge("role" => role))
        end

        # ASKED of what it holds rather than asserted: every call delegates to
        # one spawner, so this tool is exactly as parallel-safe as the spawners
        # on offer. Restating {Subagent#parallel_safe?}'s `true` would have gone
        # on claiming it for a spawner wired to answer otherwise.
        def parallel_safe? = @spawners.each_value.all?(&:parallel_safe?)

        # @param restored [Array<Telemetry::ChildStopped>] each restored under the role it stopped in
        # @return [self]
        def restore(restored)
          @spawners.each_value { |spawner| spawner.restore(restored) }
          self
        end

        # Each spawner descends as its own, so every role on offer is capped at
        # the child's ceiling exactly as a lone spawner would be.
        def descend(parent:, escalation:, holder:, bounds: NO_BOUNDS, spend: Budget::Shared::Null, lend: NoLend)
          self.class.new(@spawners.transform_values do |spawner|
            spawner.descend(parent:, escalation:, holder:, bounds:, spend:, lend:)
          end)
        end

        protected

        def perform(input, invocation)
          return refused(input.role) unless @spawners.key?(input.role)
          return no_lease(input.role) if input.attributes["extends"] && !keeps?(@spawners.fetch(input.role))

          @spawners.fetch(input.role).call(input.attributes.except("role").compact, invocation)
        end

        private

        def role_tools_note
          notes = @spawners.filter_map do |role, spawner|
            "#{role} can use only #{spawner.policy.only.join(", ")}" unless spawner.policy.only.empty?
          end
          notes.empty? ? "" : " #{notes.join("; ")}."
        end

        def keeps?(spawner) = spawner.input_model <= Subagent::Kept::Input

        def no_lease(role)
          keepers = @spawners.select { |_, spawner| keeps?(spawner) }.keys
          Tool::Result.error("role #{role} takes no extends; only #{keepers.join(", ")} keeps a lease")
        end

        def refused(role)
          Tool::Result.error("no #{role.inspect} role is on offer here; name one of #{roles.join(", ")}")
        end
      end

      # The isolation a seam was never taught about: the shared-process
      # baseline, so a spawn over an unwired seam resolves its paths exactly
      # where it did before a lease was ever taken.
      #
      # Shared for {NO_OBSERVER}'s equality reason, and NOT frozen for a reason
      # of its own: it owns a worker-id sequence, and a frozen counter cannot
      # count. Sharing one sequence across every unwired seam costs nothing --
      # {Isolation::Null} ignores the id it is handed.
      NO_ISOLATION = Isolation::Leases.new

      # Config::Middleware has no value equality, so a fresh empty would make 2
      # unconfigured seams compare unequal.
      NO_MIDDLEWARE = Config::Middleware.empty

      # The cell of a spawner no policy confines: one nothing reads, so a lease taken into it is no one's.
      NO_BOUNDS = -> { Sensitivity::Bounds::Cell.new(Sensitivity::Bounds::NONE) }

      # Paths outside the project lent read-only to a spawner's children, and the one rule that refuses any.
      # Shared by every copy of the spawner, so a refusal is journaled once however many children are lent it.
      class Lend
        # @param paths [Array<String>] absolute
        # @param journal [#<<] where a refused path is journaled
        def initialize(paths, journal:)
          @paths = paths.uniq.freeze
          @lending = Sensitivity::Bounds::Lending.new(journal:)
        end

        # @return [Array<String>]
        attr_reader :paths

        def empty? = @paths.empty?

        # @param policy [Sensitivity::Policy] the session's, which the child's stack cuts its bounds from
        # @param worker_env [WorkerEnv] the child's
        # @return [WorkerEnv] carrying the bounds its stack would cut it, joined with each path not refused
        def over(policy, worker_env)
          roots = [policy.root, worker_env.checkout || worker_env.cwd]
          refused = @lending.refused(@paths, home: policy.home, roots:, classifier: policy)
          lent = Sensitivity::Bounds.of(reads: @paths - refused.keys, facts: policy.file_facts)
          worker_env.with(bounds: Sensitivity::Policy.bounds_for(policy, worker_env) | lent)
        end
      end

      # What a spawner lends when nothing is.
      module NoLend
        def self.paths = [].freeze

        def self.empty? = true
      end

      # The scope of a seam no board confines.
      module UNSCOPED
        def self.current = Session::Unconfined
      end

      # What a spawner with no place of its own to give a child offers: just
      # the task, and a child that leases as the run's isolation says.
      module Unkept
        UNLEASED = -> { Session::Unconfined }

        def self.input_model = Input

        def self.lease_for(_extends) = UNLEASED

        # A plan-scope child's spike, kept by the scope that lent it rather than by this spawner. One
        # gone since took the child's work with it, so the resume is refused.
        #
        # @param dir [String]
        # @param cwd [String, nil] where in it the child worked; `dir` itself when nil
        # @param units [Sandbox::Units] the sandbox units the spike's commands run in
        # @return [Kept::Reopened]
        def self.reopened(dir, cwd: nil, units: Sandbox::Units::NONE)
          Kept::Reopened.at(dir, cwd:, reminder: format(Kept::RESUMED, dir: cwd || dir), units:,
                                 refusal: "its spike, #{dir}, is gone, so its work cannot be resumed")
        end

        # @param units [Sandbox::Units] the sandbox units a reopened spike's commands run in
        # @return [Sandboxed] this spawner's place, reopening spikes into those units
        def self.on(units) = Sandboxed.new(units:)

        # {Unkept}, whose resumed children run in a sandbox unit of their own, as a fresh one's do.
        Sandboxed = Data.define(:units) do
          def input_model = Unkept.input_model

          def lease_for(extends) = Unkept.lease_for(extends)

          def reopened(dir, cwd: nil) = Unkept.reopened(dir, cwd:, units:)
        end
      end

      # Where a researcher works: a directory of its own, KEPT after it ends,
      # since what it wrote there is the only copy of its findings. A scratch
      # directory by default; with `extends`, a spike of a git repository inside
      # the project or a related directory, checked out on a `lain/plan/<key>`
      # branch of its own, so whatever it commits lands on that branch. The key
      # is a fresh random one per spawn and never a worker id, because an owned
      # branch that already exists is reused, and 2 researchers must never
      # share one.
      #
      # Both live under lain's state home, per project, rather than the
      # temporary root a reboot clears, and outside the fleet's worktree root,
      # so {Isolation::Gc} never reaps a clean spike once its chat has exited.
      # Nothing here releases a lease either: a release removes a clean
      # worktree and deletes a branch nothing committed on, which is exactly
      # what kept means not to do.
      class Kept
        EXTENDS = "A git repository inside the project or one of its related directories. The subagent works " \
                  "in a new worktree of it on a branch of its own; without it, in an empty scratch directory. " \
                  "Under plan scope it is still checked, but the subagent works in the plan's spike instead."

        # A lease never holds the project itself, and a task names its files
        # relative to the project, so the child is told where to read them.
        PROJECT = "The project is at %<root>s; read its files by absolute path."

        SCRATCH = "Your working directory is %<dir>s, an empty scratch directory of your own that is kept after " \
                  "you finish, and a write outside it is refused. #{PROJECT}".freeze

        RESUMED = "Your working directory is %<dir>s, where you worked before you stopped, kept since; a write " \
                  "outside it is refused."

        SPIKE = "Your working directory is %<dir>s, in a new worktree of %<repo>s checked out on the branch " \
                "%<branch>s, which keeps what you commit after you finish, and a write outside it is refused. " \
                "#{PROJECT}".freeze

        # An `extends` naming no repository the researcher may work in.
        class Refused < Error; end

        # One lease's records, keyed by its directory, since no worker id
        # names a researcher's lease.
        Recorded = Data.define(:journal, :origin, :backend) do
          def call(kind)
            journal << Telemetry::IsolationLease.new(kind:, worker_key: "research.#{File.basename(origin.path)}",
                                                     backend:, **origin.to_h)
          end
        end

        # The child's scope, whose lend records the lease kept when the child
        # ends however it ends, since nothing releases a kept lease.
        class Confined < Session::Confined
          # @param worker_env [WorkerEnv] the lease's environment, naming its
          #   directory as the checkout
          # @param reminder [String] what the model is told about where it is
          # @param kept [#call] records the lease kept
          # @param listing [#call] the files the child wrote, as text; empty for none
          # @param acquired [#call] records the lease acquired again, for a resume
          # @param units [Sandbox::Units] the sandbox units the directory's commands run in
          def initialize(worker_env:, reminder:, kept:, listing: -> { "" }, acquired: -> {}, units: Sandbox::Units::NONE)
            @kept = kept
            @units = units
            @listing = listing
            @acquired = acquired
            super(worker_env:, reminder:)
          end

          def lend(leases) = Lent.new(lent: super, kept: @kept, listing: @listing, units: @units)

          # This directory, for a resume of the child that stopped in it. Checked now, as an
          # `extends` is, so a resume whose directory is gone starts no child.
          #
          # @return [#call] answering this scope, its lease recorded acquired again
          # @raise [Refused] when the directory is gone
          def relet
            raise Refused, Kept.refused(root) unless File.directory?(root)

            -> { tap { @acquired.call } }
          end
        end

        # A kept directory a restarted run lends a resumed child again, confined to it as it was.
        # Opened only when the resume asks, so a directory gone since refuses that resume alone.
        Reopened = Data.define(:confined) do
          # @param dir [String] the directory the stopped child was confined to
          # @param cwd [String, nil] where in it the child worked; `dir` itself when nil
          # @param reminder [String] what the model is told about where it is
          # @param recorded [#call] `kind -> void`, records the lease kept or acquired
          # @param listing [#call] the files the child wrote, as text; empty for none
          # @param refusal [String] why a resume is refused when the directory is gone
          # @param units [Sandbox::Units] the sandbox units the directory's commands run in
          # @return [Reopened]
          def self.at(dir, reminder:, cwd: nil, recorded: ->(_kind) {}, listing: -> { "" }, refusal: Kept.refused(dir),
                      units: Sandbox::Units::NONE)
            new(confined: lambda do
              Confined.new(worker_env: WorkerEnv.new(cwd: cwd || dir, env: ENV.to_h, checkout: dir), reminder:,
                           listing:, kept: -> { recorded.call(:kept) }, acquired: -> { recorded.call(:acquired) },
                           units:)
            rescue SystemCallError
              raise Refused, refusal
            end)
          end

          # @return [#call] answering the directory's {Confined} scope, its lease recorded acquired again
          # @raise [Refused] when the directory is gone
          def relet = confined.call.relet
        end

        # @param dir [String] where a stopped child worked
        # @return [String] why it cannot be resumed there
        def self.gone(dir) = "its directory, #{dir}, is gone"

        # @param dir [String]
        # @return [String] the refusal of a resume in that directory
        def self.refused(dir) = "#{gone(dir)}, so it cannot be resumed"

        # What the parent is told beside the handback: the files the child left.
        Written = Data.define(:report, :listing) do
          def summary
            files = listing.call
            [report.summary, (files.empty? ? "" : "files written:\n#{files}")].reject(&:empty?).join("\n\n")
          end
        end

        # A lent checkout whose every hold ends by recording the lease kept, and runs in a sandbox unit of its own.
        Lent = Data.define(:lent, :kept, :listing, :units) do
          def lane = lent.lane

          def hold(role, **)
            held = lent.hold(role, **) do |worker_env, *rest|
              units.holding(leased(worker_env), worker_env, shield: Sandbox::Units::SHIELD) { |env| yield env, *rest }
            end
            held.with(report: Written.new(report: held.report, listing:))
          ensure
            kept.call
          end

          private

          def leased(worker_env)
            Isolation::Lease.new(worker_env:, origin: Isolation::Lease::Origin.new(path: worker_env.checkout))
          end
        end

        # A subclass rather than a field on the shared one: the schema is a cache
        # key, and only a spawner that leases its child a place takes `extends`.
        class Input < Subagent::Input
          field :extends, :string, description: EXTENDS
        end

        # The {Choice} input when a member keeps its child's lease: defined here
        # because EXTENDS is, and only such a choice takes `extends`.
        Choice::Keeping = Class.new(Choice::Input) do
          field :extends, :string, description: EXTENDS
        end

        # @param paths [Paths]
        # @param root [String] the project root
        # @return [String] where the project's researchers' leases are kept
        def self.home(paths, root) = paths.container("research", key: paths.project_hash(root))

        # @param root [String] the project root, where an `extends` may lie
        # @param paths [Paths] the state home leases are kept under, and what
        #   bounds the search for a spike's repository
        # @param related [#call] `path -> Boolean`, whether the path is a
        #   related directory or lies under one
        # @param scratch [Isolation::Scratch] where a researcher with no
        #   `extends` works
        # @param journal [#<<] where each lease's {Telemetry::IsolationLease}
        #   records land, as a fleet lease's do
        # @param units [Sandbox::Units] the sandbox units each lease's commands run in
        def initialize(root:, paths:, related:, journal: Channel::Null.instance, units: Sandbox::Units::NONE,
                       scratch: Isolation::Scratch.new(root: File.join(Kept.home(paths, root), "scratch"),
                                                       prefix: "research-"))
          @root = File.expand_path(root)
          @paths = paths
          @related = related
          @journal = journal
          @units = units
          @scratch = scratch
        end

        def input_model = Input

        # Checked now, so a refused `extends` starts no child; leased only when
        # called, so a spawn that is lent a checkout cuts nothing.
        #
        # @param extends [String, nil] as the model wrote it
        # @return [#call] answering the child's {Session::Confined} scope
        # @raise [Refused]
        def lease_for(extends)
          return method(:scratched) if extends.to_s.empty?

          dir = admitted(extends)
          repo = repository(dir)
          spike = Isolation::Spike.new(repo_root: repo, cwd: dir,
                                       root: File.join(Kept.home(@paths, @root), "worktrees"))
          -> { spiked(spike, repo) }
        end

        # @param dir [String] the directory a stopped researcher was confined to, as its stop recorded it
        # @param cwd [String, nil] where in it the researcher worked, as its stop recorded it
        # @return [Reopened] that directory with the same working directory and confinement, its lease
        #   journaled under the backend that first leased it
        def reopened(dir, cwd: nil)
          spike = spike?(dir)
          backend = spike ? Isolation::Spike : Isolation::Scratch
          record = Recorded.new(journal: @journal, origin: Isolation::Lease::Origin.new(path: dir),
                                backend: backend.name)
          Reopened.at(dir, cwd:, reminder: format("#{RESUMED} #{PROJECT}", dir: cwd || dir, root: @root),
                           recorded: record, listing: spike ? -> { "" } : listed(dir), units: @units)
        end

        private

        def confined(lease, from, listing: -> { "" })
          record = Recorded.new(journal: @journal, origin: lease.origin, backend: from.class.name)
          record.call(:acquired)
          Confined.new(worker_env: lease.worker_env, reminder: yield(lease.worker_env), listing:,
                       kept: -> { record.call(:kept) }, acquired: -> { record.call(:acquired) }, units: @units)
        end

        # A scratch directory names what was written in it, as {#scratched} does; a spike's commits say that.
        def listed(dir)
          lease = Isolation::Lease.new(worker_env: WorkerEnv.new(cwd: dir, env: {}),
                                       origin: Isolation::Lease::Origin.new(path: dir))
          -> { @scratch.release(lease) }
        end

        # Under either spelling of the root, since a stop records the directory by its real path.
        def spike?(dir)
          root = File.join(Kept.home(@paths, @root), "worktrees")
          [root, File.directory?(root) ? File.realpath(root) : root].any? { |spelling| Landing.under?(dir, spelling) }
        end

        def scratched
          lease = @scratch.acquire
          confined(lease, @scratch, listing: -> { @scratch.release(lease) }) do |env|
            format(SCRATCH, dir: env.cwd, root: @root)
          end
        rescue Isolation::Scratch::Unwritable => e
          raise Refused, e.message
        end

        def spiked(spike, repo)
          lease = spike.attached(spike.acquire)
          confined(lease, spike) { |env| format(SPIKE, dir: env.cwd, repo:, branch: lease.origin.branch, root: @root) }
        end

        # Both sides by real path, so a link cannot carry a researcher out.
        def admitted(extends)
          dir = File.realpath(File.expand_path(extends, @root))
          return dir if Landing.under?(dir, File.realpath(@root)) || @related.call(dir)

          raise Refused, "extends #{extends.inspect} is neither inside the project #{@root} nor a related directory"
        rescue SystemCallError, ArgumentError
          raise Refused, "extends #{extends.inspect} names no directory"
        end

        def repository(dir)
          nearest = Project::Repository.nearest(dir, paths: @paths, home: @paths.home_or_nil)
          raise Refused, "extends #{dir} is not in a git repository" unless nearest.found?
          raise Refused, "extends #{dir} is in #{nearest.path}, which has no commit to cut a worktree from" unless
            committed?(nearest.path)

          nearest.path
        end

        def committed?(repo)
          Shell::Out.ok?(Isolation::Checkout.of(repo).run("rev-parse", "--verify", "--quiet", "HEAD^{commit}"))
        end
      end

      # What a child renders through, read off its parent at the instant of the
      # spawn: the parent's held compaction cuts, and a compaction Source of
      # the parent's arm to hold them. The child's chain stays the raw fork, so
      # its lineage, its session-file records and its questions' address are
      # what they always were; only what it renders changes.
      #
      # A child whose chain holds no cut of the parent's arm gets what a child
      # always got, and no Source: there is nothing to inherit, and a Source
      # would start compacting a child that never did. The cuts are a frozen
      # snapshot, so a cut the parent commits later never reaches it.
      class ParentView
        # @param session [Session] the parent's, whose cuts are read at spawn
        # @param arm [String] the name of the arm the source collapses under,
        #   the only arm whose cuts it holds
        # @param source [#call] builds a fresh compaction Source of that arm,
        #   one per child, since a Source is run state
        def initialize(session:, arm:, source:)
          @session = session
          @arm = arm
          @source = source
          freeze
        end

        # @param base [Ext::Timeline] where the child starts
        # @param worker_env [WorkerEnv] the child's environment
        # @param scope [Session::Unconfined, Session::Confined] where the
        #   child's tools are confined to
        # @param steps [#<<] where the child's step changes are shown
        # @return [Array(#context_for, Session)] the child's pipeline source and
        #   its session
        def call(base:, worker_env:, scope:, steps:)
          cuts = @session.compaction_cuts
          return None.call(worker_env:, scope:, steps:) unless cuts.reverse_each.any? { |cut| holds?(cut, base) }

          [@source.call, Session.new(worker_env:, scope:, seeded_cuts: cuts, steps:)]
        end

        private

        def holds?(cut, base) = cut.strategy == @arm && base.include?(cut.head)

        # The view of a spawn whose parent no compaction reaches: a grandchild,
        # or a spawn built with no parent session to read.
        module None
          def self.call(worker_env:, scope:, steps:, **)
            [Agent::PipelineSource::Null, Session.new(worker_env:, scope:, steps:)]
          end
        end
      end

      ModelChoice = Data.define(:model, :declared_by) do
        # Interned HERE and not in {.of}, because `.new` and `#with` go nowhere
        # near that factory: a member left as the caller's String is reachable
        # mutable state, and a later `<<` on it would follow the value into the
        # bound Context. Deep freezing belongs on the path every construction
        # takes.
        def initialize(model:, declared_by:)
          super(model: -model.to_s, declared_by: -declared_by.to_s)
        end

        # `context` bound to this model, refused FIRST: a provider that says it
        # has not got the model answers before the child's first ask, so nothing
        # is spent on a model nobody can serve. TOKENS, not records -- the
        # `:spawn` is already written by then ({Subagent#spawn_one_shot} records
        # it before it builds the child), so a refusal leaves that spawn and a
        # failed completion on the Store.
        #
        # THE REFUSAL IS NARROWER THAN IT READS. Only a flat denial refuses, and
        # {Provider#serves?} answers UNKNOWN wherever there is no endpoint to
        # ask -- today every provider but ollama with model metadata. So an
        # anthropic run invoking a skill that names an ollama tag is NOT caught
        # here: the name goes out and comes back as a vendor error naming
        # neither the skill nor the declaration. Widening that means giving the
        # other providers something to answer from, which is theirs, not this
        # value's.
        #
        # AND THE RUNNER KNOBS ARE NOT REBOUND. `--num-ctx` rides
        # `Lain::Context#extra` verbatim, cleared at launch against the RUN model's
        # trained maximum ({CLI::Backend::NumCtx#refuse_above_trained}), so a
        # child bound to a smaller model carries a number validated for a larger
        # one. Binding a model here changes the model and nothing else.
        def bind(context, provider:)
          raise ModelChoice::Unserved, unserved(provider) if provider.serves?(model).not_served?

          context.with_model(model)
        end

        # A choice that names a model is the more specific one, so it keeps itself.
        #
        # @param _fallback [#bind] the choice that applies when none was made
        # @return [ModelChoice] self
        def or(_fallback) = self

        private

        def unserved(provider)
          "#{declared_by} names model #{model.inspect}, and #{provider.class} says it does not serve it. " \
            "One run holds one provider, so a model outside that provider's namespace can never be spawned " \
            "against here: name a model this provider serves, or run the arm under the provider that has it"
        end
      end

      # WHICH model this one child runs under, when somebody other than the run
      # itself named it: a skill's front-matter, or a caller that picked one for
      # a spawn it is making. It binds the child's Context and nothing else, so
      # the parent's own model, and every sibling's, is untouched.
      #
      # A DECLARED preference is not a ROUTED decision, which is why this is not
      # {Oracle::Router}: the router reads a task at spawn time to answer "which
      # model suits THIS work", while a declaration was written down before any
      # task existed and has no question left to ask. Routing one through the
      # other would spend a call re-deriving an answer already on disk.
      class ModelChoice
        # Reopened for the trap a constant inside the `Data.define` block hits:
        # it would land on {Subagent} rather than here, and the one docstring
        # YARD keeps is the reopen's.

        # A declared model the run's provider says it has not got.
        class Unserved < Error; end

        # Nobody named a model, so the child keeps whatever the run's Context
        # factory hands it. Frozen and shared -- it holds no state, and a spawn
        # site asking it `bind` is what keeps `if model` out of all three.
        # `**` swallows the `provider:` a real choice refuses against: there is
        # nothing to refuse, so there is nothing to name it.
        #
        # It answers the two READERS as well as `bind`, blank for both: a caller
        # logging which model a spawn got is the next thing to want, and a Null
        # that answered only `bind` would send the first such reader to write
        # the type test this object exists to prevent.
        Null = Class.new do
          def bind(context, **) = context
          def or(fallback) = fallback
          def model = ""
          def declared_by = ""
        end.new.freeze

        # The choice, or {Null} when no name was given. Blank is unset for
        # {Bench::SpawnSeam}'s reason: a blank model has not been chosen, and
        # binding it would render a Request naming the empty string.
        #
        # @param model [String] the model name, as declared
        # @param declared_by [String] who named it, for the refusal to cite
        # @return [#bind] this choice, or {Null} when the name was blank
        def self.of(model, declared_by:)
          Blankness.blank?(model) ? Null : new(model:, declared_by:)
        end
      end

      # The room an agent has left to grant a child ({Lain::Agent#room}). Depth is
      # how many levels it may still spawn below itself.
      module Holder
        # @param depth [Integer, nil] how many levels below the holder may spawn
        # @return [Budget::Ceilings] unlimited in every kind but depth
        def self.at(depth) = Budget::Ceilings::UNLIMITED.with(depth:)

        # A holder no agent stands behind: one level of children, as a spawner
        # wired with no room of its own has always had.
        ROOT = at(1)

        # @param agent [#call] answers the holding {Lain::Agent}, late-bound because
        #   the union a holder spawns from is built before the Agent is
        # @return [Proc] answering that agent's room at each read
        def self.of(agent) = -> { agent.call.room }
      end

      # What a child spawn is built OVER: the collaborators every spawn needs
      # and no single spawn chooses. Three adopters ({Subagent},
      # {ChildBuilder}, {Skill::RoleSpawn}) took them as loose keywords, so a
      # new collaborator meant four edits that could be three-quarters done;
      # as one value it is one member and one wiring line.
      #
      # It nests HERE, under the class all three adopters build, and not as a
      # top-level `Lain::Spawn::Seam` -- that would sit a hand's breadth from
      # {Bench::SpawnSeam}, a DIFFERENT duck
      # (`call(journal:, **spawn_opts) -> Agent`).
      #
      # `toolset` is deliberately NOT a member: each adopter attenuates over a
      # different base union, so it is per-caller state, not shared seam state.
      #
      # Frozen like every Data, but NOT `Ractor.shareable?` and not aspiring to
      # be: `context_factory` and `tool_middleware` are callables, a provider is
      # a live client, and `parent` is a thunk or a Timeline. A new member
      # should say which direction it moves that claim; the current ones move it
      # nowhere new. This bundles collaborators -- it is not a value in the
      # {Ext::Event}/{Canonical} sense.
      Seam = Data.define(:provider, :context_factory, :parent, :tool_middleware, :journal, :telemetry, :display_channel,
                         :supervisor, :observer, :askers, :isolation, :escalation, :scope, :attachments, :middleware,
                         :twins, :holder, :spend, :bounds, :command, :context_window, :before_effect,
                         :call_sources, :known_paths) do
        # Everything after `tool_middleware` defaults to its Null object. The
        # first four stay required, so Data's own missing-keyword error is the
        # loud failure, unwritten.
        #
        # `tool_middleware` has no default and no named Null in lib/: a child's
        # tools run behind the stack this builds -- the guards AND the gate --
        # and a defaulted one is how a production spawn would run ungated while
        # nothing said so. So it is refused unless it can build one at all.
        #
        # It is a builder, `call(worker_env)`, called once per child as
        # that child is built, because a chat's stack reads a board that does
        # not exist yet when this seam does ({Approval::ToolGuard::Spawned}), and
        # because a stack is mutable, so one shared between children would let
        # a `#use` on one reach them all. The environment is what tells a guard
        # where a child leased into a checkout of its own writes. Who the child
        # is, what it was spawned to do and its spawn ride the origin of each
        # call it makes ({CallContext::Origin}), not the builder. It may also answer
        # `holding(cell)`, the builder over the cell its spawner grows as it leases.
        #
        # `askers` wants the same treatment and does not yet have it: its
        # default is {NoAskers}, so a chat seam assembled with no askers takes
        # a human question it can never park and never route an answer back
        # to, and says nothing about it. Requiring the keyword was tried and
        # reverted: 45 spec construction frames across 10 files build this
        # Data with the loose members, so it cannot be required until they
        # build it through one factory; {CLI::Wiring::ToolsetBuild} -- the
        # only production constructor -- requires its own.
        #
        # `telemetry` is where a record the live views fold goes -- the tee a
        # chat's approval gate journals to -- and never `journal`, the session
        # file alone. A child that did not answer names the question it left
        # parked consumed there, or the inbox lists it for the rest of the run.
        #
        # `display_channel` is the run's own display channel, which a child's writes
        # are reported to; never `journal`, which is the session file. Not
        # `display`, which would shadow Kernel#display.
        #
        # `escalation` defaults to `[AskHuman::HUMAN]`: absent a spawn, `parent`
        # IS the run's own chat, so a question asked FROM it need go no further
        # once it is addressed there. A seam a spawn built over
        # ({ChildBuilder#own_chain}) replaces this with whatever `parent`'s OWN
        # further hops are, so a grandchild's relay carries the whole road
        # rather than only its immediate parent's name.
        #
        # `scope` answers `#current`, the session scope children are spawned
        # into; a chat reads its board's. Unscoped by default, since only a
        # board can enter plan scope.
        #
        # `attachments` is the run's ONE {Lain::Attachment::Store}, and it rides
        # HERE rather than on {ChildBuilder} for the reason `parent` does: a
        # grandchild inherits the seam verbatim ({ChildBuilder#config}), and a
        # subtree resolving a picture out of a second directory is the failure
        # this member exists to make unrepresentable. Its Null is loud, so a
        # spawn seam nobody wired a store into refuses the picture it cannot find
        # instead of sending the address as if it were one. It moves the
        # shareability claim above nowhere: a {Lain::Attachment::Store} freezes
        # itself at construction and its Null is a module, so both are shareable
        # already.
        #
        # `twins` is the session's count of identical one-shot spawns, and rides
        # the seam because a role spawn builds a Subagent, and so a {Lineage},
        # per call. Its Null makes each writer count alone.
        #
        # `middleware` is the configured registrations, and rides the seam for
        # the reason `attachments` does: a grandchild inherits the seam verbatim,
        # so the whole subtree is configured alike. It holds recipes, not
        # instances: each child builds its own members from it.
        #
        # `holder` is the room the spawning agent has left, as {Budget::Ceilings}
        # or a thunk answering them, read at each spawn. A child's ceilings are
        # this attenuated by the role's request. It is late-bound for `parent`'s
        # reason, and a descended copy rebinds it to the child ({Holder.of}).
        #
        # `spend` is the holder's {Budget::Shared}, or a thunk answering it:
        # where a child's token grant is reserved and its spend settles.
        #
        # `command` is the skill line the holder is running, or a thunk answering it: a child's payments
        # are made under it, read when the child is built.
        #
        # `before_effect` is the parent's {Agent::BeforeEffect}, carried so a child's call with
        # side effects runs the same hooks the parent's does; a grandchild inherits it with the seam.
        #
        # `known_paths` is the {Sensitivity::KnownPaths} a child's tool-call line shows whole, or a thunk answering
        # it, since the chat's board does not exist yet when this seam does.
        #
        # `call_sources` is where a call's grants and marks are read from, the chat's own, so a child's call reads
        # the project's grants and the marks of its own lineage; the null holds none.
        #
        # `bounds` is the holder's {Sensitivity::Bounds::Cell}, or a thunk
        # answering it: where each checkout leased to a child is taken as a
        # lease the holder may read. It is late-bound because the holder's tool
        # stack, which reads the cell, is built after the union this seam rides in.
        #
        # `context_window` is the book a child's occupancy and tool-round room are measured
        # against: the run's probed one in a chat, so a child is not sized by the 8k fallback.
        def initialize(provider:, context_factory:, parent:, tool_middleware:, journal: Channel::Null.instance,
                       telemetry: Channel::Null.instance, display_channel: Channel::Null.instance,
                       supervisor: Supervisor::Null, observer: NO_OBSERVER,
                       askers: NoAskers, isolation: NO_ISOLATION,
                       escalation: [AskHuman::HUMAN].freeze, scope: UNSCOPED,
                       attachments: Middleware::ResolveAttachments::Unwired,
                       middleware: NO_MIDDLEWARE, twins: Lineage::Twins::Null, holder: Holder::ROOT,
                       spend: Budget::Shared::Null, bounds: NO_BOUNDS, command: nil,
                       context_window: ContextWindow.default, before_effect: Agent::BeforeEffect::NONE,
                       call_sources: CallContext::Sources::NULL, known_paths: Sensitivity::KnownPaths::NONE)
          Seam.refuse_unbuildable(tool_middleware)

          super
        end

        # `seam:` or the loose members, never both -- honoring both would mean
        # silently preferring one and dropping the other.
        #
        # A stray keyword is a TYPO, not a conflict, and the two must not be
        # confused: reporting `:max_dept` as "you passed a seam AND its members"
        # would send the reader hunting for a member they never passed. So the
        # seam path partitions first and says what Ruby says on the loose path.
        def self.resolve(seam, **members)
          return new(**members) if seam.nil?

          refuse_unknown(members.keys - self.members)
          raise ArgumentError, "pass seam: or its members #{members.keys.inspect}, not both" unless members.empty?

          seam
        end

        def self.refuse_unbuildable(tool_middleware)
          return if tool_middleware.respond_to?(:call) && !middleware?(tool_middleware)

          raise NotABuilder, "tool_middleware must build a child's tool stack from its WorkerEnv, not be one: " \
                             "got #{tool_middleware.inspect}"
        end

        def self.middleware?(value) = value.is_a?(Middleware::Stack) || value.is_a?(Middleware::Base)

        def self.refuse_unknown(unknown)
          return if unknown.empty?

          raise ArgumentError, "unknown #{"keyword".pluralize(unknown.size)}: #{unknown.map(&:inspect).join(", ")}"
        end
        private_class_method :refuse_unknown, :middleware?
      end

      # What a child IS: the union it renders, the Agent over it, the tool
      # stack enforcing its attenuation. Parent-agnostic by construction -- `parent`
      # arrives per {#build}, never at initialize -- so one builder serves every
      # spawn without carrying spawn-specific state.
      class ChildBuilder
        # A child has TWO lifetimes to answer for: the Agent the caller runs,
        # and the {AskHuman::Directory::Registration}, which nothing but a
        # `deregister` releases. Holding the pair is what lets this own the
        # release, in the two shapes below rather than as the same `ensure`
        # copied into {Subagent}.
        #
        # Both are `ensure`, never `rescue StandardError`: a cancelled dispatch
        # raises `Async::Stop`, which is not a StandardError, and a child
        # cancelled mid-ask is as unreachable as one that returned.
        #
        # `tools` names what the child was granted, which is what decides
        # whether it may be asked to rebase its own work: only a shell can run
        # git. `asker` and `feed` are what a child that did not answer leaves
        # its record through.
        Child = Data.define(:agent, :registration, :tools, :asker, :feed, :reservation) do
          # A one-shot child's lifetime IS the dispatch, so the release lands
          # on every exit from it. `timeline` is read AFTER the block: the
          # caller wants the settled head, not the one the child started from.
          # A child its ceiling stopped still paid, so its spend settles on
          # every exit too.
          def answered
            response = yield(agent, tools)
            [agent.timeline, response]
          ensure
            reservation.settle(agent.spent)
            registration.deregister
          end

          # An actor's lifetime outlives the launch, so the registration goes
          # WITH it -- unless no actor comes out at all, in which case the
          # release happens here or never: the Actor reference goes with the
          # raise, so nothing else could ever hold this.
          def launched
            actor = nil
            actor = yield(agent, registration, tools, reservation)
          ensure
            unless actor
              reservation.settle(agent.spent)
              registration.deregister
            end
          end

          # The head a child that did not answer stopped at, written into the
          # record first: its completion cites that head, and an iteration that
          # raised never returned to write it.
          def settled
            feed.catch_up(agent.timeline)
            agent.timeline
          end

          # The question set this child last put to a human, which one that did
          # not answer may have left parked.
          def asked = [asker.last_question&.digest].compact
        end

        # One spawn's own chain: where the child STARTS, how to read its live
        # head, the feed its committed turns reach the session record through,
        # and the whole road a question the child asks travels before it reaches
        # a human -- the parent's own correlation first, then wherever THAT
        # parent's own questions would go, which {#own_chain} reads off the
        # seam being spawned INTO rather than recomputing. The four travel
        # together because the asker needs the other three before the Agent
        # that owns them exists.
        Chain = Data.define(:base, :timeline, :feed, :escalation, :spawn, :payments) do
          # A correlation is a chain's ROOT digest, and an `:inherit` spawn is
          # `parent.fork`, so child and parent share a root PERMANENTLY -- the
          # child's own future correlation is therefore the SAME STRING as
          # `parent`'s, computable here from `base` before the child's own
          # Timeline exists (a fork's root never changes as later turns land
          # on it). Left uncollapsed, a hop would address a chain to ITSELF:
          # the child's own Q writes `from:` that string and {#asking_handle}
          # would hand it right back as `to:`. `base` carries no head at all
          # under `fresh`/`sibling_template` (a brand-new root), so
          # `correlation_of` reads nil there and nothing collapses -- the
          # ordinary, already-correct case.
          #
          # `chunk_while` collapses every RUN of equal addresses to one --
          # not just the leading self-address, because an `:inherit` chain
          # several spawns deep can repeat the SAME root at every hop -- and
          # `drop(1)` removes the leading entry, which is always the child's
          # own identity rather than an address the record should carry.
          #
          # A class method rather than an instance one: {ChildBuilder#own_chain}
          # needs this value BEFORE a Chain exists to call it on.
          def self.escalation_road(base, parent, beyond)
            road = [EventLog::ChainWriter.correlation_of(base), EventLog::ChainWriter.correlation_of(parent), *beyond]
            road.chunk_while { |a, b| a == b }.map(&:first).drop(1)
          end

          # What a child's asker is handed instead of a bare timeline thunk:
          # the same live head, and the escalation road so the Q names who it
          # was actually put to and {AskHuman} can relay it the rest of the
          # way without ever touching an ancestor's own dispatch.
          def asking_handle
            AskHuman::Parent.new(read: timeline, to: escalation.first, escalation: escalation.drop(1))
          end
        end

        attr_reader :policy, :toolset, :budget, :reservation, :lend

        # `name` is what a human is TOLD is asking when this child puts a
        # question to them, so a role spawn announces as "researcher" rather
        # than as a 71-character correlation.
        def initialize(seam:, toolset:, policy:, budget:, persona: Role::Persona::Null,
                       model: ModelChoice::Null, name: "subagent", compaction: ParentView::None,
                       reservation: Budget::Shared::Unreserved, payer: Requester::UNNAMED, lend: NoLend)
          @payer = payer
          @lend = lend
          @seam = seam
          @toolset = toolset
          @policy = policy
          @budget = budget
          @persona = persona
          @model = model
          @name = name
          @compaction = compaction
          @reservation = reservation
        end

        # This builder, its children asked about as `requester`.
        def named(requester)
          self.class.new(seam: @seam, toolset: @toolset, policy: @policy, budget: @budget, persona: @persona,
                         model: @model, name: @name, compaction: @compaction, payer: Requester.of(requester),
                         lend: @lend)
        end

        # This builder, lending `lend` to each child and to the spawners its union holds.
        def lending(lend)
          self.class.new(seam: @seam, toolset: @toolset, policy: @policy, budget: @budget, persona: @persona,
                         model: @model, name: @name, compaction: @compaction, reservation: @reservation,
                         payer: @payer, lend:)
        end

        # Every copy gets the spawn wiring verbatim, the seam's observer and
        # supervisor included: a grandchild's events must reach the same scribe
        # or nested spawns vanish from the session record, and its actors the
        # same reactor.
        #
        # `parent` and `escalation` are the two members a copy does NOT
        # inherit: `parent` points at the CHILD, so the grandchild's lineage
        # names the child's live head, and `escalation` becomes the CHILD's
        # OWN full road ({Chain#escalation}, computed by the `#own_chain` call
        # that is spawning THIS child) rather than staying `@seam.escalation`
        # -- the road as it looked one hop further out. Passing the unchanged
        # value here would let a grandchild's question skip straight past its
        # own parent to wherever ITS grandparent's mailbox is.
        #
        # `model` IS copied: a spawner built for a role carries that role's
        # model, so a descended copy keeps it. What binds a grandchild is still
        # whoever spawns it.
        #
        # `lend` is what the spawner a copy descends into was lent, so the subtree below it is lent the same.
        def config(parent:, escalation:, holder:, bounds:, spend:, lend: NoLend)
          { seam: @seam.with(parent:, escalation:, holder:, bounds:, spend:), toolset: @toolset, policy: @policy,
            budget: @budget, persona: @persona, model: @model, lend: }
        end

        # This builder, its child run under what the spawn was granted once
        # the holder's room clamped the role's request, and settling into it.
        def granting(reservation)
          self.class.new(seam: @seam, toolset: @toolset, policy: @policy, budget: reservation.ceilings,
                         persona: @persona, model: @model, name: @name, compaction: @compaction, reservation:,
                         payer: @payer, lend: @lend)
        end

        # `child` is late-bound through the thunk exactly as the exe wires the
        # tool itself: the union must exist before the Agent, but a
        # grandchild's lineage must name the child's LIVE head at its own spawn
        # instant, and the child's asker must attribute its questions to the
        # child's own chain rather than to the parent's.
        #
        # That handle is the ONE thing the asker and the union share, which is
        # why enrolment happens here rather than at the tool: nothing above this
        # method can name a child that does not exist yet.
        # A child built while a scope confines runs in the scope's environment
        # whatever environment it was handed -- an actor's supervisor leases one
        # of the run's own -- and its session is confined to that scope.
        #
        # The task is handed to the tool guard, so an approval the child asks
        # for can be weighed against what it was spawned to do.
        def build(parent, worker_env: WorkerEnv.default, scope: @seam.scope.current,
                  progress: Progress::Null, task: nil, opening: Fresh.new(prompt: task))
          child = nil
          spend = Budget::Shared.new
          worker_env = with_lend(worker_env)
          chain = own_chain(parent, progress, opening) { child.timeline }
          progress.measuring { child }
          view = @compaction.call(base: chain.base, worker_env: scope.env_over(worker_env), scope:,
                                  steps: child_steps)
          # Minted afresh for a resumed child too, so what it leased to its own children before a stop is not read back.
          cell = Sensitivity::Bounds::Cell.new(Sensitivity::Bounds::NONE)
          union = child_union(chain.timeline, chain.escalation, Holder.of(-> { child }), spend, cell)
          spawned(enrolled(chain), chain, union, view, task:, spend:, cell:).tap { |built| child = built.agent }
        end

        private

        def enrolled(chain) = @seam.askers.enrol(chain.asking_handle, agent: @name, spawn: chain.spawn)

        # On top of the bounds the child's stack would cut it from the same policy, never in their place, so the
        # child keeps its write hold and its cut's reads.
        def with_lend(worker_env)
          @lend.empty? ? worker_env : @lend.over(@seam.tool_middleware.guard_inputs.sensitivity, worker_env)
        end

        # One spawn's own chain, built HERE rather than at the Agent, because
        # the asker is enrolled before the Agent exists and needs the feed.
        # Per SPAWN and never memoized on the builder: a fan-out runs sibling
        # spawns concurrently over one of these, so a shared feed would promote
        # one sibling's turns against another's stop digest.
        #
        # Hoisting the base above the attenuation is
        # free because every {Tool::SpawnPolicy::PrefixStrategy} builds one
        # purely -- `Timeline.empty` or an O(1) `parent.fork` -- so a spawn that
        # goes on to raise merely discards it.
        #
        # The escalation road: `parent`'s own correlation first -- the chain
        # being spawned FROM, not the child's own, exactly as {Lineage#message}
        # names its `to:`, so a child's question and the spawn's own result
        # message address the same identity by the same derivation -- then
        # `@seam.escalation`, which is `parent`'s OWN further road (defaulted
        # to `[HUMAN]` when `parent` is the run's own chat, or set by an
        # ENCLOSING `#own_chain` call when `parent` is itself a spawned child;
        # see {ChildBuilder#config}). {Chain.escalation_road} collapses a run
        # this may create for an `:inherit` spawn; read here rather than
        # inside {Chain#asking_handle} because that method's receiver is the
        # CHILD's own chain, which has no way back to the parent it was
        # spawned under.
        def own_chain(parent, progress, opening, &timeline)
          base = opening.base(@policy.prefix, parent)
          Chain.new(base:, timeline:, escalation: Chain.escalation_road(base, parent, @seam.escalation),
                    feed: TurnFeed.new(observer: progress.watching(@seam.observer), base: base.head_digest),
                    spawn: progress.spawn, payments: progress.accounted_by(@seam.journal))
        end

        # A spawn that raises past this point (a Context that will not render,
        # a stack the gate does not close) leaves no lifetime
        # for anyone to hang a `deregister` on, and retention runs from
        # `register` to `deregister` and nothing else -- so this method is the
        # only place that release can live.
        def spawned(enrolled, chain, union, view, task:, spend:, cell:)
          child = nil
          asker = enrolled.asker
          allowed = granted(@policy.attenuate(union), asker)
          child = Child.new(agent: spawn_agent(chain, granted(union, asker), allowed, view, task:, spend:, cell:),
                            registration: enrolled.registration, tools: allowed.names, asker:, feed: chain.feed,
                            reservation: @reservation)
        ensure
          # Keyed on the handle rather than `rescue StandardError`, so a
          # CANCELLED spawn releases too: `Async::Stop` is not a StandardError.
          enrolled.registration.deregister unless child
        end

        # The child's own asker, granted ON TOP of the attenuated set rather
        # than folded into the union it attenuates from: no role in the catalog
        # names `ask_human` in its `only`-set, so a set that went through
        # {Tool::SpawnPolicy#attenuate} would have dropped it.
        #
        # The grant is a default with a CONDITION that must survive a future
        # edit: the ROLE governs it, through {Tool::SpawnPolicy}'s `unattended`
        # -- an arm that answers with nobody minding it holds no tool that can
        # block on a human, and `only:` cannot say so from inside a set this
        # grant is deliberately outside of.
        #
        # REPLACING rather than appending, and the strip is UNCONDITIONAL where
        # the grant is not. A union that already holds an `ask_human` holds the
        # PARENT's, whose questions would be attributed to the parent's chain
        # and whose promise the parent's {AskHuman::Outstanding} holds. So an
        # early return for the unattended case would leave the PARENT's asker
        # standing in the dispatch union -- reachable, and under `handler_union`
        # rendered, to the very child the role just muted.
        def granted(set, asker)
          own = @policy.unattended ? [] : [asker]
          Toolset.new(set.reject { |tool| tool.name == asker.name } + own)
        end

        # Every spawner in the injected union is replaced by a descended copy:
        # handing the SAME instances down would let a nested spawn keep its
        # constructing holder, and recursion would never terminate via depth.
        # The copy's schema bytes are identical, so the rendered tools block --
        # and with it the cache prefix -- is unchanged.
        #
        # Keyed on the `#descend` DUCK rather than on the class, which is safe
        # only because this union is assembled below the trust boundary: a run's
        # own wiring decides what is in it, never the model, so a tool answering
        # the duck is one lain put there.
        def child_union(parent_handle, escalation, holder, spend, bounds)
          over = { parent: parent_handle, escalation:, holder:, spend:, bounds:, lend: @lend }
          Toolset.new(@toolset.map { |tool| tool.respond_to?(:descend) ? tool.descend(**over) : tool })
        end

        # A fresh `Session` per spawn -- never `Session::Null` -- so a
        # write-capable child can satisfy EditFile's read-before-write contract
        # against its OWN read-set. Built here, not memoized: a builder is
        # reused across sibling spawns, so a memoized Session would leak one
        # sibling's reads into the next. This builder is never handed the
        # parent's Session, so the child's read-set starts empty by
        # construction.
        #
        # Its tool phase is whatever stack the seam's builder makes for THIS
        # child: a chat's is the parent's own stack over the parent's board, gate
        # included, so a child's read is masked, parked and released, and its
        # gated call asked about, exactly as the parent's.
        #
        # The interpreter is a bare {Effect::Handler::Live}: the runner resolves
        # each call against the RENDERED toolset -- the attenuated set under
        # `schema`, the descended union under `handler_union` -- so a permitted
        # nested subagent is clamped to what this child has left.
        #
        # The child Agent's `tool_cancelled` records discard, deliberately,
        # while the seam's records around it reach the session file: in the
        # parent's file they would read as the parent's.
        def spawn_agent(chain, union, allowed, (pipeline_source, session), task:, spend:, cell:)
          mailbox = child_mailbox(chain)
          Agent.new(
            provider: @seam.provider, context: child_context(session.worker_env),
            toolset: @policy.posture.rendered_toolset(union:, allowed:), timeline: chain.base,
            session:, budget: @budget, grace: Subagent::GRACE_TURNS,
            instrumentation: Agent::Instrumentation.new(
              turn_middleware: recorded_turns(chain, mailbox), model_middleware: child_budget,
              tool_middleware: child_stack(session.worker_env, allowed, cell:), pipeline_source:
            ),
            accounting: child_accounting(chain, spend), mailbox:,
            context_window: @seam.context_window, before_effect: @seam.before_effect,
            call_sources: @seam.call_sources, line_mask: child_line_mask,
            origin: CallContext::Origin.child(requester: @payer, task:, spawn: chain.spawn),
            display: child_display, display_as: @name
          )
        end

        def child_line_mask = Sensitivity::LineMask.new(known_paths: Lain.live(@seam.known_paths))

        # Display alone: the todo write that moved the step is already in the session file as a TodoSnapshot.
        def child_steps = LabelledDisplay.new(@seam.display_channel, label: @name)

        def child_display
          LabelledDisplay.new(Journal::Tee.new(@seam.telemetry, @seam.display_channel), label: @name)
        end

        # A child's payments go to the session file, never to the live tee:
        # the parent's HUD and compaction would take a child's reading as their
        # own. Each names its spawn, so a reader pairing payments with the
        # parent's requests can skip it. A child built with no spawn names
        # none, so its payments are not journaled; its spend still settles.
        # The command is read once, at the spawn: a child does the work of the
        # skill that started it, even after that skill line has ended.
        def child_accounting(chain, spend)
          return Agent::Accounting.new(spend:) if chain.spawn.nil?

          Agent::Accounting.new(journal: chain.payments, spawn: chain.spawn, spend:,
                                role: @payer.role || @payer.name,
                                command: @payer.skill || Lain.live(@seam.command))
        end

        # Addressed to the spawn digest; a child built with no spawn gets no inbox.
        def child_mailbox(chain)
          return Context::Mailbox::Null if chain.spawn.nil?

          Context::Mailbox::Live.new(recipient: ->(_timeline) { chain.spawn }, observer: @seam.observer)
        end

        # The child's model phase, and its one member: a prompt the provider
        # refuses WHOLE is the one failure a child cannot report as an answer,
        # and without this the spawner was handed the server's own error body,
        # naming neither the child nor anything the spawner could do about it.
        #
        # Its record goes to the seam's DURABLE journal and never to the
        # telemetry tee. That is the opposite of the rule the rest of this seam
        # follows, and for the reason that rule exists: a live view folds what
        # it is fanned, and this count is the CHILD's -- measured against the
        # child's window on a chain the parent never rendered -- so folding it
        # would move the parent's HUD onto a context the human cannot act on.
        # The record names the spawn so a reader can tell whose it is wherever
        # it is read back.
        #
        # The attachment resolver is the second member and the INNERMOST one, for
        # the reason it is innermost in a chat ({CLI::Wiring#model_phase}). A
        # child that did not resolve would send its parent's screenshot as the
        # address string and ask the model about a picture nothing put in front
        # of it -- reachable today through the `inherit` prefix, whose child
        # renders the parent's whole history, and through any image-bearing tool
        # the child is granted.
        def child_budget
          voice = Middleware::RequestBudget::Child.new(name: @name)
          Middleware::Stack.new([*@seam.middleware.members(:model),
                                 Middleware::RequestBudget.new(journal: @seam.journal, voice:),
                                 Middleware::ResolveAttachments.new(attachments: @seam.attachments)])
        end

        # `schema` renders the attenuated set, so the stack as built suffices;
        # `handler_union` renders the shared union, so {Middleware::RefuseUnpermitted}
        # enforces the `only`-set the model can see but must not use.
        #
        # It goes just outside the path refusal, never around the whole stack
        # and never inside the gate: the guards still see every call first, and
        # a call the child was never attenuated to is refused outright, not
        # parked for a human who would then watch it be refused anyway. Into a
        # COPY, because a builder may hand every child the one stack it holds.
        #
        # Whatever the builder returns is held to {Middleware::Gate.closes!}
        # first: the builder is the only place a child's gate comes from, so a
        # stack it does not end in the gate is refused here, as the child is
        # built and before any of its tools can run.
        def child_stack(worker_env, allowed, cell:)
          guard = @seam.tool_middleware
          guard = guard.holding(cell) if guard.respond_to?(:holding)
          built = guard.call(worker_env)
          stack = Middleware::Gate.closes!(Middleware::Stack.new(built.to_a))
          return stack unless @policy.posture.refuses_over_union?

          stack.insert_before(path_refusal(stack),
                              Middleware::RefuseUnpermitted.new(allowed: allowed.names, journal: @seam.journal))
        end

        # By identity: a configured member ahead of the guards may subclass
        # {Middleware::Sensitivity}, and the refusal must sit inside it.
        # {Middleware::Gate.closes!} has pinned lain's own as next to last.
        def path_refusal(stack) = stack.to_a.fetch(-2)

        # The child's turns, into the session record as each is committed,
        # before any tool it called runs: a child's `ask_human` question and a
        # grandchild's :spawn are written DURING that tool round and cite the
        # turn that opened it, and an iteration that parks on a human never
        # returns to catch up afterwards. The timeline rides a thunk because the
        # turn env carries the PRE-step snapshot, and is late-bound because the
        # middleware must exist before the Agent that runs it.
        def recorded_turns(chain, mailbox)
          Middleware::Stack.new([*@seam.middleware.members(:turn),
                                 Middleware::WrapUp.new(mailbox:, ceiling: -> { @budget.iterations },
                                                        grace: Subagent::GRACE_TURNS, note: method(:wrap_up_note)),
                                 Middleware::JournalTurns.new(scribe: chain.feed, timeline: chain.timeline)])
        end

        # A stopped child hands its parent only the files it read and its last
        # text block, so the child is told to write its findings down as text.
        def wrap_up_note(left:, ceiling:)
          "#{left} of #{ceiling} iterations remain. A child stopped at its ceiling hands back only the " \
            "files it read and its last text block, so write your findings as text now. " \
            "Your final answer must stay under #{ANSWER_BOUND.limit} bytes."
        end

        # Three composed reshapes over the factory's Context: PERSONA first, then
        # the PREFIX strategy, then the model. Persona is the inner reshape so
        # the role's marked bulk is what a fresh child renders, and a strategy
        # that rewrites system sees the persona'd context rather than the bare
        # factory one. The model binds LAST and outermost: it touches nothing the
        # other two read, and a Context is built before the child's first ask,
        # so a model the provider has not got is refused with no token spent.
        def child_context(worker_env)
          @model.bind(reshaped_context(worker_env), provider: @seam.provider)
        end

        def reshaped_context(worker_env)
          @policy.prefix.child_context(@persona.child_context(@seam.context_factory.call, worker_env:),
                                       journal: @seam.journal)
        end
      end
    end
  end
end
