# frozen_string_literal: true

require "json"
require "time"

module Lain
  class StatusFeed
    # The published struct, understood: the one place that turns
    # `cache_deadline` into a warm/cold answer and the whole struct into the one
    # HUD line every surface shows.
    #
    # Both halves are here because they are one subject -- what the state feed
    # MEANS -- and splitting them put the deadline comparison in five places and
    # the HUD's shape in two (a Ruby jq program and a byte-identical copy of it
    # in `plugin/tmux/scripts/lain-status`). {StatusFeed} publishes `#hud` as a
    # field, so a renderer downstream reads a string and carries no derivation
    # at all; that is what lets the shipped shell script drop `jq`.
    #
    # WHAT THE PRE-RENDERED FIELD COSTS is freshness, on every surface that
    # shows it -- the tmux bar, `lain up`'s status-right, and the editor plugin's
    # `lain.hud()`. The glyph is decided when a publish happens, and a publish
    # happens on an EVENT, so an idle session keeps showing the marker its last
    # turn earned however long it sits. Past the cache profile's window that
    # marker is WRONG, and wrong optimistically: it says 🔥 when the truth is ❄,
    # and a human who believes it pays full price for a prefix they thought was
    # cached.
    #
    # The prompt's own ●/○ is no better and never was. {Frontend::TTY} composes
    # the prompt once per input cycle and hands Reline a String, so that marker
    # is stamped at the turn boundary too. What this card removed is the only
    # surface that DID re-evaluate the deadline on a timer -- a jq program tmux
    # re-ran every status-interval -- and keeping it meant keeping two spellings
    # of one HUD. `elapsed`, `idle` and `since_compaction` have always had this
    # property; a periodic republish is the one fix that answers all four, and
    # it is a decision of its own rather than a line here.
    #
    # An absent PUBLICATION is never an error. A missing file, bytes that are
    # not JSON, and valid JSON that is not a struct are all "nothing published
    # yet", because every caller is drawing a prompt or a status bar and none
    # of them may raise there; {#warmth} answers `:unpublished`. A struct that
    # WAS published carries `inbox_count`, `derivation_refusal_streak` and
    # `window_guessed` on every write, so the readers of those three fetch
    # them and a state lacking one is refused.
    class Reading
      # The terminal's markers -- a filled circle for a cache still inside its
      # sliding TTL, a hollow one for a deadline already passed.
      WARM = "●"
      COLD = "○"

      # The status bar's, which is a different surface with a different budget:
      # one cell in a bar a human reads from across a desk, where a glyph that
      # carries its own colour beats one that needs the bar to supply it.
      HUD_WARM = "🔥"
      HUD_COLD = "❄"

      # {StatusFeed::ModeState} publishes `mode_lighter` as the first FREE-FORM
      # string on this struct -- a degradation path can put a foreign journal's
      # raw posture name in it -- so the closed vocabulary every other segment
      # draws on does not cover that one. Three kinds of character are STRIPPED
      # rather than escaped, because each would be lost differently downstream and
      # no one escaping serves both: a `"` or a `\` ends the field early for a
      # reader of the JSON, a `#` opens tmux's own format syntax, and a control
      # character (the line is `cat` from hud.txt, raw) would reach the bar.
      # Dropping them costs a character of a name; keeping them costs the whole line.
      UNRENDERABLE = /["\\#[:cntrl:]]/

      # The bar trims what the published number does not. {ContextWindow.default}
      # answers an unmatched model -- every Ollama id -- with a conservative
      # 8,192, so a real 32k local window publishes 4.0 and an unclamped render
      # says `ctx:400%`. A pegged 100% reads as "full", which is the one thing a
      # human can act on.
      FULL_PERCENT = 100

      GUESS = "~"

      SEPARATOR = " · "

      # Floor, so a window 99.5% full never reads as the full one the clamp
      # means; every surface that prints occupancy goes through here.
      #
      # @param ratio [Numeric] used tokens over the window; may exceed 1.0
      # @return [Integer] 0..100
      def self.percent(ratio) = (ratio * FULL_PERCENT).floor.clamp(0, FULL_PERCENT)

      # @param path [String] a published state file, absent or unreadable as
      #   often as not
      # @return [Reading] over whatever was there, or over nothing
      def self.at(path) = new(struct_in(path))

      def self.struct_in(path)
        parsed = JSON.parse(File.read(path))
        parsed.is_a?(Hash) ? parsed : {}
      rescue SystemCallError, JSON::ParserError
        {}
      end
      private_class_method :struct_in

      # @param state [Hash] string-keyed, as published -- {StatusFeed#state}'s
      #   own derivation serves a live in-process reader just as well as a
      #   parsed file serves a separate process. BORROWED, not owned: a caller
      #   handing over the live struct keeps writing to it, so this object makes
      #   no immutability promise it could not keep.
      def initialize(state)
        @state = state
      end

      # THREE answers, not two. "Nothing has published a deadline" is not a cold
      # cache: a caller rendering cold for it asserts a window went stale when
      # none was ever opened. The prompt draws nothing for it; `/status` says so
      # in words.
      #
      # @param now [Time] the wall clock, injected so a spec never races a real
      #   deadline
      # @return [Symbol] `:warm`, `:cold` or `:unpublished`
      def warmth(now:)
        deadline = cache_deadline
        return :unpublished if deadline.nil?

        deadline > now ? :warm : :cold
      end

      # The whole HUD, every field named in words: marker, the agent and inbox
      # counts that are always there, then whatever optional segment the struct
      # actually carries. A state written before a field existed renders the
      # line it always did rather than `approve 0`, which is noise rather than
      # information on every quiet chat.
      #
      # @param now [Time] the wall clock the marker is decided against
      # @param timed [Boolean] whether a model call shows its seconds; false for
      #   the string a file carries, which is rendered once and would freeze them
      # @return [String] ending in exactly one space, so the last segment never
      #   sits hard against the right edge of a bar
      def hud(now:, timed: true)
        segments = [agents, context, inbox, *optional_segments(now:, timed:)].compact
        "#{marker(now:)} #{segments.join(SEPARATOR)} "
      end

      def fleet_size = Array(@state["fleet"]).size

      # The fullest running child's window, beside the main chat's own.
      def fullest_child
        fills = Array(@state["fleet_tree"]).filter_map { _1["occupancy"] if _1["state"] == "running" }
        "max #{self.class.percent(fills.max)}%" unless fills.empty?
      end

      def inbox_count = @state.fetch("inbox_count").to_i

      # A reader deciding whether a streak is a STALL is doing something this
      # object deliberately does not.
      def derivation_refusal_streak = @state.fetch("derivation_refusal_streak").to_i

      # Only an explicit `true` marks a guess.
      def window_guessed? = @state.fetch("window_guessed") == true

      # The mark a percentage carries when its denominator was a guess. A
      # guessed window is a floor somebody picked, so 61% of it can be 15% of
      # the context the server really loaded.
      def guess_mark = window_guessed? ? GUESS : ""

      private

      def cache_deadline
        Stamp.iso8601(@state["cache_deadline"])
      end

      def marker(now:) = warmth(now:) == :warm ? HUD_WARM : HUD_COLD

      def optional_segments(now:, timed:)
        [approvals, flagged, run_tokens, mode_lighter, in_flight(now:, timed:), done_agents]
      end

      def agents = "agents #{fleet_size}"

      def inbox = "inbox #{inbox_count}"

      def approvals
        pending = @state["approvals_pending"].to_i
        "approve #{pending}" if pending.positive?
      end

      def flagged
        unseen = @state["egress_flagged"].to_i
        "flagged #{unseen}" if unseen.positive?
      end

      def context
        parts = [occupancy, fullest_child].compact
        "ctx #{parts.join(" ")}" unless parts.empty?
      end

      # A genuinely empty context still renders `ctx:0%`; only ABSENCE is
      # silent, which is what distinguishes a fresh session from a measured one.
      def occupancy
        ratio = @state["occupancy"]
        ratio && "#{guess_mark}#{self.class.percent(ratio)}%"
      end

      # A state published before agents existed carries no rows and renders as it always did.
      def done_agents
        agents = @state["agents"]
        rows = agents.is_a?(Hash) ? Array(agents["rows"]).grep(Hash) : []
        finished = rows.select { _1["state"] == "done" }.size
        "done #{finished}" if finished.positive?
      end

      # "usage" would read as the plan's consumption, but {StatusFeed} sums only
      # what THIS process was billed on THIS key; "session" would read as the
      # whole conversation, but a {Session} survives a `--resume` where this
      # counter does not. A bar has no room for 20938112, so it is abbreviated.
      def run_tokens
        spent = @state["run_tokens"]
        spent && "tokens #{abbreviated(spent)}"
      end

      # The unit is chosen on the ROUNDED value, so 999_950 reads 1M and never 1000k.
      def abbreviated(count)
        return count.to_s if count < 1_000

        thousands = (count / 1_000.0).round(1)
        thousands < 1_000 ? "#{trimmed(thousands)}k" : "#{trimmed((count / 1_000_000.0).round(1))}M"
      end

      def trimmed(number) = number.to_s.delete_suffix(".0")

      # `tool` names tools asked for and awaiting results, not ones known to be
      # running. Only the model's seconds read a clock, so a live reader's line
      # moves; a clock stepping back clamps to zero.
      def in_flight(now:, timed:)
        slot = @state["in_flight"]
        return unless slot.is_a?(Hash)

        slot["kind"] == "tool" ? tools_awaited(slot["tools"]) : model_call(slot["since"], now, timed)
      end

      def tools_awaited(tools)
        names = Array(tools).map do |name|
          name.to_s.gsub(UNRENDERABLE, "")
        end.reject(&:empty?).uniq
        "tool #{names.join(",")}" unless names.empty?
      end

      def model_call(since, now, timed)
        return "model" unless timed

        "model #{[(now - Time.iso8601(since)).floor, 0].max}s"
      rescue ArgumentError, TypeError
        nil
      end

      # ALREADY COMPOSED upstream (the posture's lighter plus every active
      # layer's, empty under the silent default posture), so this renderer
      # carries no copy of the mode ladder and only has to know that empty means
      # quiet.
      def mode_lighter
        lighter = @state["mode_lighter"].to_s.gsub(UNRENDERABLE, "")
        lighter unless lighter.empty?
      end
    end
  end
end
