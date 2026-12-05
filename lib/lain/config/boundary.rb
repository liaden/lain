# frozen_string_literal: true

module Lain
  class Config
    Boundary = Data.define(:host_ask)

    # The `boundary` table of the user's config.rb. `host_ask` lets bash run unsandboxed, one human answer per call,
    # on a box that cannot build the sandbox; only the person may choose that, so no project file may declare it.
    class Boundary
      TABLE = "`boundary`"

      # @param host_ask [Object]
      # @param path [String, nil] the config file and line to name
      # @return [Boundary]
      # @raise [Refusal] for a host_ask that is neither true nor false
      def self.from(host_ask, path:)
        unless [true, false].include?(host_ask)
          raise Refusal.new("host_ask must be true or false, got #{host_ask.inspect}", path:, table: TABLE,
                                                                                       key: "host_ask", value: host_ask)
        end

        new(host_ask:)
      end

      # @return [Boundary] bash refused on a box without the sandbox
      def self.empty = new(host_ask: false)

      def host_ask? = host_ask
    end
  end
end
