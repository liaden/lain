# frozen_string_literal: true

module Lain
  module Sandbox
    module Parts
      # A unit's parts in the one order they are folded, which is a security rule ({Parts} says why). It names the 3
      # a unit asks for, and answers a null part when it holds none, so no caller checks for nil.
      class Fold
        include Enumerable

        # @param parts [Array<Part>] in fold order, frozen here
        def initialize(parts)
          @parts = parts.freeze
          freeze
        end

        # @yieldparam part [Part]
        # @return [Enumerator, Array]
        def each(&block) = @parts.each(&block)

        # @return [Boolean]
        def empty? = @parts.empty?

        # @return [ProxyPart, ProxyPart::None]
        def proxy = grep(ProxyPart).first || ProxyPart::None.new

        # @return [Overlay, Overlay::None]
        def overlay = grep(Overlay).first || Overlay::None.new

        # @return [GhShim, GhShim::None]
        def gh = grep(GhShim).first || GhShim::None.new

        # @return [CheckoutSecrets, CheckoutSecrets::None]
        def secrets = grep(CheckoutSecrets).first || CheckoutSecrets::None.new

        # A decoy keeps a file's name and hides only its bytes, which the path policy gates for the in-process tools.
        #
        # @return [Fold] every part but {CheckoutSecrets}, as what the sandbox shows is judged by name
        def viewed = Fold.new(grep_v(CheckoutSecrets))
      end
    end
  end
end
