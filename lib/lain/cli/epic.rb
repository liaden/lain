# frozen_string_literal: true

module Lain
  module CLI
    # The `lain epic` verbs that work on one epic's own document: `status`,
    # which says where it stands, and `add`/`split`/`merge`, which edit its
    # issue graph. Every one returns a String and prints nothing -- only the
    # frontend touches a stream (output discipline).
    #
    # They are one class because they answer WHICH epic the same way. Each edit
    # verb used to construct one of these just to reach {#resolve_slug}, and a
    # second spelling of "the sole epic in the home" would let two verbs work on
    # different epics without either of them raising.
    #
    # The cost: seven objects hold one of these as `epics:` -- the Neovim status
    # view ({CLI::Wiring::EpicSeat}) among them -- and all seven asked only
    # questions until the edit verbs landed here, so an injected `epics:` is no
    # longer a read-only collaborator. Nobody calls the writers, and a consumer
    # that wants the narrow surface should take a duck of the three readers.
    #
    # `status` is read-only and deterministic, so two runs over the same home
    # and the same session files are diffable.
    #
    # == The remaining-work rule
    #
    # **Not done is remaining**, where done is {Epic::DONE} and nothing else.
    # `abandoned` still blocks whatever it blocked ({Epic::Graph#ready} satisfies
    # a blocker only when it is done), so treating it as finished -- an earlier
    # draft did -- named an abandoned issue in a `blocked by` annotation while
    # showing it nowhere. The rule keeps every id named in an annotation present
    # in the listing above it.
    #
    # == The edit verbs, and what they write
    #
    # `add`/`split`/`merge` are one {Epic::Graph} structural edit, applied,
    # journaled as a {Epic::GraphRevision} and written back to `epic.md` -- in
    # that order, because the edit is what can refuse. Every one reads a fresh
    # graph off disk and writes at most once, so a refusal (an unknown issue, a
    # would-be cycle, a duplicate id) leaves `epic.md` and the Journal exactly
    # as they were: nothing here degrades to a partial edit.
    #
    # The write goes through the `homes:` the caller lends, which a chat makes
    # {Epic::Home::Journaled}: its review baton refuses an edit while a human
    # holds `epic.md` under review ({Epic::Review}), so a split never rewrites
    # a file being read. Without `homes:` the write goes straight to the
    # artifact, as the command line does. The revision itself is journaled in
    # the vocabulary built for exactly that ({Epic::Scribe#graph_revised}).
    #
    # == Every constant from the epic tier is spelled in full
    #
    # It is spelled `Lain::Epic`, never `Epic`: the lexical scope here is
    # `Lain::CLI::Epic`, so a bare `Epic` resolves to THIS class and
    # `Epic::Home` would look for `Lain::CLI::Epic::Home`.
    class Epic
      # A slug was given and the home holds no such epic.
      class UnknownEpic < Error; end

      # A document name was given that names no kind of epic document.
      class UnknownDocument < Error; end

      # `merge` was asked to fold in a side that has already finished, or is in
      # flight: silently reopening it under the merged id would erase that
      # progress, so the caller is told which side and what it already is.
      class UnmergeableIssue < Error; end

      # `add`, `split` or `merge` would edit an issue the Journal still has a
      # question open about -- a sign-off parked awaiting a human, or one
      # already approved. {CLI::Epic#apply} reads no runtime state otherwise
      # ({Epic::Graph} is a pure document-level value), so this is the one
      # place a structural edit is checked against what a session actually did
      # with the issue it is about to rewrite.
      class GatedIssue < Error; end

      # No slug was given and the home holds more than one epic. Loud rather
      # than a guess: the alphabetically-first would report on work the caller
      # never asked about, in a command whose job is telling the truth about
      # which work is where.
      class Ambiguous < Error; end

      # How an ambiguity refusal spells the way out. The caller supplies the
      # MIDDLE, so every verb's advice is the invocation that just refused with
      # one slug added, and the trailing `SLUG` stays here rather than in four
      # strings that can drift apart.
      REMEDY = "name one: %<remedy>s"

      # The remedy for a caller that is not necessarily a command line: the epic
      # tools read status and shows through this class too.
      BY_SLUG = "pass its slug"

      # The container exists but cannot be listed. Its own class for
      # {Epic::Home::UnreadableArtifact}'s reason: an unreadable directory is not
      # "no epics yet", and the empty-home message would report a permissions
      # fault as a fresh project.
      class UnreadableHome < Error
        def initialize(path, cause)
          super("cannot list the epics in #{path}: #{cause.message}")
        end
      end

      # A file the session glob matched cannot be read as a journal. The session
      # directory is one the user owns, so a stray `weird.ndjson/` subdirectory
      # (EISDIR) or a mode-000 file (EACCES) is reachable without anything being
      # wrong with this tier -- and a raw `Errno::EISDIR` escapes exe/lain's
      # `rescue Lain::Error` and prints a backtrace at a user who asked for a
      # status report.
      #
      # Named, not skipped: a journal that cannot be read may hold this epic's
      # transitions, and walking past it reports stale progress as current. A
      # torn sign-off or stage line refuses under the same name, for the same
      # reason.
      # The refusal belongs to {Journal::SessionJournals}, which owns the read; kept as a
      # name here because this command's specs rescue it by this constant.
      UnreadableJournal = Journal::SessionJournals::Unreadable

      # Whether git ignores a path, answered by git itself.
      #
      # Repo mode exists so a team can review an epic in a pull request, and
      # this repository's own .gitignore holds `/.lain/`, which is where repo
      # mode resolves -- so a repo home can be invisible to the tool it was
      # chosen for. {Epic::Home} does not detect this: it is a pure path
      # calculator with no Sink and no subprocess, so the check belongs beside
      # the line that prints the resolved home.
      #
      # It asks and NEVER edits .gitignore -- what to ignore is the user's
      # policy. Unanswerable is "not ignored", not a failure: no git on PATH, or
      # a root that is no repository, must not fail a status report over a
      # warning about a setup that may not even be in use.
      class GitIgnores
        # What git says when it will not name the rule. `-v` always prints one,
        # so this is unreachable in practice; the alternative to a fallback is
        # an empty reason, which reads as "not ignored" and drops a true warning.
        UNNAMED = "an ignore rule this git would not name"

        # {Shell::Out} rather than backticks: it spawns without forking this
        # process, and it captures both streams, so nothing git says
        # interleaves into a Journal or a TTY.
        def initialize(root, shell_out_factory: Lain::Shell::Out.public_method(:new))
          @root = root
          @shell_out_factory = shell_out_factory
        end

        # The rule that ignores +path+, or "" when nothing does.
        #
        # A reason and not a predicate: "this is ignored" leaves the user to hunt
        # WHICH pattern did it, across a repo's .gitignore, .git/info/exclude and
        # the global core.excludesFile, and `-v` answers that for free.
        #
        # Exit 0 is ignored, 1 is not, 128 is could-not-answer (no repository
        # here) -- so only a literal 0 is a yes.
        def reason(path)
          shell = Lain::Isolation::WalkedCheckout.of(@root, shell_out_factory: @shell_out_factory)
                                                 .run("check-ignore", "-v", "--", path)
          return "" unless Shell::Out.ok?(shell)

          rule(shell.stdout)
        rescue SystemCallError
          ""
        end

        private

        # `-v` prints `<source>:<line>:<pattern>\t<pathname>`. The source field
        # is handed on verbatim rather than parsed apart: a pattern may hold a
        # colon, and `.gitignore:5:/.lain/` is already exactly what the user
        # would grep for.
        def rule(stdout)
          field = stdout.to_s.lines.first.to_s.split("\t").first.to_s.strip
          field.empty? ? UNNAMED : field
        end
      end

      # The one sentence a stage approved at bytes it no longer holds is reported in, so `lain epic status` and
      # the planning view cannot word it two ways.
      #
      # @param stage [#to_s] an epic-wide stage
      # @param view [Lain::Epic::GateView] its gate against the artifact's digest now
      # @return [String, nil] nil where the approval still covers the artifact, or there is none
      def self.unsubmitted_note(stage, view)
        case view.phase
        when :edited then "#{stage} was approved at other bytes and must be submitted again"
        when :gone then "#{stage} was approved but its file is gone; restore it, then submit it again"
        end
      end

      # `root:` defaults to the RESOLVED project's, not to `Dir.pwd`. A
      # `lain chat` mounts its epic under {Project::Resolver.default_project}'s
      # root, and this command must ask the same object or the two go blind to
      # each other's epics -- the resolver WALKS, so anything under a `.lain/`
      # already has root != cwd. They agreed before only because both read pwd.
      #
      # @param root [String] the project root; the config file and a repo-mode
      #   home both resolve under it
      # @param paths [Paths] injected, so a spec resolves against a throwaway
      #   XDG state home
      # @param config [Config] `.lain/config.rb`, already read
      # @param ignores [#reason] the git question, injected so no spec has to
      #   build a repository to exercise the warning
      # @param journal [#<<, nil] a journal the caller owns, which an edit's
      #   revision lands in; nil opens (and closes) one per edit
      # @param homes [#call, nil] answers a slug with the home an edit reads and
      #   writes through; nil resolves the plain home
      # @param runs [#call] answers an epic slug and issue ids with the ids no live run holds
      def initialize(root: Project::Resolver.default_project.root, paths: Paths.new, config: Config.load(root:, paths:),
                     ignores: GitIgnores.new(root), journal: nil, homes: nil, runs: Runs.new(root, paths:))
        @runs = runs
        @journal = journal
        @homes = homes || method(:home_for)
        @root = root
        @paths = paths
        @config = config
        @ignores = ignores
      end

      # @param slug [String, nil] the epic to report on; omitted resolves to the
      #   sole epic in the home
      # @param mermaid [Boolean] render {Epic::Mermaid} over the fold instead of
      #   the text projection -- the diagram is drawn from the same {#progress}
      #   this class exposes publicly, so a mermaid render and a text render
      #   can never disagree about which issue is ready
      # @return [String] the rendered projection, or the guidance an empty home
      #   deserves
      # @raise [Ambiguous, UnknownEpic, UnreadableHome] and any {Lain::Error}
      #   from the home, the document, or the fold -- exe/lain renders all of
      #   them as a message with no backtrace
      def status(slug = nil, mermaid: false)
        slugs = slugs_in(container)
        return unstarted(container) if slugs.empty?

        resolved = chosen(slug, slugs, container, remedy: BY_SLUG)
        mermaid ? Lain::Epic::Mermaid.render(progress(resolved)) : report(resolved)
      end

      # One of an epic's documents, verbatim, except an issue, which is shown
      # as its {Lain::Epic::IssueView}.
      #
      # @param doc [String] `research`, `epic`, `issues/ID` or `sources/NAME`
      # @param slug [String, nil] the epic; omitted resolves to the sole one
      # @return [String] the document's bytes, or an issue's rendered view
      # @raise [UnknownDocument] for any other name
      # @raise [Lain::Error] a missing document, an unresolvable epic, or an
      #   unwritable id
      def show(doc = "research", slug = nil)
        slugs = slugs_in(container)
        resolved = chosen(slug, slugs, container, remedy: BY_SLUG)
        document(home_for(resolved), doc)
      end

      # WHICH epic a bare command means: the sole one in the home, or the named
      # one checked against it.
      #
      # Public because every epic verb has to answer it the SAME way -- a second
      # spelling of "the sole epic" would let two verbs report on different work,
      # silently, since neither would raise. `remedy` has no default for the
      # same reason: it would let the NEXT verb inherit advice for a command its
      # operator never ran.
      #
      # @param slug [String, nil]
      # @param remedy [String] the command line the operator should run instead, slug as SLUG, built with {Lain::Epic::Remedy}
      # @return [String] the resolved slug
      # @raise [Ambiguous, UnknownEpic, UnreadableHome]
      def resolve_slug(slug = nil, remedy:) = chosen(slug, slugs_in(container), container, remedy:)

      # The Journal's runtime truth folded over `epic.md`, for a slug already
      # resolved (through {#resolve_slug} or {#status}'s own `chosen`).
      #
      # Public so a second renderer over the same fold -- {Epic::Mermaid} here,
      # the `lain://status` buffer later -- asks this object rather than
      # re-walking {Home} and {Journals} itself, which is what keeps a text
      # report and a diagram of the SAME epic from ever disagreeing about which
      # issue is ready. `slug` is required and unchecked against the container
      # on purpose: every caller already resolved it, and re-validating here
      # would just be a second copy of {#resolve_slug}'s own rule.
      #
      # @param slug [String] a real epic slug, already resolved
      # @return [Epic::Progress]
      # @raise [Lain::Error] from the home or the fold
      def progress(slug)
        Lain::Epic::Progress.fold(journals_for(slug).to_a, graph: home_for(slug).read_epic, epic_slug: slug)
      end

      # The digest a gate is read against: the artifact as it stands, or for an implementation, whose changeset
      # has no artifact in the epic home to re-read, the standing digest.
      #
      # @param partition [Lain::Epic::SignoffQueue::Partition]
      # @param standing [Lain::Epic::Signoff::Decision, nil] the partition's newest settling verdict
      # @return [String, nil] nil where the artifact is gone
      def digest_now(partition, standing)
        return standing&.digest if partition.stage == "implementation"

        artifact_digest(partition.epic_slug, partition.stage, partition.issue_id)
      end

      # The stage {#progress} would read, from the same journals but without
      # the document: research is approved before epic.md is written, and an
      # approval still has to know where the epic stands.
      #
      # @param slug [String] a real epic slug, already resolved
      # @return [Epic::Stage]
      # @raise [Lain::Error] from the fold
      def stage(slug) = Lain::Epic::Progress.stage(journals_for(slug).to_a, epic_slug: slug)

      # @param id [String] the new issue's id
      # @param title [String] the new issue's title
      # @param slug [String, nil] the epic; omitted resolves to the sole one
      # @param discovered_from [String, nil] the live issue this one grew out
      #   of, if any
      # @return [String] the applied edit, rendered
      # @raise [Lain::Error] any refusal from {Epic::Issue} or {Epic::Graph},
      #   before anything is written
      def add(id, title, slug = nil, discovered_from: nil)
        apply(slug, remedy: "lain epic add ISSUE_ID TITLE SLUG") do |graph|
          fiber = nil
          revised = graph.add(Lain::Epic::Issue.new(id:, title:), discovered_from:) { |cut| fiber = cut }
          [revised, fiber]
        end
      end

      # {#add} for an issue a caller has already built WHOLE -- edges,
      # description and provenance included -- which is what a QA checkpoint
      # files: a fix that blocks the checkpoint it was found at. The same one
      # write path, so the edit is refused, written and journaled exactly as an
      # `epic add` is.
      #
      # @param issue [Epic::Issue] the arriving issue
      # @param slug [String, nil] the epic; omitted resolves to the sole one
      # @return [String] the applied edit, rendered
      # @raise [Lain::Error] any refusal from {Epic::Graph}, before anything is
      #   written
      def file(issue, slug = nil)
        apply(slug, remedy: "lain epic add ISSUE_ID TITLE SLUG") do |graph|
          fiber = nil
          revised = graph.add(issue) { |cut| fiber = cut }
          [revised, fiber]
        end
      end

      # @param id [String] the issue leaving
      # @param into [String] the parts arriving, comma-separated ids -- each
      #   inherits `id`'s title, description and criteria; an author edits
      #   `epic.md` afterward to tell the parts apart
      # @param slug [String, nil] the epic; omitted resolves to the sole one
      # @param subjects [Hash{String => String}] each part's own test subject; a
      #   part not named here has none, and that is refused when `id` has one
      # @return [String] the applied edit, rendered
      # @raise [Error] naming `id`, before anything is written
      # @raise [Lain::Error] any other refusal from {Epic::Graph}, likewise
      #   before anything is written
      def split(id, into, slug = nil, subjects: {})
        apply(slug, remedy: "lain epic split ISSUE_ID SLUG") do |graph|
          original = graph.fetch(id)
          parts = Listed.comma(into).map { |part_id| split_part(original, part_id, subjects) }
          refuse_unplaced_parts!(original, parts)
          fiber = nil
          revised = graph.split(id, into: parts) { |cut| fiber = cut }
          [revised, fiber]
        end
      end

      # @param left [String] one issue leaving
      # @param right [String] the other issue leaving
      # @param slug [String, nil] the epic; omitted resolves to the sole one
      # @param as [String] the merged issue's id
      # @param title [String, nil] the merged issue's title; defaults to
      #   combining both sides' so the command is usable without it
      # @return [String] the applied edit, rendered
      # @raise [UnmergeableIssue] naming a side already done or in_flight
      # @raise [Lain::Error] any refusal from {Epic::Issue} or {Epic::Graph},
      #   before anything is written
      def merge(left, right, slug = nil, as:, title: nil)
        apply(slug, remedy: "lain epic merge LEFT RIGHT SLUG") do |graph|
          left_issue = graph.fetch(left)
          right_issue = graph.fetch(right)
          refuse_finished_side!(left_issue, right_issue)
          arrival = Lain::Epic::Issue.new(id: as, title: title || merged_title(left_issue, right_issue),
                                          description: merged_description(left_issue, right_issue),
                                          criteria: merged_criteria(left_issue, right_issue),
                                          subject: left_issue.subject, level: left_issue.level)
          fiber = nil
          revised = graph.merge(left, right, as: arrival) { |cut| fiber = cut }
          [revised, fiber]
        end
      end

      # @param kind [String] `blocks` or `related`
      # @param from [String] the issue that gains the edge
      # @param to [String] the issue the edge names
      # @param slug [String, nil] the epic; omitted resolves to the sole one
      # @return [String] the applied edit, rendered
      # @raise [Lain::Error] a cycle, a repeated edge or an unknown issue, before anything is written
      def link(kind, from, to, slug = nil)
        amended(slug) { |graph, cut| graph.link(kind, from, to, &cut) }
      end

      # {#link}'s inverse, with the same parameters.
      def unlink(kind, from, to, slug = nil)
        amended(slug) { |graph, cut| graph.unlink(kind, from, to, &cut) }
      end

      # @param id [String] the issue to retitle
      # @param title [String] its new title
      # @param slug [String, nil] the epic; omitted resolves to the sole one
      # @return [String] the applied edit, rendered
      def retitle(id, title, slug = nil)
        amended(slug) { |graph, cut| graph.retitle(id, title, &cut) }
      end

      # {#retitle} for the description.
      def describe(id, description, slug = nil)
        amended(slug) { |graph, cut| graph.describe(id, description, &cut) }
      end

      # {#retitle} for the test subject.
      def subject(id, subject, slug = nil)
        amended(slug) { |graph, cut| graph.subject(id, subject, &cut) }
      end

      private

      # The in-place edits' shape: the graph op takes the callback that catches
      # its fiber, and {#apply} wants graph and fiber back together.
      def amended(slug)
        apply(slug, remedy: "pass the epic's slug") do |graph|
          fiber = nil
          revised = yield(graph, ->(cut) { fiber = cut })
          [revised, fiber]
        end
      end

      # A part never inherits the subject: two parts mirroring one source file
      # would write their failing tests to the same path.
      def split_part(original, part_id, subjects)
        original.with(id: part_id, subject: subjects[part_id])
      end

      def refuse_unplaced_parts!(original, parts)
        unplaced = parts.select { |part| part.subject.nil? }.map(&:id)
        return if original.subject.nil? || unplaced.empty?

        raise Lain::Error, "issue #{original.id.inspect} has a test subject, so each part must name its own: " \
                           "#{unplaced.join(", ")} have none. Give each part a `Subject: <path>` line in epic.md"
      end

      # Memoized: three of the four callers above ask for it in one invocation,
      # and it is pure path arithmetic over values this object already holds.
      def container = @container ||= Lain::Epic::Home.container(config: @config, paths: @paths, root: @root)

      def home_for(slug) = Lain::Epic::Home.resolve(config: @config, paths: @paths, slug:, root: @root)

      # ONE {Journals}, so the records folded and the directory reported are the
      # same walk rather than two that could disagree.
      def report(slug)
        home = home_for(slug)
        walked = journals_for(slug)
        progress = Lain::Epic::Progress.fold(walked.to_a, graph: home.read_epic, epic_slug: slug)
        stopped, unchecked = stopped_in(slug, progress)
        Report.new(slug:, path: home.path, sessions: walked.where, progress:, note: untracked_note(home.path), stopped:,
                   closed: [closed_stage_note(slug, progress.stage, walked.to_a), unchecked,
                            *unsubmitted_notes(slug, walked.to_a)].reject(&:empty?).join("\n")).to_s
      end

      # @return [Array(Array<String>, String)] the stopped ids, and a note when liveness could not be read
      def stopped_in(slug, progress)
        ids = progress.in_flight_ids
        [ids.empty? ? [] : @runs.call(slug, ids), ""]
      rescue Runs::Unchecked => e
        [[], "liveness not checked, so no issue is claimed stopped: #{e.message}"]
      end

      # A stage standing approved at bytes its artifact no longer holds opens nothing: the boundary
      # reads it as not approved, and only a fresh submit settles it.
      def unsubmitted_notes(slug, records)
        signoff = Lain::Epic::Signoff.from_journal(records)
        (Lain::Epic::STAGES - Lain::Epic::ISSUE_STAGES).filter_map do |stage|
          self.class.unsubmitted_note(stage, gate_view(signoff, slug, stage, nil))
        end
      end

      # An issue-scoped earlier stage is approved per issue, so no single
      # answer exists for the epic as a whole and it is left out.
      def closed_stage_note(slug, stage, records)
        blocked = stage.blocked_by(Lain::Epic::SignoffQueue.from_journal(records), epic_slug: slug)
        parked = blocked[:parked].map(&:name)
        unapproved = blocked[:unapproved].reject(&:issue_scoped?).map(&:name)
        reasons = [("#{parked.join(", ")} still holds parked sign-offs" unless parked.empty?),
                   ("#{unapproved.join(", ")} is not approved" unless unapproved.empty?)].compact
        reasons.empty? ? "" : "#{stage} is not open: #{reasons.join("; ")}"
      end

      def journals_for(slug) = Journals.new(paths: @paths, root: @root, epic_slug: slug)

      def records_for(slug) = journals_for(slug).to_a

      # A directory whose name is a legal slug. Anything else is skipped rather
      # than refused: no epic can be spelled that way, so a stray `.DS_Store`
      # must not stop a real epic being reported.
      def slugs_in(container)
        return [] unless File.directory?(container)

        Dir.children(container).select { |entry| epic_dir?(container, entry) }.sort
      rescue SystemCallError => e
        raise UnreadableHome.new(container, e)
      end

      def epic_dir?(container, entry)
        Lain::Epic::Home::NAME.match?(entry) && File.directory?(File.join(container, entry))
      end

      def chosen(slug, slugs, container, remedy:)
        return sole(slugs, container, remedy:) if slug.nil?
        return slug if slugs.include?(slug)

        held = slugs.empty? ? "no epics" : listed(slugs)
        raise UnknownEpic, "no epic #{slug.inspect} in #{container} -- it holds #{held}"
      end

      # An empty home is reachable only through {#resolve_slug}: {#status}
      # answers {#unstarted} before it ever chooses. "holds 0 epics ()" would be
      # a sentence about nothing, so the emptiness is said outright.
      def sole(slugs, container, remedy:)
        raise UnknownEpic, "no epics yet in #{container} -- there is nothing to name" if slugs.empty?
        return slugs.first if slugs.one?

        raise Ambiguous, "#{container} holds #{slugs.size} epics (#{listed(slugs)}) -- " +
                         format(REMEDY, remedy:)
      end

      def document(home, doc)
        kind, id = doc.split("/", 2)
        case [kind, id]
        in ["research", nil] then home.research.read
        in ["epic", nil] then home.epic.read
        in ["issues", String] then Lain::Epic::IssueView.read(home, id).to_markdown
        in ["sources", String] then home.source(id).read
        else raise UnknownDocument,
                   "no document #{doc.inspect} -- name one of research, epic, issues/ID or sources/NAME"
        end
      end

      def listed(slugs) = slugs.map { |slug| "`#{slug}`" }.join(", ")

      # An empty home is a fresh project, not a failure: guidance and exit 0,
      # where a raise would exit nonzero over a state every epic passes through.
      def unstarted(container)
        ["no epics yet in #{container}", untracked_note(container),
         "start one with the research-epic skill -- it interviews you, writes research.md, " \
         "and lands epic.md in a new SLUG/ directory here"].reject(&:empty?).join("\n")
      end

      # Said in the output rather than raised: the status an ignored repo home
      # hides is exactly what the caller asked for. Only repo mode can have it,
      # so git is not even asked otherwise. The rule is named in the message
      # because the actionable half is WHICH pattern to drop, not that one
      # exists.
      def untracked_note(path)
        return "" unless @config.epics_home == :repo

        rule = @ignores.reason(path)
        return "" if rule.empty?

        "warning: #{rule} makes git ignore this home, so these epics are invisible to review -- " \
          "repo mode exists to put them in a pull request. Drop that pattern " \
          "(this command never edits .gitignore)."
      end

      def merged_title(left, right) = "#{left.title} / #{right.title}"

      # Both sides' prose, kept rather than dropped: a merge with `title:`
      # given still lost the departing issues' descriptions before this, one
      # blank paragraph away from disappearing for good. Empty defaults drop
      # out rather than leaving a stray blank paragraph for a side nobody wrote
      # anything on.
      def merged_description(left, right) = [left.description, right.description].reject(&:empty?).join("\n\n")

      # Both sides' acceptance criteria as scenarios in ONE fence -- the
      # document grammar Issue enforces allows exactly one criteria block per
      # issue, so two fences could not both survive the round trip. Re-rendered
      # from the parsed IR rather than string-spliced, which is what lets two
      # criteria blocks that disagree only in an already-refused way (a bad
      # fence, say) still combine into one that is genuinely well-formed.
      def merged_criteria(left, right)
        scenarios = [left, right].filter_map(&:criteria)
                                 .flat_map { |source| Lain::Gherkin::Criteria.parse(source).to_a }
        return nil if scenarios.empty?

        fence = Lain::Gherkin::Parse::FENCE
        "#{fence}#{Lain::Gherkin::Parse::TAG}\n#{scenarios.map(&:render).join("\n\n")}\n#{fence}\n"
      end

      # Reopening a side that already finished, or that is mid-flight, under a
      # merged id would erase the work it recorded -- {Epic::DONE} and
      # `"in_flight"` are the two statuses a merge must never silently fold in.
      # `abandoned` is deliberately not here: it is unfinished work, exactly
      # the shape a merge exists to fold.
      def refuse_finished_side!(left, right)
        finished = [left, right].find { |issue| [Lain::Epic::DONE, "in_flight"].include?(issue.status) }
        return unless finished

        raise UnmergeableIssue, "issue #{finished.id.inspect} is #{finished.status} -- a merge cannot fold in a " \
                                "side that is already done or in_flight"
      end

      # The one shape every edit shares. The read and the write are two
      # different touches of the SAME artifact deliberately -- nothing here
      # holds the graph across the block, so a refusal inside the block leaves
      # the write uncalled rather than calling it on a half-built value.
      #
      # `source` is read through `home.epic` rather than `Home#read_epic`, and
      # read exactly once: `Home#read_epic` parses and drops the preamble, and
      # `Home#write_epic` never takes one back, which between them would
      # delete whatever prose a human put above the first heading on every
      # edit this method makes. Parsing `source` twice (once for the preamble,
      # once for the graph the block edits) keeps both readings of the one
      # write `journal_revision` records.
      #
      # The write runs BEFORE `journal_revision`, not after: a crash in
      # that window (disk full, `SIGKILL`) leaves `epic.md` advanced to the
      # new graph with no `graph_revision` record of the edit -- reviewed and
      # kept deliberately, because the other order is worse. Journaling first
      # would record an edit that then fails to land, which is a record lying
      # about the artifact; this way the artifact never lies about itself,
      # only the audit trail is short one entry. The cost is real but narrow:
      # the lineage chain a replay walks is missing exactly that edit, and
      # nothing reads `graph_revision` records for anything but that replay
      # today -- `epic.md` itself, `Progress.fold`, and every other reader
      # answer straight from the graph that is actually on disk.
      def apply(slug, remedy:)
        resolved = resolve_slug(slug, remedy:)
        home = @homes.call(resolved)
        source = home.epic.read
        preamble = Lain::Epic::Document.preamble_of(source)
        parsed = Lain::Epic::Document.parse_markdown(source)
        # Read outside {Epic::Home#read_epic} for the preamble's sake (see
        # above), so this owes the graph it parsed the same question that
        # method asks its own -- an id {Document} accepted that this epic's
        # Home could never write.
        Lain::Epic::Home.refuse_unwritable_ids!(parsed)
        revised, fiber = yield(parsed)
        refuse_unemittable_arrivals!(parsed, revised)
        refuse_gated_edit!(resolved, fiber, parsed, revised)
        home.epic.write(Lain::Epic::Document.to_markdown(revised, preamble:))
        journal_revision(resolved, fiber)
        Applied.new(resolved, fiber).to_s
      end

      # The pre-edit graph was checked above, so only what the edit introduced
      # can still be unwritable; an id already in the file keeps its repair
      # message rather than blocking every later edit.
      def refuse_unemittable_arrivals!(before, after)
        known = before.ids
        after.reject { |issue| known.include?(issue.id) }.each do |issue|
          failures = issue.emittable_failures
          raise Lain::Epic::MalformedIssue, "issue #{issue.id.inspect}: #{failures.join("; ")}" if failures.any?
        end
      end

      # Every id the fiber's revision is about to remove -- empty for `add`,
      # which removes nothing -- checked against what the Journal says about
      # it. Run after the edit already validated structurally ({Epic::Graph}'s
      # own id, dangling-edge and cycle refusals) and before either write, so a
      # gated id leaves both `epic.md` and the Journal exactly as they were.
      #
      # @param slug [String] the epic being edited
      # @param fiber [Epic::GraphFiber] the edit about to be journaled
      # @param before [Epic::Graph] the graph as read
      # @param after [Epic::Graph] the graph the edit built
      # @raise [GatedIssue] naming the id and the gate holding it
      def refuse_gated_edit!(slug, fiber, before, after)
        signoff = Lain::Epic::Signoff.from_journal(records_for(slug))
        (fiber.preimage | rewritten_ids(before, after)).each { |issue_id| refuse_if_gated!(slug, signoff, issue_id) }
      end

      # A gate's digest is the {Epic::IssueView}'s bytes, which carry the derived
      # Blocked by line, so a neighbour is rewritten when that view changes and
      # not only when its stored {Epic::Issue} does. The authored half is the
      # same on both sides, so it is left out of the comparison.
      def rewritten_ids(before, after)
        before.ids.select { |id| after.ids.include?(id) && view_digest(before, id) != view_digest(after, id) }
      end

      def view_digest(graph, id)
        Lain::Epic::IssueView.new(issue: graph.fetch(id), graph:, authored: "").digest
      end

      # The phases that stale what a human is looking at when the issue is rewritten: a draft waiting on
      # them, a hold asking the work to wait, or an approval of the bytes as they stand. An approval of
      # other bytes, or of a file that is gone, covers nothing the edit could stale.
      REFUSED_PHASES = %i[parked held approved].freeze
      private_constant :REFUSED_PHASES

      REMEDIES = { parked: "approve or deny it", held: "answer or release the hold",
                   approved: "discard or re-approve it" }.freeze
      private_constant :REMEDIES

      def refuse_if_gated!(slug, signoff, issue_id)
        gated = Lain::Epic::ISSUE_STAGES.map { |stage| gate_view(signoff, slug, stage, issue_id) }
                                        .find { |view| REFUSED_PHASES.include?(view.phase) }
        return unless gated

        raise GatedIssue, "issue #{issue_id.inspect} holds a #{gated.phase} #{gated.partition.stage} gate " \
                          "(#{gate_digest_of(gated)}) -- #{REMEDIES.fetch(gated.phase)} " \
                          "before editing this epic's graph"
      end

      # @param slug [String] a real epic slug, already resolved
      # @param stage [#to_s] the stage whose artifact is asked about
      # @param issue_id [String, nil] the issue, for an issue-scoped stage
      # @return [String, nil] the artifact's digest as it stands now; nil where it is gone
      def artifact_digest(slug, stage, issue_id)
        EpicSubmit::Digests.new(config: @config, paths: @paths, root: @root).digest(slug, stage, issue_id)
      end

      def gate_view(signoff, slug, stage, issue_id)
        partition = Lain::Epic::SignoffQueue::Partition.new(epic_slug: slug, stage:, issue_id:)
        signoff.view(partition, current: digest_now(partition, signoff.standing(partition)))
      end

      def gate_digest_of(view)
        case view.phase
        when :parked then view.waiting.first
        when :held then view.held.first
        else view.standing.digest
        end
      end

      # A lent journal is the caller's to close. Otherwise opened and closed
      # around this one write, the way {EpicSubmit} opens one around its one
      # decision: the fiber is already known good (it named the
      # graph `write_epic` just wrote), so nothing here can refuse.
      def journal_revision(slug, fiber)
        return Lain::Epic::Scribe.new(epic_slug: slug, journal: @journal).graph_revised(fiber) if @journal

        journal = Journal.open(paths: @paths, root: @root)
        begin
          Lain::Epic::Scribe.new(epic_slug: slug, journal:).graph_revised(fiber)
        ensure
          journal.close
        end
      end

      # One structural edit's report: what it moved and the digest pair a
      # replay would check. Held apart from the three edit verbs because
      # "resolve the epic, read the graph, run the edit, write it back,
      # journal the fiber" is one shape all three share -- the only thing that
      # differs is what the edit itself is, which arrives at {#apply} as a
      # block, and this is only the rendering of what came back.
      #
      # The block runs BEFORE anything is written: {Epic::Graph}'s own
      # operations (`fetch`, `split`, `merge`, `Graph.new` under the hood) are
      # what refuse an unknown id, a self-merge, or a graph that would carry a
      # cycle, and every one of those refusals raises out of the block, past
      # `write_epic` and `graph_revised`, before either runs -- so this class
      # only ever renders a fiber that already named a graph on disk.
      class Applied
        EDGE_OPERATIONS = %w[link unlink].freeze

        def initialize(slug, fiber)
          @slug = slug
          @fiber = fiber
        end

        def to_s
          return edge_sentence if EDGE_OPERATIONS.include?(@fiber.operation)

          ["#{@fiber.operation} applied to epic `#{@slug}`: #{ids(@fiber.preimage)} -> #{ids(@fiber.results)}",
           "  epic.md written; graph #{@fiber.before} -> #{@fiber.after}"].join("\n")
        end

        private

        def edge_sentence
          args = @fiber.arguments
          verb = @fiber.operation == "link" ? "linked" : "unlinked"
          ["#{verb} `#{args["from"]}` #{args["kind"]} `#{args["to"]}` in epic `#{@slug}`",
           "  epic.md written; graph #{@fiber.before} -> #{@fiber.after}"].join("\n")
        end

        def ids(list) = list.empty? ? "(none)" : list.map { |id| "`#{id}`" }.join(", ")
      end
      private_constant :Applied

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

        # Which files, in what order, is {Journal::SessionJournals}' contract; what stays
        # here is WHICH RECORDS ARE THIS EPIC'S. The extraction also fixed a real
        # defect: `Dir.glob` treats the DIRECTORY name as a pattern, so a
        # `$XDG_STATE_HOME` containing `[` matched nothing -- silently.
        # {Journal::SessionJournals} uses `Dir.children` and pins the case.
        def files = walk.files

        # The directories this walk folded, forwarded so {Report} can print them:
        # the container is keyed on the root, the records on two directories.
        def where = walk.where

        private

        # Both the root's directory (where a chat files) and the working
        # directory's (where `lain epic submit` writes), or a verdict submitted
        # from a subdirectory would be invisible to `status`.
        # Pinned by spec/lain/seams/epic_project_keying_seam_spec.rb.
        def walk = @walk ||= Journal::SessionJournals.of(@paths, @root, types: epic_types)

        # The list bounds WHAT GETS MATERIALIZED, not what gets believed.
        # Ordering has to sort, so without this filter every record of every
        # session this project ever ran lands in one Array for the sake of a
        # handful of epic records. It is not a correctness guard, and a probe
        # proved it: opening it to everything changes no output, because the fold
        # dispatches by type itself and ignores what it does not recognize.
        def epic_types
          [Lain::Epic::IssueTransition::JOURNAL_TYPE,
           Lain::Epic::StageTransition::JOURNAL_TYPE,
           Lain::Epic::SignoffQueue::JOURNAL_TYPE]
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

      # Which in-flight issues no live run holds, read off the leases: a run
      # takes a clone lease naming its pid and switches it onto the issue's
      # branch, and a journal alone cannot tell a running issue from one whose
      # run died. Clones are the only checkout production leases.
      class Runs
        # The leases could not be listed, so nothing can be said about a run.
        class Unchecked < Lain::Error; end

        def initialize(root, paths: Paths.new, table: Lain::Isolation::LeaseLock::ProcessTable.new,
                       shell_out_factory: Lain::Shell::Out.public_method(:new))
          @root = root
          @paths = paths
          @table = table
          @shell_out_factory = shell_out_factory
        end

        # @param slug [String] the epic
        # @param ids [Array<String>] in-flight issue ids
        # @return [Array<String>] those no live lease holds
        # @raise [Unchecked] when the repository or its leases cannot be read
        def call(slug, ids)
          held = holding
          ids.reject { |id| held.include?("refs/heads/#{Lain::CLI::EpicDriver::IssueActor.branch_name(slug, id)}") }
        rescue Lain::Isolation::Checkout::Failed => e
          raise Unchecked, e.message
        end

        private

        def holding = registry.entries.select { |entry| entry.lock.held?(@table) }.map(&:branch)

        def registry
          repo = Lain::Project::Repository.nearest(@root, paths: @paths, home: @paths.home_or_nil)
          raise Unchecked, "#{@root} is not in a git repository" unless repo.found?

          leases = Lain::CLI::IsolationBackend.worktree_root(repo.path, paths: @paths)
          Lain::Isolation::Clone::Registry.new(repo_root: repo.path, root: leases, paths: @paths,
                                               shell_out_factory: @shell_out_factory)
        end
      end
      private_constant :Runs

      # The text projection of one {Epic::Progress}: summary, the ready set, the
      # remaining issues by wave. Its own object because rendering is not
      # resolving -- it knows nothing about config, homes, or journals.
      #
      # The boundary is the Progress rather than the prose: the empty-home
      # guidance and the tracking warning are produced BEFORE any epic has been
      # chosen, so moving them here would mean constructing a Report with nothing
      # to report on. They arrive as the `note` this object simply prints.
      class Report
        # `sessions:` is printed rather than merely held: one epic at one home
        # folds different records from different working directories and reports
        # different progress, with nothing else in the output to say why.
        def initialize(slug:, path:, sessions:, progress:, note:, stopped: [], closed: "")
          @stopped = stopped
          @slug = slug
          @closed = closed
          @path = path
          @sessions = sessions
          @progress = progress
          @note = note
        end

        def to_s = [preamble, ready, remaining].join("\n\n")

        private

        def preamble
          ["epic `#{@slug}` — #{@progress.summary(stopped: @stopped)}", "home: #{@path}", "sessions: #{@sessions}",
           @closed, @note]
            .reject(&:empty?).join("\n")
        end

        # First, because it answers "what do I do now". Ready issues appear
        # again below in their wave -- the wave listing is everything that
        # remains, and hiding them would make the dependency picture wrong.
        def ready
          issues = [*@progress.ready, *stopped_issues]
          return "ready: nothing#{because}" if issues.empty?

          ["ready:", *issues.map { |issue| "  #{glyph(issue)}" }].join("\n")
        end

        # A stopped issue is still `in_flight` in the journal, which is the status the driver launches
        # from, so the next run starts it. Never reached with an empty ready set, so {#because} counts none.
        def stopped_issues = @progress.graph.select { |issue| @stopped.include?(issue.id) }

        # Why nothing is ready, COUNTED rather than asserted. The first draft
        # said "every remaining issue is blocked or already moving", false in
        # five shapes -- an abandoned issue is neither, and on a finished epic it
        # claimed a reason for issues that do not exist, one line above
        # "remaining: nothing". It now tallies the residual set or says nothing.
        def because
          tallies = residual_tally
          tallies.empty? ? "" : " (#{tallies.join(", ")})"
        end

        # `pending` is reported as BLOCKED by derivation: ready is
        # pending-with-every-blocker-done, so while the ready set is empty every
        # pending issue necessarily has an unfinished blocker. Ordered by the
        # pipeline, not by count, so two runs of one epic read the same way.
        def residual_tally
          open = @progress.graph.reject { |issue| issue.status == Lain::Epic::DONE }
          { "blocked" => "pending", "in flight" => "in_flight", "abandoned" => "abandoned" }
            .map { |label, status| [label, open.count { |issue| issue.status == status }] }
            .reject { |_label, count| count.zero? }
            .map { |label, count| "#{count} #{label}" }
        end

        def remaining
          waves = residual_waves
          return "remaining: nothing -- every issue is done" if waves.empty?

          ["remaining, by wave:", *waves.flat_map { |number, issues| wave(number, issues) }].join("\n")
        end

        # {Epic::Graph#waves} is status-blind by design, which is correct as a
        # DAG layering and wrong as a to-do list. Done issues are dropped and an
        # emptied wave disappears, but the survivors KEEP their numbers: a wave
        # names a layer of the graph, which does not move when work lands, and
        # renumbering would make "wave 3" mean something different every morning.
        def residual_waves
          @progress.graph.waves.each_with_index.filter_map do |issues, index|
            open = issues.reject { |issue| issue.status == Lain::Epic::DONE }
            [index + 1, open] unless open.empty?
          end
        end

        def wave(number, issues)
          ["  wave #{number}", *issues.map { |issue| "    #{glyph(issue)}#{blockers(issue)}" }]
        end

        # The blockers still HOLDING this issue -- the same test
        # {Epic::Graph#ready} applies, so the two cannot disagree about stuck.
        def blockers(issue)
          holding = blockage.holding(issue.id)
          return "" if holding.empty?

          " (blocked by #{holding.map { |id| "`#{id}`" }.join(", ")})"
        end

        # Memoized because this report reads one fixed fold: the relation was
        # rebuilt per issue otherwise -- see {Epic::Blockage}.
        def blockage = @blockage ||= Lain::Epic::Blockage.of(@progress.graph)

        # The document's own marks, so a status reads here the way the markdown
        # spells it.
        def glyph(issue)
          "[#{Lain::Epic::Document::STATUS_MARKS.fetch(issue.status)}] `#{issue.id}` #{issue.title}"
        end
      end
      private_constant :Report
    end
  end
end
