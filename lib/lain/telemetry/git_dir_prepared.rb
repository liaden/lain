# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # The path is interned: the same few files are named in every chat.
      class GitDirPrepared < Declarative::Carrier
        attribute :path, :lain_interned
      end
    end

    # A file in a git dir the sandbox shows was made empty before a call, so it is held read-only instead of being
    # left for a call to plant: git reads a `config.worktree` as config once the extension is on.
    GitDirPrepared = Data.define(:path) do
      include Journalable

      def initialize(path:) = super(**Carriers::GitDirPrepared.settle!(path:))
    end
  end
end
