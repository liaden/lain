# frozen_string_literal: true

require "json"

module Lain
  module Frontend
    # The frame codec. Nothing here knows what a frame MEANS -- that is the
    # server's half and the pane's -- so both ends share one spelling of the
    # wire.
    module InputCodec
      def self.dump(frame) = "#{JSON.generate(frame)}\n"

      # @return [Hash, nil] nil for a line that is not a frame, which a stream
      #   half-written by a killed peer can be
      def self.load(line)
        parsed = JSON.parse(line.to_s)
        parsed if parsed.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
