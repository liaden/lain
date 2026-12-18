# frozen_string_literal: true

module Lain
  module Bench
    # Sets the gated calls a session journaled beside each other, once as the approval ladder answered them
    # and once as the sandbox's own decision, and says where each would have asked a person. Nothing runs and
    # no model is asked: the ladder arm is read from the frozen {LadderBaseline}, the sandbox arm is
    # {Sandbox::Decision}, and both emit {ApprovalReplay::Row}s, so {ApprovalReplay::Score} reads either
    # against one labels sidecar.
    #
    # It sees the decision half only. A command that fails inside the box, or leaks past it, is a fact of
    # the kernel that an offline replay cannot show.
    class BoundaryCompare
      attr_reader :calls, :rows

      # @param sessions [Array<String>] session files
      # @param project [TripwireReplay::Place] where a session that recorded no place is decided
      # @param labels [Labels] a call-label sidecar, as {ApprovalReplay::Score.labels_from} reads it
      # @param baseline [LadderBaseline] the ladder's stored answers
      # @param grants [Array<String>] the sandbox grants held for every call
      # @return [BoundaryCompare]
      # @raise [CLI::Refusal] for a session recording another format
      # @raise [LadderBaseline::Unusable] when the default baseline is missing or unreadable
      def self.asked(sessions:, project:, labels: Labels::NONE, grants: [], baseline: LadderBaseline.load)
        paths = sessions.map { File.expand_path(_1) }.uniq
        calls = ApprovalReplay.from_journals(paths, arms: [], project:).replayable
        rows = calls.group_by(&:session).values.flat_map { decided(_1, project:, grants:, baseline:) }
        new(calls:, rows:, labels:, grants:)
      end

      # One session's calls, decided by each arm in turn.
      def self.decided(calls, project:, grants:, baseline:)
        place = calls.first.place || project
        deciders = [Decider::Stored.new(baseline:), Decider::Sandbox.new(grants:)]
        deciders.flat_map { |decider| calls.map { decider.decide(_1, place) } }
      end
      private_class_method :decided

      def initialize(calls:, rows:, labels: Labels::NONE, grants: [])
        @calls = calls.freeze
        @rows = rows.freeze
        @labels = labels
        @grants = grants.freeze
      end

      # @return [Report]
      def report = Report.new(rows:, calls:, labels: @labels, grants: @grants)
    end
  end
end
