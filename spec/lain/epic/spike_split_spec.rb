# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# A spike issue's anchored work, split before its gate: the whole tip is kept on
# `refs/heads/spike/<slug>/<issue-id>`, and what is gated and landed is 1 commit
# over the epic's branch holding only the issue's allowed paths. Drives real git
# in a throwaway repository.
RSpec.describe Lain::Epic::SpikeSplit, :seam do
  around do |example|
    Dir.mktmpdir("lain-spike-split") do |tmp|
      @tmp = File.realpath(tmp)
      FileUtils.cp_r("#{SeedRepo.at("TOPLEVEL" => "top\n")}/.", top)
      FileUtils.mkdir_p([root, sessions_dir])
      git("branch", "-M", "main")
      write("README" => "seed\n", "docs/old.md" => "old\n", "docs/résumé.md" => "old résumé\n", "docs/a" => "a\n")
      git("add", "-A")
      git("commit", "-q", "-m", "the project")
      git("switch", "-q", "-c", "epic/demo")
      example.run
    end
  end

  let(:sub) { "" }
  let(:spiked) { allowing("docs/m0-findings.md") }

  def top = File.join(@tmp, "repo")
  def root = sub.empty? ? top : File.join(top, sub)
  def paths = @paths ||= Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@tmp, "state"), "HOME" => @tmp })
  def sessions_dir = paths.filing_dir(root:)
  def config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: {}))
  def home = Lain::Epic::Home.resolve(config:, paths:, root:, slug: "demo")

  # git prints a path as raw bytes, and these paths are UTF-8.
  def git(*, env: {}) = SeedRepo.git(root, *, env:).stdout.strip.dup.force_encoding(Encoding::UTF_8)

  def shell(*args)
    Lain::Shell::Out.new("git", "-C", root, *args, environment: Lain::Isolation::Worktree::GIT_CONTEXT_SCRUB)
                    .run_command
  end

  def write(files)
    files.each do |path, body|
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), body)
    end
  end

  def epic_tip = git("rev-parse", "refs/heads/epic/demo")

  def lane = "issue.demo.m0.1"

  def anchor = Lain::Isolation::Worktree::Handback::Naming.new(lane).ref

  def kept = "refs/heads/spike/demo/m0"

  def allowing(*paths) = "## Kind\n\nspike\n\n## Allowed paths\n\n#{paths.map { "- #{_1}" }.join("\n")}\n"

  def view(authored = spiked)
    issue = Lain::Epic::Issue.new(id: "m0", title: "the m0 spike", status: "in_flight")
    Lain::Epic::IssueView.new(issue:, graph: Lain::Epic::Graph.new(issues: [issue]), authored:)
  end

  def work
    { "docs/m0-findings.md" => "what m0 found\n", "spike/main.rs" => "fn main() {}\n",
      ".spike-logs/run.log" => "ran\n", "README" => "rewritten by the spike\n" }
  end

  # The spike's work, committed on a detached tip and anchored as a retirement anchors it.
  def spike(files = work, removed: [], from: epic_tip, env: {}, before: nil)
    git("switch", "-q", "--detach", from)
    before&.call
    write(files)
    git("add", "-A", ".")
    git("rm", "-q", "-r", *removed) unless removed.empty?
    git("commit", "-q", "-m", "spike work", env:)
    sha = git("rev-parse", "HEAD")
    git("update-ref", anchor, sha)
    git("switch", "-q", "epic/demo")
    Lain::Isolation::WorkerHandoff::Report.new(kind: :declined, ref: anchor, sha:)
  end

  def split = described_class.new(repo_root: root, slug: "demo", base: epic_branch)

  def epic_branch
    Lain::Isolation::WorkingBranch.new("epic/demo", repo_root: root, git: Lain::Isolation::WalkedCheckout.of(root))
  end

  def split_of(report, authored = spiked, lane: self.lane) = split.call(view(authored), report, lane:)

  def blob(rev, path) = git("rev-parse", "#{rev}:./#{path}")

  def changed(from, to)
    git("-c", "core.quotepath=false", "diff", "--relative", "--no-renames", "--name-status",
        "#{from}..#{to}").lines(chomp: true)
  end

  shared_examples "a split of the allowed paths" do
    it "keeps the old tip on spike/<slug>/<issue-id>, and answers 1 commit over the epic of the allowed path" do
      before = epic_tip
      report = spike

      landed = split_of(report)

      expect(git("rev-parse", kept)).to eq(report.sha)
      expect(git("rev-parse", "#{landed.sha}^")).to eq(before)
      expect(git("rev-list", "--count", "#{before}..#{landed.sha}")).to eq("1")
      expect(changed(before, landed.sha)).to eq(["A\tdocs/m0-findings.md"])
      expect(git("diff", "--relative", "--stat", "#{before}..#{landed.sha}"))
        .to match(%r{\Adocs/m0-findings\.md \| 1 \+\n 1 file changed})
      expect(blob(landed.sha, "docs/m0-findings.md")).to eq(blob(report.sha, "docs/m0-findings.md"))
      expect(blob(landed.sha, "README")).to eq(blob(before, "README"))
    end

    it "carries a modified file whose name is not ASCII, with the tip's contents" do
      before = epic_tip
      report = spike({ "docs/résumé.md" => "new findings\n", "spike/x" => "x\n" })

      landed = split_of(report, allowing("docs/"))

      expect(changed(before, landed.sha)).to eq(["M\tdocs/résumé.md"])
      expect(blob(landed.sha, "docs/résumé.md")).to eq(blob(report.sha, "docs/résumé.md"))
    end

    it "carries an added file whose name is not ASCII, allowed by its exact name" do
      before = epic_tip
      report = spike({ "docs/naïve.md" => "u\n", "spike/x" => "x\n" })

      landed = split_of(report, allowing("docs/naïve.md"))

      expect(changed(before, landed.sha)).to eq(["A\tdocs/naïve.md"])
      expect(blob(landed.sha, "docs/naïve.md")).to eq(blob(report.sha, "docs/naïve.md"))
    end
  end

  # Scenario: A spike is gated and lands with only its deliverable
  describe "a spike issue with allowed paths" do
    it_behaves_like "a split of the allowed paths"

    context "when the project is a subdirectory of its repository" do
      let(:sub) { "project" }

      it_behaves_like "a split of the allowed paths"
    end

    it "anchors the split commit beside the attempt's own anchor, and carries the rest of the report" do
      report = spike

      landed = split_of(report)

      expect(landed.ref).to eq(described_class.anchor(lane))
      expect(git("rev-parse", landed.ref)).to eq(landed.sha)
      expect(landed.kind).to eq(report.kind)
      expect(git("rev-parse", anchor)).to eq(report.sha)
    end

    it "carries the tip's own author and committer, with their dates, not whoever splits it" do
      env = { "GIT_AUTHOR_NAME" => "Spike Author", "GIT_AUTHOR_EMAIL" => "spike@example.com",
              "GIT_AUTHOR_DATE" => "1500000000 +0200", "GIT_COMMITTER_NAME" => "Spike Committer",
              "GIT_COMMITTER_EMAIL" => "committer@example.com", "GIT_COMMITTER_DATE" => "1500000100 -0500" }
      report = spike(env:)

      landed = split_of(report)

      format = "--format=%an|%ae|%ad|%cn|%ce|%cd"
      expect(git("show", "-s", "--date=raw", format, landed.sha))
        .to eq("Spike Author|spike@example.com|1500000000 +0200|Spike Committer|committer@example.com|" \
               "1500000100 -0500")
    end

    it "carries the deletion of an allowed path, under a directory allowed whole" do
      report = spike({ "docs/m0-findings.md" => "found\n", "spike/x" => "x\n" }, removed: ["docs/old.md"])

      landed = split_of(report, allowing("docs/"))

      expect(changed(epic_tip, landed.sha)).to contain_exactly("A\tdocs/m0-findings.md", "D\tdocs/old.md")
    end

    it "carries a submodule the spike added under an allowed path, and drops one outside it" do
      nested = lambda do |path|
        dir = File.join(root, path)
        FileUtils.mkdir_p(dir)
        SeedRepo.git(dir, "init", "-q")
        File.write(File.join(dir, "f"), "f\n")
        SeedRepo.git(dir, "add", "f")
        SeedRepo.git(dir, "-c", "user.name=n", "-c", "user.email=n@example.com", "commit", "-q", "-m", "nested")
      end
      report = spike({ "docs/f.md" => "f\n" }, before: -> { %w[docs/mod spike/mod].each(&nested) })

      landed = split_of(report, allowing("docs/"))

      expect(changed(epic_tip, landed.sha)).to contain_exactly("A\tdocs/f.md", "A\tdocs/mod")
      expect(git("ls-tree", landed.sha, "docs/mod")).to start_with("160000 commit #{blob(report.sha, "docs/mod")}")
    end

    it "carries a path with a space in it" do
      report = spike({ "docs/a b.md" => "u\n", "spike/x" => "x\n" })

      expect(changed(epic_tip, split_of(report, allowing("docs/")).sha)).to eq(["A\tdocs/a b.md"])
    end

    it "is built over the merge-base, so a sibling that landed since is neither carried nor reverted" do
      base = epic_tip
      report = spike
      git("switch", "-q", "epic/demo")
      write("docs/sibling.md" => "a sibling's finding\n")
      git("add", "-A", ".")
      git("commit", "-q", "-m", "a sibling landed")

      landed = split_of(report, allowing("docs/"))

      expect(git("rev-parse", "#{landed.sha}^")).to eq(base)
      expect(changed(base, landed.sha)).to eq(["A\tdocs/m0-findings.md"])
      expect(git("merge-tree", "--write-tree", epic_tip, landed.sha).lines.size).to eq(1)
    end

    it "answers the same commit and ref on a second split of the same tip, after the epic moved on" do
      report = spike
      first = split_of(report)
      write("docs/sibling.md" => "a sibling's finding\n")
      git("add", "-A", ".")
      git("commit", "-q", "-m", "a sibling landed")

      second = split_of(report)

      expect([second.sha, second.ref]).to eq([first.sha, first.ref])
      expect(git("for-each-ref", "--format=%(refname)", "refs/heads/spike/")).to eq(kept)
    end

    it "moves the spike branch forward onto a relaunched tip that descends from the one it keeps" do
      first = spike
      split_of(first)
      second = spike({ "docs/m0-findings.md" => "found more\n" }, from: first.sha)

      landed = split_of(second, lane: "issue.demo.m0.2")

      expect(git("rev-parse", kept)).to eq(second.sha)
      expect(blob(landed.sha, "docs/m0-findings.md")).to eq(blob(second.sha, "docs/m0-findings.md"))
    end

    it "refuses a spike branch that keeps a commit the tip does not descend from, naming it, and moves nothing" do
      git("switch", "-q", "--detach", epic_tip)
      git("commit", "-q", "--allow-empty", "-m", "elsewhere")
      elsewhere = git("rev-parse", "HEAD")
      git("switch", "-q", "epic/demo")
      git("update-ref", kept, elsewhere)
      report = spike

      expect { split_of(report) }.to raise_error(described_class::Refused, %r{#{kept} already keeps #{elsewhere}})
      expect(git("rev-parse", kept)).to eq(elsewhere)
      expect(git("for-each-ref", "--format=%(refname)", "refs/lain/worker/")).to eq(anchor)
    end

    it "refuses a spike that changed none of its allowed paths" do
      report = spike({ "spike/main.rs" => "fn main() {}\n" })

      expect { split_of(report) }.to raise_error(described_class::Refused, /none of its allowed paths/)
    end

    it "refuses a split that would carry a path outside the allowed ones, as a file turned directory does" do
      report = spike({ "docs/a/x" => "x\n" }, before: -> { git("rm", "-q", "docs/a") })

      expect { split_of(report, allowing("docs/a/x")) }.to raise_error(described_class::Refused)
      expect(git("for-each-ref", "--format=%(refname)", "refs/lain/worker/")).to eq(anchor)
    end
  end

  it "lists only the issue's own split anchors, never those of an issue whose id starts with its own" do
    own = described_class.anchor("issue.demo.m0.2")
    [own, *%w[issue.demo.m0.1.1 issue.demo.m0.10.1].map { described_class.anchor(_1) }]
      .each { git("update-ref", _1, epic_tip) }

    listed = described_class.anchored(Lain::Isolation::WalkedCheckout.of(root), slug: "demo", issue_id: "m0")

    expect(listed).to eq([[epic_tip, own]])
  end

  it "refuses a spike issue with no Allowed paths section, naming the section, and writes no ref" do
    report = spike

    expect { split_of(report, "## Kind\n\nspike\n") }.to raise_error(described_class::Refused, /m0.*## Allowed paths/)
    expect(shell("rev-parse", "--verify", "--quiet", kept).exitstatus).to eq(1)
  end

  # Scenario: An issue without a Kind section is submitted as today
  it "answers the report it was given for an issue without a Kind section, and writes no ref" do
    report = spike

    expect(split_of(report, "## Allowed paths\n\n- docs/m0-findings.md\n")).to equal(report)
    expect(git("for-each-ref", "--format=%(refname)", "refs/heads/spike/", "refs/lain/worker/")).to eq(anchor)
  end

  describe "landing the split through lain epic land" do
    def session(*records)
      File.open(File.join(sessions_dir, "fixture.ndjson"), "a") do |io|
        journal = Lain::Journal.new(io:, clock: -> { "2026-01-01T00:00:00Z" })
        records.each { |record| journal.record(record) }
      end
    end

    def approval(stage, digest)
      Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: "demo", stage:,
                                   verdict: Lain::Approval::Verdict::Approve.new, answered_by: "human",
                                   policy: "hands_off", latency: 0.0, issue_id: "m0")
    end

    def split_in_home
      home.write_epic(Lain::Epic::Graph.new(issues: [Lain::Epic::Issue.new(id: "m0", title: "the m0 spike",
                                                                           status: "in_flight")]))
      home.issue("m0").write(spiked)
      plan = Lain::Epic::Submission.issue_plan(view: Lain::Epic::IssueView.read(home, "m0"), slug: "demo",
                                               issue_id: "m0")
      session(approval("issue_plan", plan.digest))
      report = spike
      [report, split.call(Lain::Epic::IssueView.read(home, "m0"), report, lane:)]
    end

    def land = Lain::CLI::EpicLand.new(root:, paths:, config:).land("m0", "demo")

    it "lands only the split commit, so nothing outside the allowed paths reaches the epic" do
      _report, landed = split_in_home
      session(approval("implementation", Lain::Epic::Submission.implementation_address(slug: "demo", issue_id: "m0",
                                                                                       sha: landed.sha)))

      expect(land).to include("landed m0 at #{landed.sha} onto epic/demo")
      expect(git("-c", "core.quotepath=false", "ls-tree", "-r", "--name-only", "--full-name", "refs/heads/epic/demo")
               .lines(chomp: true))
        .to contain_exactly("TOPLEVEL", "README", "docs/old.md", "docs/a", "docs/m0-findings.md", "docs/résumé.md")
    end

    it "advises approving the split, never the spike's whole tip, while no gate has approved it" do
      report, landed = split_in_home

      refusal = begin
        land
      rescue Lain::Error => e
        e.message
      end

      expect(refusal).to include(landed.sha)
      expect(refusal).not_to include(report.sha)
    end
  end
end
