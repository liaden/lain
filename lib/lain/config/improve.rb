# frozen_string_literal: true

module Lain
  class Config
    Improve = Data.define(:auto)

    # The `improve` table of the user's config.rb: whether a launch may start the detached pass that
    # reviews the last session when it showed friction. Only the user's file may declare it, because
    # whether a model runs in the background is the person's call, not a project's.
    class Improve
      TABLE = "`improve`"
      DEFAULTS = { "auto" => true }.freeze
      KEYS = DEFAULTS.keys.freeze

      # @param table [Hash{String=>Object}, nil]
      # @param path [String, nil] the config file and line to name
      # @return [Improve]
      # @raise [Refusal] for an unknown key, or an auto that is neither true nor false
      def self.from(table, path:)
        auto = DEFAULTS.merge(Table.read(table, path:, name: TABLE, keys: KEYS)).fetch("auto")
        unless [true, false].include?(auto)
          raise Refusal.new("auto must be true or false, got #{auto.inspect}", path:, table: TABLE, key: "auto",
                                                                               value: auto)
        end

        new(auto:)
      end

      # @return [Improve] the pass on
      def self.empty = from(nil, path: nil)
    end
  end
end
