# frozen_string_literal: true

require "io/event"

module Lain
  # Keeps io-event's URing selector out of every reactor. Under it, measured with io-event 1.22.3 on
  # Linux 7.1, a write at an offset onto a full disk or past a file size limit reports every byte
  # written when only part landed, and the next write is acknowledged too, so an atomic file or a
  # plain File.write is left truncated with nothing raised. Append writes, the journal's, raise as
  # they should. The EPoll selector raises ENOSPC or EFBIG for the same write. An explicit URing
  # choice is overridden too, since what it costs is silent data loss. Remove the pin once a
  # reactor write under URing raises on a full disk (spec/lain/seams/reactor_short_write_spec.rb
  # shows it).
  module IoSelector
    VARIABLE = "IO_EVENT_SELECTOR"

    # @param env [Hash] the environment the reactor will read its selector from
    # @param selectors [Module] where the selector classes live
    # @return [void]
    def self.pin(env = ENV, selectors: ::IO::Event::Selector)
      return unless selectors.const_defined?(:URing) && selectors.const_defined?(:EPoll)

      chosen = env[VARIABLE]
      env[VARIABLE] = "EPoll" if chosen.nil? || chosen == "URing"
    end
  end
end
