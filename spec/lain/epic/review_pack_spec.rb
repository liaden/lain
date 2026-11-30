# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Epic::ReviewPack do
  def issue(id, blocks: []) = Lain::Epic::Issue.new(id:, title: "the #{id} issue", blocks:)

  # 6 waves: a1, b1, c1 c2, d1, e1, f1.
  def graph
    Lain::Epic::Graph.new(issues: [issue("a1", blocks: ["b1"]), issue("b1", blocks: %w[c1 c2]),
                                   issue("c1", blocks: ["d1"]), issue("c2", blocks: ["d1"]),
                                   issue("d1", blocks: ["e1"]), issue("e1", blocks: ["f1"]), issue("f1")])
  end

  def write_issue(id, body = "BODY-#{id}\n") = File.write(@home.issue(id).path, body)

  def pack(stage: "issue_plan", wave: 3) = described_class.for(@home.read_epic, @home, records, stage:, wave:)

  def gated(id)
    view = Lain::Epic::IssueView.read(@home, id)
    Lain::Epic::Submission.issue_plan(view:, slug: "nyotes", issue_id: id).content_digest
  end

  def reviewed(read, must_fix: "issues/c1.md: no owner is named", slug: "nyotes", stage: "issue_plan",
               documents: {})
    findings = "## cluster 1 of 1 -- wave 3\n\nMUST-FIX:\n- #{must_fix}\nMINOR:\n- none\nVERDICT: revise\n"
    Lain::Epic::ReviewResult.parse(findings, epic_slug: slug, stage:, read:, documents:, clusters: 1, critics: 1)
                            .to_journal
  end

  def nits_round(read, minor: "issues/c1.md: a typo")
    findings = "## cluster 1 of 1 -- wave 3\n\nMUST-FIX:\n- none\nMINOR:\n- #{minor}\nVERDICT: approve\n"
    Lain::Epic::ReviewResult.parse(findings, epic_slug: "nyotes", stage: "issue_plan", read:, clusters: 1, critics: 1)
                            .to_journal
  end

  def bytes(relative) = Lain::Workspace::Snapshot::Blob.new(bytes: File.binread(File.join(@home.path, relative))).digest

  def read_now = %w[epic.md research.md issues/c1.md issues/c2.md].to_h { [_1, bytes(_1)] }

  def answered(question, answer, epic_slug: "nyotes")
    Lain::Telemetry::QuestionAnswered.new(question:, answer:, requester: "chat", epic_slug:).to_journal
  end

  let(:records) { [] }

  around do |example|
    Dir.mktmpdir("lain-review-pack") do |made|
      @project = File.realpath(made)
      example.run
    end
  end

  before do
    paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@project, "state"), "HOME" => @project })
    @home = Lain::Epic::Home.resolve(config: Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo)), paths:,
                                     root: @project, slug: "nyotes")
    FileUtils.mkdir_p(File.join(@home.path, "issues"))
    @home.write_epic(graph)
    %w[a1 b1 c1 c2].each { write_issue(_1) }
  end

  describe "the reviewer knows the layout" do
    it "lists every wave's ids and marks which are written" do
      expect(pack.layout.map { [_1.number, _1.ids, _1.written] })
        .to eq([[1, ["a1"], ["a1"]], [2, ["b1"], ["b1"]], [3, %w[c1 c2], %w[c1 c2]], [4, ["d1"], []],
                [5, ["e1"], []], [6, ["f1"], []]])
    end

    it "scopes the verdict to the reviewed wave's ids" do
      expect(pack.scope_ids).to eq(%w[c1 c2])
      expect(pack.to_s).to include("wave 3 of 6", "covers c1, c2 only")
    end

    it "tells the reviewer to judge a later wave's unwritten issue against epic.md" do
      text = pack.to_s

      expect(text).to include("wave 5: e1 (not written)", "wave 3: c1 (written), c2 (written)")
      expect(text).to match(/not written.*judge.*against epic\.md.*not.*missing/m)
    end

    it "scopes an epic_plan review to epic.md" do
      expect(pack(stage: "epic_plan", wave: nil).scope_ids).to eq(["epic_plan"])
    end
  end

  describe "answered questions are evidence" do
    let(:records) do
      [reviewed({}), answered("Who blesses the owner?", "the human does, in round 6"),
       answered("Unrelated?", "another epic", epic_slug: "other"), answered("Stray?", "no epic", epic_slug: nil)]
    end

    it "carries every answer the human gave about this epic, and no other" do
      expect(pack.answers.map { [_1.question, _1.answer] }).to eq([["Who blesses the owner?",
                                                                    "the human does, in round 6"]])
    end

    it "shows them to the reviewer in a later round" do
      expect(pack.to_s).to include("Who blesses the owner?", "the human does, in round 6")
      expect(pack.to_s).not_to include("another epic")
    end
  end

  describe "a second round reads the diff" do
    let(:records) { [] }

    before do
      records << reviewed(%w[c1 c2].to_h { [_1, gated(_1)] })
      write_issue("c1", "BODY-c1 revised\n")
    end

    it "carries the earlier round as prior" do
      expect(pack.prior.map(&:must_fix)).to eq([["issues/c1.md: no owner is named"]])
      expect(pack.to_s).to include("issues/c1.md: no owner is named")
    end

    it "counts each reviewed id's earlier rounds" do
      records << reviewed({ "c2" => gated("c2") })

      expect(pack.rounds).to eq("c1" => 1, "c2" => 2)
      expect(pack.spent(2)).to eq(["c2"])
    end

    it "counts no round whose closing blocks did not parse" do
      2.times do
        records << Lain::Epic::ReviewResult.parse("a refused reviewer\n", epic_slug: "nyotes", stage: "issue_plan",
                                                                          read: { "c2" => gated("c2") }, clusters: 1,
                                                                          critics: 1).to_journal
      end

      expect(pack.rounds).to eq("c1" => 1, "c2" => 1)
    end

    it "counts every attempt, parsed or not, toward an outer ceiling" do
      3.times do
        records << Lain::Epic::ReviewResult.parse("a refused reviewer\n", epic_slug: "nyotes", stage: "issue_plan",
                                                                          read: { "c2" => gated("c2") }, clusters: 1,
                                                                          critics: 1).to_journal
      end

      expect(pack.attempts).to eq("c1" => 1, "c2" => 4)
      expect(pack.exhausted(4)).to eq(["c2"])
    end

    it "spends no id whose newest parsed round held only nits" do
      records << reviewed({ "c1" => gated("c1"), "c2" => gated("c2") }) << nits_round({ "c1" => gated("c1") })

      expect(pack.rounds).to eq("c1" => 3, "c2" => 2)
      expect(pack.spent(2)).to eq(["c2"])
    end

    it "names every id once each one's newest parsed round held only nits" do
      records << nits_round({ "c1" => gated("c1"), "c2" => gated("c2") })

      expect(pack.nits_only).to eq(%w[c1 c2])
    end

    it "names no id while one has a must-fix in its newest round or was never reviewed" do
      records << nits_round({ "c1" => gated("c1") })
      expect(pack.nits_only).to be_empty

      records << reviewed({ "c2" => gated("c2") }) << nits_round({ "c1" => gated("c1") })
      expect(pack.nits_only).to be_empty
    end

    it "ignores an unparsed round when it looks for the newest" do
      records << nits_round({ "c1" => gated("c1"), "c2" => gated("c2") })
      records << Lain::Epic::ReviewResult.parse("refused\n", epic_slug: "nyotes", stage: "issue_plan",
                                                             read: { "c1" => gated("c1") }, clusters: 1,
                                                             critics: 1).to_journal

      expect(pack.nits_only).to eq(%w[c1 c2])
    end

    it "counts a round over every wave toward each wave's ids" do
      records << reviewed(%w[a1 b1 c1 c2].to_h { [_1, gated(_1)] })

      expect(pack.spent(2)).to eq(%w[c1 c2])
    end

    it "counts only rounds over the same slug, stage and wave" do
      records << reviewed({ "a1" => gated("a1") }) << reviewed({ "c1" => "x", "c2" => "y" }, slug: "other")
      records << reviewed({ "epic_plan" => "z" }, stage: "epic_plan")

      expect(pack.prior.size).to eq(1)
      expect(pack(wave: 1).prior.size).to eq(1)
      expect(pack(stage: "epic_plan", wave: nil).prior.size).to eq(1)
    end

    it "takes the findings and the digests from the latest round" do
      shown = { "issues/c1.md" => bytes("issues/c1.md") }
      records << reviewed({ "c1" => gated("c1"), "c2" => "older" }, must_fix: "issues/c2.md: later finding",
                                                                    documents: shown)

      expect(pack.prior.last.must_fix).to eq(["issues/c2.md: later finding"])
      expect(pack.diff.shown).to eq(shown)
    end
  end

  describe "rounds since the last human verdict" do
    def failed_round(ids = %w[c1 c2], outcomes: ["failed"])
      Lain::Epic::ReviewResult.parse("provider down\n", epic_slug: "nyotes", stage: "issue_plan",
                                                        read: ids.to_h { [_1, gated(_1)] }, clusters: 1, critics: 1,
                                                        outcomes:).to_journal
    end

    def verdict(issue_id: nil, stage: "issue_plan", slug: "nyotes",
                answer: Lain::Approval::Verdict::Deny.new(note: "fix"))
      Lain::Epic::GateDecision.new(artifact_digest: "blake3:#{"a" * 64}", epic_slug: slug, stage:, verdict: answer,
                                   answered_by: "human", policy: "interactive", latency: 1.0, issue_id:).to_journal
    end

    let(:records) { [reviewed(%w[c1 c2].to_h { [_1, gated(_1)] }), reviewed(%w[c1 c2].to_h { [_1, gated(_1)] })] }

    it "spends the rounds before the verdict no more" do
      expect(pack.spent(2)).to eq(%w[c1 c2])

      records << verdict(issue_id: "c1") << verdict(issue_id: "c2")

      expect(pack.spent(2)).to be_empty
      expect(pack.rounds).to eq("c1" => 0, "c2" => 0)
    end

    it "restarts the count at a repeat of the same verdict over the same digest" do
      records.replace([verdict(issue_id: "c1"), reviewed({ "c1" => gated("c1") }), reviewed({ "c1" => gated("c1") })])
      expect(pack.rounds["c1"]).to eq(2)

      records << verdict(issue_id: "c1")

      expect(pack.rounds["c1"]).to eq(0)
    end

    it "counts attempts from the rounds since the verdict, not from every earlier one" do
      records.replace(Array.new(4) { reviewed({ "c1" => gated("c1") }) })
      expect(pack.exhausted(4)).to eq(["c1"])

      records << verdict(issue_id: "c1")

      expect(pack.exhausted(4)).to be_empty
    end

    it "counts the rounds reviewed after the verdict" do
      records << verdict(issue_id: "c1") << verdict(issue_id: "c2") << reviewed({ "c1" => gated("c1") })

      expect(pack.rounds).to eq("c1" => 1, "c2" => 0)
    end

    it "still carries the earlier rounds as prior and lists a never-reviewed id by them" do
      records << verdict(issue_id: "c1")

      expect(pack.prior.size).to eq(2)
      expect(pack.unreviewed).to be_empty
    end

    it "is not reset by a verdict on another epic, another id or a parked one" do
      records << verdict(slug: "other", issue_id: "c1") << verdict(issue_id: "a1") << verdict(stage: "epic_plan")
      records << verdict(issue_id: "c1", answer: Lain::Epic::GateDecision::Deferred.new(note: "parked"))

      expect(pack.spent(2)).to eq(%w[c1 c2])
    end

    it "is reset for the epic plan by a verdict with no issue id" do
      records.replace([reviewed({ "epic_plan" => "z" }, stage: "epic_plan")] * 2)
      epic = described_class.for(@home.read_epic, @home, records, stage: "epic_plan", wave: nil)
      records << verdict(stage: "epic_plan")

      expect(epic.spent(2)).to eq(["epic_plan"])
      expect(described_class.for(@home.read_epic, @home, records, stage: "epic_plan", wave: nil).spent(2)).to be_empty
    end

    describe "failed rounds" do
      it "counts a round whose every critic failed, and spends no round on it" do
        records.replace([failed_round])

        expect(pack.rounds).to eq("c1" => 0, "c2" => 0)
        expect(pack.failed).to eq("c1" => 1, "c2" => 1)
      end

      it "does not count a round whose critics were refused, empty or answered" do
        records.replace([failed_round(outcomes: ["refused"]), failed_round(outcomes: ["empty"]),
                         failed_round(outcomes: %w[failed answered]), failed_round(outcomes: %w[failed refused])])

        expect(pack.failed).to eq("c1" => 0, "c2" => 0)
      end

      it "spends 1 attempt on a round every critic ended on its ceiling, and counts no failed round" do
        records.replace([failed_round(outcomes: %w[ceiling ceiling])])

        expect(pack.attempts).to eq("c1" => 1, "c2" => 1)
        expect(pack.failed).to eq("c1" => 0, "c2" => 0)
      end

      it "counts a round every one of 2 critics failed" do
        records.replace([failed_round(outcomes: %w[failed failed])])

        expect(pack.failed).to eq("c1" => 1, "c2" => 1)
      end

      it "counts no failed round for a record written before outcomes were kept" do
        records.replace([failed_round.except("outcomes")])

        expect(pack.failed).to eq("c1" => 0, "c2" => 0)
      end

      it "names the ids that reached the limit and starts afresh after a verdict" do
        records.replace([failed_round, failed_round])

        expect(pack.failing(2)).to eq(%w[c1 c2])

        records << verdict(issue_id: "c1") << verdict(issue_id: "c2")

        expect(pack.failing(2)).to be_empty
      end
    end
  end

  describe "documents the previous round read" do
    before do
      File.write(File.join(@home.path, "research.md"), "RESEARCH\n")
      records << reviewed(%w[c1 c2].to_h { [_1, gated(_1)] }, documents: read_now)
      write_issue("c1", "BODY-c1 revised\n")
    end

    it "carries the digests the latest round showed its reviewers" do
      expect(pack.diff.shown).to eq(read_now.merge("issues/c1.md" => records.first.dig("documents", "issues/c1.md")))
      expect(pack.to_s).to include("shown below by its digest alone")
    end

    it "knows nothing from a record written before documents were recorded" do
      records.replace([reviewed(%w[c1 c2].to_h { [_1, gated(_1)] }).except("documents")])

      expect(pack.diff.shown).to eq({})
    end

    it "knows nothing from a round whose closing blocks did not parse" do
      unparsed = Lain::Epic::ReviewResult.parse("a refused reviewer\n", epic_slug: "nyotes", stage: "issue_plan",
                                                                        read: %w[c1 c2].to_h { [_1, gated(_1)] },
                                                                        documents: read_now, clusters: 1, critics: 1)
      records << unparsed.to_journal

      expect(pack.diff.shown).to eq({})
      expect(pack.to_s).to include("shown in full")
    end

    it "lists the must-fix an unparsed round kept from the critics who answered" do
      answer = "MUST-FIX:\n- issues/c1.md: no owner is named\nMINOR:\n- none\nVERDICT: revise"
      text = "## cluster 1 of 1 -- wave 3\n\n2 critics read this chunk\n\n### critic 1\n\n#{answer}\n\n" \
             "### critic 2\n\nno block"
      partial = Lain::Epic::ReviewResult.parse(text, epic_slug: "nyotes", stage: "issue_plan",
                                                     read: %w[c1 c2].to_h { [_1, gated(_1)] }, clusters: 1, critics: 2)
      records << partial.to_journal

      expect(pack.to_s).to include("- issues/c1.md: no owner is named", "1 critic did not answer")
    end

    it "names a document the round read that is gone since" do
      FileUtils.rm(File.join(@home.path, "research.md"))

      expect(pack.diff.deleted).to eq(["research.md"])
      expect(pack.to_s).to include("Deleted since the previous round: research.md")
    end
  end

  describe "a first round" do
    it "has no prior and knows no document" do
      expect(pack.prior).to be_empty
      expect(pack.diff).to have_attributes(shown: {}, deleted: [])
    end

    it "reads each reviewed issue's gated digest now" do
      expect(pack.diff.now).to eq(%w[c1 c2].to_h { [_1, gated(_1)] })
    end
  end
end
