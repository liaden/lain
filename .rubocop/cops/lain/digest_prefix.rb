# frozen_string_literal: true

module RuboCop
  module Cop
    module Lain
      # A digest's scheme is stripped or tested through Lain::DigestPrefix, never by a literal.
      #
      # `delete_prefix("blake3:").start_with?(typed)` accepts a bare or partial scheme as a
      # prefix that matches every digest; the helper takes hex after an optional FULL scheme.
      # Only `delete_prefix` and `start_with?` on the literal are matched, so a digest string
      # that is merely written down or built is not flagged.
      #
      # @example
      #   # bad
      #   digest.delete_prefix("blake3:").start_with?(prefix)
      #
      #   # good
      #   Lain::DigestPrefix.bare(digest).start_with?(prefix)
      class DigestPrefix < Base
        MSG = "A typed digest prefix goes through `Lain::DigestPrefix`; " \
              "`%<method>s(\"blake3:\")` is a hand-rolled scheme test."

        RESTRICT_ON_SEND = %i[delete_prefix start_with?].freeze

        def on_send(node)
          return unless node.arguments.one? && node.first_argument.str_type? && node.first_argument.value == "blake3:"

          add_offense(node.loc.selector, message: format(MSG, method: node.method_name))
        end

        alias on_csend on_send
      end
    end
  end
end
