# frozen_string_literal: true

module Lain
  module CLI
    # Which epic a chat is in, the ONE ownership baton over it, and the
    # {Lain::Tools::RequestReview} hung off that baton. {Lain::CLI::Wiring::ToolsetBuild} is handed
    # this rather than working it out: `(home:, review:, notes:)` always travel
    # together AND carry an invariant between them.
    #
    # == The invariant, which is the whole reason this is an object
    #
    # ONE `Epic::Review` per slug, and the SAME instance is the journaled home's
    # `reviews:` and the tool's `review:`. Two Reviews sharing a journal both
    # hand out generation 1, and `Epic::Review::Replay#park` calls that a wiring
    # error and CARRIES the damage rather than refusing -- so a second Review
    # never announces itself, it just quietly stops guarding. Built once in
    # {#initialize} rather than memoized, so there is no second path to one.
    #
    # == A chat never fails to start over an epic
    #
    # Every refusal from the epic tier answers {NoEpic}, whose whole surface is
    # `tools` and `mounted?`: its tools are epic_write, epic_graph, epic_status, epic_show, epic_review
    # and epic_submit, which need no mounted epic. `home` and `review` have no honest null (which epic this is
    # cannot be defaulted), so answering them would be a lie rather than a Null
    # Object.
    #
    # == Two constants named Epic, and they are different classes
    #
    # The lexical scope here is `Lain::CLI`, so a bare `Epic` is {CLI::Epic} and
    # the artifact tier must be spelled `Lain::Epic::...` in full.
    class EpicMount
      # What a chat is told when the tool it might have had is not there. The
      # lost capability comes first: "there are 2 epics here" on its own reads as
      # a status line rather than as something that just cost a tool.
      UNWIRED = "request_review is not wired for this chat: %<reason>s"

      # No epic resolved. `tools` and `mounted?` are the entire duck its
      # callers depend on; the class comment says why `home` and `review` are
      # absent. Its tools are the epic_write, epic_graph, epic_status, epic_show, epic_review and
      # epic_submit a chat needs to start its first epic, reshape it and put it before its gates.
      class NoEpic
        # @param homes [Homes] where epic_write resolves a home per call, and
        #   which epic_graph edits through
        def initialize(homes:)
          @homes = homes
          @epic_write = Lain::Tools::EpicWrite.new(homes:)
          @epic_graph = Lain::Tools::EpicGraph.new(epics: homes.epics)
          @epic_status = Lain::Tools::EpicStatus.new(homes:)
          @epic_show = Lain::Tools::EpicShow.new(homes:)
          freeze
        end

        # @param submitter [#submit] the chat's in-process gate submitter
        # @param critique [#call, nil] `(subject:, instructions:) -> String`; nil leaves out epic_review
        # @return [Array<Lain::Tool>]
        def tools(submitter:, critique: nil)
          [@epic_write, @epic_graph, @epic_status, @epic_show, *EpicMount.review_tool(homes, critique),
           EpicMount.submit_tool(homes, submitter)]
        end

        def mounted? = false

        # @return [Lain::Workspace] empty: a chat in no epic has no home to name
        def workspace = Lain::Workspace.empty

        # @return [Homes] where a written epic document is read back through
        attr_reader :homes
      end

      # The journaled home for any slug, guarded by the reviews every session
      # recorded for it. The mounted epic answers with the mount's own home, so
      # its one `Epic::Review` stays the only guard over its journal.
      class Homes
        # @param journal [#<<] where a write's {Lain::Epic::DocWritten} lands
        # @param root [String] the project root the home resolves under
        # @param paths [Paths] the state home the sessions directory resolves under
        # @param config [Config] `.lain/config.rb`, which says where epics live
        # @param mounted [Lain::Epic::Home::Journaled, nil] the mounted epic's home
        def initialize(journal:, root:, paths:, config:, mounted: nil)
          @journal = journal
          @root = root
          @paths = paths
          @config = config
          @mounted = mounted
        end

        # Folded per call rather than at startup: an unmounted chat pays for the
        # walk only when it writes, and a review opened since is still seen.
        # The mounted slug keeps the mount's own Review, folded once at startup.
        #
        # @param slug [String] the epic, checked against {Lain::Epic::Home::NAME}
        # @return [Lain::Epic::Home::Journaled]
        def for(slug)
          return @mounted if @mounted&.slug == slug

          Lain::Epic::Home::Journaled.new(Lain::Epic::Home.resolve(config: @config, paths: @paths, root: @root, slug:),
                                          journal: @journal, reviews: reviews(slug), signoffs: reopen)
        end

        # @return [String] the project root a path is shown relative to
        attr_reader :root

        # @return [Paths] the state home the project's trust and the sessions are read under
        attr_reader :paths

        # @return [#<<] the chat's session journal, where an epic_review round lands
        attr_reader :journal

        # Every session's, read per call, so a review from an earlier chat or a
        # moment ago is found by its id, and an answer the human gave in any
        # chat reaches the next review.
        #
        # @return [Journal::SessionJournals] the journaled {Lain::Epic::ReviewResult},
        #   {Lain::Telemetry::QuestionAnswered} and {Lain::Epic::GateDecision} records, oldest first
        def review_results
          Journal::SessionJournals.of(@paths, @root, types: [Lain::Epic::ReviewResult::JOURNAL_TYPE,
                                                             Lain::Epic::ReviewPack::ANSWERED,
                                                             Lain::Epic::SignoffQueue::JOURNAL_TYPE])
        end

        # The epic verbs, journaling into the chat's own session record.
        #
        # @return [CLI::Epic]
        def epics = Epic.new(root: @root, paths: @paths, config: @config, journal: @journal, homes: method(:for))

        private

        def reopen = EpicSubmit.reopen(journal: @journal, root: @root, paths: @paths, config: @config)

        def reviews(slug)
          Lain::Epic::Review.from_journal(EpicMount.prior_claims(@paths, root: @root), journal: @journal,
                                                                                       epic_slug: slug)
        end
      end

      # The slug resolves BEFORE the journal is opened or folded: the
      # overwhelmingly common chat is not in an epic at all, and it must pay one
      # directory listing to find that out rather than a fold of every session
      # this project has ever recorded.
      #
      # `SystemCallError` is rescued beside {Lain::Error} because the session
      # directory is created on demand ({Paths#sessions_dir}) and the epics
      # container is a path a user owns: a read-only state home must cost this
      # chat its review tool, never its startup.
      #
      # Under --no-journal the baton is not durable, and that is a comment rather
      # than a startup notice: it works in memory for the process's life, and
      # such a session writes no session file for --resume to resume anyway.
      #
      # @param chronicle [Epic::Chronicle] the epic's record, mounted read-write
      # @param options [Hash] the parsed CLI options; `:epic` names the slug
      # @param notice [#call, nil] told why a mount was abandoned; silent by default
      # @param root [String] the project directory the epic's home is resolved under
      # @param config [Config] `.lain/config.rb`, loaded by the caller: a file that
      #   will not load refuses the launch, and is never a reason to drop the tool
      # @param paths [Paths] the state home, shared by the mount and the null
      # @param injected [Hash] collaborators the caller substitutes, passed to {.mount}
      # @option injected [#call, nil] :bindings a thunk reading the live
      #   {HumanReplies}, which the tool reads at CALL time because it does not
      #   exist yet when the toolset is built
      # @return [EpicMount, NoEpic]
      def self.for(chronicle:, options:, root:, config:, notice: nil, paths: Paths.new, **injected)
        mount(chronicle:, options:, root:, config:, paths:, **injected)
      rescue Lain::Error, SystemCallError => e
        (notice || SILENT).call(unwired(e)) if worth_saying?(options[:epic], e)
        NoEpic.new(homes: Homes.new(journal: chronicle.record_journal, root:, paths:, config:))
      end

      # @param chronicle [Epic::Chronicle] the epic's record, mounted read-write
      # @param options [Hash] the parsed CLI options
      # @param root [String] the project directory the epic's home is resolved under
      # @param paths [Paths] where an epic's files live
      # @param config [Config] `.lain/config.rb`, loaded by the caller
      # @param bindings [#call, nil] a thunk reading the live {HumanReplies}
      # @param told [#call] the run's one line to the human, forwarded to the tool
      # @param changesets [#source, nil] builds the review source
      # @param surface [#present, #call, nil] where a changeset is drawn, or a
      #   thunk reading one
      # @param view [#open, #marks, #call, nil] the rendering a review gesture's
      #   row number resolves through, or a thunk reading one
      # @param policy [Lain::Review::Verdict::Policy, nil] verdict admissibility
      # @option options [String] :epic the slug `Epic#resolve_slug` refuses by
      #   name when it is ambiguous or unknown
      # @return [EpicMount]
      def self.mount(chronicle:, options:, told:, root:, config:, paths:,
                     bindings: nil, changesets: nil, surface: nil, view: nil, policy: nil)
        new(slug: Epic.new(root:, paths:, config:).resolve_slug(options[:epic], remedy: Lain::Epic::Remedy.chat("SLUG")),
            journal: chronicle.record_journal, root:, paths:, config:, bindings:, told:,
            changesets:, surface:, view:, policy:)
      end

      # Silent for the ordinary case, loud for every refusal a human could act
      # on.
      #
      # "Nobody named an epic and the home holds none" is exactly `slug.nil?`
      # plus {CLI::Epic::UnknownEpic}, and a startup line for it would fire in
      # every chat in every project that has never used the epic tier. Everything
      # else cost this session a tool it could have had, so it is said.
      def self.worth_saying?(slug, error) = !(slug.nil? && error.is_a?(Epic::UnknownEpic))

      # No sentence of its own bolted on: {CLI::Epic::Ambiguous} is asked on
      # behalf of `chat --epic`, so its remedy already names the flag a chat can
      # use. Adding one here is what made a notice name two commands.
      def self.unwired(error) = format(UNWIRED, reason: error.message)

      # Every session journal in this project, not merely this chat's: the claim
      # a restart has to rebuild was written by the session that died.
      # {Lain::Epic::Standing#journals} is not reused because its type filter is
      # the progress tier's and would materialize none of these.
      #
      # == What it costs, measured rather than guessed
      #
      # Startup, in-epic: 35 ms over 50 files / 2.7 MB, 203 ms over 300 files /
      # 32 MB. Outside an epic: 0 ms, because {.for} resolves the slug first and
      # the common chat stops there. Nothing prunes the session directory, so an
      # epic-using project pays a linearly growing tax at every start -- bounding
      # it (an mtime window, or chaining back through the session header) is a
      # follow-up against this walk.
      #
      # == Why folding EVERY file is the safer half of a real hazard
      #
      # A generation is a per-Review counter from 1, so two dead sessions can
      # both have handed out 1 for this slug, and one's close then releases the
      # other's held claim. Folding everything MITIGATES that: `Review::Replay`
      # takes its high-water across every record it is given, so each session
      # starts above every claim it can see, where a narrower fold would put
      # every session back at 1. What is left is the genuinely concurrent case,
      # which a generation carrying a session id would close.
      #
      # The root's directory, as {Lain::Epic::Standing#journals} reads it: a chat
      # files its claims under the root.
      #
      # @param paths [Paths] the state home the sessions directory resolves under
      # @param root [String] the project root
      # @return [Array<Hash>] every review open and close record on disk
      def self.prior_claims(paths, root:)
        Journal::SessionJournals.of(paths, root,
                                    types: [Lain::Epic::ReviewOpened::JOURNAL_TYPE,
                                            Lain::Epic::ReviewClosed::JOURNAL_TYPE]).to_a
      end

      # A collection, like {#tools}, so a chat with no critique seam carries no nil.
      def self.review_tool(homes, critique)
        critique ? [Lain::Tools::EpicReview.new(homes:, critique:)] : []
      end

      # The journals are asked for at call time, so a review id is looked up in
      # what every session has written by then.
      #
      # @param homes [Homes] whose journals a review id is looked up in
      # @param submitter [#submit] the chat's in-process gate submitter
      # @return [Lain::Tools::EpicSubmit]
      def self.submit_tool(homes, submitter)
        Lain::Tools::EpicSubmit.new(submitter:, reviews: -> { homes.review_results })
      end

      private_class_method :mount, :worth_saying?, :unwired

      attr_reader :slug, :review, :notes

      # The Review is built HERE and not behind a memo, so "one per slug" is
      # structural. It is also what puts the journal fold inside {.for}'s rescue:
      # a torn session file must cost the chat its review tool at startup, not
      # raise later out of the toolset build.
      #
      # @param slug [String] the epic this chat is mounted into, already resolved
      #   by `Epic#resolve_slug`
      # @param journal [#<<] where the epic records land -- the chat's own
      #   session journal, which is what {Lain::Epic::Standing#journals} reads back
      # @param root [String] the project root the epic's home is resolved under
      # @param paths [Paths] the XDG/project path authority
      # @param config [Config] `.lain/config.rb`, loaded -- carries what its
      #   `epics` verb declares
      # @param bindings [#call, nil] a thunk reading the live {HumanReplies},
      #   which the tool reads at CALL time because it does not exist yet when
      #   the toolset is built
      # @param told [#call] the run's one line to the human. Required and not
      #   defaulted, all the way down: this mount deliberately passes no
      #   `editor:` (see {#request_review}), so it is the only thing that names
      #   a file to the human, and a mount that silently defaulted it would open
      #   reviews nobody could learn about.
      # @param changesets [#source, nil] builds the {Lain::Review::Source} an
      #   `implementation` review reads its diff from; nil leaves the tool's
      #   {Lain::Tools::RequestReview::NoChangesets}, which refuses the stage
      # @param surface [#present, #call, nil] where a changeset is drawn, or a
      #   thunk reading one; nil leaves {Lain::Review::Surface::Null}
      # @param view [#open, #marks, #call, nil] the rendering a review gesture's
      #   row number resolves through, or a thunk reading one
      # @param policy [Lain::Review::Verdict::Policy, nil] whether a verdict may
      #   stand; nil leaves {Lain::Review::Verdict::Policy.default}
      def initialize(slug:, journal:, root:, paths:, config:, told:, bindings: nil,
                     changesets: nil, surface: nil, view: nil, policy: nil)
        @slug = slug
        @journal = journal
        @root = root
        @paths = paths
        @config = config
        @bindings = bindings
        @told = told
        # One ivar because they are one decision: the seams the changeset half
        # of the tool takes, which arrive together and forward together.
        @review_seams = { changesets:, surface:, view:, policy: }.freeze
        @notes = Lain::Tools::RequestReview::Notes.new(journal:)
        @review = rebuilt_review
      end

      # A collection rather than a tool-or-nil, so {Lain::CLI::Wiring::ToolsetBuild} appends
      # whatever the epic tier offers with no nil check -- {NoEpic} answers the
      # same message without request_review.
      #
      # @param submitter [#submit] the chat's in-process gate submitter, which
      #   needs the ask_human the toolset is built with
      # @param critique [#call, nil] `(subject:, instructions:) -> String`, which
      #   the chat's spawn runs a document critique through; nil leaves out epic_review
      # @return [Array<Lain::Tool>]
      def tools(submitter:, critique: nil)
        [*(@tools ||= [request_review, epic_write, epic_graph, epic_status, epic_show]),
         *EpicMount.review_tool(homes, critique), EpicMount.submit_tool(homes, submitter)]
      end

      def mounted? = true

      # The workspace line that names where this chat's epic lives, so the
      # model never guesses a path under `.lain/`.
      #
      # @return [Lain::Workspace]
      def workspace
        names = [epic_graph, epic_show, epic_status].map(&:name).join(", ")
        Lain::Workspace.empty.with("This chat is mounted on the epic #{slug}, whose home is #{home.path}. " \
                                   "Read and change it through #{names}.")
      end

      # The journaled home, guarded by the SAME Review the tool holds. A second
      # construction anywhere would leave the regeneration guard guarding
      # nothing.
      def home
        @home ||= Lain::Epic::Home::Journaled.new(
          Lain::Epic::Home.resolve(config: @config, paths: @paths, root: @root, slug:),
          journal: @journal, reviews: review,
          signoffs: EpicSubmit.reopen(journal: @journal, root: @root, paths: @paths, config: @config)
        )
      end

      # @return [Homes] where a written epic document is read back through
      def homes
        @homes ||= Homes.new(journal: @journal, root: @root, paths: @paths, config: @config, mounted: home)
      end

      private

      # `editor:` is deliberately not passed, and it is a finding rather than an
      # omission: the object answering `open_review` is {Frontend::Neovim}, which
      # {Repl#run} builds as a local and publishes only as its `command_inbox`,
      # so no wiring can reach it. {Tools::RequestReview::NoEditor} is therefore
      # the honest collaborator -- `told:` names the path and the human opens it
      # themselves, while the editor's `done` gesture still settles the review
      # because that rail IS the bound command inbox.
      #
      # Which makes `told:` load-bearing HERE and nowhere more: it is not one of
      # several ways the human finds out, it is the only one this construction
      # leaves, and the call parks on an unbounded await behind it. That is why
      # it is required rather than defaulted at every hop down to the tool.
      #
      # The changeset seams are supplied by nobody here either, but by {Wiring}
      # rather than by default -- while nothing injected them, every
      # `implementation` call in every real process refused with
      # {Tools::RequestReview::Refusals::NO_CHANGESET} and no spec could see it,
      # because a spec passes its own. A caller that passes none still gets a
      # tool that refuses the stage in one sentence naming the wiring.
      def request_review
        Lain::Tools::RequestReview.new(home:, review:, notes:, bindings: @bindings, told: @told,
                                       **@review_seams)
      end

      def epic_write = Lain::Tools::EpicWrite.new(homes:)

      def epic_graph = Lain::Tools::EpicGraph.new(epics: homes.epics)

      def epic_status = Lain::Tools::EpicStatus.new(homes:)

      def epic_show = Lain::Tools::EpicShow.new(homes:)

      # `Epic::Review.from_journal` and not `Review.new`, so a chat restarted
      # while a human still holds a file goes on refusing to overwrite it.
      #
      # It fails OPEN on its own records: {Journal::SessionJournals} counts and skips a
      # torn line of a type no sign-off rests on, so a `review_opened` torn by a
      # crash is simply gone, and `open?(path) == false` means only that no
      # readable claim says otherwise. A torn sign-off in the same directory
      # refuses the read, which {.for} turns into a chat with no review tool and
      # a notice naming the line.
      def rebuilt_review
        Lain::Epic::Review.from_journal(prior_claims, journal: notes, epic_slug: slug)
      end

      def prior_claims = EpicMount.prior_claims(@paths, root: @root)
    end
  end
end
