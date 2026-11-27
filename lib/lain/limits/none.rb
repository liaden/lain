# frozen_string_literal: true

module Lain
  module Limits
    # The wrapper for a box that cannot scope: the command runs as given.
    module None
      NOTE = "no user bus: running unlimited"

      # @return [Plan]
      def self.wrap(argv, env:) = Plan.new(argv:, env:)

      # @return [String] what a caller journals when it falls back
      def self.note = NOTE

      def self.unsupported(**) = []
    end
  end
end
