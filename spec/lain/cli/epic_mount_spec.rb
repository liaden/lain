# frozen_string_literal: true

require "async"
require "stringio"
require "tmpdir"

# The chat's end of the epic tier: which epic this session is in, the ONE
# ownership baton over it, and the {Lain::Tools::RequestReview} hung off that
# baton.
#
# The examples that park go through {#parked}, never a bare `task.with_timeout`
# -- a review is an unbounded wait by design, so a regression that never settles
# has to FAIL rather than hang. A hung run reports "fewer examples, 0 failures",
# which reads exactly like a pass. Copied from spec/lain/tools/request_review_spec.rb,
# which says why the obvious bound does not bound.
RSpec.describe Lain::CLI::EpicMount do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  let(:io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io:) }
  # The seam Wiring reaches the session record through -- /dev/null under
  # --no-journal, a real journal here, exactly as {Switchboard.for} reads it.
  let(:chronicle) { instance_double(Lain::CLI::Chronicle, record_journal: journal) }
  let(:invocation) { Lain::Tool::Invocation.new(context: Lain::Session::Null.instance) }
  # The run's one line to the human, recorded. Required at every hop down to
  # the tool, so a mount cannot open a review nobody could be told about.
  let(:told) { [] }

  # Records what the chat's epic_submit hands it, the way {CLI::EpicSubmit}
  # would be asked.
  let(:submitter) do
    Class.new do
      attr_reader :asked

      def submit(stage, slug = nil, issue: nil, digest: nil, wave: nil, **)
        (@asked ||= []) << [stage, slug, issue, digest, wave]
        Lain::Tool::Result.ok("approved #{stage}")
      end
    end.new
  end

  # Fully injected, so neither this machine's real epics nor its real session
  # journals can reach an example: repo-mode home under the tmpdir, and an XDG
  # state home inside it too.
  def paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@dir, "state"), "HOME" => @dir })

  # The root's directory, where {EpicMount#prior_claims} folds and where a chat's Chronicle writes;
  # `paths` is injected on a throwaway XDG state home inside the fixture's tmpdir.
  def sessions_dir = paths.filing_dir(root: @dir)
  def config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo))

  def mount_for(options: {}, **overrides)
    described_class.for(chronicle:, options:, root: @dir, paths:, config:, told: told.method(:<<), **overrides)
  end

  def tools_of(mount) = mount.tools(submitter:)

  def notices_from(options: {})
    said = []
    [mount_for(options:, notice: ->(message) { said << message }), said]
  end

  def issue(id) = Lain::Epic::Issue.new(id:, title: "the #{id} issue")
  def three_issue_graph = Lain::Epic::Graph.new(issues: [issue("a1"), issue("b2"), issue("c3")])

  def bare_home(slug) = Lain::Epic::Home.resolve(config:, paths:, root: @dir, slug:)

  # An epic exists once its document is on disk -- {Home.resolve} is pure and
  # creates nothing, so the write is what makes the directory the slug listing
  # finds.
  def create_epic(slug, graph = three_issue_graph)
    bare_home(slug).tap { |home| home.epic.write(Lain::Epic::Document.to_markdown(graph)) }
  end

  def written_side(home) = Lain::Epic::Intake::Written.new(graph: three_issue_graph, bytes: home.epic.read)

  # A bound that actually bounds: `task.with_timeout` alone raises in the
  # CALLING task while the child is still parked on the review's promise, and
  # `Sync` does not return until every child has finished. Stopping the children
  # in an `ensure` is what returns.
  def parked(timeout: 5, &block)
    Sync do |task|
      @runs = []
      begin
        task.with_timeout(timeout) { yield(task) }
      ensure
        @runs.each(&:stop)
      end
    end
  end

  # One tool call as a child task, registered with {#parked} so it cannot
  # outlive the example. `task.async` runs synchronously up to the first park,
  # so the review is already open when this returns.
  def call_in(task, tool, input)
    task.async { tool.call(input, invocation) }.tap { |run| @runs << run }
  end

  describe "which epic a chat is in" do
    it "wires request_review over the sole epic in the home" do
      create_epic("alpha")

      mount = mount_for

      expect(mount.slug).to eq("alpha")
      expect(tools_of(mount).map(&:name)).to eq(%w[request_review epic_write epic_graph epic_status epic_show
                                                   epic_submit])
    end

    it "adds epic_review beside epic_graph when the chat can run a critique" do
      create_epic("alpha")
      critique = ->(subject:, instructions:) { [subject, instructions] }

      mounted = mount_for.tools(submitter:, critique:)
      unmounted = mount_for(options: { epic: "nope" }).tools(submitter:, critique:)

      expect(mounted.map(&:name)).to eq(%w[request_review epic_write epic_graph epic_status epic_show epic_review
                                           epic_submit])
      expect(unmounted.map(&:name)).to eq(%w[epic_write epic_graph epic_status epic_show epic_review epic_submit])
    end

    describe "a review handed from epic_review to epic_submit", :seam do
      let(:journal) { Lain::Journal.open(paths:, root: @dir) }
      let(:reviewing) do
        Class.new do
          attr_reader :reviews

          def submit(stage, _slug = nil, review: nil, **)
            (@reviews ||= []) << review
            Lain::Tool::Result.ok("approved #{stage}")
          end
        end.new
      end

      after { journal.close }

      def handed(mount, minor)
        text = "## cluster 1 of 1 -- epic\n\nMUST-FIX:\n- none\nMINOR:\n- #{minor}\nVERDICT: approve\n"
        critique = ->(**) { Lain::Review::Critique::Findings.new(text, %w[answered]) }
        tools = mount.tools(submitter: reviewing, critique:).to_h { [_1.name, _1] }
        said = Sync { tools.fetch("epic_review").call({ "stage" => "epic_plan", "slug" => "alpha" }, invocation) }
        id = said.text[/review-\h+/]
        Sync do
          tools.fetch("epic_submit").call({ "stage" => "epic_plan", "slug" => "alpha", "review" => id }, invocation)
        end
        [id, reviewing.reviews.last]
      end

      it "reads the human's gate verdicts beside the reviews, so a count can restart at one" do
        create_epic("alpha")
        journal << Lain::Epic::GateDecision.new(artifact_digest: "blake3:#{"a" * 64}", epic_slug: "alpha",
                                                stage: "epic_plan", verdict: Lain::Approval::Verdict::Deny.new,
                                                answered_by: "human", policy: "interactive", latency: 1.0)

        expect(mount_for.homes.review_results.map { _1["type"] }).to eq(["gate_decision"])
      end

      it "journals the review in the chat's record and resolves its id, mounted or not" do
        create_epic("alpha")

        { "mounted" => mount_for, "unmounted" => mount_for(options: { epic: "nope" }) }.each do |minor, mount|
          id, review = handed(mount, minor)

          expect(review).to have_attributes(id:, epic_slug: "alpha", verdict: "approve", minor: [minor])
          journal << Lain::Epic::GateDecision.new(artifact_digest: "blake3:#{"a" * 64}", epic_slug: "alpha",
                                                  stage: "epic_plan", verdict: Lain::Approval::Verdict::Deny.new,
                                                  answered_by: "human", policy: "interactive", latency: 1.0)
        end
      end
    end

    it "tells the chat its epic slug, its home path and the epic tools, so it never guesses the path" do
      create_epic("alpha")

      line = mount_for.workspace.reminders.join("\n")

      expect(line).to include("alpha", bare_home("alpha").path, "epic_graph", "epic_show", "epic_status")
    end

    it "tells a chat in no epic nothing about one" do
      expect(mount_for(options: { epic: "nope" }).workspace).to be_empty
    end

    it "exposes the homes a document read resolves through, mounted or not" do
      create_epic("alpha")

      expect(mount_for.homes).to respond_to(:for)
      expect(mount_for(options: { epic: "nope" }).homes).to respond_to(:for)
    end

    # The whole reason --epic exists: the sole-epic default cannot answer, and
    # guessing would hand a human somebody else's document to review.
    it "offers no review tool, and says which epics are here, when several are and none was named" do
      create_epic("alpha")
      create_epic("beta")

      mount, said = notices_from

      expect(tools_of(mount).map(&:name)).to eq(%w[epic_write epic_graph epic_status epic_show epic_submit])
      expect(said.join).to include("alpha", "beta", "lain chat --epic SLUG")
    end

    # A chat is not a subcommand. The refusal used to carry `lain epic status
    # SLUG` and this class bolted its own sentence on after it, so one notice
    # named two commands and only the second one would have helped.
    it "advises the chat flag alone, never the epic subcommand it is not" do
      create_epic("alpha")
      create_epic("beta")

      _mount, said = notices_from

      expect(said.join).not_to include("lain epic status")
    end

    it "resolves the named epic over the sole-epic default" do
      create_epic("alpha")
      create_epic("beta")

      mount = mount_for(options: { epic: "beta" })

      expect(mount.slug).to eq("beta")
      expect(tools_of(mount).map(&:name)).to eq(%w[request_review epic_write epic_graph epic_status epic_show
                                                   epic_submit])
    end

    # The ordinary case. Most chats are not in an epic, and a startup line about
    # it every time would be noise no one can act on.
    it "says nothing at all when the project has no epics" do
      mount, said = notices_from

      expect(mount).not_to be_mounted
      expect(tools_of(mount).map(&:name)).to eq(%w[epic_write epic_graph epic_status epic_show epic_submit])
      expect(said).to be_empty
    end

    # Not the ordinary case: the human named one. Silence here would leave them
    # believing the tool is wired.
    it "names an epic that is not there rather than dropping the tool silently" do
      create_epic("alpha")

      _mount, said = notices_from(options: { epic: "ghost" })

      expect(said.join).to include("ghost")
    end

    # A chat must never fail to start over this, whatever the epic tier says.
    it "starts anyway when the epics container cannot be listed" do
      FileUtils.mkdir_p(File.join(@dir, ".lain"))
      File.write(File.join(@dir, ".lain", "epics"), "not a directory")

      mount = nil

      expect { mount = mount_for }.not_to raise_error
      expect(tools_of(mount).map(&:name)).to eq(%w[epic_write epic_graph epic_status epic_show epic_submit])
    end
  end

  describe "epic_submit" do
    def submit_through(mount)
      tools_of(mount).find { |tool| tool.name == "epic_submit" }
                     .call({ "stage" => "research", "slug" => "alpha" }, invocation)
    end

    it "submits through the submitter the chat hands a mounted epic" do
      create_epic("alpha")

      expect(submit_through(mount_for).content).to eq("approved research")
      expect(submitter.asked).to eq([["research", "alpha", nil, nil, nil]])
    end

    it "submits through the same submitter in a chat that mounted no epic" do
      mount = mount_for

      expect(mount).not_to be_mounted
      expect(submit_through(mount).content).to eq("approved research")
      expect(submitter.asked).to eq([["research", "alpha", nil, nil, nil]])
    end
  end

  describe "the ONE baton per slug" do
    before { create_epic("alpha") }

    # Two Reviews sharing one journal both hand out generation 1, and
    # {Review::Replay#park} calls that a wiring error and CARRIES the damage
    # rather than refusing -- so the memo is the guard.
    it "hands back the identical Review every time" do
      mount = mount_for

      expect(mount.review).to equal(mount.review)
    end

    it "journals the review through the notes tee, so the tool has a reader for the annotations" do
      mount = mount_for

      expect(mount.notes).to equal(mount.notes)
      expect(mount).to be_mounted
      expect(tools_of(mount).first).to be_a(Lain::Tools::RequestReview)
    end

    # The invariant this whole object exists for, asserted rather than read off
    # the wiring: the SAME Review is the journaled home's `reviews:` and the
    # tool's `review:`, or the regeneration guard guards nothing.
    it "guards the journaled home with the SAME Review it hands the tool" do
      mount = mount_for
      path = bare_home("alpha").epic.path

      parked do |task|
        run = call_in(task, tools_of(mount).first, { "stage" => "epic_plan" })

        expect { mount.home.write_epic(three_issue_graph) }
          .to raise_error(Lain::Epic::Home::Journaled::ReviewPending)

        mount.review.settle(mount.review.generation_for(path), disk: File.binread(path))
        run.wait
      end
    end

    it "lets the home write again once the baton is back" do
      mount = mount_for
      path = bare_home("alpha").epic.path

      parked do |task|
        run = call_in(task, tools_of(mount).first, { "stage" => "epic_plan" })
        mount.review.settle(mount.review.generation_for(path), disk: File.binread(path))
        run.wait
      end

      expect { mount.home.write_epic(three_issue_graph) }.not_to raise_error
    end
  end

  # Review.from_journal, not Review.new: a chat restarted while a human still
  # holds a file must go on refusing to overwrite it.
  describe "a chat restarted mid-review" do
    it "rebuilds the open baton from the session journals and still refuses to regenerate" do
      home = create_epic("alpha")
      sessions = sessions_dir
      File.open(File.join(sessions, "prior.ndjson"), "ab") do |file|
        prior = Lain::Epic::Review.new(journal: Lain::Journal.new(io: file), epic_slug: "alpha")
        prior.open(path: home.epic.path, written: written_side(home))
      end

      mount = mount_for

      expect(mount.review.open?(home.epic.path)).to be(true)
      expect { mount.home.write_epic(three_issue_graph) }
        .to raise_error(Lain::Epic::Home::Journaled::ReviewPending)
    end

    # The claims fold reads the same directory a sign-off lives in, and a torn
    # sign-off there refuses every fold by default. A chat does not die of it:
    # the mount's refusal costs the review tool and says why, naming the line.
    it "mounts no review over a torn sign-off in the session journals, and says which line" do
      create_epic("alpha")
      File.write(File.join(sessions_dir, "prior.ndjson"),
                 %({"ts":"2026-01-01T00:00:00.000000Z","type":"gate_decision","artifact_digest":"bla))

      mount, said = notices_from

      expect(mount).not_to be_mounted
      expect(said.join).to include("prior.ndjson", "line 1")
    end

    # The fold is scoped to THIS epic: another epic's open claim must not hold
    # this one's document.
    it "ignores a claim belonging to another epic" do
      home = create_epic("alpha")
      other = create_epic("beta")
      sessions = sessions_dir
      File.open(File.join(sessions, "prior.ndjson"), "ab") do |file|
        prior = Lain::Epic::Review.new(journal: Lain::Journal.new(io: file), epic_slug: "beta")
        prior.open(path: other.epic.path, written: written_side(other))
      end

      mount = mount_for(options: { epic: "alpha" })

      expect(mount.review.open?(home.epic.path)).to be(false)
    end
  end

  describe "the collaborators the tool is late-bound to" do
    before { create_epic("alpha") }

    # HumanReplies does not exist when the toolset is built, so the wiring hands
    # a thunk and the tool reads it at CALL time.
    it "reads the bindings thunk when the tool asks, not when the mount is built" do
      replies = nil
      mount = mount_for(bindings: -> { replies })
      tool = tools_of(mount).first

      expect(tool.send(:bindings)).to equal(Lain::Tools::RequestReview::NoBindings)

      replies = :the_live_replies
      expect(tool.send(:bindings)).to eq(:the_live_replies)
    end

    # The successor to "never hands the tool a nil notifier", and a stronger
    # claim than that one was: with no `editor:` passed here on purpose, this
    # seam is the ONLY thing that names a waiting file to the human, so what is
    # pinned is that the mount's own line reaches the tool rather than merely
    # that something non-nil did.
    it "hands the tool the line to the human it was mounted with" do
      tools_of(mount_for).first.send(:instance_variable_get, :@told).call("epic.md is open for review")

      expect(told).to eq(["epic.md is open for review"])
    end

    # `changesets:` is nil BY DEFAULT and deliberately -- a verdict has no
    # rail to arrive on yet, so a default source would ship a park nobody could
    # end -- and these two are one claim in two halves: the seam is THREADED, so
    # a caller that can answer turns the half on by injecting one rather than by
    # editing this class.
    it "leaves the changeset seam unwired, so implementation refuses rather than parking" do
      result = tools_of(mount_for).first.call({ "stage" => "implementation", "base" => "main" }, invocation)

      expect(result).to be_error
      expect(result.content).to include("no changeset")
    end

    it "forwards an injected changeset seam to the tool" do
      changesets = Class.new do
        def initialize = @asked = []

        attr_reader :asked

        def source(base:, head:)
          @asked << [base, head]
          nil
        end
      end.new
      tools_of(mount_for(changesets:)).first.call({ "stage" => "implementation", "base" => "main" }, invocation)

      expect(changesets.asked).to eq([%w[main HEAD]])
    end
  end

  describe "epic_graph, with or without a mounted epic" do
    def epic_graph(mount) = tools_of(mount).find { |tool| tool.name == "epic_graph" }

    def split_scaffold(mount, slug: "frugirl-mvp")
      epic_graph(mount).call({ "verb" => "split", "slug" => slug, "id" => "scaffold", "into" => "cargo-init,ci" },
                             invocation)
    end

    def write_epic_md(slug)
      bare_home(slug).epic.write("# Frugirl\n\n### [ ] `scaffold` scaffold it\n")
    end

    it "edits the named epic from a chat mounted into another, journaling in this session" do
      create_epic("alpha")
      write_epic_md("frugirl-mvp")

      result = split_scaffold(mount_for(options: { epic: "alpha" }))

      expect(result).not_to be_error
      expect(bare_home("frugirl-mvp").read_epic.ids).to eq(%w[cargo-init ci])
      expect(io.string).to include('"type":"graph_revision"', '"epic_slug":"frugirl-mvp"')
    end

    it "refuses while request_review holds epic.md, leaving the file as the human has it" do
      write_epic_md("frugirl-mvp")
      mount = mount_for
      path = bare_home("frugirl-mvp").epic.path
      before = File.read(path)

      parked do |task|
        run = call_in(task, tools_of(mount).first, { "stage" => "epic_plan" })
        result = split_scaffold(mount)

        expect(result).to be_error
        expect(result.content).to include(path, "under review")
        expect(File.read(path)).to eq(before)
        mount.review.settle(mount.review.generation_for(path), disk: File.binread(path))
        run.wait
      end
    end

    it "edits an epic from a chat in no epic" do
      write_epic_md("frugirl-mvp")
      create_epic("other-one")

      result = split_scaffold(mount_for)

      expect(result).not_to be_error
      expect(io.string).to include('"type":"graph_revision"')
    end
  end

  describe "epic_write, with or without a mounted epic" do
    def epic_write(mount) = tools_of(mount).find { |tool| tool.name == "epic_write" }

    def write_research(mount, slug: "frugirl-mvp", content: "# research\n")
      epic_write(mount).call({ "slug" => slug, "artifact" => "research", "content" => content }, invocation)
    end

    def open_claim_from_another_session(slug)
      home = bare_home(slug)
      home.research.write("# what the human holds\n")
      File.open(File.join(sessions_dir, "prior.ndjson"), "ab") do |file|
        prior = Lain::Epic::Review.new(journal: Lain::Journal.new(io: file), epic_slug: slug)
        prior.open(path: home.research.path, written: Lain::Epic::Intake::Prose.new(bytes: home.research.read))
      end
    end

    it "lands research.md in the epic home from a chat in a project with no epics yet" do
      result = write_research(mount_for, content: "# frugirl\nfindings\n")

      expect(result).not_to be_error
      expect(File.read(bare_home("frugirl-mvp").research.path)).to eq("# frugirl\nfindings\n")
      expect(io.string).to include('"type":"doc_written"', '"epic_slug":"frugirl-mvp"', '"kind":"research"')
    end

    it "refuses a mounted chat's write while request_review holds the document" do
      create_epic("frugirl-mvp")
      mount = mount_for
      write_research(mount)
      path = bare_home("frugirl-mvp").research.path

      parked do |task|
        run = call_in(task, tools_of(mount).first, { "stage" => "research" })
        result = write_research(mount, content: "# regenerated\n")

        expect(result).to be_error
        expect(result.content).to include(path, "under review")
        mount.review.settle(mount.review.generation_for(path), disk: File.binread(path))
        run.wait
      end
    end

    # A second epic leaves the chat unmounted: with two and none named, the
    # sole-epic default cannot answer.
    it "honors, from an unmounted chat, a review another session left open" do
      open_claim_from_another_session("frugirl-mvp")
      create_epic("another")
      mount = mount_for

      result = write_research(mount, content: "# regenerated\n")

      expect(mount).not_to be_mounted
      expect(result).to be_error
      expect(result.content).to include("research.md", "under review")
      expect(File.read(bare_home("frugirl-mvp").research.path)).to eq("# what the human holds\n")
    end

    describe "an issue plan approved at its wave gate, then rewritten" do
      def issue_digest(slug)
        Lain::CLI::EpicSubmit::Digests.new(config:, paths:, root: @dir).digest(slug, "issue_plan", "a1")
      end

      def approve_in_another_session(slug)
        bare_home(slug).issue("a1").write("old prose\n")
        File.open(File.join(sessions_dir, "prior.ndjson"), "ab") do |file|
          Lain::Journal.new(io: file).record(
            Lain::Epic::GateDecision.new(artifact_digest: issue_digest(slug), epic_slug: slug, stage: "issue_plan",
                                         verdict: Lain::Approval::Verdict::Approve.new, answered_by: "human",
                                         policy: "signoff", latency: 0.1, issue_id: "a1")
          )
        end
      end

      def rewrite_issue(mount, slug)
        epic_write(mount).call({ "slug" => slug, "artifact" => "issue", "issue" => "a1", "content" => "new prose\n" },
                               invocation)
      end

      def reopen_records = journal_records(io, "gate_decision")

      it "journals a reopen and says the wave needs resubmitting, from a mounted chat" do
        create_epic("alpha")
        approve_in_another_session("alpha")

        result = rewrite_issue(mount_for, "alpha")

        expect(reopen_records).to contain_exactly(a_hash_including("policy" => "deferred", "issue_id" => "a1",
                                                                   "reason" => "reopened by an edit"))
        expect(result.content).to include("a1", "reopened by this edit", "wave 1")
      end

      it "parks the issue again when epic.md is rewritten with its criteria changed" do
        create_epic("alpha")
        approve_in_another_session("alpha")
        criteria = "```gherkin\nScenario: nobody approved this\n  Given a change\n```\n"
        graph = bare_home("alpha").read_epic
        edited = Lain::Epic::Graph.new(issues: graph.issues.map { _1.id == "a1" ? _1.with(criteria:) : _1 })

        result = epic_write(mount_for).call({ "slug" => "alpha", "artifact" => "epic",
                                              "content" => Lain::Epic::Document.to_markdown(edited) }, invocation)

        expect(reopen_records).to contain_exactly(a_hash_including("policy" => "deferred", "issue_id" => "a1"))
        expect(result.content).to include("issue a1", "reopened by this edit", "wave 1")
      end

      it "reopens nothing when epic.md is rewritten with only statuses changed" do
        create_epic("alpha")
        approve_in_another_session("alpha")
        graph = bare_home("alpha").read_epic
        flipped = Lain::Epic::Graph.new(issues: graph.issues.map { _1.with_status("done") })

        result = epic_write(mount_for).call({ "slug" => "alpha", "artifact" => "epic",
                                              "content" => Lain::Epic::Document.to_markdown(flipped) }, invocation)

        expect(reopen_records).to be_empty
        expect(result.content).not_to include("reopened")
      end

      it "does the same from an unmounted chat" do
        create_epic("alpha")
        create_epic("another")
        approve_in_another_session("alpha")

        result = rewrite_issue(mount_for, "alpha")

        expect(reopen_records.size).to eq(1)
        expect(result.content).to include("reopened by this edit")
      end

      it "acknowledges the write and names the damaged record when a gate decision elsewhere is torn" do
        create_epic("alpha")
        approve_in_another_session("alpha")
        File.write(File.join(sessions_dir, "torn.ndjson"), "{\"type\":\"gate_decision\"}\n")

        result = rewrite_issue(mount_for, "alpha")

        expect(result).not_to be_error
        expect(File.read(bare_home("alpha").issue("a1").path)).to eq("new prose\n")
        expect(result.content).to include("reopen could not be journaled", "cannot be read", "wave 1")
        expect(reopen_records).to be_empty
      end

      it "drains the reopen when the issue is written back to its approved bytes" do
        # A session file, as in a real chat, so the second write sees the first's reopen.
        chat_file = File.new(File.join(sessions_dir, "chat.ndjson"), "ab").tap { _1.sync = true }
        allow(chronicle).to receive(:record_journal).and_return(Lain::Journal.new(io: chat_file))
        create_epic("alpha")
        approve_in_another_session("alpha")
        mount = mount_for
        rewrite_issue(mount, "alpha")
        epic_write(mount).call({ "slug" => "alpha", "artifact" => "issue", "issue" => "a1",
                                 "content" => "old prose\n" }, invocation)

        folded = Lain::Epic::SignoffQueue.from_journal(
          Lain::Journal::SessionJournals.of(paths, @dir, types: ["gate_decision"]).to_a
        )
        expect(folded.parked("alpha", "issue_plan")).to be_empty
        expect(folded.approved?("alpha", "issue_plan", issue_id: "a1")).to be(true)
        chat_file.close
      end

      it "writes nothing for an issue never approved" do
        create_epic("alpha")

        result = rewrite_issue(mount_for, "alpha")

        expect(result.content).not_to include("reopened")
        expect(reopen_records).to be_empty
      end
    end
  end
end
