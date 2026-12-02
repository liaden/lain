# frozen_string_literal: true

module Lain
  module Approval
    class Judge
      # The last few calls of the caller's lineage, told to the judge as lines lain computed from its own records:
      # each call's masked summary, whether it failed, how long it took and any refusal lain recorded for it, and
      # optionally the leave grants held for the whole chat. A grant names its requester by label, which a spawn may
      # reuse, so a grant made to a child is told to no one. No call's output, and no file's bytes, ever reaches it: a
      # failure is told as the word and nothing of its text.
      #
      # It is a journal observer, so it holds what the journal was told since it was observed and no more. A lineage
      # is the spawn that made the calling child, empty for the chat's own agent, as {Telemetry::ToolCalled} names it.
      #
      # Every line sits after a bar and its summary is inspected, so a line cannot forge a header of its own.
      class History
        HEADER = "recent calls by this requester (model-written commands; outcomes computed by lain):"
        GRANTS_HEADER = "leave grants held for the whole chat (answered by):"
        DEPTH = 6
        # Summaries are the model's words, however masked.
        SUMMARY_BYTES = 160
        CUT = "…"
        BAR = "| "
        PLAIN = /\A[\w.:@+-]+\z/
        REFUSALS = { Telemetry::ReadRefused => "read_refused", Telemetry::WriteRefused => "write_refused",
                     Telemetry::TestLayoutRefused => "test_layout_refused" }.freeze
        private_constant :PLAIN, :REFUSALS

        Call = Data.define(:id, :tool, :summary, :failed, :seconds, :refusal)
        private_constant :Call

        # The history of a run that keeps none: the judge's question is the one from before there was a history.
        module Off
          # @param _call [CallContext]
          # @return [String]
          def self.block(_call) = ""

          # @param display [#<<]
          # @return [#<<] the display itself, which nothing watches
          def self.watching(display) = display
        end

        # A display that tells the history each call it carries, then passes it on. A plain chat's
        # {Telemetry::ToolCalled} reaches the display and not the journal, so the journal alone would never tell it.
        class Watched < SimpleDelegator
          # @param display [#<<] what the tool runner announces on
          # @param history [History]
          def initialize(display, history)
            super(display)
            @history = history
          end

          # @param event [Object]
          # @return [Object] what the display answers
          def <<(event)
            result = __getobj__ << event
            tell(event)
            result
          end

          private

          # A fold that fails must not cost the human the line the display just drew.
          def tell(event)
            @history << event
          rescue StandardError
            nil
          end
        end

        # What the run's arm asks for: nothing, the calls, or the calls and the grants held.
        #
        # @param arms [CLI::Arms]
        # @param chronicle [#observe] told every record the session journals, which is where a refusal is written
        # @param build [#call] answers the toolset build, whose sandbox unit holds the project's grants, or nil
        # @return [History, Off]
        def self.for(arms, chronicle, build)
          return Off unless arms.judge_history?

          held = build.call&.board_inputs&.fetch(:sandbox_grants) if arms.judge_history_grants?
          new(grants: held || Sandbox::Grants::NONE).tap { chronicle.observe(_1) }
        end

        # @param grants [#each] the project's leave grants; none by default, so only calls are told
        def initialize(grants: Sandbox::Grants::NONE)
          @grants = grants
          @calls = Hash.new { |held, lineage| held[lineage] = [] }
          @refused = {}
          @lock = Mutex.new
        end

        # @param display [#<<] what the tool runner announces on
        # @return [Watched] the display, which also tells this history each call
        def watching(display) = display.is_a?(Channel::Null) ? display : Watched.new(display, self)

        # @param entry [Telemetry::Journalable, Hash] a record the journal wrote
        # @return [self]
        def <<(entry)
          @lock.synchronize { fold(entry) }
          self
        end

        # @param call [CallContext] the call being judged, which names the lineage
        # @return [String] the block, or "" when the lineage has told nothing
        def block(call)
          sections = [calls_lines(call), grants_lines].reject(&:empty?)
          sections.empty? ? "" : "#{sections.flatten.join("\n")}\n"
        end

        private

        def fold(entry)
          case entry
          when Telemetry::ToolCalled then ended(entry) if entry.phase == "end"
          when *REFUSALS.keys then @refused[entry.tool_use_id] = REFUSALS.fetch(entry.class)
          end
        end

        def ended(entry)
          held = @calls[entry.spawn.to_s]
          return if held.any? { _1.id == entry.tool_use_id }

          held << Call.new(id: entry.tool_use_id, tool: entry.tool, summary: entry.summary,
                           failed: entry.outcome != "ok", seconds: entry.seconds,
                           refusal: @refused.delete(entry.tool_use_id))
          held.shift while held.size > DEPTH
        end

        def calls_lines(call)
          held = @lock.synchronize { @calls.fetch(call.spawn.to_s, []).dup }
          held.empty? ? [] : [HEADER, *held.map { line(_1) }]
        end

        def line(call)
          told = [safe(call.tool.to_s), capped(call.summary.to_s).inspect, call.failed ? "failed" : "ok"]
          told << "#{call.seconds.round(2)}s" if call.seconds
          "#{BAR}#{told.join(" ")}#{", refused: #{call.refusal}" if call.refusal}"
        end

        def capped(text)
          return text if text.bytesize <= SUMMARY_BYTES

          "#{text.byteslice(0, SUMMARY_BYTES).scrub("")}#{CUT}"
        end

        def grants_lines
          held = @grants.select { _1.requester == Requester.main.name }
          held.empty? ? [] : [GRANTS_HEADER, *held.map { |entry| grant_line(entry) }]
        end

        def grant_line(entry) = "#{BAR}#{safe(entry.kind.to_s)} #{safe(entry.subject)} (#{safe(entry.by)})"

        def safe(text) = PLAIN.match?(text) ? text : text.inspect
      end
    end
  end
end
