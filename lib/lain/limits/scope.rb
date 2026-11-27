# frozen_string_literal: true

require "open3"

module Lain
  module Limits
    # Wraps an argv in `systemd-run --user --scope` under a slice.
    #
    # A weight only competes with siblings, so the slice is what keeps the desktop's
    # share; MemoryMax counts page cache, so size it for the working set. MemoryHigh
    # is deliberately absent: it stalls rather than limits once swap is full.
    class Scope
      PROPERTIES = {
        cpu_weight: ["CPUWeight", "cpu.weight"],
        memory_max: ["MemoryMax", "memory.max"],
        tasks_max: ["TasksMax", "pids.max"],
        io_weight: ["IOWeight", "io.weight"]
      }.freeze

      # @param cpu_weight [Integer, nil]
      # @param memory_max [String, Integer, nil]
      # @param tasks_max [Integer, nil] left unset by default: a low cap breaks parallel_tests and cargo
      # @param io_weight [Integer, nil] only where the io controller is delegated
      # @param slice [String] a dashed name nests under its prefixes
      # @param runner [#call] runs an argv under an env and answers `[output, status]`
      def initialize(cpu_weight: nil, memory_max: nil, tasks_max: nil, io_weight: nil, slice: "lain.slice",
                     runner: Open3.method(:capture2e))
        @requested = { cpu_weight:, memory_max:, tasks_max:, io_weight: }.compact.freeze
        @slice = slice
        @runner = runner
      end

      # The wrapper needs the parent's bus env, so the env passes through whole, as {None} does.
      #
      # @param argv [Array<String>]
      # @param env [Hash] the parent env
      # @return [Plan]
      def wrap(argv, env:)
        Plan.new(argv: [*prefix, "--", *argv], env:)
      end

      # @return [nil] a scope has nothing to explain
      def note = nil

      # systemd-run exits 0 for a property its controller lacks, so the cgroup files are read back.
      #
      # @return [Array<Symbol>] requested properties with no file in the scope's cgroup, or all of
      #   them when the probe scope cannot start
      def unsupported(env:)
        plan = wrap(["sh", "-c", probe_script], env:)
        out, status = @runner.call(plan.env, *plan.argv)
        status.success? ? out.split.map(&:to_sym) & @requested.keys : @requested.keys
      end

      private

      def prefix
        ["systemd-run", "--user", "--scope", "--quiet", "--slice=#{@slice}",
         *@requested.flat_map { |key, value| ["-p", "#{PROPERTIES.fetch(key).first}=#{value}"] }]
      end

      def probe_script
        checks = @requested.keys.map do |key|
          %(test -e "/sys/fs/cgroup$p/#{PROPERTIES.fetch(key).last}" || echo #{key})
        end
        ["p=$(cut -d: -f3 /proc/self/cgroup)", *checks].join("; ")
      end
    end
  end
end
