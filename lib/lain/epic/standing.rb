# frozen_string_literal: true

module Lain
  module Epic
    # Where an epic stands: the Journal's runtime truth folded over `epic.md`.
    # One object, so every surface that asks reads the same walk and cannot
    # disagree about which stage or issue is open.
    class Standing
      # @param paths [Paths] the state home the sessions directory resolves under
      # @param root [String] the project root
      # @param config [Config] `.lain/config.rb`, already read
      def initialize(paths:, root:, config:)
        @paths = paths
        @root = root
        @config = config
      end

      # The stage {#progress} would read, from the same journals but without
      # the document: research is approved before epic.md is written, and an
      # approval still has to know where the epic stands.
      #
      # @param slug [String] a real epic slug, already resolved
      # @return [Epic::Stage]
      # @raise [Lain::Error] from the fold
      def stage(slug) = Progress.stage(journals(slug).to_a, epic_slug: slug)

      # `slug` is unchecked against the home on purpose: every caller already
      # resolved it, and checking again would be a second copy of that rule.
      #
      # @param slug [String] a real epic slug, already resolved
      # @return [Epic::Progress]
      # @raise [Lain::Error] from the home or the fold
      def progress(slug) = Progress.fold(journals(slug).to_a, graph: home(slug).read_epic, epic_slug: slug)

      # @param slug [String] a real epic slug
      # @return [Enumerable<Hash>] the epic's records, answering `where` too
      def journals(slug) = Journals.new(paths: @paths, root: @root, epic_slug: slug)

      private

      def home(slug) = Home.resolve(config: @config, paths: @paths, slug:, root: @root)

      # Every session journal this project has written, narrowed to one epic and
      # ordered by the timestamp each record carries.
      #
      # Plural on purpose: an epic spans days and sessions, so the newest-session
      # resolution every other report command uses would silently drop last
      # week's transitions.
      class Journals
        include Enumerable

        def initialize(paths:, root:, epic_slug:)
          @paths = paths
          @root = root
          @epic_slug = epic_slug
        end

        def each(&block)
          return to_enum(:each) unless block

          ordered.each(&block)
          self
        end

        # The directories this walk folded, forwarded so a report can print them:
        # the container is keyed on the root, the records on two directories.
        def where = walk.where

        private

        # Both the root's directory (where a chat files) and the working
        # directory's (where `lain epic submit` writes), or a verdict submitted
        # from a subdirectory would be invisible to `status`.
        # Pinned by spec/lain/seams/epic_project_keying_seam_spec.rb.
        #
        # Which files, in what order, is {Journal::SessionJournals}' contract; what stays
        # here is WHICH RECORDS ARE THIS EPIC'S. It lists with `Dir.children`
        # because `Dir.glob` treats `[` in a directory name as a pattern.
        def walk = @walk ||= Journal::SessionJournals.of(@paths, @root, types: epic_types)

        # The list bounds WHAT GETS MATERIALIZED, not what gets believed.
        # Ordering has to sort, so without this filter every record of every
        # session this project ever ran lands in one Array for the sake of a
        # handful of epic records. It is not a correctness guard, and a probe
        # proved it: opening it to everything changes no output, because the fold
        # dispatches by type itself and ignores what it does not recognize.
        def epic_types
          [IssueTransition::JOURNAL_TYPE,
           StageTransition::JOURNAL_TYPE,
           SignoffQueue::JOURNAL_TYPE]
        end

        # {Journal::SessionJournals} has already put every epic record in `ts` order; the
        # only narrowing left is to this epic.
        def ordered = walk.select { |record| attributable?(record) }

        # Ours, or unattributable.
        #
        # A record naming ANOTHER epic is dropped here rather than handed to the
        # fold: this walk spans every session the project ever ran, so
        # the folds foreign-journal refusal would fire on the normal case and is
        # deliberately unreachable from here.
        #
        # A record with a BLANK slug is kept, so the fold's own guard refuses it.
        # Dropping it would report "nothing happened" for a record that says
        # something did.
        def attributable?(record)
          slug = record["epic_slug"].to_s
          slug.strip.empty? || slug == @epic_slug
        end
      end
      private_constant :Journals
    end
  end
end
