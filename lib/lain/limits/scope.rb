# frozen_string_literal: true

module Lain
  module Limits
    # Wraps an argv in `systemd-run --user --scope` under a slice.
    #
    # A weight only competes with siblings, so the slice is what keeps the desktop's
    # share; MemoryMax counts page cache, so size it for the working set. MemoryHigh
    # is deliberately absent: it stalls rather than limits once swap is full.
    class Scope
      PROPERTIES = {
        cpu_weight: "CPUWeight",
        memory_max: "MemoryMax",
        tasks_max: "TasksMax",
        io_weight: "IOWeight"
      }.freeze

      # @param cpu_weight [Integer, nil]
      # @param memory_max [String, Integer, nil]
      # @param tasks_max [Integer, nil] left unset by default: a low cap breaks parallel_tests and cargo
      # @param io_weight [Integer, nil] only where the io controller is delegated
      # @param slice [String] a dashed name nests under its prefixes
      def initialize(cpu_weight: nil, memory_max: nil, tasks_max: nil, io_weight: nil, slice: "lain.slice")
        @requested = { cpu_weight:, memory_max:, tasks_max:, io_weight: }.compact.freeze
        @slice = slice
      end

      # The wrapper needs the parent's bus env, so the env passes through whole, as {None} does.
      #
      # @param argv [Array<String>]
      # @param env [Hash] the parent env
      # @return [Plan]
      def wrap(argv, env:)
        Plan.new(argv: [*prefix, "--", *argv], env:)
      end

      # @return [Array<String>] each requested property as `systemctl set-property` takes it
      def settings = @requested.map { |key, value| "#{PROPERTIES.fetch(key)}=#{value}" }

      # @return [nil] a scope has nothing to explain
      def note = nil

      private

      # The description is fixed because systemd would otherwise copy the whole argv into the unit and the journal.
      def prefix
        [SYSTEMD_RUN, "--user", "--scope", "--quiet", "--collect", "--description=lain", "--slice=#{@slice}",
         *settings.flat_map { ["-p", _1] }]
      end
    end
  end
end
