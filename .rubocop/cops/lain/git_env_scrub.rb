# frozen_string_literal: true

module RuboCop
  module Cop
    module Lain
      # A git lain spawns takes its environment from GitEnv, never from a scrub built by hand.
      #
      # Two hand-built lists drifted apart once, and a variable one of them missed let a commit
      # hook's repository leak into a child git. A scrub is the shape that CLEARS inherited
      # variables: a hash setting any GIT_ name to nil, an `except` or `delete` of one, or a
      # blanket filter on the `GIT_` prefix (`start_with?` or an anchored regexp). Setting
      # `GIT_DIR` to a path points git at a repository on purpose and is not flagged. No
      # autocorrect: which GitEnv member a site wants is a decision, not a rewrite.
      #
      # @example
      #   # bad
      #   ENV.keys.grep(/\AGIT_/)
      #   ENV.to_h.reject { _1.start_with?("GIT_") }
      #   { "GIT_AUTHOR_NAME" => nil, "GIT_COMMITTER_NAME" => nil }
      #   env.except("GIT_DIR", "GIT_INDEX_FILE")
      #
      #   # good
      #   GitEnv::SPAWN.merge("GIT_INDEX_FILE" => path)
      class GitEnvScrub < Base
        MSG = "A hand-built git scrub drifts from the one list; take the env from `GitEnv` " \
              "(`GitEnv::SPAWN`, `GitEnv.ambient`) and merge only the one variable you set on purpose."

        PREFIX = "GIT_"
        ANCHORED_PREFIX = /\A(?:\\A|\^)GIT_/
        RESTRICT_ON_SEND = %i[except delete start_with?].freeze

        def on_regexp(node)
          add_offense(node) if node.content.match?(ANCHORED_PREFIX)
        end

        def on_hash(node)
          add_offense(node) if node.pairs.any? { |pair| unsets_git_name?(pair) }
        end

        def on_send(node)
          add_offense(node) if scrubbing_call?(node)
        end

        private

        def unsets_git_name?(pair)
          pair.value.nil_type? && git_name?(pair.key)
        end

        def scrubbing_call?(node)
          node.arguments.any? { git_name?(_1) }
        end

        def git_name?(node)
          node.str_type? && node.value.start_with?(PREFIX)
        end
      end
    end
  end
end
