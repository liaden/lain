# frozen_string_literal: true

module Lain
  module CLI
    class Watch
      # Decides whether a journal record chains to the watched spawn S, an actor or a one-shot
      # alike, by stepping {Journal::Projection::Lineage} as the records arrive: the same fold
      # {Bench::Session::Lineages} reads a closed file through, so the live view and the read-back
      # agree. Only {Telemetry::Message} records are ever admitted: `turn` records are the PARENT's
      # render chain, and a child's own turns arrive as `child_turn` records this view does not render.
      #
      # Anchoring is FIRST-MATCH: a stream cannot know whether a second match is still to come, so
      # the first spawn record the selector matches is the one watched, and every LATER matching
      # spawn is reported through `on_shadowed` -- named once, then ignored -- rather than silently
      # merging two lineages into one view. Pick a longer prefix to watch the other one.
      class LineageFilter
        # The anchoring spawn's digest; nil until a spawn matches.
        attr_reader :anchor

        # @param selector [String] a prefix of the watched spawn's digest
        # @param on_shadowed [#call] invoked with each LATER spawn digest the
        #   selector also matches; the caller owns saying so out loud
        # @param on_illegal [#call] invoked with each {TransitionTable::IllegalMove} an admitted
        #   record made; the caller owns saying so out loud
        def initialize(selector:, on_shadowed: ->(_digest) {}, on_illegal: ->(_move) {})
          @selector = selector
          @on_shadowed = on_shadowed
          @on_illegal = on_illegal
          @anchor = nil
          @lineages = Journal::Projection::Lineage.unit
        end

        # @return [Boolean] whether any spawn has anchored the lineage yet
        def anchored? = !@anchor.nil?

        # @param record [Telemetry::Journalable, Telemetry::Untyped] one journal record, as
        #   {Telemetry.read} answers it
        # @return [Boolean] whether the record chains to the watched spawn
        def admit?(record)
          known = @lineages.illegal.size
          @lineages = @lineages.step(record)
          return false unless record.is_a?(Telemetry::Message)

          anchors(record)
          return false unless anchored? && @lineages.member?(@anchor, record.digest)

          @lineages.illegal.drop(known).each { |move| @on_illegal.call(move) }
          true
        end

        private

        # The first match claims the anchor; the anchor itself re-admits
        # quietly (content addressing makes re-puts idempotent); only a
        # DIFFERENT matching spawn is shadowed.
        def anchors(record)
          return unless record.kind == :spawn && DigestPrefix.match?(record.digest, @selector)

          @anchor ||= record.digest
          @on_shadowed.call(record.digest) unless record.digest == @anchor
        end
      end
    end
  end
end
