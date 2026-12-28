# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# `exe/lain` is a script, not a lib file; it guards its own `LainCLI.start`, so
# loading it here defines the Thor commands without running one. Needed by the
# "the argv a refusal advises" group, which replays each remedy through the
# REAL command line rather than trusting a literal.
load File.expand_path("../../../exe/lain", __dir__) unless defined?(LainCLI::Epic)

# `lain epic status` is the read-only projection of the epic tier: the document
# an author wrote, with the Journal's runtime truth folded over it.
#
# Two things here are easy to get wrong and are specified rather than assumed.
# First, an epic spans DAYS and SESSIONS, so the journal is plural -- the
# newest-session shortcut every other report command takes would silently drop
# last week's transitions. Second, `Graph#waves` is status-blind by design, so
# the remaining-work view is computed from the folded statuses; a finished first
# wave is not "start here".
RSpec.describe Lain::CLI::Epic do
  around do |example|
    Dir.mktmpdir do |tmp|
      @tmp = tmp
      FileUtils.mkdir_p(root)
      example.run
    end
  end

  def root = File.join(@tmp, "project")
  def state_home = File.join(@tmp, "state")
  def paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => state_home, "HOME" => state_home })
  def config(home = :xdg) = Lain::Config.new(epics: Lain::Config::Epics.new(home:))

  # Nothing in this file may consult the real repository's .gitignore, so the
  # git question arrives as an injected answer everywhere except the examples
  # that pin how it is asked. "" is the whole vocabulary for "nothing ignores
  # this"; anything else is the rule that does.
  def ignores(answer: "") = instance_double(Lain::CLI::Epic::GitIgnores, reason: answer)

  def command(home: :xdg, ignored: "", **extra)
    described_class.new(root:, paths:, config: config(home), ignores: ignores(answer: ignored), **extra)
  end

  def runs_holding(*held) = ->(_slug, ids) { ids - held }

  def issue(id, **overrides) = Lain::Epic::Issue.new(id:, title: "the #{id} issue", **overrides)

  def graph_of(*issues) = Lain::Epic::Graph.new(issues:)

  def container(home = :xdg)
    Lain::Epic::Home.container(config: config(home), paths:, root:)
  end

  def write_epic(slug, graph, home: :xdg)
    Lain::Epic::Home.resolve(config: config(home), paths:, root:, slug:).write_epic(graph)
  end

  # The root's directory, which {Lain::Epic::Standing#journals} folds; `paths` is injected on a
  # throwaway XDG state home inside the fixture's tmpdir.
  def sessions_dir = paths.filing_dir(root:)

  # One session file, stamped with a clock the example controls: ordering across
  # files is by the `ts` on the record, never by the filename.
  def session(name, *records, at: "2026-01-01T00:00:00Z")
    path = File.join(sessions_dir, name)
    File.open(path, "w") do |io|
      journal = Lain::Journal.new(io:, clock: -> { at })
      records.each { |record| journal.record(record) }
    end
    path
  end

  def transition(issue_id, to_status: "done", from_status: "pending", epic_slug: "alpha")
    Lain::Epic::IssueTransition.new(epic_slug:, issue_id:, from_status:, to_status:)
  end

  def stage_event(stage, event: "started", epic_slug: "alpha")
    Lain::Epic::StageTransition.new(epic_slug:, stage:, event:)
  end

  def verdict(approved:, at:, stage: "research")
    Lain::Epic::GateDecision.new(artifact_digest: "blake3:#{"a" * 64}", epic_slug: "alpha", stage:,
                                 verdict: approved ? Lain::Approval::Verdict::Approve.new : Lain::Approval::Verdict::Deny.new,
                                 answered_by: "human", policy: "signoff", latency: 1.5)
                            .to_journal.merge("ts" => at)
  end

  # a blocks b blocks c: three waves, one issue each, so a residual view is
  # visible as soon as anything finishes.
  def chain = graph_of(issue("a", blocks: ["b"]), issue("b", blocks: ["c"]), issue("c"))

  describe "an in-flight issue no run holds" do
    let(:twenty_five) { graph_of(*(1..25).map { |n| issue("i#{n}", status: n <= 4 ? "done" : "in_flight") }) }

    it "reads as stopped, and lists the issues the next run starts under ready" do
      write_epic("alpha", twenty_five)

      out = command(runs: runs_holding).status

      expect(out).to include("4/25 done, 21 stopped (no run holds them)")
      expect(out).to include("ready:\n  [~] `i10` the i10 issue")
      expect(out).not_to include("ready: nothing")
    end

    it "keeps an issue a live run holds in flight, and lists only the stopped one" do
      write_epic("alpha", graph_of(issue("a", status: "in_flight"), issue("b", status: "in_flight")))

      out = command(runs: runs_holding("a")).status

      expect(out).to include("1 in flight, 1 stopped (no run holds them)")
      expect(out).to include("ready:\n  [~] `b` the b issue\n")
      expect(out.split("remaining").first).not_to include("[~] `a`")
    end

    it "says liveness could not be checked, and claims nothing stopped, when the leases cannot be read" do
      write_epic("alpha", graph_of(issue("a", status: "in_flight")))

      out = command.status

      expect(out).to include("1 in flight, 0 gates parked")
      expect(out).to include("liveness not checked")
    end

    context "with real clone leases", :seam do
      def git(dir, *) = SeedRepo.git(dir, *)

      def lease_root = Lain::Isolation::Backend.worktree_root(root, paths:)

      def registry
        Lain::Isolation::Clone::Registry.new(repo_root: root, root: lease_root,
                                             shell_out_factory: Lain::Shell::Out.public_method(:new), paths:)
      end

      def lease(name, id, reason)
        branch = Lain::CLI::EpicDriver::IssueActor.branch_name("alpha", id)
        git(root, "branch", branch)
        path = File.join(lease_root, name)
        registry.add(path, git(root, "rev-parse", "HEAD").stdout.strip, reason:)
        git(path, "fetch", "-q", root, "#{branch}:#{branch}")
        git(path, "switch", "-q", branch)
      end

      before do
        SeedRepo.into(root, {})
        FileUtils.mkdir_p(lease_root)
        write_epic("alpha", graph_of(issue("a", status: "in_flight"), issue("b", status: "in_flight")))
      end

      it "stops only the issue whose lease holder is gone" do
        live = Lain::Isolation::LeaseLock::ProcessTable.new.current.reason
        lease("w1", "a", live)
        lease("w2", "b", live.sub(/start=\S+/, "start=1"))

        out = command(runs: described_class.const_get(:Runs).new(root, paths:)).status

        expect(out).to include("1 in flight, 1 stopped (no run holds them)")
        expect(out).to include("ready:\n  [~] `b` the b issue\n")
      end

      it "says liveness was not checked when listing the leases fails" do
        lease("w1", "a", Lain::Isolation::LeaseLock::ProcessTable.new.current.reason)
        failing = ->(*, **) { raise Lain::Isolation::Checkout::Failed, "git is unavailable" }

        out = command(runs: described_class.const_get(:Runs).new(root, paths:, shell_out_factory: failing)).status

        expect(out).to include("liveness not checked").and include("2 in flight, 0 gates parked")
      end

      it "reads the production default the same way" do
        lease("w1", "a", Lain::Isolation::LeaseLock::ProcessTable.new.current.reason)

        expect(command.status).to include("1 in flight, 1 stopped (no run holds them)")
      end
    end
  end

  describe "the projection" do
    it "renders the ready set before the waves, and renders it identically twice" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"), transition("b"))

      first = command.status
      second = command.status

      expect(first).to eq(second)
      expect(first.index("ready:")).to be < first.index("remaining")
    end

    it "opens with the epic, its summary, and the resolved home" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"))

      expect(command.status.lines.first(2).map(&:chomp)).to eq(
        ["epic `alpha` — stage research — 1/3 done, 0 in flight, 0 gates parked",
         "home: #{File.join(container, "alpha")}"]
      )
    end

    it "counts a held issue as held in the summary, not as a denial or a parked gate" do
      write_epic("alpha", chain)
      held = Lain::Epic::GateDecision.new(artifact_digest: "blake3:#{"b" * 64}", epic_slug: "alpha",
                                          stage: "issue_plan", issue_id: "a", answered_by: "human",
                                          verdict: Lain::Approval::Verdict::Hold.new(note: "after lunch"),
                                          policy: "interactive", latency: 1.0)
      session("one.ndjson", held)

      expect(command.status.lines.first.chomp)
        .to eq("epic `alpha` — stage research — 0/3 done, 0 in flight, 0 gates parked, 1 held")
    end

    it "lists every ready issue with its status glyph" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"), transition("b"))

      expect(command.status).to include("ready:\n  [ ] `c` the c issue")
    end

    it "renders one done issue of two, byte for byte" do
      write_epic("alpha", graph_of(issue("a", blocks: ["b"]), issue("b")))
      session("one.ndjson", transition("a"))

      expect(command.status).to eq(<<~STATUS.chomp)
        epic `alpha` — stage research — 1/2 done, 0 in flight, 0 gates parked
        home: #{File.join(container, "alpha")}
        sessions: #{sessions_dir}

        ready:
          [ ] `b` the b issue

        remaining, by wave:
          wave 2
            [ ] `b` the b issue
      STATUS
    end

    it "says so plainly when nothing is ready" do
      write_epic("alpha", graph_of(issue("a", status: "in_flight")))

      expect(command.status).to include("ready: nothing")
    end
  end

  # `#progress` is the public seam a second renderer (the `--mermaid` flag
  # here, a live status buffer later) reads instead of re-walking Home and the
  # journals itself, so a diagram and the text report above can never
  # disagree about which issue is ready.
  describe "#progress" do
    it "returns the same folded state the text report renders from" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"))

      progress = command.progress("alpha")

      expect(progress).to be_a(Lain::Epic::Progress)
      expect(progress.status("a")).to eq("done")
      expect(progress.ready.map(&:id)).to eq(["b"])
    end
  end

  # Research is approved before plan-epic writes epic.md, so an approval asks
  # where the epic stands through a fold that needs no document.
  describe "#stage" do
    it "folds the epic's stage from the same journals, with no epic.md written" do
      session("one.ndjson", stage_event("research", event: "completed"), stage_event("epic_plan"))

      expect(command.stage("alpha").name).to eq("epic_plan")
    end

    it "agrees with the stage the whole fold reads once the document exists" do
      session("one.ndjson", stage_event("epic_plan"))
      write_epic("alpha", chain)

      expect(command.stage("alpha")).to eq(command.progress("alpha").stage)
    end
  end

  describe "--mermaid" do
    it "renders the mermaid diagram instead of the text report" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"))

      diagram = command.status("alpha", mermaid: true)

      expect(diagram).to start_with("flowchart TD\n")
      expect(diagram).to include("class n_a done")
      expect(diagram).to include("n_a --> n_b")
    end

    it "renders byte-identically across two runs, from the same fold the text report reads" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"))

      first = command.status("alpha", mermaid: true)
      second = command.status("alpha", mermaid: true)

      expect(first).to eq(second)
      expect(first).to eq(Lain::Epic::Mermaid.render(command.progress("alpha")))
    end

    it "resolves the sole epic exactly as the text report does, when no slug is named" do
      write_epic("alpha", graph_of(issue("a")))

      expect(command.status(mermaid: true)).to include("n_a")
    end
  end

  # The parenthetical after "ready: nothing" is the first thing a reader hits,
  # and the first draft asserted a cause it never computed ("every remaining
  # issue is blocked or already moving") -- false for an abandoned issue, and
  # false on a finished or empty epic, where it claimed a reason for issues that
  # do not exist one line above "remaining: nothing".
  describe "why nothing is ready" do
    it "counts the residual set instead of asserting a cause" do
      write_epic("alpha", graph_of(issue("a", status: "in_flight", blocks: %w[b c]),
                                   issue("b"), issue("c"), issue("d", status: "abandoned")))

      expect(command.status).to include("ready: nothing (2 blocked, 1 in flight, 1 abandoned)")
    end

    # Ready is pending-with-every-blocker-done, so while the ready set is empty
    # every pending issue necessarily has an unfinished blocker. "Blocked" is a
    # derivation here, not a guess.
    it "names a pending issue blocked, since an unblocked one would be ready" do
      write_epic("alpha", graph_of(issue("a", status: "abandoned", blocks: ["b"]), issue("b")))

      expect(command.status).to include("ready: nothing (1 blocked, 1 abandoned)")
    end

    it "claims no cause at all when every issue is done" do
      write_epic("alpha", graph_of(issue("a", status: "done")))

      expect(command.status).to include("ready: nothing\n")
    end

    it "claims no cause at all for an epic with no issues" do
      write_epic("alpha", graph_of)

      expect(command.status).to include("ready: nothing\n")
    end
  end

  # The whole residual view turns on one status. It used to be a bare literal in
  # four places; it is now named on the value that owns the closed set, and this
  # pins that the name still points into that set.
  describe "the remaining-work rule" do
    it "is spelled by Epic::DONE, which is a stored status" do
      expect(Lain::Epic::STORED_STATUSES).to include(Lain::Epic::DONE)
    end

    it "does not name abandoned as finished" do
      expect(Lain::Epic::DONE).not_to eq("abandoned")
    end
  end

  describe "the remaining-work view" do
    # Graph#waves is status-blind on purpose; the display list is not.
    it "drops a wave whose issues are all finished, keeping the surviving waves' numbers" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"), transition("b"))

      remaining = command.status.split("remaining, by wave:").last

      expect(remaining).to include("wave 3")
      expect(remaining).not_to include("wave 1")
      expect(remaining).not_to include("`a`")
    end

    it "indents each issue under its wave with the document's own glyphs" do
      write_epic("alpha", graph_of(issue("a", status: "in_flight", blocks: ["b"]), issue("b")))

      expect(command.status).to include("  wave 1\n    [~] `a` the a issue\n")
    end

    it "annotates an issue with the blockers still holding it" do
      write_epic("alpha", graph_of(issue("a", status: "abandoned", blocks: ["b"]), issue("b")))

      expect(command.status).to include("[ ] `b` the b issue (blocked by `a`)")
    end

    # An abandoned issue is not finished: it still blocks, and only an edge edit
    # gets past it. Dropping it from the listing once named an id in a
    # `blocked by` annotation that appeared nowhere else in the report.
    it "keeps an abandoned issue in the listing, wearing its own glyph" do
      write_epic("alpha", graph_of(issue("a", status: "abandoned", blocks: ["b"]), issue("b")))

      expect(command.status).to include("[!] `a` the a issue")
    end

    it "names no blocker it does not also list" do
      write_epic("alpha", graph_of(issue("a", status: "abandoned", blocks: ["b"]),
                                   issue("b", blocks: ["c"]), issue("c")))
      output = command.status

      named = output.scan(/blocked by ([^)]+)\)/).flatten.flat_map { |list| list.scan(/`([^`]+)`/) }.flatten
      listed = output.split("remaining, by wave:").last.scan(/\[.\] `([^`]+)`/).flatten

      expect(named).not_to be_empty
      expect(named - listed).to be_empty
    end

    it "drops a done blocker from the annotation -- it holds nothing" do
      write_epic("alpha", graph_of(issue("a", status: "done", blocks: ["b"]), issue("b")))

      expect(command.status).to include("[ ] `b` the b issue\n")
      expect(command.status).not_to include("blocked by")
    end

    it "says so plainly when every issue is done" do
      write_epic("alpha", graph_of(issue("a", status: "done"), issue("b", status: "done")))

      expect(command.status).to include("remaining: nothing")
    end
  end

  describe "journal discovery" do
    it "folds transitions from EVERY session, not just the newest" do
      write_epic("alpha", chain)
      session("older.ndjson", transition("a"), at: "2026-01-01T00:00:00Z")
      session("newer.ndjson", transition("b"), at: "2026-02-01T00:00:00Z")

      expect(command.status).to include("2/3 done")
    end

    it "orders records by ts across files, not by filename" do
      write_epic("alpha", chain)
      session("zzz-first.ndjson", transition("a", to_status: "in_flight"), at: "2026-01-01T00:00:00Z")
      session("aaa-last.ndjson", transition("a", from_status: "in_flight"), at: "2026-02-01T00:00:00Z")

      expect(command.status).to include("1/3 done, 0 in flight")
    end

    it "reads ephemeral .btw.ndjson sessions too -- what happened is what happened" do
      write_epic("alpha", chain)
      session("scratch.btw.ndjson", transition("a"))

      expect(command.status).to include("1/3 done")
    end

    it "ignores another epic's transitions instead of refusing the whole walk" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("a"), transition("q", epic_slug: "beta"))

      expect(command.status).to include("1/3 done")
    end

    # Epic::Progress.fold refuses a journal that names epics and none of them
    # yours -- the right rule for a caller handing ONE journal for ONE epic.
    # This caller deliberately spans every session the project ever ran, so most
    # epic records in the input belong to other epics and that guard would fire
    # on the normal case. Partitioning before the fold is what keeps it
    # unreachable, and until this example existed only a comment said so: a
    # mutation making `attributable?` answer true for everything survived the
    # whole suite.
    it "renders normally when every epic record in every session belongs to another epic" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("q", epic_slug: "beta"), stage_event("implementation", epic_slug: "beta"))

      expect { command.status }.not_to raise_error
      expect(command.status).to include("0/3 done")
    end

    # Pins the BEHAVIOUR, and deliberately does not claim to pin the closed
    # `epic_types` filter: a probe opening that filter to everything left this
    # example green, because the fold dispatches by type itself and ignores what
    # it does not recognize. The filter bounds what gets materialized, not what
    # gets believed. This example is what would catch the fold's dispatch
    # changing under us.
    it "ignores a record of an unrelated type even when it names this epic" do
      write_epic("alpha", chain)
      session("one.ndjson", { "type" => "turn", "epic_slug" => "alpha", "issue_id" => "ghost",
                              "from_status" => "pending", "to_status" => "done" })

      expect(command.status).to include("0/3 done")
    end

    # An epic record naming NO epic could be ours, so it is handed to the fold
    # rather than filtered away: dropping it would report "nothing happened" for
    # a line that says something did. The fold's own guard is what refuses it,
    # so there is one rule and not two.
    it "hands an unattributable epic record to the fold rather than dropping it" do
      write_epic("alpha", chain)
      session("one.ndjson", { "type" => "issue_transition", "epic_slug" => " ", "issue_id" => "a",
                              "from_status" => "pending", "to_status" => "done" })

      expect { command.status }.to raise_error(ArgumentError, /epic_slug/)
    end

    it "carries the stage another session started" do
      write_epic("alpha", chain)
      session("one.ndjson", stage_event("epic_plan"))

      expect(command.status).to include("stage epic_plan")
    end

    it "says the stage is not open when the approval of an earlier stage was withdrawn" do
      write_epic("alpha", chain)
      session("one.ndjson", stage_event("epic_plan"),
              verdict(approved: true, at: "2026-01-01T00:00:01Z"), verdict(approved: false, at: "2026-01-01T00:00:02Z"))

      report = command.status

      expect(report).to include("stage epic_plan")
      expect(report).to include("epic_plan is not open: research is not approved")
    end

    it "says the stage is not open while an earlier stage still holds a parked sign-off" do
      write_epic("alpha", chain)
      parked = verdict(approved: false, at: "2026-01-01T00:00:01Z").merge("policy" => "deferred",
                                                                          "verdict" => "deferred")
      session("one.ndjson", stage_event("epic_plan"), parked)

      expect(command.status).to include("epic_plan is not open: research still holds parked sign-offs")
    end

    it "says nothing of an unapproved issue-scoped earlier stage, which has no single answer per epic" do
      write_epic("alpha", chain)
      session("one.ndjson", stage_event("implementation"), verdict(approved: true, at: "2026-01-01T00:00:01Z"),
              verdict(approved: true, at: "2026-01-01T00:00:02Z", stage: "epic_plan"))

      expect(command.status).not_to include("is not open")
    end

    it "stays quiet about the boundary while the earlier stage stands approved" do
      write_epic("alpha", chain)
      session("one.ndjson", stage_event("epic_plan"), verdict(approved: true, at: "2026-01-01T00:00:01Z"))

      expect(command.status).not_to include("is not open")
    end

    it "reads the document alone when no session ever named this epic" do
      write_epic("alpha", chain)

      expect(command.status).to include("0/3 done")
    end
  end

  describe "the phase of a stage's gate" do
    def approval(stage, digest)
      Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: "alpha", stage:,
                                   verdict: Lain::Approval::Verdict::Approve.new, answered_by: "human",
                                   policy: "interactive", latency: 1.0)
    end

    def digest_now(stage) = Lain::CLI::EpicSubmit::Digests.new(config:, paths:, root:).digest("alpha", stage, nil)

    def home = Lain::Epic::Home.resolve(config:, paths:, root:, slug: "alpha")

    # Scenario: an edited plan is not shown approved
    it "says an approved epic plan was approved at other bytes once its graph was split" do
      write_epic("alpha", chain)
      session("gates.ndjson", approval("epic_plan", digest_now("epic_plan")))
      command.split("b", "b1,b2", "alpha")

      expect(command.status).to include("epic_plan was approved at other bytes and must be submitted again")
    end

    it "tells the model's epic_status the same, since the tool prints this report" do
      write_epic("alpha", chain)
      session("gates.ndjson", approval("epic_plan", digest_now("epic_plan")))
      command.split("b", "b1,b2", "alpha")
      homes = Lain::CLI::EpicMount::Homes.new(journal: Lain::Journal.new(io: StringIO.new), root:, paths:,
                                              config: config(:xdg))
      tool = Lain::Tools::EpicStatus.new(homes:)

      result = tool.call({ "slug" => "alpha" }, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))

      expect(result.content).to include("epic_plan was approved at other bytes and must be submitted again")
    end

    # Scenario: a research gate on stale bytes
    it "says the research approval is for other bytes once research.md changed" do
      write_epic("alpha", chain)
      home.research.write("first findings")
      session("gates.ndjson", approval("research", digest_now("research")))
      home.research.write("other findings")

      expect(command.status).to include("research was approved at other bytes and must be submitted again")
    end

    it "says an approved stage whose file is gone must be restored and submitted again" do
      write_epic("alpha", chain)
      home.research.write("first findings")
      session("gates.ndjson", approval("research", digest_now("research")))
      FileUtils.rm(home.research.path)

      expect(command.status).to include("research was approved but its file is gone")
    end

    it "says nothing of a stage whose approval is of the bytes it holds now" do
      write_epic("alpha", chain)
      home.research.write("first findings")
      session("gates.ndjson", approval("research", digest_now("research")),
              approval("epic_plan", digest_now("epic_plan")))

      expect(command.status).not_to include("other bytes")
    end
  end

  describe "choosing an epic" do
    it "takes the only epic in the home when no slug is given" do
      write_epic("alpha", chain)

      expect(command.status).to include("epic `alpha`")
    end

    it "takes the named epic when several exist" do
      write_epic("alpha", chain)
      write_epic("beta", graph_of(issue("z")))

      expect(command.status("beta")).to include("epic `beta`")
    end

    it "refuses an unnamed choice between several epics, listing them" do
      write_epic("alpha", chain)
      write_epic("beta", graph_of(issue("z")))

      expect { command.status }
        .to raise_error(Lain::CLI::Epic::Ambiguous, /`alpha`, `beta`.*name one: pass its slug/m)
    end

    # Every epic verb asks this one question, so the remedy has to name the
    # command the OPERATOR ran: one shared remedy naming `status` tells a human
    # who ran `submit` to go read a report instead of re-running what refused.
    it "advises the command it was asked on behalf of" do
      write_epic("alpha", chain)
      write_epic("beta", graph_of(issue("z")))

      expect { command.resolve_slug(nil, remedy: Lain::Epic::Remedy.chat("SLUG")) }
        .to raise_error(Lain::CLI::Epic::Ambiguous, /name one: lain chat --epic SLUG/)
    end

    # The remedy is a keyword with no default: `resolve_slug` is the one
    # question every verb asks, and a default would let the NEXT verb silently
    # inherit advice for a command its operator did not run -- which is the
    # whole defect this argument exists to close.
    it "refuses to answer for a caller that will not say which command asked" do
      write_epic("alpha", chain)

      expect { command.resolve_slug(nil) }.to raise_error(ArgumentError, /remedy/)
    end

    it "names an unknown slug and the epics that do exist" do
      write_epic("alpha", chain)

      expect { command.status("gamma") }
        .to raise_error(Lain::CLI::Epic::UnknownEpic, /"gamma".*`alpha`/m)
    end

    it "skips entries that no epic could be named" do
      write_epic("alpha", chain)
      FileUtils.touch(File.join(container, "notes.txt"))
      FileUtils.mkdir_p(File.join(container, "Not A Slug"))

      expect(command.status).to include("epic `alpha`")
    end
  end

  # Ties each remedy to the argv it advises, which nothing else in the suite
  # does. The two halves are pinned SEPARATELY -- the message literals in this
  # file and the three verb specs, the CLI's own arity in epic_land_spec.rb's
  # "refuses a second selector on the resume command" -- so they can drift apart
  # with every example still green. Give `--resume` a sha positional again and
  # `lain epic land ISSUE_ID SLUG --resume` goes stale in silence: the very
  # defect this whole card exists to close, recurring one level up, in the file
  # a future author is most likely to touch.
  #
  # So no remedy is retyped here. Each is READ OUT of the refusal that just
  # emitted it and handed straight back to Thor.
  describe "the argv a refusal advises" do
    # What an operator substitutes for the placeholders while reading the
    # sentence. `SLUG` is one of the two epics the refusal just listed.
    def concrete = { "SLUG" => "alpha", "ISSUE_ID" => "a1", "SHA" => "b" * 40, "STAGE" => "research" }

    def argv_for(remedy) = remedy.split.map { |word| concrete.fetch(word, word) }

    # A RuntimeError, deliberately: Thor turns an ArgumentError raised under
    # dispatch INTO an arity refusal, so an ArgumentError sentinel would be
    # indistinguishable from the very failure this group is looking for.
    def dispatched = "the CLI dispatched into the command body"

    # `debug: true` because exe/lain sets `exit_on_failure? = true`: without it
    # Thor answers a rejected argv by calling `exit`, and a SystemExit inside an
    # example truncates the run while still reporting zero failures.
    def start_cli(argv)
      with_env("XDG_STATE_HOME" => state_home, "HOME" => state_home) do
        Dir.chdir(root) { LainCLI.start(argv, debug: true) }
      end
      nil
    rescue StandardError => e
      e
    end

    def remedy_advised_by(argv) = start_cli(argv).message[/name one: lain ([^\n]+)/, 1]

    it "advises argv the CLI accepts, for every verb whose refusal names one" do
      write_epic("alpha", chain)
      write_epic("beta", graph_of(issue("z")))
      triggers = { "submit" => %w[epic submit research],
                   "land" => %w[epic land a1], "resume" => %w[epic land a1 --resume], "finish" => %w[epic finish] }

      advised = triggers.transform_values { |argv| remedy_advised_by(argv) }
      [described_class, Lain::CLI::EpicSubmit, Lain::CLI::EpicLand,
       Lain::CLI::EpicFinish].each { |klass| allow(klass).to receive(:new).and_raise(dispatched) }

      replayed = advised.transform_values { |remedy| start_cli(argv_for(remedy))&.message }

      expect(replayed).to eq(advised.keys.to_h { |verb| [verb, dispatched] })
    end
  end

  describe "an empty home" do
    it "names the resolved home and how to start, without raising" do
      message = command.status

      expect(message).to include(container)
      expect(message).to include("no epics yet")
      expect(message).to include("research-epic")
    end

    it "answers the same way when the home directory does not exist at all" do
      expect(File).not_to exist(container)
      expect(command.status).to include("no epics yet")
    end
  end

  describe "the repo-mode tracking warning" do
    # Repo mode's only reason to exist is review in a pull request, and this
    # repo's own .gitignore holds `/.lain/` -- so a repo home can be invisible
    # to the very tool it was chosen for.
    it "warns when a repo home is git-ignored" do
      write_epic("alpha", chain, home: :repo)

      expect(command(home: :repo, ignored: ".gitignore:5:/.lain/").status).to include("makes git ignore this home")
    end

    # The actionable half of the warning is WHICH pattern to drop; without it
    # the reader is told to go and hunt for it.
    it "names the rule that does the ignoring, and says it never edits .gitignore" do
      write_epic("alpha", chain, home: :repo)

      message = command(home: :repo, ignored: ".gitignore:5:/.lain/").status

      expect(message).to include(".gitignore:5:/.lain/")
      expect(message).to include("never edits .gitignore")
    end

    it "stays quiet when a repo home is tracked" do
      write_epic("alpha", chain, home: :repo)

      expect(command(home: :repo).status).not_to include("git ignore")
    end

    it "never asks about an xdg home -- being outside the repo is the arrangement" do
      write_epic("alpha", chain)
      asked = ignores(answer: ".gitignore:5:/.lain/")

      described_class.new(root:, paths:, config: config(:xdg), ignores: asked).status

      expect(asked).not_to have_received(:reason)
    end

    it "warns on an empty repo home too, where the advice matters most" do
      expect(command(home: :repo, ignored: ".gitignore:5:/.lain/").status).to include("makes git ignore this home")
    end
  end

  # The container is keyed by the resolved project root and the records live in
  # the root's session directory, so a report that named only the home would
  # leave two runs with different progress for one epic indistinguishable.
  # Printing the folded directory is what makes it visible in the one place a
  # user is already looking.
  describe "the session directories the projection folded" do
    let(:folded) { Lain::Paths.listing([paths.filing_dir(root:)]) }

    it "prints them beside the home, so two runs reporting differently can be told apart" do
      write_epic("alpha", graph_of(issue("a1")))

      expect(command.status).to include("sessions: #{folded}")
    end

    it "names them even when the fold found nothing, which is exactly when it is needed" do
      write_epic("alpha", graph_of(issue("a1")))
      FileUtils.rm_rf(sessions_dir)

      expect(command.status).to include("sessions: ")
    end
  end

  # `lain chat` mounts its epic under the resolved PROJECT ROOT, so this
  # command has to resolve the same root or the two go blind to each other's
  # epics -- and no flag is needed to reach it, because the resolver WALKS: a
  # chat or a subcommand run anywhere under a `.lain/` or a `.git` already has
  # root != cwd. Before this, both sides read `Dir.pwd` and agreed by accident.
  describe "the root a bare invocation resolves" do
    # A real project with a repo-mode epic home, entered from a subdirectory.
    # `HOME` and `XDG_STATE_HOME` are injected at the tmpdir base so the walk
    # stops inside the fixture and neither this developer's real epics nor
    # their real state home can decide an example.
    def in_subdirectory_of_a_project
      Dir.mktmpdir("epic-project-root") do |dir|
        base = File.realpath(dir)
        project = File.join(base, "repo")
        sub = File.join(project, "services", "ingest")
        FileUtils.mkdir_p(sub)
        with_env("HOME" => base, "XDG_STATE_HOME" => File.join(base, "state")) do
          write_config(project, "epics home: :repo\n")
          Dir.chdir(sub) { yield(project, sub) }
        end
      end
    end

    def write_repo_epic(project, slug)
      path = File.join(project, ".lain", "epics", slug, "epic.md")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, Lain::Epic::Document.to_markdown(graph_of(issue("a1"))))
    end

    # The regression stated as the user sees it: the epic is right there, the
    # chat can see it, and `lain epic status` from a subdirectory could not.
    it "reports on an epic the chat can see, from a subdirectory of its project", :seam do
      in_subdirectory_of_a_project do |project, _sub|
        write_repo_epic(project, "alpha")

        expect(described_class.new.status).to include("alpha")
      end
    end

    it "resolves the same root the chat's project does" do
      in_subdirectory_of_a_project do |project, sub|
        resolved = described_class.new.instance_variable_get(:@root)

        expect(resolved).to eq(project).and eq(Lain::Project::Resolver.default_project.root)
        expect(resolved).not_to eq(sub)
      end
    end

    # `lain epic land` and `lain epic submit` both ASK {Lain::CLI::Epic} which
    # epic a bare invocation means -- each one's own comment says two spellings
    # would disagree silently -- so their roots have to travel the same way, or
    # the object they ask is looking somewhere else entirely.
    #
    # One example over both, because what is under test is that the set AGREES.
    # Fixing three of the four and leaving `submit` behind would be the worse
    # bug: a user whose status, queue and land match the chat while submit does
    # not has a harder thing to diagnose than four that disagree together.
    {
      "lain epic land" => -> { Lain::CLI::EpicLand.new },
      "lain epic submit" => -> { Lain::CLI::EpicSubmit.new(input: nil, output: nil) }
    }.each do |command, build|
      it "hands #{command} the same root, so the epic it resolves is the same one" do
        in_subdirectory_of_a_project do |project, _sub|
          write_repo_epic(project, "alpha")
          subject = instance_exec(&build)

          expect(subject.instance_variable_get(:@root)).to eq(project)
          expect(subject.instance_variable_get(:@epics).resolve_slug(nil,
                                                                     remedy: "lain epic status SLUG")).to eq("alpha")
        end
      end
    end

    # The symptom as `lain epic submit` prints it, and it is the nastiest of the
    # four: the epic is on disk, the chat has it mounted, and submit answers
    # "no epics yet" naming a container keyed on a HASH of the working
    # directory -- a path the user cannot recognise and would never think to
    # look at. Captured rather than `not_to raise_error(UnknownEpic)`, which
    # would pass just as happily on a NoMethodError.
    it "gets past WHICH epic, instead of refusing over a cwd-keyed container" do
      in_subdirectory_of_a_project do |project, _sub|
        write_repo_epic(project, "alpha")
        refusal = submit_research

        expect(refusal).not_to be_a(Lain::CLI::Epic::UnknownEpic)
        expect(Lain::CLI::EpicSubmit.new(input: nil, output: nil).instance_variable_get(:@root)).to eq(project)
      end
    end

    # The refusal `submit` answers with, or nil when it got all the way through.
    # Every stage past slug resolution raises {Lain::Error} of some kind here --
    # there is no artifact -- so what this reports is WHICH refusal, and the
    # example above is about that being a later one.
    def submit_research
      Lain::CLI::EpicSubmit.new(input: nil, output: nil).submit("research")
      nil
    rescue Lain::Error => e
      e
    end
  end

  # The structural edits -- `lain epic add|split|merge` -- live on this class
  # rather than on a sibling that constructed one just to reach
  # {Lain::CLI::Epic#resolve_slug}. What that costs a reader is checked here:
  # the resolution a bare invocation makes, and the refusal an ambiguous home
  # gives, have to be the SAME ones `status` makes, because they are now
  # literally the same private method.
  describe "the graph-editing verbs" do
    def epic_home(slug = "alpha") = Lain::Epic::Home.resolve(config:, paths:, root:, slug:)

    describe "with a journal lent by the caller" do
      let(:lent) { StringIO.new }
      let(:lending) do
        described_class.new(root:, paths:, config: config(:xdg), ignores:, journal: Lain::Journal.new(io: lent))
      end

      it "records the revision there, and opens no session journal of its own" do
        write_epic("alpha", chain)

        lending.split("b", "b1,b2", "alpha")

        expect(lent.string).to include('"type":"graph_revision"', '"operation":"split"')
        expect(graph_revisions).to be_empty
      end

      it "leaves the lent journal open for the caller" do
        write_epic("alpha", chain)
        journal = instance_spy(Lain::Journal)

        edits = described_class.new(root:, paths:, config: config(:xdg), ignores:, journal:)
        edits.split("b", "b1,b2", "alpha")

        expect(journal).not_to have_received(:close)
      end
    end

    def graph_revisions
      Dir.children(sessions_dir).select { |name| name.end_with?(".ndjson") }.sort
         .flat_map { |name| Lain::Journal.records(File.foreach(File.join(sessions_dir, name))).to_a }
         .select { |record| record["type"] == "graph_revision" }
    end

    # Scenario: an epic's graph renders as mermaid
    it "renders every issue an edit left behind, through the same fold status reads" do
      write_epic("alpha", chain)

      command.add("d", "the d issue", "alpha", discovered_from: "c")
      diagram = command.status("alpha", mermaid: true)

      expect(diagram).to include("n_a", "n_b", "n_c", "n_d")
      expect(diagram).to include("n_a --> n_b", "n_b --> n_c")
    end

    # What a QA checkpoint files: a fix built WHOLE -- edges, provenance and a
    # description of the finding -- through the one write path `epic add` takes,
    # so the read, the refusal, the write and the journal are the same four steps.
    it "files an issue built whole, edges and provenance kept, and journals one add" do
      write_epic("alpha", chain)
      fix = Lain::Epic::Issue.new(id: "qa-fix-1-1", title: "fix: the total is off by one", blocks: ["c"],
                                  discovered_from: "b",
                                  description: "Found by QA at b.\n- evidence -- bin/total printed 2")

      told = command.file(fix, "alpha")

      expect(epic_home.read_epic.blocked_by("c")).to include("qa-fix-1-1")
      expect(epic_home.read_epic.fetch("qa-fix-1-1").description).to include("bin/total printed 2")
      expect(told).to include("add applied to epic `alpha`")
      expect(graph_revisions.map { |record| [record["operation"], record.dig("arguments", "discovered_from")] })
        .to eq([%w[add b]])
    end

    # The same refusals an `epic add` meets, met before anything is written: the
    # gate check runs on the fiber's preimage, and the graph refuses a dangling
    # edge, so a fix naming an issue that does not exist writes nothing.
    it "refuses a fix whose edge names no issue, leaving the epic untouched" do
      write_epic("alpha", chain)
      dangling = Lain::Epic::Issue.new(id: "qa-fix-1-1", title: "fix: nothing", blocks: ["nobody"])

      expect { command.file(dangling, "alpha") }.to raise_error(Lain::Error, /nobody/)
      expect(epic_home.read_epic.ids).not_to include("qa-fix-1-1")
      expect(graph_revisions).to be_empty
    end

    where(:bad) { [["late_discovery"], ["a.b"]] }
    with_them do
      it "refuses add of that id, naming the id and the rule, leaving epic.md unchanged" do
        write_epic("alpha", chain)
        before = epic_home.epic.read

        expect { command.add(bad, "a title", "alpha") }
          .to raise_error(Lain::Error, /#{Regexp.escape(bad.inspect)}.*lowercase letters, digits and dashes/)
        expect(epic_home.epic.read).to eq(before)
        expect(graph_revisions).to be_empty
      end
    end

    it "refuses a filed issue whose id the filesystem cannot hold, leaving epic.md unchanged" do
      write_epic("alpha", chain)
      before = epic_home.epic.read
      bad = Lain::Epic::Issue.new(id: "qa_fix", title: "fix: nothing")

      expect { command.file(bad, "alpha") }.to raise_error(Lain::Error, /"qa_fix".*lowercase letters/)
      expect(epic_home.epic.read).to eq(before)
    end

    it "refuses a split whose child id the filesystem cannot hold" do
      write_epic("alpha", chain)
      before = epic_home.epic.read

      expect { command.split("a", "x_y,x2", "alpha") }.to raise_error(Lain::Error, /"x_y"/)
      expect(epic_home.epic.read).to eq(before)
    end

    it "refuses a merge into an id the filesystem cannot hold" do
      write_epic("alpha", chain)

      expect { command.merge("a", "b", "alpha", as: "a_b", title: "t") }.to raise_error(Lain::Error, /"a_b"/)
    end

    it "ignores an empty part in the comma list" do
      write_epic("alpha", chain)

      command.split("a", "a1,,a2", "alpha")

      expect(epic_home.read_epic.ids).to contain_exactly("a1", "a2", "b", "c")
    end

    it "replaces one issue with its parts and journals one graph_revision" do
      write_epic("alpha", chain)

      told = command.split("a", "a1,a2", "alpha")

      expect(epic_home.read_epic.ids).to contain_exactly("a1", "a2", "b", "c")
      expect(told).to include("split applied to epic `alpha`")
      expect(graph_revisions.map { |record| record["operation"] }).to eq(["split"])
    end

    # Scenario: a split part must name its own subject
    it "refuses to split an issue with a subject into parts that name none" do
      write_epic("alpha", graph_of(issue("a", subject: "app/a.rb", level: "unit"), issue("b")))
      before = epic_home.epic.read

      expect { command.split("a", "a1,a2", "alpha") }
        .to raise_error(Lain::Error, /subject.*a1, a2/m)
      expect(epic_home.epic.read).to eq(before)
    end

    it "splits an issue with a subject when every part names its own" do
      write_epic("alpha", graph_of(issue("a", subject: "app/a.rb"), issue("b")))

      command.split("a", "a1,a2", "alpha", subjects: { "a1" => "app/a1.rb", "a2" => "app/a2.rb" })

      expect(epic_home.read_epic.fetch("a2").subject).to eq("app/a2.rb")
    end

    it "names only the parts still lacking a subject" do
      write_epic("alpha", graph_of(issue("a", subject: "app/a.rb"), issue("b")))

      expect { command.split("a", "a1,a2", "alpha", subjects: { "a1" => "app/a1.rb" }) }
        .to raise_error(Lain::Error, /a2/) { |error| expect(error.message).not_to include("a1") }
    end

    it "keeps the first issue's subject and level through a merge" do
      write_epic("alpha", graph_of(issue("a", subject: "app/a.rb", level: "unit"), issue("b", subject: "app/b.rb")))

      command.merge("a", "b", "alpha", as: "ab")

      expect(epic_home.read_epic.fetch("ab")).to have_attributes(subject: "app/a.rb", level: "unit")
    end

    it "replaces two issues with one, inheriting both sides' edges" do
      write_epic("alpha", chain)

      command.merge("a", "b", "alpha", as: "ab", title: "the merged issue")

      expect(epic_home.read_epic.fetch("ab").blocks).to eq(["c"])
    end

    # A Gherkin fence around one named scenario, so two issues merged in a
    # test can be told apart by which scenario each contributed.
    def criteria_for(name)
      <<~GHERKIN
        ```gherkin
        Scenario: #{name}
          Given a
          Then b
        ```
      GHERKIN
    end

    # Scenario: merge keeps both criteria
    it "merges two issues, keeping both descriptions and both criteria as one emittable issue" do
      write_epic("alpha", graph_of(issue("a", description: "First.", criteria: criteria_for("a's scenario")),
                                   issue("b", description: "Second.", criteria: criteria_for("b's scenario"))))

      command.merge("a", "b", "alpha", as: "ab")

      merged = epic_home.read_epic.fetch("ab")
      expect(merged.description).to eq("First.\n\nSecond.")
      expect(Lain::Gherkin::Criteria.parse(merged.criteria).map(&:name))
        .to contain_exactly("a's scenario", "b's scenario")
      expect(merged).to be_emittable
    end

    # Scenario: merging a done issue refuses
    it "refuses to merge a done issue, naming it as done" do
      write_epic("alpha", graph_of(issue("a", status: "done"), issue("b")))

      expect { command.merge("a", "b", "alpha", as: "ab") }
        .to raise_error(Lain::CLI::Epic::UnmergeableIssue, /"a".*done/m)
      expect(graph_revisions).to be_empty
    end

    it "refuses to merge an in_flight issue, naming it" do
      write_epic("alpha", graph_of(issue("a"), issue("b", status: "in_flight")))

      expect { command.merge("a", "b", "alpha", as: "ab") }
        .to raise_error(Lain::CLI::Epic::UnmergeableIssue, /"b".*in_flight/m)
    end

    def gate_decision(stage:, issue_id:, approved:, policy: approved ? "interactive" : "deferred",
                      digest: "blake3:#{"a" * 64}",
                      verdict: approved ? Lain::Approval::Verdict::Approve.new : Lain::Epic::GateDecision::Deferred.new)
      Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: "alpha", stage:, verdict:,
                                   answered_by: "human", policy:, latency: 1.0, issue_id:)
    end

    # An approval of the issue's plan at the bytes the issue holds now, which is what a real submit records.
    def approved_plan(id, stage: "issue_plan")
      epic_home.issue(id).write("")
      current = Lain::CLI::EpicSubmit::Digests.new(config:, paths:, root:).digest("alpha", stage, id)
      gate_decision(stage:, issue_id: id, approved: true, digest: current)
    end

    def hold_decision(id, digest: "blake3:#{"b" * 64}", stage: "issue_plan")
      Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: "alpha", stage:,
                                   verdict: Lain::Approval::Verdict::Hold.new(note: "after lunch"),
                                   answered_by: "human", policy: "interactive", latency: 1.0, issue_id: id)
    end

    # Scenario: an edit over a parked gate refuses
    it "refuses to split an issue holding a parked implementation gate, naming the gate" do
      write_epic("alpha", chain)
      session("gates.ndjson", gate_decision(stage: "implementation", issue_id: "a", approved: false))

      expect { command.split("a", "a1,a2", "alpha") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"a".*parked.*implementation/m)
      expect(graph_revisions).to be_empty
    end

    # Scenario: splitting an ungated issue refuses when an approved neighbour changes
    it "refuses to split an ungated issue whose approved neighbour's bytes the split changes" do
      write_epic("alpha", chain)
      before = epic_home.epic.read
      session("gates.ndjson", approved_plan("a"))

      expect { command.split("b", "b1,b2", "alpha") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"a".*approved.*issue_plan/m)
      expect(epic_home.epic.read).to eq(before)
      expect(graph_revisions).to be_empty
    end

    it "refuses to split an issue whose approved downstream neighbour's derived Blocked by line the split changes" do
      write_epic("alpha", chain)
      before = epic_home.epic.read
      session("gates.ndjson", approved_plan("c"))

      expect { command.split("b", "b1,b2", "alpha") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"c".*approved.*issue_plan/m)
      expect(epic_home.epic.read).to eq(before)
    end

    it "refuses to merge 2 ungated issues when an approved neighbour's bytes the merge changes" do
      write_epic("alpha", graph_of(issue("a", blocks: ["b"]), issue("b"), issue("c"), issue("d", blocks: ["c"])))
      session("gates.ndjson", approved_plan("a"))

      expect { command.merge("b", "c", "alpha", as: "bc") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"a".*approved.*issue_plan/m)
    end

    it "refuses to split an ungated issue whose approved neighbour only relates to it" do
      write_epic("alpha", graph_of(issue("a", related: ["b"]), issue("b")))
      session("gates.ndjson", approved_plan("a"))

      expect { command.split("b", "b1,b2", "alpha") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"a".*approved.*issue_plan/m)
    end

    it "splits an ungated issue when its neighbour's approval was later denied" do
      write_epic("alpha", chain)
      session("gates.ndjson", gate_decision(stage: "issue_plan", issue_id: "a", approved: true),
              gate_decision(stage: "issue_plan", issue_id: "a", approved: false, policy: "interactive",
                            verdict: Lain::Approval::Verdict::Deny.new))

      expect { command.split("b", "b1,b2", "alpha") }.not_to raise_error
    end

    # Scenario: a split that changes no gated issue goes through
    it "splits an ungated issue when the only gated issue is not a neighbour" do
      write_epic("alpha", graph_of(issue("a"), issue("b"), issue("c")))
      session("gates.ndjson", approved_plan("a"))

      command.split("b", "b1,b2", "alpha")

      expect(epic_home.read_epic.ids).to include("b1", "b2")
    end

    it "refuses to merge an issue holding an approved issue_plan gate, naming the gate" do
      write_epic("alpha", chain)
      session("gates.ndjson", approved_plan("b"))

      expect { command.merge("a", "b", "alpha", as: "ab") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"b".*approved.*issue_plan/m)
    end

    # Scenario: held_gate reads the newest decision
    it "does not refuse to merge an issue whose issue_plan approval a later deny revoked" do
      write_epic("alpha", chain)
      session("gates.ndjson", gate_decision(stage: "issue_plan", issue_id: "b", approved: true),
              gate_decision(stage: "issue_plan", issue_id: "b", approved: false, policy: "interactive",
                            verdict: Lain::Approval::Verdict::Deny.new))

      expect { command.merge("a", "b", "alpha", as: "ab") }.not_to raise_error
    end

    it "refuses an issue whose only gate decision is a hold, naming the hold" do
      write_epic("alpha", chain)
      session("gates.ndjson", hold_decision("b"))

      expect { command.merge("a", "b", "alpha", as: "ab") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"b".*held.*issue_plan.*#{"b" * 64}/m)
      expect(graph_revisions).to be_empty
    end

    it "reads an approval with a hold on other bytes over it as held" do
      write_epic("alpha", chain)
      session("gates.ndjson", approved_plan("b"), hold_decision("b"))

      expect { command.merge("a", "b", "alpha", as: "ab") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"b".*held.*issue_plan/m)
    end

    it "names the standing digest when an approval refuses the edit" do
      write_epic("alpha", chain)
      decision = approved_plan("b")
      session("gates.ndjson", decision)

      expect { command.merge("a", "b", "alpha", as: "ab") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"b".*approved.*issue_plan.*#{decision.artifact_digest}/m)
    end

    it "does not refuse an issue whose approval is of other bytes than the issue holds now" do
      write_epic("alpha", chain)
      epic_home.issue("b").write("")
      session("gates.ndjson", gate_decision(stage: "issue_plan", issue_id: "b", approved: true))

      expect { command.merge("a", "b", "alpha", as: "ab") }.not_to raise_error
    end

    it "does not refuse an issue whose approved plan file is gone" do
      write_epic("alpha", chain)
      decision = approved_plan("b")
      FileUtils.rm(epic_home.issue("b").path)
      session("gates.ndjson", decision)

      expect { command.merge("a", "b", "alpha", as: "ab") }.not_to raise_error
    end

    it "names the issue_plan gate when the issue also has a parked implementation" do
      write_epic("alpha", chain)
      session("gates.ndjson", approved_plan("b"),
              gate_decision(stage: "implementation", issue_id: "b", approved: false))

      expect { command.merge("a", "b", "alpha", as: "ab") }.to raise_error(Lain::CLI::Epic::GatedIssue) do |error|
        expect(error.message).to include("holds a approved issue_plan gate")
      end
    end

    it "refuses an issue whose approved implementation stands, since a changeset has no bytes to go stale" do
      write_epic("alpha", chain)
      session("gates.ndjson", gate_decision(stage: "implementation", issue_id: "b", approved: true))

      expect { command.merge("a", "b", "alpha", as: "ab") }
        .to raise_error(Lain::CLI::Epic::GatedIssue, /"b".*approved.*implementation/m)
    end

    it "does not refuse an issue no gate was ever opened for" do
      write_epic("alpha", chain)

      expect { command.merge("a", "b", "alpha", as: "ab") }.not_to raise_error
    end

    it "does not refuse add, which removes no issue, even while another issue holds a parked gate" do
      write_epic("alpha", chain)
      session("gates.ndjson", gate_decision(stage: "implementation", issue_id: "a", approved: false))

      expect { command.add("d", "the d issue", "alpha") }.not_to raise_error
    end

    describe "the edge and text verbs" do
      # Scenario: an edge is added without rewriting epic.md
      it "links an edge, rewriting only that issue's line and journaling one link revision" do
        write_epic("alpha", chain)
        before = epic_home.epic.read.lines

        told = command.link("blocks", "a", "c", "alpha")
        changed = epic_home.epic.read.lines - before

        expect(epic_home.read_epic.blocked_by("c")).to contain_exactly("a", "b")
        expect(changed.size).to eq(1)
        expect(told).to include("linked `a` blocks `c`")
        expect(graph_revisions.map { |record| record["operation"] }).to eq(%w[link])
      end

      it "unlinks an edge and says so" do
        write_epic("alpha", chain)

        told = command.unlink("blocks", "a", "b", "alpha")

        expect(epic_home.read_epic.fetch("a").blocks).to be_empty
        expect(told).to include("unlinked `a` blocks `b`")
      end

      # Scenario: a link that makes a cycle is refused
      it "refuses a link that closes a cycle through 2 hops, naming it and writing nothing" do
        write_epic("alpha", chain)
        before = epic_home.epic.read

        expect { command.link("blocks", "c", "a", "alpha") }
          .to raise_error(Lain::Epic::MalformedGraph, /a.*b.*c/m)
        expect(epic_home.epic.read).to eq(before)
        expect(graph_revisions).to be_empty
      end

      it "retitles, describes and sets the subject through the one write path" do
        write_epic("alpha", chain)

        command.retitle("a", "renamed", "alpha")
        command.describe("a", "the new body", "alpha")
        command.subject("a", "lib/a.rb", "alpha")

        expect(epic_home.read_epic.fetch("a")).to have_attributes(title: "renamed", description: "the new body",
                                                                  subject: "lib/a.rb")
        expect(graph_revisions.map { |record| record["operation"] }).to eq(%w[retitle describe subject])
      end

      it "names the epics and asks for the slug when a link meets 2 epics, advising no command that does not exist" do
        write_epic("alpha", chain)
        write_epic("beta", graph_of(issue("z")))

        expect { command.link("blocks", "a", "c") }
          .to raise_error(Lain::CLI::Epic::Ambiguous, /`alpha`, `beta`.*name one: pass the epic's slug/m)
      end

      it "refuses a link while the far end holds a gate, since both ends are in the digest" do
        write_epic("alpha", chain)
        session("gates.ndjson", approved_plan("c"))

        expect { command.link("blocks", "a", "c", "alpha") }
          .to raise_error(Lain::CLI::Epic::GatedIssue, /"c".*approved.*issue_plan/m)
        expect(graph_revisions).to be_empty
      end
    end

    it "lets an edit through once a parked gate is denied rather than left standing" do
      write_epic("alpha", chain)
      session("park.ndjson", gate_decision(stage: "implementation", issue_id: "a", approved: false),
              at: "2026-01-01T00:00:00Z")
      session("deny.ndjson", gate_decision(stage: "implementation", issue_id: "a", approved: false,
                                           policy: "interactive", verdict: Lain::Approval::Verdict::Deny.new),
              at: "2026-01-01T00:00:01Z")

      expect { command.split("a", "a1,a2", "alpha") }.not_to raise_error
    end

    # Scenario: a graph edit keeps the preamble
    it "keeps an epic's preamble through an edit" do
      home = epic_home
      preamble = "# The alpha epic\n\nWhy this epic exists.\n\n"
      home.epic.write("#{preamble}#{Lain::Epic::Document.to_markdown(chain)}")

      command.add("d", "the d issue", "alpha")

      expect(home.epic.read).to start_with(preamble)
    end

    # Scenario: a slug is resolved once per command
    #
    # Counted on the SUCCESS path, which is the only path where a second
    # resolution is reachable: on the ambiguous path the first one raises, so an
    # example that counts there is green however many calls the code makes.
    # What this guards is the reason the three edit verbs moved onto this class
    # at all -- they used to hold a {Lain::CLI::Epic} and ask it, and the fold
    # is only worth anything if asking twice cannot creep back in. A
    # re-resolution would also re-walk the container between the read and the
    # write, which is where a home that changed mid-edit gets two answers.
    it "resolves the epic exactly once per edit" do
      write_epic("alpha", chain)
      verb = command
      allow(verb).to receive(:resolve_slug).and_call_original

      verb.add("d", "the d issue")

      expect(verb).to have_received(:resolve_slug).once
    end

    it "refuses an ambiguous home in the verb the operator actually ran, writing nothing" do
      write_epic("alpha", chain)
      write_epic("beta", graph_of(issue("z")))

      refusal = begin
        command.add("d", "the d issue")
      rescue Lain::CLI::Epic::Ambiguous => e
        e
      end

      expect(refusal.message).to include("name one: lain epic add ISSUE_ID TITLE SLUG")
      expect(graph_revisions).to be_empty
    end

    it "resolves the sole epic when no slug is named, exactly as the projection does" do
      write_epic("alpha", chain)

      command.add("d", "the d issue")

      expect(epic_home.read_epic.ids).to include("d")
    end

    it "refuses an unknown issue before anything is written" do
      write_epic("alpha", chain)
      before_bytes = epic_home.epic.read

      expect { command.split("z", "z1,z2", "alpha") }.to raise_error(Lain::Error, /no issue "z" in the epic graph/)
      expect(epic_home.epic.read).to eq(before_bytes)
      expect(graph_revisions).to be_empty
    end

    # Scenario: an unwritable id refuses at parse. `issue("a_b")` constructs
    # cleanly -- the document grammar has no quarrel with an underscore -- so
    # this epic.md is one only a hand edit or an older writer could have
    # produced; the refusal has to be {Epic::Home}'s own read catching it,
    # never Issue's construction.
    it "refuses lain epic status over an epic.md declaring an id Home::NAME cannot write" do
      write_epic("alpha", graph_of(issue("a_b"), issue("c")))

      expect { command.status("alpha") }
        .to raise_error(Lain::Epic::Home::UnwritableId, /"a_b".*filesystem name/m)
    end

    it "refuses an edit verb's own read the same way, before anything is written" do
      write_epic("alpha", graph_of(issue("a_b"), issue("c")))
      before_bytes = epic_home.epic.read

      expect { command.add("d", "the d issue", "alpha") }
        .to raise_error(Lain::Epic::Home::UnwritableId, /"a_b"/)
      expect(epic_home.epic.read).to eq(before_bytes)
      expect(graph_revisions).to be_empty
    end
  end

  describe Lain::CLI::Epic::GitIgnores do
    # `git check-ignore -v`: exit 0 ignored, 1 not ignored, 128 unanswerable
    # (no repository here). All three are pinned -- 128 is the one a comment
    # used to claim and no example checked.
    def shell(exitstatus:, stdout: "")
      instance_double(Lain::Shell::Out, run_command: nil, exitstatus:, stdout:, stderr: "")
    end

    def reason_from(runner, path: "/x")
      described_class.new(root, shell_out_factory: ->(*, **) { runner }).reason(path)
    end

    it "asks git with -v, scoped to the root, and reads back the rule" do
      runner = shell(exitstatus: 0, stdout: ".gitignore:5:/.lain/\t.lain/epics\n")
      seen = []
      factory = lambda do |*argv, **options|
        seen = [argv, options]
        runner
      end

      rule = described_class.new(root, shell_out_factory: factory).reason("/x")

      expect(rule).to eq(".gitignore:5:/.lain/")
      expect(seen).to eq([["git", "-C", root, "check-ignore", "-v", "--", "/x"],
                          { environment: Lain::GitEnv.scrubbed_spawn.merge("GIT_NO_REPLACE_OBJECTS" => "1",
                                                                           "GIT_GRAFT_FILE" => "/dev/null/grafts") }])
    end

    it "asks git through Shell::Out when no factory is injected", :seam do
      allow(Lain::Shell::Out).to receive(:new).and_call_original

      expect(described_class.new(root).reason("/x")).to be_a(String)
      expect(Lain::Shell::Out).to have_received(:new).with("git", "-C", root, "check-ignore", "-v", "--", "/x",
                                                           environment: Lain::GitEnv.scrubbed_spawn.merge(
                                                             "GIT_NO_REPLACE_OBJECTS" => "1",
                                                             "GIT_GRAFT_FILE" => "/dev/null/grafts"
                                                           ))
    end

    it "hands the source field on verbatim, so a pattern holding a colon survives" do
      runner = shell(exitstatus: 0, stdout: ".gitignore:5:/a:b/\t/a:b/c\n")

      expect(reason_from(runner)).to eq(".gitignore:5:/a:b/")
    end

    it "answers empty when git says the path is tracked" do
      expect(reason_from(shell(exitstatus: 1))).to eq("")
    end

    # A warning must never be able to fail a status report about a setup that
    # may not even be in use.
    it "answers empty when the root is no repository at all (exit 128)" do
      expect(reason_from(shell(exitstatus: 128, stdout: "fatal: not a git repository\n"))).to eq("")
    end

    it "answers empty when there is no git to ask" do
      factory = ->(*) { raise Errno::ENOENT, "git" }

      expect(described_class.new(root, shell_out_factory: factory).reason("/x")).to eq("")
    end

    # Unreachable through git itself, and kept because the alternative to a
    # fallback is "" -- which reads as "not ignored" and would silently drop a
    # warning that is true.
    it "still reports an ignore it cannot name, rather than falling silent" do
      expect(reason_from(shell(exitstatus: 0, stdout: ""))).to eq(described_class::UNNAMED)
    end
  end

  describe "loud failures" do
    it "surfaces a missing epic.md as a Lain::Error the exe can render" do
      FileUtils.mkdir_p(File.join(container, "alpha"))

      expect { command.status }.to raise_error(Lain::Error, /epic\.md/)
    end

    # The session directory belongs to the user, so a stray subdirectory wearing
    # a journal's name is reachable without anything being wrong here -- and a
    # raw Errno::EISDIR escapes exe/lain's `rescue Lain::Error` as a backtrace.
    # Named and not skipped: an unreadable journal may hold this epic's
    # transitions, so walking past it would report stale progress as current.
    it "names a session file it cannot read, as a Lain::Error rather than a raw errno" do
      write_epic("alpha", chain)
      FileUtils.mkdir_p(File.join(sessions_dir, "weird.ndjson"))

      expect { command.status }
        .to raise_error(Lain::CLI::Epic::UnreadableJournal, /weird\.ndjson/)
    end

    it "names an unreadable session file the same way" do
      write_epic("alpha", chain)
      denied = session("denied.ndjson", transition("a"))
      File.chmod(0o000, denied)

      expect { command.status }.to raise_error(Lain::CLI::Epic::UnreadableJournal, /denied\.ndjson/)
    end

    it "surfaces a drifted journal as a Lain::Error, never a silent status" do
      write_epic("alpha", chain)
      session("one.ndjson", transition("ghost"))

      expect { command.status }.to raise_error(Lain::Error, /issue "ghost"/)
    end
  end

  describe "#show" do
    def home_for(slug) = Lain::Epic::Home.resolve(config:, paths:, root:, slug:)

    def show_via_cli(*argv)
      with_env("XDG_STATE_HOME" => state_home, "HOME" => state_home) do
        Dir.chdir(root) { capture_stdout { LainCLI.start(["epic", "show", *argv], debug: true) } }
      end
    end

    def capture_stdout
      original = $stdout
      $stdout = StringIO.new
      yield
      $stdout.string
    ensure
      $stdout = original
    end

    before { home_for("frugirl").research.write("# Research\n") }

    it "prints the sole epic's research through the command line" do
      expect(show_via_cli).to include("# Research")
    end

    it "prints a document with no trailing newline byte for byte" do
      home_for("frugirl").research.write("# Research\nno newline")

      expect(show_via_cli).to eq("# Research\nno newline")
    end

    it "no longer prints a plans/ document" do
      expect { command.show("plans/a1") }.to raise_error(Lain::CLI::Epic::UnknownDocument, %r{plans/a1})
    end

    it "prints an issue document as its view, the graph's links included" do
      home_for("frugirl").epic.write("### [ ] `a1` First\n\n### [ ] `b2` Second\n\nBlocks: `a1`\n")
      home_for("frugirl").issue("a1").write("the a1 issue\n")

      expect(command.show("issues/a1")).to eq("# a1 -- First\n\nthe a1 issue\n\n## Links\n\nBlocked by: `b2`\n")
    end

    it "prints a research source through the command line" do
      home_for("frugirl").source("asr-ecosystem").write("the cited fact\n")

      expect(show_via_cli("sources/asr-ecosystem")).to eq("the cited fact\n")
    end

    it "names the missing file and the epic home" do
      expect { command.show("epic", "frugirl") }
        .to raise_error(Lain::Error, /epic\.md.*#{Regexp.escape(container)}|#{Regexp.escape(container)}.*epic\.md/)
    end

    it "lists the document names it accepts when given an unknown one" do
      expect { command.show("notes") }
        .to raise_error(Lain::CLI::Epic::UnknownDocument, %r{research, epic, issues/ID or sources/NAME\z})
    end
  end
end
