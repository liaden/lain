# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # The path is interned, since a lineage names the same few repositories again and again.
      class ConfigVetted < Declarative::Carrier
        attribute :path, :lain_interned
        attribute :ctime
      end
    end

    # A git config of a repository a call made, after the sandbox took out every setting git would run, and the
    # ctime the file has then. A lineage reads a config whose ctime is still that one as no code the model wrote,
    # in this session or one resumed from it; a later change, or a config never vetted, stays written.
    #
    # Durable journal only; nothing on the display shows it.
    ConfigVetted = Data.define(:path, :ctime) do
      include Journalable

      # @param path [String] absolute; the config file
      # @param ctime [Integer] the file's ctime once vetted, in nanoseconds
      def initialize(path:, ctime:)
        settled = Carriers::ConfigVetted.settle!(path:, ctime:)

        super(**settled, ctime: Integer(settled[:ctime]))
      end
    end
  end
end
