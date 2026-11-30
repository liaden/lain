# frozen_string_literal: true

require "securerandom"

module Lain
  module Sandbox
    # Runs each command of a limited agent in a cgroup scope under that agent's own slice, so a runaway build is
    # bounded and a detached descendant stays inside the bound. The limits sit on the slice, once per agent, because
    # on each scope N commands would each get the whole figure, and a CPU weight only competes between siblings.
    # `systemd-run` is not reachable from inside the sandbox, so it is the prefix that runs before bwrap.
    #
    # Limits it does not reach: a chat killed by SIGKILL never stops, so its slices and their drop-ins stay until
    # logout; and where the bus goes after a slice is set, each later call exits 1 from systemd-run and does not
    # run, and a command the kernel kills for memory reads as a bare 143. Neither is told to the model or journaled.
    class Scope
      include Part

      # What a digest is cut to for a slice name: names reach systemd only as hex.
      LEAF = 12

      # @param limits [Limits::Scope, Limits::None] what {Limits.detect} found on this host
      # @param roles [#fetch] role name to {Role}, raising {Role::Catalog::Unknown} for a name it lacks
      # @param ceiling [Hash{Symbol => Integer}] the limits of the agent that spawns every child, which is the chat's
      #   own: a role's figure is met against it, never raised above it
      # @param id [String] hex naming this unit's slice
      # @param journal [#<<] where a stop that fails is said, since a stop is handed nothing
      # @param runner [#call] runs `systemctl` under an env and answers `[output, status]`
      # @return [Scope]
      def self.for(limits:, journal:, roles: Role::Catalog, ceiling: {}, id: SecureRandom.hex(6),
                   runner: Limits::CAPTURE)
        new(limits:, journal:, roles:, ceiling:, id:, runner:)
      end

      def initialize(limits:, journal:, roles:, ceiling:, id:, runner:)
        @scoped = limits != Limits::None
        @roles = roles
        @ceiling = ceiling
        @id = id
        @runner = runner
        @journal = journal
        @lock = Mutex.new
        @stopped = false
        @slices = {}
        @failures = []
        @told = false
      end

      # @param call [CallContext]
      # @return [Array<String>] the `systemd-run` words; none where the agent has no limits, the host no user bus, or
      #   the slice could not be limited, so the call runs unscoped
      def prefix(call)
        limits = met(call.origin)
        return [] unless @scoped && limits.any?

        slice = slice(call.origin)
        # Held across the spawn: a call of the same agent waits for the one setting the slice and shares its answer.
        ready = @lock.synchronize { @stopped ? nil : @slices.fetch(slice) { @slices[slice] = limited(slice, limits) } }
        ready ? scope_words(slice) : []
      end

      # @param _call [CallContext]
      # @param journal [#<<]
      # @return [Array<String>] no note: a limit is not reported in the command's own output
      def after(_call, journal:, **)
        degrade(journal, Limits::None.note) unless @scoped || @told
        @told = true
        degrade(journal, @failures.shift) until @failures.empty?
        []
      end

      # Stops the unit's own slice, which holds only this chat's agents, then drops what was set on each of theirs.
      # A command that fails is said once, with the rest, and never raised: the others still run.
      # @return [void]
      def stop
        attempted = @lock.synchronize do
          @stopped = true
          @slices.keys.tap { @slices.clear }
        end
        return if attempted.empty?

        commands = [["stop", unit_slice], *attempted.map { |slice| ["revert", slice] }]
        failed = commands.filter_map { |verb, slice| ended(verb, slice) }
        degrade(@journal, failed.join("; ")) unless failed.empty?
      end

      private

      # @return [String, nil] why the command failed, nil where it did not
      def ended(verb, slice)
        out, status = systemctl(verb, slice)
        "#{verb} #{slice} failed: #{out.to_s.strip}" unless status.success?
      rescue SystemCallError => e
        "#{verb} #{slice} failed: #{e.message}"
      end

      def scope_words(slice) = Limits::Scope.new(slice:).wrap([], env: {}).argv.slice(..-2)

      def limited(slice, limits)
        out, status = systemctl("set-property", "--runtime", slice, *Limits::Scope.new(**limits).settings)
        status.success? || unlimited(slice, out.to_s.strip)
      rescue SystemCallError => e
        unlimited(slice, e.message)
      end

      def unlimited(slice, reason)
        @failures << "#{slice} could not be limited: #{reason}"
        nil
      end

      def systemctl(*words) = @runner.call({}, Limits::SYSTEMCTL, "--user", *words)

      def degrade(journal, reason)
        journal << Telemetry::CapabilityDegraded.new(capability: :limits, requirer: self.class.name, provider: reason)
      rescue StandardError
        nil
      end

      def unit_slice = "lain-#{@id}.slice"

      def slice(origin)
        leaf = Canonical.digest(origin.spawn || origin.name).split(":").last
        "lain-#{@id}-#{leaf[0, LEAF]}.slice"
      end

      def met(origin) = (role(origin)&.limits || {}).merge(@ceiling) { |_limit, mine, theirs| [mine, theirs].min }

      def role(origin)
        name = origin.requester.role
        @roles.fetch(name.to_sym) if name
      rescue Role::Catalog::Unknown
        nil
      end
    end
  end
end
