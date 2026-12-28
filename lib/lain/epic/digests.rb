# frozen_string_literal: true

module Lain
  module Epic
    # Each epic's artifacts as they stand now, by slug: the digest source every
    # stage boundary of this project reads, whichever command asks it.
    class Digests
      # @param config [Config] says where the epics live
      # @param paths [Paths] the state home an XDG epic home resolves under
      # @param root [String] the project root
      def initialize(config:, paths:, root:)
        @config = config
        @paths = paths
        @root = root
      end

      # @param epic_slug [String] the epic
      # @param stage [#to_s] an earlier stage than the one opening
      # @param issue_id [String, nil] the issue, for an issue-scoped stage
      # @return [String, nil] see {Artifacts#digest}
      def digest(epic_slug, stage, issue_id)
        home = Home.resolve(config: @config, paths: @paths, root: @root, slug: epic_slug)
        Artifacts.new(home:, root: @root, issue: issue_id).digest(stage)
      end
    end
  end
end
