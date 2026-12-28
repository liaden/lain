# frozen_string_literal: true

module Lain
  module CLI
    module EpicDriver
      # What a run says about the gates it did not land, read when the run ends rather than when each
      # gate answered: a human may decide a held gate from the CLI while other issues are still running.
      class RunSummary
        # The phase belongs to the issue's whole gate, so every sentence names the commit this run anchored.
        module Unopened
          GATE_PARKED = "its implementation gate parked %<sha>s for sign-off, so nothing landed: see `lain epic queue`"

          GATE_HELD = "a human held its implementation gate (%<digest>s), so %<sha>s did not land: answer it with " \
                      "`lain epic approve %<digest>s` or `lain epic deny %<digest>s`"

          GATE_DENIED = "its implementation gate denied %<sha>s, so nothing landed"

          GATE_DENIED_WHY = "#{GATE_DENIED}: %<why>s".freeze

          GATE_UNDECIDED = "its implementation gate has no decision on %<sha>s, so nothing landed: submit it again " \
                           "with `%<remedy>s`"

          GATE_APPROVED_LATE = "its implementation gate has since been approved, so %<sha>s did not land in this " \
                               "run: land it with `%<remedy>s`"

          GATE_STALE = "%<note>s, so %<sha>s did not land"

          # @param view [Epic::GateView] the gate over the issue's commit, in any phase
          # @param slug [String] the epic
          # @param issue_id [String]
          # @param sha [String] the anchored commit
          # @return [String]
          def self.reason(view, slug:, issue_id:, sha:)
            case view.phase
            when :parked then format(GATE_PARKED, sha:)
            when :held then format(GATE_HELD, sha:, digest: view.held.last)
            when :denied then denied(view, slug, issue_id, sha)
            when :open then undecided(slug, issue_id, sha)
            when :approved then format(GATE_APPROVED_LATE, sha:, remedy: Lain::Epic::Remedy.land(issue_id, slug))
            else format(GATE_STALE, sha:, note: Lain::Epic::Submission.unsubmitted_note("its implementation", view))
            end
          end

          # The partition stands denied over whichever commit was refused last, which need not be this one.
          def self.denied(view, slug, issue_id, sha)
            return undecided(slug, issue_id, sha) unless view.denied?(view.current)

            why = view.standing.verdict.note.to_s.lines.first.to_s.strip
            why.empty? ? format(GATE_DENIED, sha:) : format(GATE_DENIED_WHY, sha:, why:)
          end

          def self.undecided(slug, issue_id, sha)
            remedy = Lain::Epic::Remedy.submit("implementation", slug, issue: issue_id, digest: sha)
            format(GATE_UNDECIDED, sha:, remedy:)
          end
          private_class_method :denied, :undecided
        end

        # The one state a rerun cannot recover on its own: the work is anchored
        # and the issue is still in flight, but the merge never happened, so the
        # next attempt's anchor would be refused by this one. The way out is a
        # command, and the reply has to name it.
        STRANDED = "its work is anchored at %<sha>s but never reached the working branch (%<why>s) -- finish it " \
                   "with `%<remedy>s`, which merges what is already anchored"

        # Everything the landing refused BEFORE it merged anything. There is no
        # merge to resume, so the refusal speaks for itself: each of these names
        # its own remedy already.
        REFUSED = "its landing was refused before anything merged, so its work is still anchored and the issue " \
                  "is untouched: %<why>s"

        # @param reason [String]
        # @param cause [String, nil] why the issue's actor failed, when it did
        # @return [String] the reason, with the failure beside it
        def self.with_cause(reason, cause) = cause ? "#{reason} (its actor failed: #{cause})" : reason

        # @param slug [String] the epic
        # @param reread [#call] `call(shas_by_issue) -> Hash{String => Epic::GateView}`, the gates as the journal
        #   holds them now
        def initialize(slug:, reread:)
          @slug = slug
          @reread = reread
          @shas_by_issue = {}
        end

        # @param issue_id [String]
        # @param sha [String] the anchored commit
        # @param view [Epic::GateView] the gate as it answered, in any phase
        # @return [String] the sentence for it, remembered so {#refreshed} can say it again later
        def reason(issue_id, sha, view)
          @shas_by_issue[issue_id] = sha
          Unopened.reason(view, slug: @slug, issue_id:, sha:)
        end

        # @param reported [Array<#issue_id>] the entries the run ended with
        # @param causes [Hash{String => String}] why an issue's actor failed, by issue
        # @return [Array] the entries, each remembered gate's reason read afresh
        def refreshed(reported, causes)
          views = current_views
          reported.map { |entry| (view = views[entry.issue_id]) ? fresh(entry, view, causes) : entry }
        end

        # `--resume` finishes a merge that HAPPENED and was journaled, so it is
        # the way out of exactly one state. A refusal raised before anything
        # merged has nothing to resume -- the command would answer that there is
        # no landing to resume -- so sending a human there would cost them a second
        # refusal to work out. It reports itself instead.
        #
        # @param issue_id [String]
        # @param sha [String] the anchored commit
        # @param error [StandardError] what the landing raised
        # @return [String]
        def unlanded(issue_id, sha, error)
          return format(REFUSED, why: error.message) if refused_before_merging?(error)

          remedy = Lain::Epic::Remedy.land(issue_id, @slug, resume: true)
          format(STRANDED, sha:, remedy:, why: "#{error.class}: #{error.message}")
        end

        private

        def refused_before_merging?(error) = error.is_a?(Lain::RefusedBeforeActing)

        # An unreadable journal here must not cost the run its landed result, so the sentences it already
        # holds stand.
        def current_views
          @shas_by_issue.empty? ? {} : @reread.call(@shas_by_issue)
        rescue StandardError
          {}
        end

        def fresh(entry, view, causes)
          sha = @shas_by_issue.fetch(entry.issue_id)
          reason = Unopened.reason(view, slug: @slug, issue_id: entry.issue_id, sha:)
          entry.with(reason: -self.class.with_cause(reason, causes[entry.issue_id]))
        end
      end
    end
  end
end
