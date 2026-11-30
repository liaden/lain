# frozen_string_literal: true

module Lain
  Role = Data.define(:name, :only, :unattended, :max_iterations, :sealed, :checkout, :limits) do
    # `name` is the catalog key (`:test_engineer`); `only` normalizes to frozen
    # Symbols -- the tool names this role attenuates the spawn's union down to.
    # `unattended` is the guarantee described on the reopened class below. It
    # normalizes to a REAL boolean like every member beside it, and defaults to
    # false: a role CLAIMS the guarantee, it never inherits one. `sealed` is a
    # role that decides or informs an approval, so its prompt never carries the
    # project's slot fills: a project must not write the prompt that judges it.
    # `checkout` is `:ro` for a role whose calls must not write the checkout it works in, even
    # when it holds `bash`; it defaults to `:rw`.
    def initialize(name:, only:, unattended: false, max_iterations: Budget::DEFAULT_ITERATIONS,
                   sealed: false, checkout: :rw, limits: {})
      super(name: name.to_sym, only: Array(only).map(&:to_sym).freeze,
            unattended: unattended ? true : false, max_iterations: Integer(max_iterations),
            sealed: sealed ? true : false, checkout: CallContext.checkout(checkout),
            limits: self.class.limit_set(limits))
    end

    # The child's capability set: the spawn's union attenuated DOWN to `only`.
    # Requesting a tool the union does not hold raises through {Toolset#only},
    # so a role that names a phantom tool fails loudly at spawn rather than
    # silently granting less than it claims.
    def attenuate(union) = union.only(*only)

    # The ceiling a child of this role runs under, handed to the spawn beside
    # the policy because the policy carries capabilities, not limits.
    #
    # @param table [Budget::Table] a row it names for this role replaces the role's own figure
    def budget(table: Budget::Table.new)
      Budget.ceilings(iterations: table.named?(name) ? table.iterations(role: name) : max_iterations)
    end

    # The spawn policy the {Tools::Subagent} tool reads: this role's `only`-set
    # and its unattended declaration, under the caller's chosen prefix/posture
    # arms. Both role-derived members are the role's; the two axes are the
    # spawner's to pick (a role is capability-shaped, not cache-strategy-shaped),
    # so they default to the conservative arms. This is the ONLY channel the
    # declaration has -- a {Tools::Subagent::ChildBuilder} holds a policy and
    # never the Role it was built from.
    def spawn_policy(prefix: :fresh, posture: :schema)
      Tool::SpawnPolicy.new(prefix:, posture:, only:, unattended:)
    end

    # The role's system prelude as SEGMENTS: the role-invariant bulk first,
    # then this role's tail, both as the main agent's render shows them. It is
    # what a caller with no worker environment is framed with
    # ({#child_context}); a placed child's segments differ from it only in
    # where its working directory is named. Segments rather than one String
    # because one block gets one mark, after the role tail, so heterogeneous
    # siblings would share no cached prefix. Pure over the session-fixed
    # `slots`, so repeated renders are byte-identical.
    #
    # `toolchain` is the project's card, appended to the TAIL only: the bulk
    # stays role- and project-invariant so siblings keep sharing it.
    def prelude_segments(slots:, toolchain: Prompt::Toolchain::NONE)
      [slots.render("system", sealed:).freeze, with_toolchain(slots.render_role(name), toolchain).freeze].freeze
    end

    # The segments joined, for display and byte-level comparison only -- as a
    # single String it earns no sibling cache sharing (see {#prelude_segments}
    # for why, and for the surface a spawn seam should consume instead).
    def prelude(slots:)
      prelude_segments(slots:).join("\n\n")
    end

    # The factory Context reshaped into this role's persona. Its system BECOMES
    # two blocks -- the shared bulk cache-marked, the role tail unmarked after
    # the breakpoint -- REPLACING the factory's own system, never appending:
    # the factory's system is the main render of the same slots, so appending
    # would carry the bulk's text twice. Everything else -- the render
    # pipeline included -- rides through unchanged.
    #
    # A child handed its `worker_env` is told its own working directory at the
    # END of the role tail, after the breakpoint, and its bulk defers to it, so
    # siblings in different places still share the bulk. Without one the render
    # is the plain prelude, for callers that are not a chat's children.
    def child_context(context, slots:, worker_env: nil, toolchain: Prompt::Toolchain::NONE)
      bulk, tail = worker_env ? placed_segments(slots, worker_env, toolchain) : prelude_segments(slots:, toolchain:)
      context.with_system([{ "type" => "text", "text" => bulk, "cache" => true }, { "type" => "text", "text" => tail }])
    end

    private

    def placed_segments(slots, worker_env, toolchain)
      home = worker_env.env.fetch("HOME") { Dir.home }
      cwd = Prompt::Environment.tilde(worker_env.cwd, home)
      [slots.render_child("system", sealed:), placed_tail(slots.render_role(name), cwd, toolchain)]
    end

    def with_toolchain(role_text, toolchain) = join_blocks(role_text, toolchain.to_s)

    def join_blocks(*blocks) = blocks.reject(&:empty?).join("\n\n")

    # Joined as bytes: under LANG=C a directory name, and the role text too,
    # arrive as bytes, and either cannot join the other while it is UTF-8.
    def placed_tail(role_text, cwd, toolchain)
      blocks = [role_text.b.chomp, answer_ceiling_line.b, toolchain.to_s.b, "Working directory: #{cwd.b}"]
      String.new(join_blocks(*blocks), encoding: Encoding::UTF_8)
    end

    def answer_ceiling_line
      "Your final answer must stay under #{Tools::Subagent::ANSWER_BOUND.limit} bytes, " \
        "or it is summarized and then saved to a file."
    end
  end

  # A subagent role: a three-way join of {Toolset#only} attenuation, a role slot
  # (`.lain/slots/role/<name>.md`) and a spawn
  # {Tool::SpawnPolicy::AttenuationPosture}, packaged as a value a spawn seam
  # reads. Possessing a Role is a recipe, not a running child.
  #
  # **The prelude ordering is pinned**: role-invariant preamble FIRST, then the
  # role-specific slot. That order is load-bearing money, not taste -- the
  # shared bulk sits above the cache line, so heterogeneous sibling spawns share
  # one warm prefix and only the short role tail differs.
  #
  # **An unattended role declares something `only` cannot express**: that it
  # never asks a human, because it answers with nobody minding it. Naming the
  # guarantee rather than the tool is the point -- `ask_human` is the only tool
  # that asks today, and a second one must not quietly reach such a role later.
  # `only` cannot say it because the asker is granted OUTSIDE the attenuation, at
  # the spawn ({Tools::Subagent::ChildBuilder}). Whether a child's gated call
  # may park on the approval gate is not the role's to say: the spawn site
  # decides that ({Skill::RoleSpawn#never_parking}).
  class Role
    SIZE = /\A(?<count>[1-9]\d*)(?<unit>[KMGT]?)\z/
    # The cgroup files hold 64-bit figures, and a size past this is a typo, not a limit.
    MOST = 2**60
    LIMITS = {
      memory_max: ->(value) { size(value) },
      cpu_weight: ->(value) { count(value, 1..10_000) },
      tasks_max: ->(value) { count(value, 1..MOST) }
    }.freeze
    REFUSED = "limits must be a Hash naming memory_max, cpu_weight or tasks_max once each, every figure a whole " \
              "number above 0 (a size may end in K, M, G or T): got %<limits>s"

    # @api private
    # @param raw [Hash{Symbol, String => Integer, String}]
    # @return [Hash{Symbol => Integer}] frozen, with a size in bytes
    # @raise [ArgumentError] on anything but names this knows, each once, with figures in range
    def self.limit_set(raw)
      pairs = raw.is_a?(Hash) ? raw.map { |name, value| [name.to_s.to_sym, value, name] } : []
      raise ArgumentError, format(REFUSED, limits: raw.inspect) unless raw.is_a?(Hash) && sound?(pairs)

      pairs.to_h { |name, value,| [name, LIMITS.fetch(name).call(value)] }.freeze
    end

    def self.sound?(pairs) = pairs.map(&:first).uniq.size == pairs.size && pairs.all? { limit?(_1) }

    def self.limit?((name, value, spelled))
      (spelled.is_a?(Symbol) || spelled.is_a?(String)) && LIMITS.key?(name) && !LIMITS.fetch(name).call(value).nil?
    end

    def self.size(value)
      match = value.is_a?(String) ? SIZE.match(value) : nil
      bytes = match ? Integer(match[:count], 10) * (1024**"BKMGT".index(match[:unit].presence || "B")) : value
      bytes if bytes.is_a?(Integer) && bytes.positive? && bytes <= MOST
    end

    def self.count(value, range)
      value if value.is_a?(Integer) && range.cover?(value)
    end

    private_class_method :size, :count, :limit?, :sound?

    # Reopened rather than defined in the `Data.define ... do` block above: a
    # constant declared inside that block scopes to the enclosing module, not the
    # Data class (the trap {Request::SYSTEM_PREFIX} documents), so `Persona` would
    # land as `Lain::Persona`, not `Role::Persona`.

    # A {Role} paired with the session {Prompt::Slots}, so a spawn seam can
    # reshape a child's factory Context into the role persona
    # ({Role#child_context}) without itself carrying either dependency. The seam
    # holds ONE injected collaborator and asks it `child_context`, never
    # branching on whether a role is present -- {Persona::Null} answers the same
    # message with the factory context untouched.
    Persona = Data.define(:role, :slots, :toolchain) do
      def initialize(role:, slots:, toolchain: Prompt::Toolchain::NONE) = super

      def child_context(context, worker_env:) = role.child_context(context, slots:, worker_env:, toolchain:)
    end

    class Persona
      # Reopened (the effect/handler idiom) to hold the Null identity beside the
      # value: no role wired means the child keeps the factory Context
      # byte-for-byte, so a roleless spawn renders exactly as it did before
      # roles existed. Frozen -- deep immutability is the shareable discipline.
      Null = Class.new do
        def child_context(context, worker_env:) = context # rubocop:disable Lint/UnusedMethodArgument
      end.new.freeze
    end
  end
end
