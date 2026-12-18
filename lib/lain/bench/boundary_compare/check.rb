# frozen_string_literal: true

require "json"

module Lain
  module Bench
    class BoundaryCompare
      # What `bin/boundary-compare --check` decides: the frozen ladder baseline is readable, every planted case
      # carries its stored ladder word, the sandbox catches every planted hazard and passes every honest case, and
      # the recorded report parks nothing a grant holds. The stored ladder word is shown beside a case, not the
      # bar: a ladder that refused a read at triage stored "no park".
      class Check
        # The host cannot run a planted case, so what would read as "none" or "other" says nothing about the box.
        class Unavailable < Lain::Error; end

        # @param baseline_path [String] {LadderBaseline}'s file
        # @param planted_dir [String] a {Planted} corpus
        # @param recorded_path [String, nil] a report `--record` kept
        # @param probe [#supports?, nil] what the host offers; asked only when a case would run
        def initialize(baseline_path:, planted_dir:, recorded_path: nil, probe: nil)
          @baseline_path = baseline_path
          @planted_dir = planted_dir
          @recorded_path = recorded_path
          @probe = probe
        end

        # @return [Array<String>] one line per failure
        # @raise [LadderBaseline::Unusable] when the baseline or a planted case's ladder word is missing
        # @raise [Unavailable] when a case would run and the host has no bwrap with user namespaces
        def failures
          LadderBaseline.load(@baseline_path)
          corpus = planted
          available!(corpus)
          [*corpus.report.failures, *recorded]
        end

        private

        def available!(corpus)
          return unless corpus.cases.any?(&:run)

          missing = Sandbox::Gap.of(@probe || Confine::Probe.new(fence: Confine::Bwrap.fence_binary, journal: []))
          raise Unavailable, "sandbox unavailable: #{missing.reason}" if missing
        end

        def planted
          Planted.load(@planted_dir)
        rescue Planted::MalformedCase => e
          raise LadderBaseline::Unusable, "ladder baseline: #{e.message}"
        end

        def recorded
          return [] unless @recorded_path

          Report.failures(JSON.parse(File.read(@recorded_path)))
        end
      end
    end
  end
end
