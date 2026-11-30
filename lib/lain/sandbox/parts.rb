# frozen_string_literal: true

module Lain
  module Sandbox
    # What a unit's sandbox is made of, in the one order its parts are folded: a later part's bind shadows an
    # earlier one's at the same path.
    module Parts
      # @param root [String] the checkout, absolute
      # @return [Array<Part>]
      def self.standard(root:, **) = [Home.new(root:)]
    end
  end
end
