# frozen_string_literal: true

module Lain
  class Skill
    # Reopens the {Skill} value class (`Skill = Data.define`): a `module Skill`
    # would collide with the Data class and raise, so this uses `class Skill`,
    # the same reopen {Skill::Invocation} uses.

    # The call-time role-selecting spawn seam: `(role_name, context_mode,
    # prompt) -> subagent result`. Where {Tools::Subagent} fixes its policy at
    # construction (the model cannot choose a role), this lets the CALLER pick a
    # role and a context mode PER CALL -- additive, not a change to the
    # model-facing tool, which stays construction-fixed.
    #
    # None of its collaborators is role-specific: the role, its policy and its
    # persona all derive from `role_name` and `context_mode` at {#call} time, so
    # the seam is held once and the per-call work is role selection only. An
    # unknown role fails loudly BEFORE any spawn, so a typo spends no tokens.
    class RoleSpawn
      # Public because the study bench asks which provider and journal a role's
      # children ran against, and because the wiring's own spec asserts that this
      # seam and the chat subagent's are the SAME object.
      attr_reader :seam

      # Where one role's children work when that role keeps each a directory
      # of its own: the seam they spawn over, already confined to the lease and
      # announcing the role, and the {Tools::Subagent::Kept} that leases it.
      Placed = Data.define(:seam, :kept)

      # A backend that cuts no checkout and asks where to run at each acquire,
      # because a never-parking copy is built once (a judge holds it for the
      # run) while the chat's directory can move between rulings.
      InPlace = Data.define(:worker_env) do
        def acquire(_worker_id = nil) = Isolation::Lease.new(worker_env: worker_env.call)
      end
      private_constant :InPlace

      # A placed role spawned where its lease cannot hold it.
      class Refused < Error; end

      # What a placed role becomes under {#never_parking}: that guard holds no
      # child in a lease, so the spawn refuses rather than run one unconfined.
      Unplaceable = Data.define(:role) do
        def seam = raise(Refused, "#{role} keeps a lease of its own, which a never-parking spawn cannot hold it in")

        def kept = seam
      end

      # `toolset` and `slots` stay their own keywords rather than joining the
      # seam: each adopter attenuates over a different base union, and `slots`
      # is the persona source the seam's shape has no use for.
      #
      # The seam's `observer` is forwarded verbatim into the spawned Subagent's
      # Lineage: the child's :spawn/:message events must reach the session
      # scribe the exe wires, or the child's lineage lands on the Null chain
      # writer and vanishes from the record -- silent record loss one level up,
      # per {Tools::Subagent}. The Null defaults live on the Seam and MATCH
      # Subagent's own, so omitting them is byte-identical to spawning the tool
      # directly; the loose pre-Seam keywords still work through `**spawn_over`,
      # and passing a seam AND its members raises. The tool guard is the one
      # member with no default, on the loose path as on the seam, and it answers
      # `with(requester:)` beside `call`, so each child is named by its role.
      #
      # @param toolset [Toolset] the union a role attenuates from
      # @param slots [Prompt::Slots] where a role's persona is read from
      # @param seam [Tools::Subagent::Seam, nil] the spawn collaborators, or nil
      #   to build them from the loose members
      # @param compaction [Tools::Subagent::ParentView, #call] what every child
      #   it builds reads its parent's held cuts through
      # @param placed [Hash{Symbol => Placed}] by role name, the roles whose
      #   children each work in a kept directory of their own
      # @param worker_env [#call] answers, at each spawn, the {WorkerEnv} a
      #   never-parking child runs in: the chat's own, which a scope change moves
      # @param answer [Tools::Subagent::Answer] what every child's answer is
      #   bounded by, and kept through when it will not fit
      # @param roles [Config::Roles] the model each role's children run under, beneath a model the caller binds
      # @param toolchain [#to_s] the project's toolchain card, told to every role child
      # @param budget [Budget::Table] the ceilings a role's children run under; the configured table, so a
      #   `budget` row reaches every child
      # @param spawn_over [Hash] the loose seam members, when no seam is given
      def initialize(toolset:, slots:, roles:, toolchain:, seam: nil, compaction: Tools::Subagent::ParentView::None,
                     placed: {}, worker_env: WorkerEnv.method(:default), answer: Tools::Subagent::ANSWER,
                     budget: Budget::Table.new, **spawn_over)
        @seam = Tools::Subagent::Seam.resolve(seam, **spawn_over)
        @answer = answer
        @roles = roles
        @placed = placed
        @worker_env = worker_env
        @toolset = toolset
        @slots = slots
        @compaction = compaction
        @toolchain = toolchain
        @budget = budget
      end

      # `context_mode` names the prefix strategy directly (`:inherit` -> inherit
      # the parent conversation, `:fresh` -> a new root over the shared Store);
      # an unknown mode fails loudly through {Tool::SpawnPolicy::PrefixStrategy},
      # the same posture the catalog takes toward an unknown role.
      #
      # The model rides as a PER-CALL argument beside the role, not as a member
      # of the held seam: one instance answers a skill that declared a model, a
      # caller that picked one, and the run's own default, and only the seam is
      # the same for all three. A caller that names none passes nothing --
      # {Tools::Subagent::ModelChoice::Null} is the default, so no branch here
      # or below asks whether a model was chosen.
      #
      # `skill` is the skill whose scaffold the child was spawned to run, shown
      # beside its role wherever the child is named to a human.
      def call(role_name, context_mode, prompt, model: Tools::Subagent::ModelChoice::Null, skill: nil)
        build_subagent(Role::Catalog.fetch(role_name), context_mode, model, skill).run(prompt)
      end

      # This spawn, lending its children an environment the caller already
      # holds rather than leasing each a checkout of its own. Every other seam
      # member is unchanged, so they run behind the same guard and gate. A
      # placed role still works in its own kept directory instead.
      #
      # @param worker_env [WorkerEnv] the held checkout's environment
      # @param lane [String, nil] a lane name of its own for the lent children,
      #   so a retry's one-shot spawns do not share the failed attempt's
      #   address; the caller's lane when nil
      # @return [RoleSpawn]
      # @raise [Isolation::Leases::Lane::Refused] when git would not accept the name
      def within(worker_env, lane: nil)
        self.class.new(seam: @seam.with(isolation: lent(worker_env, lane)), toolset: @toolset, slots: @slots,
                       compaction: @compaction, placed: @placed, worker_env: @worker_env, answer: @answer,
                       roles: @roles, toolchain: @toolchain, budget: @budget)
      end

      # This spawn, its children built through the seam guard's never-parking
      # copy ({CLI::ToolGuard::NeverParking}): what an approval judge spawns
      # through, because it waits on the child with the judged call parked.
      # It reads no parent's cuts: a judge spawns :fresh. It leases no
      # checkout, because a read-only child has nothing to keep apart. A
      # placed role refuses here.
      #
      # @return [RoleSpawn]
      def never_parking
        self.class.new(seam: @seam.with(tool_middleware: @seam.tool_middleware.never_parking, isolation: unleased),
                       toolset: @toolset, slots: @slots, placed: unplaceable,
                       worker_env: @worker_env, answer: @answer, roles: @roles, toolchain: @toolchain, budget: @budget)
      end

      private

      def unleased = Isolation::Leases.new(backend: InPlace.new(@worker_env), lane: @seam.isolation.lane)

      # The caller's own lane travels with the lease it lends, so a lent
      # child's spawn says which issue it served rather than reading as the
      # run's own unnamed lane.
      def lent(worker_env, lane)
        lane = lane.nil? ? @seam.isolation.lane : Isolation::Leases::Lane.named(lane)
        Isolation::Leases::InPlace.new(worker_env:, lane:)
      end

      # Everything the CALL decides: the role's policy, persona and child name,
      # plus the model this one child was bound to. The seam and union
      # this instance already held.
      def build_subagent(role, context_mode, model, skill)
        place = placed(role)
        who = Requester.new(name: role.name.to_s, role: role.name.to_s, skill:)
        Tools::Subagent.new(
          seam: named_for(who, place.seam), toolset: @toolset, policy: role.spawn_policy(prefix: context_mode),
          persona: Role::Persona.new(role:, slots: @slots, toolchain: @toolchain),
          model: model.or(@roles.choice_for(role.name)),
          budget: role.budget(table: @budget), name: role.name.to_s, announces_as: who, compaction: @compaction,
          kept: place.kept, answer: @answer
        )
      end

      # The judge and the journal are told the child's own role, not whoever
      # spawned it.
      def named_for(who, seam) = seam.with(tool_middleware: seam.tool_middleware.with(requester: who))

      def unplaceable = @placed.to_h { |name, _| [name, Unplaceable.new(name)] }

      def placed(role) = @placed.fetch(role.name) { Placed.new(seam: @seam, kept: Tools::Subagent::Unkept) }
    end
  end
end
