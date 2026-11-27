# frozen_string_literal: true

module Lain
  module CLI
    # What a chat runs: what the human typed, over what a resumed or forked
    # header recorded, or over launch defaults for a fresh chat. Each carrier
    # keeps its own `from_header`, because they read an absent key differently
    # on purpose.
    module Recorded
      # @param typed [#over] the flags as typed, an unset field nil
      # @param header [Hash] the recorded session header; empty for a fresh chat
      # @param from_header [#call] header -> the recorded carrier
      # @param fresh [#over, nil] what to lay the typed flags over when there is no header; nil keeps typed alone
      # @return [#over] the typed flags over the recorded carrier, or over `fresh`
      def self.over(typed:, header:, from_header:, fresh: nil)
        return fresh ? typed.over(fresh) : typed if header.empty?

        typed.over(from_header.call(header))
      end
    end
  end
end
