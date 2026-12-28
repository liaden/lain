# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

# The sign-off desk: the parked and held gates, read from the session journals and decided by journaling a
# terminal decision. A failed rebuild aborts; it never degrades to an empty queue, because an empty queue reads
# as drained and drained opens the next stage.
RSpec.describe Lain::Epic::SignoffDesk do
  subject(:desk) { described_class.new(paths:, root:, config:, clock:) }

  around do |example|
    Dir.mktmpdir { |dir| @state_home = dir and example.run }
  end

  let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @state_home })) }
  let(:root) { File.join(@state_home, "project").tap { |dir| FileUtils.mkdir_p(dir) } }
  let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: {})) }
  let(:home) { Lain::Epic::Home.resolve(config:, paths:, root:, slug: "alpha") }
  let(:now) { Time.utc(2026, 7, 28, 9, 0, 0) }
  let(:clock) { -> { now } }
  let(:digest_a) { "blake3:#{"a" * 64}" }
  let(:digest_b) { "blake3:#{"b" * 64}" }
  let(:digest_c) { "blake3:#{"c" * 64}" }

  def decision(digest:, at:, policy:, verdict: Lain::Epic::GateDecision::Deferred.new, slug: "alpha", stage: "research",
               answered_by: "gate_adjudicator", reason: nil, **scope)
    Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: slug, stage:, verdict:,
                                 answered_by:, policy:, latency: 1.5, reason:, **scope)
                            .to_journal.merge("ts" => at)
  end

  def parked(digest, at: "2026-07-28T06:00:00.000000Z", **scope)
    decision(digest:, at:, policy: "deferred", answered_by: "deferred", **scope)
  end

  def write_journal(records, name: "20260728T060000-100.ndjson", under: root)
    lines = records.map { |record| record.is_a?(String) ? record : JSON.generate(record) }
    dir = paths.filing_dir(root: under).tap { FileUtils.mkdir_p(_1) }
    File.write(File.join(dir, name), "#{lines.join("\n")}\n")
  end

  def journal_records(under: root)
    dir = paths.filing_dir(root: under)
    Dir.children(dir).sort.flat_map { Lain::Journal.records(File.foreach(File.join(dir, _1))).to_a }
  end

  def signoffs = journal_records.select { _1["type"] == "gate_decision" && _1["policy"] == "signoff" }

  def rows(records) = described_class.const_get(:Review).new(records, now:).rows

  describe ".human?" do
    it "counts the desk and the phone, with or without its device, and nothing that merely starts alike" do
      surfaces = ["human", "remote", "remote:pixel", "remotely", "timeout", "unanswered", nil]

      expect(surfaces.map { described_class.human?(_1) }).to eq([true, true, true, false, false, false, false])
    end
  end

  # Scenario: the desk reads the project it was given
  describe "a desk built for another project than the one the process stands in" do
    subject(:desk) { described_class.new(paths:, root: other, clock:) }

    let(:other) { File.join(@state_home, "other").tap { |dir| FileUtils.mkdir_p(dir) } }

    before do
      allow(Lain::Project::Resolver).to receive(:default_project)
        .and_return(instance_double(Lain::Project, root:))
      Lain::Journal.open(paths:, root:) do |journal|
        scribe = Lain::Epic::Scribe.new(epic_slug: "alpha", journal:)
        scribe.stage_completed("research").stage_started("epic_plan")
      end
      write_journal([parked(digest_a)], under: other)
    end

    it "advances the stage it reads from its own project, not the default one" do
      drained = desk.approve(digest_a)

      expect(drained.advances).to eq(["research completed, epic_plan started"])
      expect(journal_records(under: other).select { _1["type"] == "stage_transition" }.map { _1["stage"] })
        .to eq(%w[research epic_plan])
    end
  end

  describe "#listing" do
    before do
      write_journal([parked(digest_a), parked(digest_b, at: "2026-07-28T07:00:00.000000Z", stage: "epic_plan")])
    end

    it "returns each parked row with its wait, and what it read" do
      listing = desk.listing

      expect(listing.rows.map { [_1.item.artifact_digest, _1.waited, _1.held] })
        .to eq([[digest_a, 3 * 60 * 60.0, false], [digest_b, 2 * 60 * 60.0, false]])
      expect(listing).to have_attributes(files: 1, lines: 2, records: 2, unreadable: 0, misfiled: [],
                                         dirs: [paths.filing_dir(root:)])
    end

    it "narrows to one epic when a slug is given" do
      write_journal([parked(digest_c, slug: "beta")], name: "20260728T061000-101.ndjson")

      expect(desk.listing(slug: "beta").rows.map { _1.item.artifact_digest }).to eq([digest_c])
    end

    it "counts a torn line rather than refusing" do
      write_journal([parked(digest_a), "}{ torn"])

      expect(desk.listing).to have_attributes(unreadable: 1, rows: [have_attributes(reason: nil)])
    end
  end

  describe "the rows the review builds" do
    it "carries the later deferral's reason when an artifact was deferred twice" do
      records = ["first try", second = "second try"].each_with_index.map do |reason, at|
        decision(digest: digest_c, at: "2026-07-28T06:2#{at}:00.000000Z", policy: "deferred",
                 answered_by: "deferred", reason:)
      end

      expect(rows(records).map(&:reason)).to eq([second])
    end

    it "keeps the deferral's reason and park time when a human later holds the parked digest" do
      records = [decision(digest: digest_c, at: "2026-07-28T06:20:00.000000Z", policy: "deferred",
                          answered_by: "deferred", reason: "unsure at park"),
                 decision(digest: digest_c, at: "2026-07-28T07:20:00.000000Z", policy: "signoff",
                          verdict: Lain::Approval::Verdict::Hold.new, answered_by: "human", reason: "human hold note")]

      expect(rows(records).map { [_1.reason, _1.parked_at] })
        .to eq([["unsure at park", Time.iso8601("2026-07-28T06:20:00Z")]])
    end

    it "walks the records once to build every row" do
      commit = "8b6b677"
      wait = Lain::Telemetry::Park.gate(ref: digest_c, summary: "q?", deferred: true, epic_slug: "alpha",
                                        stage: "implementation", issue_id: "a", sha: commit)
      counts = Struct.new(:passed, :failed, :errors).new([1], [], [])
      ran = Lain::Telemetry::TestsRan.from(counts, issue_id: "a", sha: commit)
      records = [parked(digest_c, at: "2026-07-28T06:20:00.000000Z", stage: "implementation", issue_id: "a"),
                 wait.to_journal.merge("ts" => "2026-07-28T06:20:00.000000Z"),
                 ran.to_journal.merge("ts" => "2026-07-28T06:19:00.000000Z")]
      walks = 0
      walked = Enumerator.new do |yielder|
        walks += 1
        records.each { |record| yielder << record }
      end

      expect(rows(walked).map { [_1.question, _1.tests] }).to eq([["q?", "1 passed"]])
      expect(walks).to eq(1)
    end
  end

  describe "#approve" do
    before { write_journal([parked(digest_a)]) }

    it "returns the decisions it journaled, answered by the human under the signoff policy" do
      drained = desk.approve(digest_a)

      expect(drained.decisions.map { [_1.artifact_digest, _1.answered_by, _1.policy, _1.approved?] })
        .to eq([[digest_a, "human", "signoff", true]])
      expect(signoffs.map { _1["answered_by"] }).to eq(["human"])
    end

    it "refuses an unknown digest, naming it and listing the parked ones" do
      expect { desk.approve(digest_c) }
        .to raise_error(described_class::UnknownDigest, /#{Regexp.escape(digest_c)}.*#{Regexp.escape(digest_a)}/m)
    end

    it "journals nothing at all when the digest is unknown" do
      expect { desk.approve(digest_c) }.to raise_error(described_class::UnknownDigest)

      expect(signoffs).to be_empty
    end

    it "refuses a slug by saying approve wants a digest, still listing what is parked" do
      expect { desk.approve("alpha") }
        .to raise_error(described_class::UnknownDigest,
                        /approve names a parked artifact by digest.*"alpha".*#{Regexp.escape(digest_a)}/m)
    end

    it "leaves the digest-shaped refusal wording as it was" do
      expect { desk.approve(digest_c) }.to raise_error(described_class::UnknownDigest) { |error|
        expect(error.message).to start_with("no parked sign-off for #{digest_c.inspect}")
        expect(error.message).not_to include("names a parked artifact by digest")
      }
    end
  end

  describe "#deny" do
    before { write_journal([parked(digest_a)]) }

    it "returns a decision that did not approve, and advances nothing" do
      drained = desk.deny(digest_a, reason: "wrong crate")

      expect(drained.decisions.map { [_1.approved?, _1.reason] }).to eq([[false, "wrong crate"]])
      expect(drained.advances).to be_empty
    end

    it "refuses a slug by saying deny wants a digest" do
      expect { desk.deny("alpha") }
        .to raise_error(described_class::UnknownDigest, /deny names a parked artifact by digest.*"alpha"/m)
    end
  end

  describe "parked gates for two issues" do
    before do
      write_journal([parked(digest_a, stage: "implementation", issue_id: "greet"),
                     parked(digest_b, at: "2026-07-28T06:10:00.000000Z", stage: "implementation", issue_id: "shout")])
    end

    it "names the issue beside each digest when the one typed is parked nowhere" do
      expect { desk.approve(digest_c) }.to raise_error(described_class::UnknownDigest, %r{alpha/implementation/greet})
    end
  end

  describe "approving a parked issue plan whose epic has no document" do
    subject(:desk) do
      described_class.new(paths:, root:, config:, clock:,
                          standing: Lain::Epic::Standing.new(paths:, root:, config:))
    end

    before do
      home.research.write("the research, such as it is\n")
      approved = %w[research epic_plan].map do |stage|
        decision(digest: Lain::Epic::Digests.new(config:, paths:, root:).digest("alpha", stage, nil) ||
                         "blake3:#{stage}-gone",
                 at: "2026-07-28T05:00:00.000000Z", policy: "signoff", verdict: Lain::Approval::Verdict::Approve.new,
                 answered_by: "human", stage:)
      end
      write_journal([*approved, parked(digest_a, stage: "issue_plan", issue_id: "a")])
    end

    # An issue's status is folded from the epic's own document, so a plan
    # approved where that document is missing is refused before the sign-off
    # lands, naming the document and where it was looked for -- the real cause,
    # rather than advice to go and stand somewhere else.
    it "refuses, naming the document and where it looked, journaling nothing" do
      expect { desk.approve(digest_a) }.to raise_error(described_class::MissingEpicDocument) { |error|
        expect(error.message).to include('"alpha"', "issue_plan", 'issue "a"', home.epic.path)
        expect(error.message).not_to include("inside the project")
      }
      expect(signoffs.count { _1["artifact_digest"] == digest_a }).to eq(0)
    end
  end

  describe "#held_gates" do
    before do
      write_journal([decision(digest: digest_a, at: "2026-07-28T06:00:00.000000Z", policy: "interactive",
                              verdict: Lain::Approval::Verdict::Hold.new(note: "after lunch"), answered_by: "human")])
    end

    it "names the same held digests the phone's agenda lists" do
      agenda = Lain::Remote::Agenda::Gates.new(paths:, root:)

      expect(desk.held_gates.map(&:artifact_digest)).to eq(agenda.each.map(&:digest))
      expect(desk.held_gates.map(&:artifact_digest)).to eq([digest_a])
    end
  end

  describe "a deferral stamped in the future" do
    before { write_journal([parked(digest_a, at: "2026-07-28T12:00:00.000000Z")]) }

    it "refuses as a damaged record, naming the skew and what to check, and journals nothing" do
      expect { desk.approve(digest_a) }.to raise_error(described_class::UnreadableRecord, /future.*clock/mi)
      expect(signoffs).to be_empty
    end

    it "refuses the listing rather than returning a negative wait" do
      expect { desk.listing }.to raise_error(described_class::UnreadableRecord)
    end
  end

  describe "a malformed gate_decision record" do
    before { write_journal([parked(digest_a), parked(digest_b).tap { _1.delete("policy") }]) }

    it "aborts the listing and the approval rather than reading a shorter queue, journaling nothing" do
      expect { desk.listing }.to raise_error(described_class::UnreadableRecord, /policy/)
      expect { desk.approve(digest_a) }.to raise_error(described_class::UnreadableRecord, /policy/)
      expect(signoffs).to be_empty
    end
  end

  describe "a gate_decision whose verdict field is not a verdict word" do
    before do
      write_journal([parked(digest_a),
                     decision(digest: digest_a, at: "2026-07-28T06:30:00.000000Z", policy: "signoff",
                              answered_by: "human").merge("verdict" => "maybe")])
    end

    it "refuses the listing and the approval as a Lain::Error, in one line naming the record" do
      [-> { desk.listing }, -> { desk.approve(digest_a) }].each do |command|
        expect(&command).to raise_error(Lain::Error) { |error|
          expect(error.message).to include("gate_decision", digest_a, "alpha/research", "verdict")
          expect(error.message).not_to include("\n")
        }
      end
    end
  end

  describe "a deferral whose timestamp cannot be read" do
    before { write_journal([parked(digest_a, at: "not-a-timestamp")]) }

    it "refuses rather than journaling a latency nobody measured" do
      expect { desk.approve(digest_a) }.to raise_error(described_class::UnreadableRecord, /no readable `ts`/)
      expect(signoffs).to be_empty
    end
  end

  it "spells the evidence journal type the way the producing record does" do
    record = Lain::Epic::Gate::Adjudicator::GateEvidence.missing(
      "no findings", { artifact_digest: digest_a, epic_slug: "alpha", stage: "research", question: "q" }, latency: 1.0
    )

    expect(described_class::EVIDENCE_TYPE).to eq(record.journal_type)
  end

  it "keeps the journal words other writers read" do
    expect([described_class::HUMAN, described_class::PARKED_TYPE, described_class::TESTS_TYPE])
      .to eq(%w[human park tests_ran])
  end
end
