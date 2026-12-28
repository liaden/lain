# frozen_string_literal: true

require "active_support/core_ext/string/inflections"

module Lain
  module CLI
    # `lain epic queue [SLUG]` / `lain epic approve DIGEST` / `lain epic deny
    # DIGEST`: the morning review. What a {Lain::Epic::Gate::Policy::Deferred}
    # refused and parked, read over coffee and decided through
    # {Lain::Epic::SignoffDesk}. Returns Strings; only the frontend prints.
    #
    # This is the screen a human reads specifically to decide that nothing is
    # outstanding, so the empty rendering names the directory it read AND what it
    # understood there -- lines seen, records kept, lines it could parse nothing
    # from. A count of FILES cannot tell "understood it" from "understood none of
    # it", and an honest empty has to be checkable.
    class EpicQueue
      # @param paths [Paths] resolves the filing directory the desk reads and appends to
      # @param clock [#call] returns "now" as a Time, for the wait a sign-off records
      # @param root [String] the project root, where a chat files its journal
      # @param config [Config, nil] says where the epics live, for the boundary's
      #   current digests and where an epic stands; nil loads the root's own when
      #   an approval first needs it
      def initialize(paths: Paths.new, clock: Lain::Epic::SignoffDesk::DEFAULT_CLOCK,
                     root: Project::Resolver.default_project.root, config: nil)
        @desk = Lain::Epic::SignoffDesk.new(paths:, root:, config:, clock:)
      end

      # @param slug [String, nil] narrow to one epic; every epic when omitted
      # @return [String] the parked items, reviewable-first
      def listing(slug = nil)
        read = @desk.listing(slug:)
        body = read.rows.empty? ? empty_listing(slug, read) : rendered(read.rows)
        [body, unparsed_warning(read), misfiled_warning(read)].compact.join("\n\n")
      end

      # @param digest [String] the artifact address to sign off
      # @param reason [String, nil] the human's rationale, journaled verbatim
      # @param answered_by [String] the surface the human answered on
      # @param surface [String, nil] that surface's family, such as `remote` for `remote:pixel`
      # @return [String] the confirmation
      # @raise [Lain::Epic::SignoffDesk::UnknownDigest] naming the digest and listing the parked ones
      def approve(digest, reason: nil, answered_by: Lain::Epic::SignoffDesk::HUMAN, surface: nil)
        confirmation(digest, @desk.approve(digest, reason:, answered_by:, surface:))
      end

      # @see #approve
      def deny(digest, reason: nil, answered_by: Lain::Epic::SignoffDesk::HUMAN, surface: nil)
        confirmation(digest, @desk.deny(digest, reason:, answered_by:, surface:))
      end

      private

      def rendered(rows) = [headline(rows), *rows.map { RowText.new(_1).to_s }].join("\n\n")

      def confirmation(digest, drained)
        decisions = drained.decisions
        signed = decisions.map do |decision|
          "  #{partition_of(decision)} — #{decision.approved? ? "approved" : "denied"} by " \
            "#{decision.answered_by} after #{RowText.waited_label(decision.latency)}"
        end
        ["#{decisions.first.approved? ? "signed off" : "denied"} #{digest}", *signed,
         *drained.advances.map { |line| "  #{line}" }].join("\n")
      end

      # Spelled by {Lain::Epic::SignoffQueue::Partition}, so a sign-off names its
      # issue exactly as the park it drained did.
      def partition_of(decision)
        Lain::Epic::SignoffQueue::Partition.new(epic_slug: decision.epic_slug, stage: decision.stage,
                                                issue_id: decision.issue_id).to_s
      end

      def headline(rows)
        held = rows.count(&:held)
        "#{rows.size} #{"gate".pluralize(rows.size)} waiting for sign-off#{" (#{held} held)" if held.positive?}, " \
          "ready-to-review first"
      end

      # Names what was UNDERSTOOD, not how many files were opened: a line nobody
      # could parse might BE the deferral, and a lost deferral reads as drained.
      def empty_listing(slug, counts)
        about = slug.to_s.empty? ? "" : " for epic #{slug.to_s.inspect}"
        folded = "#{counts.files} #{"journal".pluralize(counts.files)}"
        "nothing parked for sign-off#{about} (folded #{folded} under #{Paths.listing(counts.dirs)}: " \
          "#{counts.lines} #{"line".pluralize(counts.lines)}, " \
          "#{counts.records} #{"gate record".pluralize(counts.records)})"
      end

      # REPORTED, not refused: this is the one reader that tolerates a torn
      # line, because refusing would make one damaged byte take down the screen
      # a human reads to find it -- and every decision taken from here refuses.
      # Silence is the false all-clear this screen must never give, so the count
      # rides along on every rendering -- a listing with items can be missing
      # one just as easily as an empty one can.
      #
      # A FOREIGN record does not count: another writer's JSON line is valid and
      # simply is not ours, so counting it would cry wolf on every shared
      # journal.
      def unparsed_warning(counts)
        unreadable = counts.unreadable
        return nil unless unreadable.positive?

        "WARNING: #{unreadable} #{"line".pluralize(unreadable)} could not be parsed as journal records. " \
          "A parked sign-off could be among them, so this listing is not proven complete."
      end

      # A misfiled record DID parse, so it gets its own sentence naming the type
      # it wore, rather than sending the reader after torn bytes.
      def misfiled_warning(counts)
        misfiled = counts.misfiled
        return nil if misfiled.empty?

        "WARNING: #{misfiled.size} #{"record".pluralize(misfiled.size)} carrying a sign-off's fields " \
          "#{misfiled.one? ? "has" : "have"} " \
          "an unknown type (#{misfiled.uniq.join(", ")}). A parked sign-off could be among them, so this listing " \
          "is not proven complete."
      end

      # One desk row as the morning review prints it.
      class RowText
        # Coarse on purpose: a morning review asks "has this been sitting since
        # yesterday", never "how many seconds".
        def self.waited_label(seconds)
          return "#{(seconds / 86_400).floor}d" if seconds >= 86_400
          return "#{(seconds / 3_600).floor}h" if seconds >= 3_600
          return "#{(seconds / 60).floor}m" if seconds >= 60

          "#{seconds.floor}s"
        end

        # @param row [Lain::Epic::SignoffDesk::Row]
        def initialize(row) = @row = row

        def to_s
          ["#{item.stage}  epic #{item.epic_slug}#{issue}  #{held ? "held" : "waiting"} " \
           "#{self.class.waited_label(@row.waited)}",
           "  question:  #{@row.question || "<not recoverable from the journal>"}",
           *(@row.tests ? ["  tests:     #{@row.tests}"] : []),
           "  artifact:  #{item.artifact_digest}",
           "  evidence:  #{item.evidence_digest || no_evidence}",
           *reason_lines, *answer_lines].join("\n")
        end

        private

        def item = @row.item

        def held = @row.held

        def reason_lines
          return [] unless @row.reason

          [held ? "  held for:  #{@row.reason}" : "  hesitation: #{@row.reason}"]
        end

        def answer_lines
          return [] unless held

          ["  answer:    lain epic approve #{item.artifact_digest}",
           "             lain epic deny #{item.artifact_digest}"]
        end

        def issue = item.issue_id ? "  issue #{item.issue_id}" : ""

        def no_evidence
          return "<none gathered -- the spike did not answer>" if @row.spiked

          held ? "none (no adjudication ran)" : "<none -- no spike ran>"
        end
      end
      private_constant :RowText
    end
  end
end
