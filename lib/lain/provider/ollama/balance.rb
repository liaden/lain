# frozen_string_literal: true

require "time"

module Lain
  class Provider
    class Ollama < Provider
      # What `GET /api/balance` says about when a spent allowance refills.
      #
      # A usage-limit 429 carries no reset header, so this body is the only place
      # the time is stated. Both windows must be whole again before a request is
      # served, so the later of the spent ones is the answer; a body that names
      # no spent window, or is not the shape documented, names no reset at all
      # and leaves the caller its own probing.
      class Balance
        # @param body [Object] the parsed response body
        def initialize(body)
          @windows = body.is_a?(Hash) && body["included"].is_a?(Hash) ? body["included"] : {}
        end

        # @return [Provider::HTTP::QuotaReset, nil]
        def exhausted_reset
          spent = @windows.filter_map { |name, window| reset_of(name, window) }
          spent.max_by(&:at)
        end

        private

        def reset_of(name, window)
          return unless window.is_a?(Hash) && window["remaining_percent"].is_a?(Numeric)
          return unless window["remaining_percent"] <= 0

          Provider::HTTP::QuotaReset.new(window: name.to_s, at: Time.iso8601(window["resets_at"].to_s))
        rescue ArgumentError
          nil
        end
      end
    end
  end
end
