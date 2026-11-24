# frozen_string_literal: true

module Lain
  class Provider
    module HTTP
      # When a spent usage window refills, as the provider's own accounting
      # states it rather than as a response header guessed it.
      #
      # @!attribute [r] window
      #   @return [String] which allowance is spent, as the provider names it ("session", "weekly")
      # @!attribute [r] at
      #   @return [Time] when that allowance is whole again
      QuotaReset = Data.define(:window, :at)
    end
  end
end
