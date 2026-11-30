# frozen_string_literal: true

module RuboCop
  module Cop
    module Lain
      # A `.git` pointer file is read through Isolation::GitPointer, never a private regexp.
      #
      # Seven readers once kept their own `\Agitdir:` pattern and each accepted a slightly
      # different grammar than git does, so one pointer meant different roots to different
      # callers. Only a regexp literal is seen: a string form such as `start_with?("gitdir:")`
      # would need its own check.
      #
      # @example
      #   # bad
      #   text[/\Agitdir: (.+)$/, 1]
      #
      #   # good
      #   Isolation::GitPointer.read(marker)
      class GitPointerRegexp < Base
        MSG = "A `.git` pointer file is read through `Isolation::GitPointer`; " \
              "a private `\\Agitdir:` regexp drifts from git's grammar."

        def on_regexp(node)
          add_offense(node) if node.content.start_with?('\Agitdir:')
        end
      end
    end
  end
end
