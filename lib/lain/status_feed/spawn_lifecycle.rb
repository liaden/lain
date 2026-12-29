# frozen_string_literal: true

module Lain
  class StatusFeed
    # The closed vocabulary a spawn's own lineage speaks about itself, and the
    # one question both live-fleet readers ask of it: has this spawn finished,
    # so a tmux window or a published roster can drop it?
    #
    # Five marks ride a `:spawn` or `:message` body's `"lifecycle"` field --
    # `"launched"`, `"settled"`, `"paused"`, `"stopped"`, `"failed"`. An actor
    # writes `"paused"` when a usage limit holds its turn; it is not terminal,
    # so every reader asking {#terminal?} or {#finished?} keeps the spawn
    # live, and `lain watch` shows the mark beside the note. A one-shot's
    # completion speaks `"stopped"` like any other transition when its child
    # answered or was stopped, and `"failed"` when its child raised; only the
    # one that answered carries a `"result"`. The mark is the only terminal
    # signal: a completion with a result and no mark is not terminal.
    #
    # Written to the shape of {Compaction::Boundary}: read once at
    # construction, frozen, and never raising -- both readers of this object
    # are per-turn status sinks riding `Journal::Tee`, which turns a raised
    # sink into a lost turn. A record this object cannot make sense of reads
    # as an ordinary, non-terminal one rather than blowing up the turn that
    # carried it.
    class SpawnLifecycle
      LAUNCHED = "launched"
      SETTLED = "settled"
      PAUSED = "paused"
      STOPPED = "stopped"
      FAILED = "failed"

      # The closed set a `"lifecycle"` mark is checked against. A value
      # outside it is never trusted as terminal.
      MARKS = [LAUNCHED, SETTLED, PAUSED, STOPPED, FAILED].freeze

      Body = Data.define(:body)
      private_constant :Body

      # For a reader holding a record's body as a Hash and no record.
      #
      # @param body [Hash]
      # @return [SpawnLifecycle]
      def self.from_body(body) = new(Body.new(body))

      # @param record [#body, #payload] a {Telemetry::Message} or a raw
      #   {Ext::Event} -- the two shapes this reads a body out of differently, on
      #   purpose. `Event#payload` is the CONTENT-ADDRESS ENVELOPE (kind,
      #   from, to, causal_parents, correlation, payload_digest) and never
      #   carries the body at all, by that class's own doc; `Event#body` is
      #   where the body actually is. `Telemetry::Message` carries no `#body`
      #   member, and its `#payload` field IS the body
      #   (`Message.from_event` sets `payload: event.body`). `#body` is
      #   therefore tried first -- an Event answers it, a Message does not --
      #   and `#payload` is the fallback for the Message shape. A record
      #   answering neither, or answering one with something other than a
      #   Hash, reads as an ordinary tell rather than raising.
      def initialize(record)
        body = read_body(record)
        body = {} unless body.is_a?(Hash)
        # `-mark`, the house idiom (`EventLog::Kinds.normalize_role`'s `-role.to_s`):
        # `Kernel#freeze` on `self` below is not transitive, so a mark read
        # out of an unfrozen source String -- one whose body did not pass
        # through `Canonical.normalize` before reaching this object, e.g. a
        # raw `JSON.parse` result -- would otherwise leave this object
        # unshareable despite calling `freeze`.
        mark = body["lifecycle"]
        mark = -mark if mark.is_a?(String)
        @mark = MARKS.include?(mark) ? mark : nil
        @result = body.key?("result")
        freeze
      end

      # @return [Symbol, nil] the record's mark, nil for none or one outside {MARKS}
      def mark = @mark&.to_sym

      # `"settled"` is deliberately excluded: an actor writes it on EVERY
      # turn it answers back to its parent, not only its last, so treating it
      # as terminal would retire a long-lived actor on its first reply -- the
      # specific mistake this object exists to prevent.
      #
      # @return [Boolean]
      def terminal?
        @mark == STOPPED || @mark == FAILED
      end

      # A child that raised: its completion ends the spawn, and its head is
      # not an answer.
      #
      # @return [Boolean]
      def failed? = @mark == FAILED

      # Only that the body carries an answer. A reader of finished work also
      # asks {#terminal?}, which {#answered?} does.
      #
      # @return [Boolean]
      def finished? = @result

      # A one-shot that answered, the only completion a reader of finished
      # work -- consolidation, improvement, friction -- has anything to read in.
      #
      # @return [Boolean]
      def answered? = terminal? && finished?

      private

      # Both accessor calls are wrapped, narrowly: a collaborator whose own
      # `#body` or `#payload` raises must read the same as any other record
      # this object cannot make sense of, not propagate -- both consumers
      # ride `Journal::Tee`, which turns a raised sink into a lost turn.
      def read_body(record)
        return record.body if record.respond_to?(:body)
        return record.payload if record.respond_to?(:payload)

        nil
      rescue StandardError
        nil
      end
    end
  end
end
