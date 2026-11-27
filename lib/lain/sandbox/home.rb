# frozen_string_literal: true

module Lain
  module Sandbox
    # The checkout bound back at its real path over the home {Argv} hides. Everything else there is absent rather
    # than masked, so a probe for a key finds nothing to name.
    class Home
      include Part

      # @param root [String] the checkout, absolute
      def initialize(root:)
        @root = root
        freeze
      end

      # @param call [#checkout] `:ro` binds the checkout read-only
      # @return [Array<String>]
      def binds(call) = [call.checkout == :ro ? "--ro-bind" : "--bind", @root, @root]
    end
  end
end
