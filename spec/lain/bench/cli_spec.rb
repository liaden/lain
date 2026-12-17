# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

# Passes or fails each attempt at a task as scripted; every call is a fresh run.
class BenchAttemptArm < Lain::Arm
  Grade = Struct.new(:score, :pass) do
    def pass? = pass
  end

  Ledger = Struct.new(:cost_each) do
    def usage(_timeline) = Lain::Usage.new(input_tokens: 10, output_tokens: 1)
    def cost(_timeline) = cost_each
  end

  def initialize(name:, script:)
    super(name:)
    @script = script.transform_values(&:dup)
  end

  def run(task, **)
    passed = @script.fetch(task).shift
    Lain::Arm::Run.new(arm: name, timeline: nil, grade: Grade.new(passed ? 1.0 : 0.0, passed), elapsed: 0.1,
                       ledger: Ledger.new(BigDecimal("0.10")))
  end
end

# Answers every `git` the worktree backend shells out with success, recording
# the argv. This spec's claim is WHICH backend reaches the arms, not what git
# does with a checkout -- spec/lain/cli/isolation_backend_spec.rb runs the real
# thing -- so faking the subprocess keeps an arm run off the filesystem.
class BenchArmShells
  Fake = Struct.new(:argv, :exitstatus, :stderr, :stdout) do
    def run_command = self
  end

  def initialize
    @calls = []
  end

  attr_reader :calls

  def call(*argv, **)
    @calls << argv
    Fake.new(argv, 0, "", stdout_for(argv))
  end

  private

  # The worktree backend names the branch HEAD is on when it resolves, then
  # reads that branch's tip as a full SHA per lease; every other git call is
  # answered empty.
  def stdout_for(argv)
    return "refs/heads/main\n" if argv.include?("symbolic-ref")
    return "#{"0" * 40}\n" if argv.include?("rev-parse")

    ""
  end
end

# Records the isolation backend the {Lain::Arm::Driver} hands each `#run` and
# then IS the control arm: the lease lifecycle under observation is
# {Lain::Arm::SingleThread}'s own acquire/release, not a mock of it.
#
# `isolation:` is REQUIRED here, unlike on every real arm. Re-declaring the
# base's `NoIsolation` default would let this arm supply the very value the
# spec then credits the DRIVER with, so a driver that stopped passing
# `isolation:` at all would still read as one defaulting to NoIsolation.
# Required, that driver is a loud ArgumentError instead.
class IsolationRecordingArm < Lain::Arm::SingleThread
  def initialize(name:, instrument: Lain::Arm::Instrument.new(clock: -> { 0.0 }))
    super
    @isolations = []
  end

  attr_reader :isolations

  def run(task, isolation:, **rest)
    @isolations << isolation
    super
  end
end

# Stands in for the operator's Ctrl-C arriving mid-run. The single-thread arm
# runs first in {Lain::Bench::LiveArms.build}'s roster and asks the provider
# exactly once per task (the canned response ends the turn with no tool
# call), so raising on the (n+1)th call leaves exactly n runs graded -- the
# same n this provider was told to let through.
class InterruptingProvider < Lain::Provider::Mock
  def initialize(allow:, **rest)
    super(**rest)
    @allow = allow
  end

  def complete(request, **rest)
    raise Interrupt if call_count >= @allow

    super
  end
end

# Two altitude tasks at ONE size, which is the smallest suite that folds a
# distribution (Altitude's own n >= 2 rule). A constant rather than a heredoc
# inside the helper: the body is what pushed that method over MethodLength, and
# the suite is a fixture rather than a step of the helper's work.
#
# The subjects are named ABSOLUTELY, at the committed projects: a suite's
# subject paths resolve against its own directory, and this one is written into
# a temp dir that holds no projects of its own.
ALTITUDE_CLI_SUBJECTS = File.expand_path("../../fixtures/altitude/subjects", __dir__)

ALTITUDE_CLI_SUITE = <<~YAML.freeze
  tasks:
    - id: order-total
      size: small
      subject: #{ALTITUDE_CLI_SUBJECTS}/order-total
      level: unit
      prompt: "add a refund to Order"
    - id: invoice-lines
      size: small
      subject: #{ALTITUDE_CLI_SUBJECTS}/invoice-lines
      level: unit
      prompt: "net the invoice"
YAML

# Bench::CLI is ALL of `bin/qa-lain bench`'s assembly: bin/qa-lain only parses flags,
# calls these methods, and `say`s the returned Strings. Every refused input is
# a {Lain::Error} -- {CLI::Refusal} for the user's own mistakes, with the path
# context only this layer still holds, plus Session::Corrupt and the key gate
# -- so the exe rescues Lain::Error ALONE and a programmer bug's ArgumentError
# keeps its backtrace. Nothing here rescues for the user, nothing here prints.
RSpec.describe Lain::Bench::CLI do
  # Runs the block for its SIDE EFFECTS, swallowing the refusal under test: the
  # claim is about what reached the filesystem, not about the message.
  def suppress(error)
    yield
  rescue error
    nil
  end

  fixture_dir = File.expand_path("../../fixtures/sessions/variance", __dir__)

  subject(:cli) { described_class.new }

  it "offers every chat confine arm but classes" do
    expect(described_class::CONFINES).to eq((Lain::CLI::Arms::CONFINE - [:classes]).map(&:to_s))
    expect(described_class::CONFINES).to include(described_class::DEFAULT_CONFINE)
  end

  # The whole point of the taxonomy: bin/qa-lain rescues Lain::Error only, so a
  # refusal must BE one, and a bare ArgumentError must stay a loud bug.
  it "classes every bench refusal under Lain::Error" do
    expect(described_class::Refusal).to be < Lain::Error
    expect(described_class::MissingAPIKey).to be < Lain::Error
  end

  describe "#variance_report" do
    it "assembles the Variance report over every *.ndjson under a directory" do
      report = cli.variance_report([fixture_dir])
      expect(report).to start_with("Variance — 3 recordings")
      expect(report).to include("== Determinism", "== Divergence", "== Distribution ==")
    end

    it "returns a String and writes nothing to stdout or stderr" do
      expect { cli.variance_report([fixture_dir]) }.not_to output.to_stdout
      expect { cli.variance_report([fixture_dir]) }.not_to output.to_stderr
    end

    it "loads a directory's sessions in sorted filename order" do
      sorted = Dir.children(fixture_dir).sort.map { |name| File.join(fixture_dir, name) }
      expect(cli.variance_report([fixture_dir])).to eq(cli.variance_report(sorted))
    end

    it "converts Variance's n>=2 guard into a Refusal naming the sources" do
      expect { cli.variance_report([File.join(fixture_dir, "one.ndjson")]) }
        .to raise_error(described_class::Refusal, /one\.ndjson.*at least two/m)
    end

    # A typo'd or empty directory must not fall through to "needs at least two
    # recordings" -- the experimenter typed a directory, so name the directory.
    it "refuses a directory holding no *.ndjson sessions, naming the directory" do
      Dir.mktmpdir do |tmp|
        expect { cli.variance_report([tmp]) }
          .to raise_error(described_class::Refusal, /#{Regexp.escape(tmp)}/)
      end
    end

    # Dir.glob would read "run[1]" as a character class and match nothing; a
    # directory's name must never be parsed as a pattern.
    it "loads a directory whose name carries glob metacharacters" do
      Dir.mktmpdir do |tmp|
        dir = File.join(tmp, "run[1]")
        FileUtils.mkdir(dir)
        Dir.children(fixture_dir).each { |name| FileUtils.cp(File.join(fixture_dir, name), dir) }
        expect(cli.variance_report([dir])).to start_with("Variance — 3 recordings")
      end
    end

    # DryReplay's 1:1 guard fires while Variance CONSTRUCTS, long after the
    # paths are gone -- so this layer probes each recording as it loads and
    # names the one file to regenerate, not the whole directory.
    it "refuses an orphan-baseline recording as a Refusal naming the file" do
      Dir.mktmpdir do |tmp|
        FileUtils.cp(File.join(fixture_dir, "one.ndjson"), tmp)
        bytes = File.read(File.join(fixture_dir, "two.ndjson"))
        orphan = bytes.each_line.find { |line| line.include?("request_sent") }
        File.write(File.join(tmp, "two.ndjson"), bytes + orphan)
        expect { cli.variance_report([tmp]) }
          .to raise_error(described_class::Refusal, /two\.ndjson.*baseline/m)
      end
    end

    # Corrupt's own message names a digest; only this layer still holds the
    # path, and an experimenter with a directory of n sessions needs to know
    # WHICH file to regenerate.
    it "lets Session::Corrupt raise on a tampered file, naming the file" do
      Dir.mktmpdir do |tmp|
        FileUtils.cp(File.join(fixture_dir, "one.ndjson"), tmp)
        forged = File.read(File.join(fixture_dir, "two.ndjson")).sub("aspirin", "forged!")
        File.write(File.join(tmp, "two.ndjson"), forged)
        expect { cli.variance_report([tmp]) }
          .to raise_error(Lain::Bench::Session::Corrupt, /two\.ndjson/)
      end
    end

    # The other half of that sentence. A null inside a message record's
    # causal_parents is MALFORMED rather than dangling, and it used to survive
    # MessageReplay's compacting pre-check and reach the experimenter as a bare
    # Store::MissingObject with no path attached at all. It is refused a layer
    # down now; what this pins is the door -- same damage, same file, same
    # named answer, whichever layer catches it.
    it "names the file when a message record's causal_parents holds a null" do
      Dir.mktmpdir do |tmp|
        FileUtils.cp(File.join(fixture_dir, "one.ndjson"), tmp)
        event = Lain::Ext::Event.new(kind: :message, body: { "text" => "which dose?" }, from: "agent", to: "human")
        malformed = Lain::Telemetry::Message.from_event(event).to_journal.merge("causal_parents" => [nil])
        File.write(File.join(tmp, "two.ndjson"),
                   File.read(File.join(fixture_dir, "two.ndjson")) + "#{JSON.generate(malformed)}\n")
        expect { cli.variance_report([tmp]) }
          .to raise_error(Lain::Bench::Session::Corrupt, /two\.ndjson/)
      end
    end

    # The MissingObject arm is defensive, so this drives it with a miss from the
    # Rust store, whose class the Ruby one subclasses.
    it "names the file when loading it misses in the Rust store" do
      miss = begin
        Lain::Ext::Store.new.fetch("blake3:deadbeef")
      rescue Lain::Ext::Store::MissingObject => e
        e
      end
      allow(Lain::Bench::Session).to receive(:load).and_raise(miss)
      Dir.mktmpdir do |tmp|
        FileUtils.cp(File.join(fixture_dir, "one.ndjson"), tmp)
        expect { cli.variance_report([tmp]) }
          .to raise_error(Lain::Bench::Session::Corrupt, /one\.ndjson: no object/)
      end
    end

    # Compare's two comparability guards speak in the RECORDINGS' vocabulary and
    # name no file, so an experimenter who pointed this at a directory of twelve
    # sessions reads "checkout/ask vs checkout/bypass" with no way back to the
    # two at fault. Only this layer still holds the paths -- the same sentence
    # the orphan-baseline refusal above is built on.
    describe "refusing recordings that are not comparable" do
      # `fixture_dir` is a local of the enclosing block, so these stay inline
      # rather than becoming `def` helpers, which would not close over it.
      let(:flip) { { "type" => "mode_switch", "from_scope" => "checkout", "to_scope" => "checkout" } }

      it "refuses recordings under different modes as a Refusal naming the sources" do
        Dir.mktmpdir do |tmp|
          { "one.ndjson" => %w[ask bypass], "two.ndjson" => %w[bypass ask] }.each do |name, (from, to)|
            line = JSON.generate(flip.merge("from_approval" => from, "to_approval" => to))
            File.write(File.join(tmp, name), File.read(File.join(fixture_dir, name)) + "#{line}\n")
          end
          expect { cli.variance_report([tmp]) }
            .to raise_error(described_class::Refusal,
                            %r{one\.ndjson.*two\.ndjson.*ask → checkout/bypass.*checkout/bypass → checkout/ask}m)
        end
      end

      it "refuses a journal of one harness held against one naming another, naming the sources" do
        Dir.mktmpdir do |tmp|
          FileUtils.cp(File.join(fixture_dir, "one.ndjson"), tmp)
          head, *rest = File.readlines(File.join(fixture_dir, "two.ndjson"))
          parsed = JSON.parse(head)
          stamped = parsed.merge("provenance" => parsed.fetch("provenance").merge("harness" => "sha-a+blake3:1"))
          File.write(File.join(tmp, "two.ndjson"), ["#{JSON.generate(stamped)}\n", *rest].join)
          expect { cli.variance_report([tmp]) }
            .to raise_error(described_class::Refusal,
                            /one\.ndjson.*two\.ndjson.*harness: fixture \(1\) vs sha-a\+blake3:1 \(2\)/m)
        end
      end

      def restamp(tmp, stamps)
        stamps.each do |name, ts|
          head, *rest = File.readlines(File.expand_path("../../fixtures/sessions/variance/#{name}", __dir__))
          header = JSON.parse(head)
          header = ts.nil? ? header.except("ts") : header.merge("ts" => ts)
          File.write(File.join(tmp, name), ["#{JSON.generate(header)}\n", *rest].join)
        end
      end

      it "refuses recordings started days apart as a Refusal naming the spread and the flag" do
        Dir.mktmpdir do |tmp|
          restamp(tmp, "one.ndjson" => "2026-10-01T09:00:00Z", "two.ndjson" => "2026-10-01T10:00:00Z",
                       "three.ndjson" => "2026-10-20T09:00:00Z")
          expect { cli.variance_report([tmp]) }
            .to raise_error(described_class::Refusal, /one\.ndjson.*19 days.*--window/m)
        end
      end

      it "renders the same recordings under a wider window, naming it in the header" do
        Dir.mktmpdir do |tmp|
          restamp(tmp, "one.ndjson" => "2026-10-01T09:00:00Z", "two.ndjson" => "2026-10-01T10:00:00Z",
                       "three.ndjson" => "2026-10-20T09:00:00Z")
          expect(cli.variance_report([tmp], window_hours: 720))
            .to start_with("Variance — 3 recordings, started within 456 hours (window 720 hours)")
        end
      end

      it "refuses a window of zero hours as a Refusal" do
        expect { cli.variance_report([fixture_dir], window_hours: 0) }
          .to raise_error(described_class::Refusal, /window must be a positive, finite number/)
      end

      it "refuses a recording with no start time, naming the file" do
        Dir.mktmpdir do |tmp|
          restamp(tmp, "one.ndjson" => "2026-10-01T09:00:00Z", "two.ndjson" => nil,
                       "three.ndjson" => "2026-10-01T09:30:00Z")
          expect { cli.variance_report([tmp]) }
            .to raise_error(described_class::Refusal, /two\.ndjson.*missing or unreadable start time/m)
        end
      end

      it "refuses recordings from different hosts as a Refusal naming the sources" do
        Dir.mktmpdir do |tmp|
          FileUtils.cp(File.join(fixture_dir, "one.ndjson"), tmp)
          head, *rest = File.readlines(File.join(fixture_dir, "two.ndjson"))
          moved = JSON.parse(head).merge("writer" => { "pid" => 1, "start" => "0", "host" => "elsewhere" })
          File.write(File.join(tmp, "two.ndjson"), ["#{JSON.generate(moved)}\n", *rest].join)
          expect { cli.variance_report([tmp]) }
            .to raise_error(described_class::Refusal, /host: variance-fixture \(1\) vs elsewhere \(2\)/)
        end
      end

      it "refuses recordings whose degraded sets differ as a Refusal naming the sources" do
        Dir.mktmpdir do |tmp|
          FileUtils.cp(File.join(fixture_dir, "one.ndjson"), tmp)
          degraded = { "type" => "capability_degraded", "capability" => "prompt_caching" }
          File.write(File.join(tmp, "two.ndjson"),
                     File.read(File.join(fixture_dir, "two.ndjson")) + "#{JSON.generate(degraded)}\n")
          expect { cli.variance_report([tmp]) }
            .to raise_error(described_class::Refusal, /one\.ndjson.*two\.ndjson/m)
        end
      end
    end

    it "refuses a missing session file with a Refusal, not a raw ENOENT" do
      expect do
        cli.variance_report([File.join(fixture_dir, "absent.ndjson"), File.join(fixture_dir, "one.ndjson")])
      end.to raise_error(described_class::Refusal, /no session file/)
    end
  end

  describe "#variance_report given a session id" do
    it "refuses saying it takes session file paths and that lain sessions lists them" do
      expect { cli.variance_report(%w[abc123]) }
        .to raise_error(described_class::Refusal, /takes session file paths.*lain sessions/m)
    end
  end

  describe "#sweep_report" do
    it "returns the five-arm retrieval report as a String, without printing" do
      report = nil
      # One build serves all three assertions -- a sweep is ~0.3s, and the
      # output matcher runs its block anyway, so silence and content are the
      # same observation. (Only the frontend may print; see
      # the Lain/TerminalOutput cop for the whole-tree guarantee.)
      expect { report = cli.sweep_report(k: 5) }.to output("").to_stdout.and output("").to_stderr
      expect(report).to include("manifest").and include("bm25").and include("vector")
        .and include("hybrid").and include("graph")
    end

    it "is deterministic across calls" do
      expect(cli.sweep_report(k: 5)).to eq(cli.sweep_report(k: 5))
    end

    # Refusal parity with record's --n: user input refuses in the experimenter's
    # vocabulary through the exe's `rescue Lain::Error`, never a bare
    # ArgumentError backtrace.
    it "refuses a non-positive k with a Refusal, not a deep ArgumentError" do
      expect { cli.sweep_report(k: 0) }.to raise_error(described_class::Refusal, /whole number|at least/)
    end

    it "refuses a fractional k rather than silently truncating recall@2.5 to recall@2" do
      expect { cli.sweep_report(k: 2.5) }.to raise_error(described_class::Refusal, /whole number/)
    end

    it "refuses an unknown split with a Refusal, not a deep ArgumentError" do
      expect { cli.sweep_report(split: "foo") }
        .to raise_error(described_class::Refusal, /split must be one of dev, test, got "foo"/)
    end

    it "passes the split through to the sweep" do
      expect(cli.sweep_report(k: 5, split: "test")).to include("test split")
    end
  end

  # An arm run leases its workers from the SAME `--isolation` resolver the chat
  # fleet uses, so a backend name means one thing across commands -- and the
  # resolved backend has to reach EVERY arm, or the comparison is between arms
  # that ran under different confinement.
  describe "#arm_report" do
    let(:spawn_seam) do
      lambda do |journal:, **|
        Lain::Agent.new(
          provider: Lain::Provider::Mock.new(
            responses: [text_response("done", model: "claude-sonnet-4",
                                              usage: Lain::Usage.new(input_tokens: 100, output_tokens: 20))]
          ),
          toolset: Lain::Toolset.new([]),
          context: Lain::Context.new(model: "claude-opus-4-8", max_tokens: 256),
          journal:
        )
      end
    end

    let(:grader) do
      Lain::Grader::Fixture.new("settled") do |f|
        f.check("committed an assistant turn") { |timeline| timeline.to_a.map(&:role).include?("assistant") }
      end
    end

    let(:arms) { [IsolationRecordingArm.new(name: "arm-a"), IsolationRecordingArm.new(name: "arm-b")] }
    let(:tasks) { ["procedural task", "another task"] }

    # What every arm was handed, across every task in the suite.
    def isolations = arms.flat_map(&:isolations)

    it "reports the files and lines each arm wrote" do
      texts = ["FILE a.rb\nx\ny\nEND", "FILE b.rb\nz\nEND"]
      writing = lambda do |journal:, **|
        Lain::Agent.new(
          provider: Lain::Provider::Mock.new(responses: [text_response(texts.shift, model: "claude-sonnet-4")]),
          toolset: Lain::Toolset.new([]),
          context: Lain::Context.new(model: "claude-opus-4-8", max_tokens: 256), journal:
        )
      end

      report = cli.arm_report([Lain::Arm::SingleThread.new(name: "writer")], tasks:, spawn_seam: writing, grader:)

      expect(report).to match(/files written\n.*\nwriter\s+2\s+1\.0/m)
    end

    describe "with attempts" do
      let(:arms) do
        [BenchAttemptArm.new(name: "a", script: { "t1" => [true, true, true], "t2" => [false, false, true] })]
      end
      let(:tasks) { %w[t1 t2] }

      it "reports pass^k and rounds to pass for each arm" do
        report = cli.arm_report(arms, tasks:, spawn_seam:, grader:, attempts: 3)

        expect(report).to match(/^a\s+2\s+3\s+0\.50\b/)
        expect(report).to include("a: 0 of 2 tasks needed 5 or more rounds")
      end

      it "names the subset it was told it ran" do
        report = cli.arm_report(arms, tasks:, spawn_seam:, grader:, attempts: 3, subset_of: "full-suite")

        expect(report).to include("subset of full-suite (2 tasks); gap to the full set not measured")
      end
    end

    describe "with a labels sidecar" do
      let(:arms) do
        [BenchAttemptArm.new(name: "a", script: { "t1" => [false], "t2" => [false] })]
      end
      let(:tasks) { %w[t1 t2] }

      def sidecar(*lines)
        path = File.join(Dir.mktmpdir, "labels.jsonl")
        File.write(path, lines.join("\n"))
        path
      end

      it "attributes a failed task to its sidecar label and leaves the one it cannot place unattributed" do
        labels = sidecar("{\"digest\":\"#{Lain::Canonical.digest("t1")}\",\"label\":\"prompt\"}")

        report = cli.arm_report(arms, tasks:, spawn_seam:, grader:, labels:)

        expect(report).to match(/^a\s+0\s+0\s+0\s+1\s+1\s*$/)
      end

      it "refuses a sidecar with an unknown label before running anything" do
        labels = sidecar('{"digest":"x","label":"maybe"}')

        expect { cli.arm_report(arms, tasks:, spawn_seam:, grader:, labels:) }.to raise_error(ArgumentError, /maybe/)
        expect(arms.first.instance_variable_get(:@script).values.flatten).to eq([false, false])
      end
    end

    it "returns the driver's report as a String, without printing" do
      report = nil
      expect { report = cli.arm_report(arms, tasks:, spawn_seam:, grader:) }
        .to output("").to_stdout.and output("").to_stderr
      expect(report).to include("arm-a").and include("arm-b").and include("grader score")
    end

    it "leaves every arm with Arm::NoIsolation when no isolation option is given" do
      cli.arm_report(arms, tasks:, spawn_seam:, grader:)

      expect(isolations).to all(be(Lain::Arm::NoIsolation))
    end

    # THE ONE JOURNAL, READ BY TWO CONSUMERS -- and the only example in the tree
    # that holds `#arm_report`'s half of the grade wiring. `journal:` is named
    # explicitly on this method rather than left riding `**backend_options`,
    # because a keyword the isolation resolver merely forwards could never also
    # reach Arm::Driver; delete that and every OTHER example here stays green,
    # since the journal is exercised for lease telemetry and read for a verdict
    # nowhere else.
    it "journals every arm's grade into the same journal the leases are recorded in" do
      journal = Lain::Channel.new
      cli.arm_report(arms, tasks:, spawn_seam:, grader:, isolation: "none", journal:)

      records = journal.drain.grep(Lain::Telemetry::Stamped).map(&:record).grep(Lain::Telemetry::GradeRecord)
      expect(records.size).to eq(arms.size * tasks.size)
      expect(records.map(&:grader).uniq).to eq([Lain::Grader::Fixture.name])
      expect(records.map(&:score)).to all(eq(1.0))
    end

    # An unset flag is NOT `--isolation none`. Unset keeps the arm-local
    # NoIsolation, whose lease carries NO WorkerEnv at all; `none` resolves a
    # real Isolation::Null that leases the shared process environment. Passing
    # the resolver's own nil-means-default through here would collapse the two,
    # and that distinction is what tells a report's reader whether a run was
    # isolated by a backend or never leased anything.
    it "distinguishes an unset flag from an explicit isolation of none" do
      cli.arm_report(arms, tasks:, spawn_seam:, grader:, isolation: "none")

      expect(isolations).to all(be_a(Lain::Isolation::Null))
      expect(isolations.map { |backend| backend.acquire("arm-a").worker_env }).to all(be_a(Lain::WorkerEnv))
      expect(Lain::Arm::NoIsolation.acquire("arm-a").worker_env).to be_nil
    end

    it "reaches every arm with ONE resolved backend, each arm leasing under its own name", :seam do
      Dir.mktmpdir("lain-bench-project") do |project|
        Dir.mktmpdir("lain-bench-runtime") do |runtime|
          FileUtils.mkdir_p(File.join(project, ".git"))
          journal = Lain::Channel.new
          cli.arm_report(arms, tasks:, spawn_seam:, grader:, isolation: "worktree", root: project, journal:,
                               paths: Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => runtime,
                                                                          "XDG_STATE_HOME" => runtime })),
                               shell_out_factory: BenchArmShells.new)

          leases = journal.drain.grep(Lain::Telemetry::IsolationLease).group_by(&:kind)
          acquired = leases.fetch(:acquired)
          expect(isolations.uniq.size).to eq(1)
          expect(acquired.size).to eq(arms.size * tasks.size)
          expect(acquired.map(&:worker_key).uniq).to contain_exactly("arm-a", "arm-b")
          expect(acquired.map(&:backend).uniq).to eq([Lain::Isolation::Clone.name])
          # Acquire alone is not the claim: a backend that leaked every lease
          # would satisfy it. The record is a LIFECYCLE, so every acquire the
          # arms took must have a release journaled against it.
          expect(leases.fetch(:released).size).to eq(acquired.size)
        end
      end
    end

    # Forwarding backend options to a resolver that is never called would drop
    # them in silence -- and a caller who passes `journal:` for lease telemetry
    # but no name would get neither the telemetry nor a word about it, while the
    # same key one flag later (`isolation: "none", bogus: 1`) is a loud unknown-
    # keyword ArgumentError. A wiring bug, so it crashes like one.
    it "refuses backend options given with no isolation name, rather than dropping them" do
      expect { cli.arm_report(arms, tasks:, spawn_seam:, grader:, journal: Lain::Channel.new) }
        .to raise_error(ArgumentError, /journal/)
    end

    # Parity with record's unknown --provider: the ONE named Lain error, raised
    # at resolution, so the exe's `rescue Lain::Error` presents it and no arm is
    # dispatched under a backend the operator did not ask for.
    it "raises the one named Lain error on an unknown isolation name" do
      expect { cli.arm_report(arms, tasks:, spawn_seam:, grader:, isolation: "docker") }
        .to raise_error(Lain::CLI::IsolationBackend::Unknown, /docker/)
    end
  end

  # The four-arm DECOMPOSITION comparison, assembled. It spends more than
  # `bench arms` does -- the epic arms drive a whole epic per task -- so every
  # example here drives scripted seams through a Provider::Mock and resolves no
  # live provider.
  describe "#altitude_report" do
    # The seams the epic and planned arms are driven by. Anonymous classes
    # rather than named ones: a constant defined in an example group is a
    # Lint/ConstantDefinitionInBlock offence, and these have no life outside it.
    let(:launch) { Struct.new(:actor).new(Object.new) }

    let(:fleet) do
      Class.new do
        def find(*) = :row
        def retire(_row) = "anchored"
      end.new
    end

    # A driver whose run CARRIED an issue: one that carried none refuses, which
    # is right, but it is not what this example is about.
    let(:driver) do
      Class.new do
        def run(**)
          Lain::CLI::EpicDriver::Run::Result.new(
            landed: [Lain::CLI::EpicDriver::Run::Landed.new(issue_id: "ledger", sha: "a" * 40)],
            reported: [], stopped: nil
          )
        end
      end.new
    end

    # The per-issue grades the driver's grading hook collects -- in production a
    # {Lain::Grader::LeaseHarness} bound to each issue's own leased checkout.
    # Without them threaded, both epic arms roll up nothing and every cell in
    # their rows reads "not measured".
    let(:epic_grades) do
      -> { { "ledger" => Lain::Grader::Grade.new(score: 1.0, pass: true, why: "all 2 examples passed") } }
    end

    let(:seams) do
      Lain::Bench::LiveArms::Seams.new(
        planner: ->(*, **) { "Subject: lib/order.rb\n" }, actors: ->(*, **) { launch },
        supervisor: fleet, progressive: driver, hands_off: driver, slug: "demo", records: -> { [] },
        grades: epic_grades
      )
    end

    let(:said) { [] }

    # A sink that records rather than prints: the warning is the operator's, and
    # nothing in lib may reach a real stream.
    let(:sink) do
      recorder = said
      Class.new { define_method(:puts) { |*args| recorder << args.join(" ") } }.new
    end

    let(:grader) { Lain::Grader::Fixture.new("settled") { |f| f.check("ran at all") { true } } }

    let(:provider) do
      Lain::Provider::Mock.new(
        responses: Array.new(6) do
          text_response("done", model: "claude-sonnet-4",
                                usage: Lain::Usage.new(input_tokens: 80, output_tokens: 20))
        end
      )
    end

    # The key is never needed: an injected provider short-circuits the backend's
    # own resolution, and anthropic's model default is a constant.
    def backend
      Lain::CLI::Backend.new({ provider: "anthropic", max_tokens: Lain::Bench::SpawnSeam::DEFAULT_MAX_TOKENS },
                             root: Dir.pwd)
    end

    def with_fixture
      Dir.mktmpdir("lain-altitude-cli") do |dir|
        path = File.join(dir, "tasks.yml")
        File.write(path, ALTITUDE_CLI_SUITE)
        yield path
      end
    end

    # TOOLLESS, for #arms_report's reason one describe up: every claim here is
    # about the roster and the report, and a writing toolset with nothing
    # containing it is refused at this method's door.
    def altitude_report(path, **)
      cli.altitude_report(fixture_path: path, backend:, seams:, grader:, sink:, provider:,
                          tools: Lain::Bench::Harness::NO_TOOLS, **)
    end

    # The "grader score" table, arm => its mean cell. Read as CELLS rather than
    # asserted with `include`, because "not measured" is a perfectly good
    # substring of a report and satisfies every `include("epic-hands-off")` an
    # unmeasured row would ever be checked with.
    def score_rows(report)
      block = report.split("\n\n").find { |part| part.start_with?("grader score\n") }
      block.lines.drop(3).to_h do |line|
        cells = line.chomp.split(/\s{2,}/)
        [cells.first, cells[2]]
      end
    end

    # THE WHOLE ROSTER IS WHAT THE COMMAND BUILDS, so every one of the four rows
    # has to carry a real number. Two of them reading "not measured" is the
    # comparison silently not happening.
    it "returns the report as a String, with a real score for every arm on the roster" do
      with_fixture do |path|
        report = nil

        expect { report = altitude_report(path) }.to output("").to_stdout.and output("").to_stderr
        expect(report).to be_a(String)
        expect(report).to include("== small ==")
        expect(score_rows(report).keys).to eq(%w[one-shot plan-only epic-progressive epic-hands-off])
        expect(score_rows(report).values).to all(match(/\A\d+\.\d+\z/))
      end
    end

    # The warning is said BEFORE the first arm, and is deliberately not part of
    # the report: a report is pasted into an issue, where a spend warning would
    # read as a property of the experiment rather than of the command.
    it "says what it is about to spend before the first arm, and keeps it out of the report" do
      with_fixture do |path|
        report = altitude_report(path)

        expect(said.first).to include("spends real API money")
        expect(report).not_to match(/spends real/i)
      end
    end

    # The real command path with the real arms stubbed out for one that rewrites
    # the tests it is graded by: isolation is the only thing that lets a journal
    # in at all, so the lease is a copy of the committed subject.
    it "journals fixture_tampered into the journal the command was given" do
      journal = []
      copies = Lain::Bench::Altitude::Subject.new(project: "#{ALTITUDE_CLI_SUBJECTS}/order-total")
      # Every task is graded in this one order-total copy, so the other task's subject cannot vouch for it.
      allow(copies).to receive(:acquire).and_wrap_original do |acquire, *args|
        acquire.call(*args).tap { |lease| trust_project(lease.worker_env.cwd) }
      end
      allow(Lain::CLI::IsolationBackend).to receive(:resolve).and_return(copies)
      allow(Lain::Bench::LiveArms).to receive(:altitude).and_return([AltitudeTamperingArm.new("cheat")])

      with_fixture { |path| altitude_report(path, isolation: "worktree", journal:) }

      expect(journal).to all(be_a(Lain::Telemetry::FixtureTampered))
      expect(journal.map(&:arm).uniq).to eq(["cheat"])
    end

    # The same pair `bench arms` refuses, refused by the same two guards rather
    # than by a second copy of them.
    it "refuses a set isolation with no journal to record its leases in" do
      with_fixture do |path|
        expect { altitude_report(path, isolation: "worktree") }
          .to raise_error(described_class::Refusal, /--isolation worktree/)
      end
    end

    it "refuses a journal given with no isolation name to resolve it for" do
      with_fixture do |path|
        expect { altitude_report(path, journal: Lain::Channel.new) }
          .to raise_error(ArgumentError, /journal/)
      end
    end
  end

  # One provider serves every arm, so its own records go to the one file this
  # comparison has: the journal its grades and leases land in.
  describe "#arms_report's provider" do
    let(:journal) { Lain::Channel.new }
    let(:backend) { Lain::CLI::Backend.new({ provider: "anthropic", max_tokens: 64 }, root: Dir.pwd) }
    let(:uncaching) do
      Lain::Provider::Mock.new(capabilities: [], responses: [text_response("FILE lib/widget.rb\nEND",
                                                                           usage: Lain::Usage.new(input_tokens: 8))])
    end

    def arms(**)
      cli.arms_report(fixture_path: File.join(__dir__, "..", "..", "fixtures", "arms", "tasks.yml"), backend:,
                      tools: Lain::Bench::Harness::NO_TOOLS, isolation: "none", **)
    end

    it "is built over the run's journal" do
      allow(backend).to receive(:provider).and_return(uncaching)

      arms(journal:)

      expect(backend).to have_received(:provider).with(journal:)
    end

    it "journals what the arms' context needs and the provider lacks, once" do
      allow(backend).to receive(:provider).and_return(uncaching)

      arms(journal:)

      expect(journal.drain.grep(Lain::Telemetry::CapabilityDegraded).map(&:capability)).to eq([:prompt_caching])
    end
  end

  # The production path: arms_report builds the tools and the guard the arms run with, and
  # --confine reader is what puts the sandbox under their bash.
  describe "#arms_report under --confine reader", :seam do
    let(:journal) { RecordingChannel.new }
    let(:backend) { Lain::CLI::Backend.new({ provider: "anthropic", max_tokens: 64 }, root: Dir.pwd) }
    let(:execs) { [] }
    let(:tools) do
      lambda { |recorder:, journal:, exec: nil, resolver: nil|
        execs << exec
        Lain::Bench::Harness::NO_TOOLS.call(recorder:, journal:, resolver:)
      }
    end
    let(:box) { ->(argv) { [argv.include?("--status") ? '{"abi":3,"reap":true}' : "", true] } }
    let(:probe) do
      ->(journal:, fence:) { Lain::Confine::Probe.new(fence:, journal:, runner: box, ptrace_scope: -> { "0" }) }
    end
    let(:reader) { Lain::CLI::Arms::OFF.with(confine: :reader) }
    let(:looping) do
      loop_turns = Array.new(30) do |i|
        unresolved = { "type" => "tool_use", "id" => "t#{i}", "name" => "nothing#{i}", "input" => {} }
        Lain::Response.new(content: [unresolved], stop_reason: :tool_use, usage: Lain::Usage.new(input_tokens: 1))
      end
      Lain::Provider::Mock.new(responses: [*loop_turns, text_response("FILE lib/widget.rb\nEND")])
    end

    # A small checkout of its own: the walk reads the whole project root once per sandboxed call.
    let(:root) { SeedRepo.derived("bench-cli-confine", into: Dir.mktmpdir("bench-cli-root")) { nil } }
    let(:project) do
      Lain::Project.new(root: File.realpath(root), cwd: File.realpath(root), kind: :project, detected_by: :flag)
    end

    after { FileUtils.remove_entry(root) }

    def report(arms, **rest)
      allow(backend).to receive(:provider).and_return(looping)
      cli.arms_report(fixture_path: File.join(__dir__, "..", "..", "fixtures", "arms", "tasks.yml"), backend:,
                      tools:, isolation: "none", journal:, arms:, probe:, project:, paths: Lain::Paths.new, **rest)
    end

    it "hands every arm's tools a sandboxed exec" do
      report(reader)

      expect(execs.compact).not_to be_empty
      expect(execs.compact).to all(be_a(Lain::Exec::Sandboxed))
    end

    it "records the arm as a field of the report header, beside the isolation" do
      text = report(reader)

      expect(text.lines.first).to start_with("Arm driver")
      expect(text).to match(/^  confine:\s+reader$/)
    end

    it "journals the arms the run was started with, once" do
      report(reader)

      expect(journal.events.grep(Lain::Telemetry::RunArms))
        .to eq([Lain::Telemetry::RunArms.new(arms: { "confine" => "reader",
                                                     "opaque" => "refused" })])
    end

    it "writes no record when the run is refused before it starts" do
      unroutable = Lain::CLI::Backend.new({ provider: "ollama", model: "qwen3:4b" }, root: Dir.pwd)
      refused = begin
        cli.arms_report(fixture_path: File.join(__dir__, "..", "..", "fixtures", "arms", "tasks.yml"),
                        backend: unroutable, journal:, isolation: "none", arms: reader, probe:)
      rescue Lain::Error => e
        e
      end

      expect(refused).to be_a(Lain::Error)
      expect(journal.events).to be_empty
    end

    it "builds the project and paths from the injected ones rather than the process's" do
      Dir.mktmpdir do |dir|
        root = File.realpath(dir)
        project = Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :flag)
        allow(Lain::Project::Resolver).to receive(:default_project)

        report(reader, project:, paths: Lain::Paths.new)

        expect(Lain::Project::Resolver).not_to have_received(:default_project)
      end
    end

    context "when the box lacks the layers" do
      let(:box) { ->(_argv) { ["", false] } }

      it "says in the report that the arm is degraded, and journals that the sandbox is unavailable once" do
        text = report(reader)

        expect(text).to match(/^  confine:\s+reader \(degraded: the box lacks bwrap and landlock\)$/)
        expect(journal.events.grep(Lain::Telemetry::CapabilityDegraded).count { _1.capability == :sandbox }).to eq(1)
        expect(execs.compact).to all(be_a(Lain::Exec::Local))
      end
    end

    it "hands the tools no exec, journals no arms and prints no confine field with every arm off" do
      text = report(Lain::CLI::Arms::OFF)

      expect(execs.uniq).to eq([nil])
      expect(text).not_to include("confine:")
      expect(journal.events.grep(Lain::Telemetry::RunArms)).to be_empty
    end

    it "writes no exec record to the run journal with every arm off" do
      report(Lain::CLI::Arms::OFF)

      expect(journal.events.grep(Lain::Telemetry::Exec)).to be_empty
    end

    it "refuses classes, a chat's approval arm, before anything is paid for" do
      expect { report(Lain::CLI::Arms::OFF.with(confine: :classes)) }
        .to raise_error(described_class::Refusal, /--confine classes.*off, reader or workspace/)
      expect(journal.events).to be_empty
    end

    context "with --confine workspace" do
      let(:workspace) { Lain::CLI::Arms::OFF.with(confine: :workspace) }

      # The profile each arm's sandbox journals for one judge-approved call, read off the stamped copy the
      # run journal holds.
      def switches
        Dir.mktmpdir("judged-profile") do |dir|
          root = File.realpath(dir)
          ruling = Lain::Approval::Escalation::Ruling.allow(rung: Lain::Approval::Judged::NAME, because: "spec")
          execs.compact.each_with_index.map do |exec, i|
            request = Lain::Confine::Request.new(ruling:, executables: [], cwd: root, root:, tool_use_id: "tu_#{i}")
            exec.call(command: Lain::Shell::Term.of(%w[true]), cwd: root, env: {}, timeout: 10, confinement: request)
            sandboxes.find { _1.tool_use_id == "tu_#{i}" }.then { _1.plan["profile"].to_sym if _1 }
          end
        end
      end

      def sandboxes = journal.events.grep(Lain::Telemetry::Stamped).map(&:record).grep(Lain::Telemetry::Exec)

      it "hands every arm's tools a sandbox with the workspace switch on, and says so in the report" do
        text = report(workspace)

        expect(switches.uniq).to eq([:workspace])
        expect(text).to match(/^  confine:\s+workspace$/)
        expect(journal.events.grep(Lain::Telemetry::RunArms).map(&:arms))
          .to eq([{ "confine" => "workspace", "opaque" => "refused" }])
      end

      it "leaves the switch off under --confine reader" do
        report(reader)

        expect(switches.uniq).to eq([:traced])
      end

      it "tells the harness whether to confine to the worktree, not which arm" do
        flags = []
        allow(Lain::Bench::Harness::Confinement).to receive(:new).and_wrap_original do |original, **kwargs|
          flags << kwargs.fetch(:workspace)
          original.call(**kwargs)
        end

        report(workspace)
        report(reader)

        expect(flags).to eq([true, false])
      end
    end
  end

  describe "#arms_report refuses before any record is written" do
    let(:journal) { Lain::Channel.new }
    let(:backend) { Lain::CLI::Backend.new({ provider: "anthropic", max_tokens: 64 }, root: Dir.pwd) }

    def refusal(fixture, isolation: "none")
      Dir.mktmpdir do |dir|
        path = File.join(dir, "tasks.yml")
        File.write(path, fixture) if fixture
        allow(backend).to receive(:provider)
        begin
          cli.arms_report(fixture_path: path, backend:, journal:, isolation:, tools: Lain::Bench::Harness::NO_TOOLS)
        rescue Lain::Error => e
          e
        end
      end
    end

    def untouched? = journal.drain.empty? && !have_received(:provider).matches?(backend)

    it "for a missing fixture" do
      expect(refusal(nil)).to be_a(Lain::Bench::Fixture::Missing).and(have_attributes(message: /tasks\.yml/))
      expect(untouched?).to be(true)
    end

    it "for a fixture with a YAML syntax error" do
      expect(refusal("tasks: [unclosed\n")).to be_a(Lain::Bench::Fixture::Malformed)
      expect(untouched?).to be(true)
    end

    it "for a fixture whose top level is a list" do
      expect(refusal("- a\n")).to be_a(Lain::Bench::ArmTasks::MalformedTask).and(have_attributes(message: /mapping/))
      expect(untouched?).to be(true)
    end

    # The fix it names confines what the tools name and not what a shell hides,
    # so the refusal says both rather than promising a containment it lacks.
    it "for a writing toolset with nothing isolating it, saying what a worktree does and does not confine" do
      refused = Dir.mktmpdir do |dir|
        cli.arms_report(fixture_path: File.join(dir, "tasks.yml"), backend:, journal:, isolation: "none")
      rescue described_class::Refusal => e
        e
      end

      expect(refused.message).to include("--isolation worktree", "paths the tools name", "a shell command's reads",
                                         "an opaque command's writes", "--confine reader", "read-only command",
                                         "--confine workspace confines them to the worktree",
                                         "the rest traced and unconfined")
      expect(refused.message).not_to include("either way")
    end

    it "for an unknown isolation name, without resolving any backend" do
      expect(refusal("tasks: []\n", isolation: "docker2"))
        .to be_a(Lain::CLI::IsolationBackend::Unknown).and(have_attributes(message: /docker2/))
      expect(untouched?).to be(true)
    end
  end

  # Ctrl-C reaching a live arm comparison mid-run: the money already spent on
  # the runs that finished must not be thrown away with the report that would
  # have summarized every arm, so an interrupt answers with the table so far.
  describe "#arms_report, interrupted" do
    let(:journal) { Lain::Channel.new }
    let(:backend) { Lain::CLI::Backend.new({ provider: "anthropic", max_tokens: 64 }, root: Dir.pwd) }

    def arms(**)
      cli.arms_report(fixture_path: File.join(__dir__, "..", "..", "fixtures", "arms", "tasks.yml"), backend:,
                      tools: Lain::Bench::Harness::NO_TOOLS, isolation: "none", journal:, **)
    end

    it "returns the PARTIAL table over the runs graded before the interrupt, instead of raising" do
      provider = InterruptingProvider.new(allow: 2, responses: [text_response("FILE lib/widget.rb\nEND")])
      allow(backend).to receive(:provider).and_return(provider)

      report = arms

      expect(report).to start_with("Arm driver -- PARTIAL, interrupted after 2 graded runs")
      expect(report.lines.count { |line| line.match?(/\A\d+\s/) }).to eq(2)
    end

    it "heads a grade that names no arm with (no arm), not an empty line" do
      grade = Lain::Telemetry::GradeRecord.new(grader: "G", score: 1.0, pass: true, why: "ok", subject_digest: "d")
      record = Lain::Telemetry::Stamped.new(record: grade, arm: nil, task: "t")

      expect(cli.send(:partial_arms_report, [record]).lines.map(&:chomp)).to include("(no arm)")
    end

    it "groups the partial table under the arm that ran each grade" do
      provider = InterruptingProvider.new(allow: 2, responses: [text_response("FILE lib/widget.rb\nEND")])
      allow(backend).to receive(:provider).and_return(provider)

      expect(arms.lines.map(&:chomp)).to include("single-thread")
    end

    # A run graded BEFORE the interrupt still journals its own
    # Telemetry::GradeRecord into the real `--journal` -- the observing wrap
    # {Bench::CLI#arms_report} builds changes nothing about what {Arm::Driver}
    # itself records.
    it "still journals every grade that landed before the interrupt" do
      provider = InterruptingProvider.new(allow: 1, responses: [text_response("FILE lib/widget.rb\nEND")])
      allow(backend).to receive(:provider).and_return(provider)

      arms

      expect(journal.drain.grep(Lain::Telemetry::Stamped).count do |copy|
        copy.record.is_a?(Lain::Telemetry::GradeRecord)
      end).to eq(1)
    end
  end

  # An agent that loops past its iteration ceiling has FAILED that task; it is
  # not a crash of the comparison, and the money spent on every other run is
  # still owed a report.
  describe "#arms_report, when a task hits the iteration ceiling" do
    let(:journal) { Lain::Channel.new }
    let(:backend) { Lain::CLI::Backend.new({ provider: "anthropic", max_tokens: 64 }, root: Dir.pwd) }
    let(:looping) do
      loop_turns = Array.new(30) do |i|
        unresolved = { "type" => "tool_use", "id" => "t#{i}", "name" => "nothing#{i}", "input" => {} }
        Lain::Response.new(content: [unresolved], stop_reason: :tool_use, usage: Lain::Usage.new(input_tokens: 1))
      end
      Lain::Provider::Mock.new(responses: [*loop_turns, text_response("FILE lib/widget.rb\nEND")])
    end
    let(:report) do
      allow(backend).to receive(:provider).and_return(looping)
      cli.arms_report(fixture_path: File.join(__dir__, "..", "..", "fixtures", "arms", "tasks.yml"), backend:,
                      tools: Lain::Bench::Harness::NO_TOOLS, isolation: "none", journal:)
    end

    it "still renders the header, every metric table and the cost column" do
      expect(report).to include("Arm driver", "grader score", "total tokens", "cost (USD)")
    end

    it "marks the failed arm's cell with the reason instead of a distribution" do
      expect(report).to include("single-thread: failed: ceiling")
    end

    it "journals a failing grade record naming the ceiling" do
      report
      failed = journal.drain.grep(Lain::Telemetry::Stamped).map(&:record).grep(Lain::Telemetry::GradeRecord).reject(&:pass)

      expect(failed.map(&:why)).to include(a_string_matching(/ceiling/))
    end
  end

  # The containing set is ENUMERATED rather than derived, which is only safe if
  # something reddens when the advertised set grows. This is that something.
  describe "which isolation backends contain a write" do
    it "names only backends the resolver actually advertises" do
      expect(Lain::CLI::IsolationBackend::BACKENDS).to include(*described_class::CONTAINING_BACKENDS)
    end

    # THE FAIL-CLOSED HALF. A backend added upstream lands here as UNCONTAINED
    # until somebody rules on it, and this example is where they are told to.
    it "leaves every other advertised backend uncontained, so a new one must be ruled on" do
      unruled = Lain::CLI::IsolationBackend::BACKENDS - described_class::CONTAINING_BACKENDS

      expect(unruled).to eq([Lain::CLI::IsolationBackend::DEFAULT])
    end
  end

  describe "#record" do
    let(:usage) { Lain::Usage.new(input_tokens: 120, output_tokens: 30) }

    # The last mock response repeats once exhausted, so one script drives
    # every run of the sweep.
    let(:provider) do
      Lain::Provider::Mock.new(responses: [text_response("325-650 mg q4h", usage:,
                                                                           model: "claude-sonnet-4-6")])
    end

    # The ONE object record now takes for its provider and its Context, built the
    # way bin/qa-lain and every other Backend spec build it: from the flag hash.
    # `max_tokens` is spelled out because Context requires it (`Integer(nil)`
    # raises) and RECORD_DEFAULTS is where the exe's flag reads its own default
    # from, so this is the same number a run gets.
    # Bound as the exe's model_backend binds every bench backend; no secret rides these bodies.
    def backend(**options)
      Lain::CLI::Backend.new(
        { provider: "anthropic", max_tokens: described_class::RECORD_DEFAULTS.fetch(:max_tokens), **options },
        root: Dir.pwd
      ).tap { _1.egress_literals.bind_env }
    end

    def write_taskfile(dir)
      File.join(dir, "task.txt").tap do |path|
        File.write(path, "what is the aspirin dosing?\n\n  \n")
      end
    end

    # A REAL Agent::PipelineSource, not a double: the claim is that a bench run
    # can now render through a live compaction source and that the source's own
    # per-turn record reaches the session file the sweeps read back.
    def compacting_harness
      lambda do |journal:, recorder:, worker_env:|
        source = Lain::Compaction::Source.new(
          need: Lain::Compaction::Need.new(byte_threshold: 1),
          cold: Lain::Compaction::Cold.new(cache_profile: { ttl: 300 }, journal:),
          hard_cap: 1_048_576, keep_last: 20, journal:
        )
        Lain::Bench::Harness::INSTRUMENTATION.call(journal:, recorder:, worker_env:)
                                             .with(pipeline_source: source)
      end
    end

    it "records n loadable sessions through the injected provider, one numbered file per run" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        paths = cli.record(taskfile: write_taskfile(tmp), runs: 2, out:,
                           backend: backend(model: "claude-sonnet-4-6"), provider:)

        expect(paths).to eq([File.join(out, "1.ndjson"), File.join(out, "2.ndjson")])
        recordings = paths.map { |path| Lain::Bench::Session.load(path) }
        expect(recordings.map { |recording| recording.timeline.to_a.map(&:role) })
          .to all(eq(%w[user assistant]))
      end
    end

    it "writes each session in the live header shape and closes it on its head" do
      Dir.mktmpdir do |tmp|
        path = cli.record(taskfile: write_taskfile(tmp), runs: 1, out: File.join(tmp, "sessions"),
                          backend: backend(model: "claude-sonnet-4-6"), provider:).first
        records = File.foreach(path).map { |line| JSON.parse(line) }
        turns = records.select { |record| record["type"] == "turn" }

        expect(records.first).to include("type" => "session", "format" => Lain::SessionRecord::FORMAT,
                                         "compact_schedule" => "turn",
                                         "provider" => "anthropic", "model" => "claude-sonnet-4-6")
        expect(records.first).to have_key("writer")
        expect(records.first).not_to have_key("head")
        expect(records.last).to include("type" => "session_closed", "head" => turns.last.fetch("digest"))
      end
    end

    it "asks one prompt per non-blank task file line, per run" do
      Dir.mktmpdir do |tmp|
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out: File.join(tmp, "sessions"),
                   backend: backend(model: "claude-sonnet-4-6"), provider:)
        expect(provider.call_count).to eq(2)
        expect(provider.requests.map { |request| request.messages.size }).to all(eq(1))
      end
    end

    # THE CARD'S SUBJECT. Both bench agent sites passed `Toolset.new([])` and no
    # `instrumentation:`, so no bench run had ever executed with tools, a context
    # strategy or compaction -- every number the bench produced measured the
    # model, against a project whose thesis is that the harness sets the score.
    # `bench record` leases nothing -- no --isolation, no worker env, no
    # checkout of its own -- so the toolless harness is the only one it may
    # default to, and the recorded session is what says which side of that line
    # a number came from.
    it "records a toolless run by default, and the session says so" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        paths = cli.record(taskfile: write_taskfile(tmp), runs: 1, out:, backend:, provider:)

        expect(provider.requests.first.tools).to be_empty
        expect(Lain::Bench::Session.load(paths.first).toolset.to_schema).to be_empty
      end
    end

    # THE HUMAN'S RULING, made unrepresentable rather than documented: a
    # capability set that can act outside the run's own memory, with nothing
    # isolating where it acts, is refused at the door.
    it "refuses a writing toolset, because it has nothing to isolate one with" do
      Dir.mktmpdir do |tmp|
        expect do
          cli.record(taskfile: write_taskfile(tmp), runs: 1, out: File.join(tmp, "sessions"),
                     backend:, provider:, tools: Lain::Bench::Harness::TOOLS)
        end.to raise_error(described_class::Refusal, /can write.*nothing isolates/m)
      end
    end

    it "writes nothing at all when it refuses the pair" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        FileUtils.mkdir_p(out)
        suppress(described_class::Refusal) do
          cli.record(taskfile: write_taskfile(tmp), runs: 1, out:, backend:, provider:,
                     tools: Lain::Bench::Harness::TOOLS)
        end

        expect(Dir.children(out)).to be_empty
      end
    end

    # The recorder can carry the real floor, and a caller has to ASK for it --
    # RunRecorder spawns on WorkerEnv.default, so nothing it is handed is
    # contained and its own default is toolless for that reason.
    it "records a run through the real floor when the recorder is explicitly given one" do
      Dir.mktmpdir do |tmp|
        recorder = described_class::RunRecorder.new(
          provider:, context: backend(model: "claude-sonnet-4-6").context,
          attribution: Lain::Telemetry::SlotFills.from(backend.slots), prompts: ["what is the aspirin dosing?"],
          tools: Lain::Bench::Harness::TOOLS, profile: SessionSections.complete.profile
        )
        recorder.record(File.join(tmp, "1.ndjson"))

        expect(provider.requests.first.tools.map { |tool| tool["name"] })
          .to include("write_file", "read_file", "bash")
      end
    end

    it "records a toolless run when the recorder is built with no tools named" do
      Dir.mktmpdir do |tmp|
        recorder = described_class::RunRecorder.new(
          provider:, context: backend.context,
          attribution: Lain::Telemetry::SlotFills.from(backend.slots), prompts: ["what is the aspirin dosing?"],
          profile: SessionSections.complete.profile
        )
        recorder.record(File.join(tmp, "1.ndjson"))

        expect(provider.requests.first.tools).to be_empty
      end
    end

    # The other half of the harness: WHICH Context each turn rendered through.
    # PipelineSource::Null applied everywhere before this, so no bench run had a
    # context strategy at all -- and a strategy that leaves no record is a
    # measurement a comparison cannot attribute.
    it "records which pipeline rendered each request when one is wired" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        paths = cli.record(taskfile: write_taskfile(tmp), runs: 1, out:, backend:, provider:,
                           instrumentation: compacting_harness)

        types = File.readlines(paths.first).map { |line| JSON.parse(line)["type"] }
        expect(types).to include("compaction_decision")
      end
    end

    it "records sessions Variance can report over" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out:,
                   backend: backend(model: "claude-sonnet-4-6"), provider:)
        expect(cli.variance_report([out])).to include("== Distribution ==")
      end
    end

    # The mirror image of the fixtures' idempotence: fixtures REPLACE because
    # they are scripted and free, but a recorded session cost real money, so
    # an occupied path REFUSES -- Journal.open appends, and a second header in
    # one file would destroy both sweeps' loadability.
    it "refuses to overwrite an existing session file, leaving the recorded bytes untouched" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        record = -> { cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend:, provider:) }
        before = record.call.map { |path| File.binread(path) }

        expect { record.call }.to raise_error(described_class::Refusal, /already exists/)
        expect(Dir.children(out).sort.map { |name| File.binread(File.join(out, name)) }).to eq(before)
      end
    end

    # A money-spending command must not read `-n 0` as instant success.
    it "refuses a run count below one" do
      Dir.mktmpdir do |tmp|
        expect { cli.record(taskfile: write_taskfile(tmp), runs: 0, out: tmp, backend:, provider:) }
          .to raise_error(described_class::Refusal, /at least one run/)
      end
    end

    # Integer(2.5) truncates to 2 -- on a money-spending sweep, `-n 2.5` must
    # refuse rather than quietly record fewer runs than typed.
    it "refuses a fractional run count rather than truncating it" do
      Dir.mktmpdir do |tmp|
        expect { cli.record(taskfile: write_taskfile(tmp), runs: 2.5, out: tmp, backend:, provider:) }
          .to raise_error(described_class::Refusal, /whole number/)
      end
    end

    # A name outside the advertised set is a typo on a money-spending command,
    # and reading it as the default would silently measure a different run.
    it "refuses a --memory name that is not a memory source" do
      Dir.mktmpdir do |tmp|
        expect { cli.record(taskfile: write_taskfile(tmp), runs: 1, out: tmp, backend:, provider:, memory: "store") }
          .to raise_error(described_class::Refusal, /empty or project/)
      end
    end

    # The invariant CLI::Wiring::RunState#project_memory states, held on the bench too: a
    # sweep run from a subdirectory must measure recall against the memory of
    # the project it is in, not against an empty store nobody ever wrote to.
    it "keys --memory project to the project root, not to the process's cwd" do
      Dir.mktmpdir do |tmp|
        was = ENV.fetch("XDG_STATE_HOME", nil)
        ENV["XDG_STATE_HOME"] = tmp
        root = File.join(tmp, "proj")
        nested = File.join(root, "lib", "deep")
        FileUtils.mkdir_p(File.join(root, ".lain"))
        FileUtils.mkdir_p(nested)
        at_root = Lain::Memory::ProjectStore.new(project_dir: Lain::ProjectDir.new(root:))
        at_root.append(Lain::Memory::Item.new(id: "db-conventions", description: "naming", body: "snake"))

        out = File.join(tmp, "sessions")
        FileUtils.mkdir_p(out)
        path = Dir.chdir(nested) do
          cli.record(taskfile: write_taskfile(tmp), runs: 1, out:, backend:, provider:, memory: "project").first
        end
        records = File.foreach(path).map { |line| JSON.parse(line) }
        loaded = records.find { |record| record["type"] == "memory_loaded" }

        expect(loaded.fetch("version")).to eq(at_root.load.version)
      ensure
        ENV["XDG_STATE_HOME"] = was
      end
    end

    it "refuses a missing task file with a Refusal, not a raw ENOENT" do
      Dir.mktmpdir do |tmp|
        expect { cli.record(taskfile: File.join(tmp, "absent.txt"), runs: 2, out: tmp, backend:, provider:) }
          .to raise_error(described_class::Refusal, /no task file/)
      end
    end

    it "refuses a task file with no prompts" do
      Dir.mktmpdir do |tmp|
        blank = File.join(tmp, "task.txt")
        File.write(blank, "\n \n")
        expect { cli.record(taskfile: blank, runs: 2, out: tmp, backend:, provider:) }
          .to raise_error(described_class::Refusal, /no prompts/)
      end
    end

    # The default wiring builds the REAL provider and spends money, so it is
    # key-gated up front; an injected provider is the caller's own liability
    # (that is how the offline examples above run keyless).
    it "refuses to build the real provider without ANTHROPIC_API_KEY" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("ANTHROPIC_API_KEY").and_return(nil)
      Dir.mktmpdir do |tmp|
        expect { cli.record(taskfile: write_taskfile(tmp), runs: 2, out: tmp, backend:) }
          .to raise_error(described_class::MissingAPIKey, /ANTHROPIC_API_KEY/)
      end
    end

    # Chat and record resolve providers through the SAME Backend, so an
    # unknown --provider name raises the one named Lain error from either path,
    # never Thor::Error out of lib/.
    it "raises Lain::CLI::UnknownProvider on an unknown --provider name" do
      Dir.mktmpdir do |tmp|
        expect { cli.record(taskfile: write_taskfile(tmp), runs: 2, out: tmp, backend: backend(provider: "gemini")) }
          .to raise_error(Lain::CLI::UnknownProvider, /gemini/)
      end
    end

    # The provider `record` builds for itself, over the wire: its own records
    # have to reach the file of the run they happened in.
    describe "the provider the backend builds" do
      def stub_unterminated_stream
        stub_request(:post, "http://localhost:11434/api/chat")
          .to_return(status: 200, headers: { "Content-Type" => "application/x-ndjson" },
                     body: "#{JSON.generate("model" => "qwen3:4b", "done" => false,
                                            "message" => { "role" => "assistant", "content" => "par" })}\n")
      end

      def types_in(path) = File.foreach(path).map { |line| JSON.parse(line)["type"] }

      it "lands a truncated stream in the run file it cut short" do
        stub_unterminated_stream
        Dir.mktmpdir do |tmp|
          paths = cli.record(taskfile: write_taskfile(tmp), runs: 1, out: File.join(tmp, "sessions"),
                             backend: backend(provider: "ollama", model: "qwen3:4b"))

          expect(types_in(paths.first)).to include("truncated_stream", "capability_degraded")
        end
      end

      it "gives every run file its own capability record" do
        stub_unterminated_stream
        Dir.mktmpdir do |tmp|
          paths = cli.record(taskfile: write_taskfile(tmp), runs: 2, out: File.join(tmp, "sessions"),
                             backend: backend(provider: "ollama", model: "qwen3:4b"))

          expect(paths.map { |path| types_in(path).count("capability_degraded") }).to eq([1, 1])
        end
      end
    end

    # A run the provider refuses mid-sweep costs that run, not the sweep.
    describe "a failed run" do
      let(:failing) do
        Class.new(Lain::Provider::Mock) do
          def complete(request, **)
            return super if @refused

            @refused = true
            raise Lain::Provider::Ollama::APIError, "connection refused"
          end
        end
      end

      def record_with_first_failing(tmp, runs:)
        File.join(tmp, "sessions").tap do |out|
          cli.record(taskfile: write_taskfile(tmp), runs:, out:, backend: backend(model: "claude-sonnet-4-6"),
                     provider: failing.new(responses: [text_response("325-650 mg q4h", usage:,
                                                                                       model: "claude-sonnet-4-6")]))
        end
      end

      it "sets run 1 aside, records run 2, and variance names run 1 as failed" do
        Dir.mktmpdir do |tmp|
          out = record_with_first_failing(tmp, runs: 2)

          expect(Dir.children(out).sort).to eq(%w[1.failed.ndjson 2.ndjson])
          expect { cli.variance_report([out]) }
            .to raise_error(described_class::Refusal, /1\.failed\.ndjson: failed.*at least two/m)
        end
      end

      it "reports over the runs that recorded, listing the failed one apart with why it failed" do
        Dir.mktmpdir do |tmp|
          report = cli.variance_report([record_with_first_failing(tmp, runs: 3)])

          expect(report).to start_with("Variance — 2 recordings")
          expect(report).to match(/== Set aside ==\n.*1\.failed\.ndjson: failed recording /)
          expect(report).to include("(Lain::Provider::Ollama::APIError: connection refused)")
        end
      end

      it "says which run was set aside, and why, where it would have named the path" do
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")
          said = cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "claude-sonnet-4-6"),
                            provider: failing.new(responses: [text_response("fine", usage:)]))

          expect(said).to eq(["#{File.join(out, "1.failed.ndjson")} " \
                              "(set aside: Lain::Provider::Ollama::APIError: connection refused)",
                              File.join(out, "2.ndjson")])
        end
      end

      # A sweep that recorded nothing is not a success, whatever each run said.
      it "refuses when every run was set aside, naming each" do
        refusing = Class.new(Lain::Provider::Mock) do
          def complete(*) = raise(Lain::Provider::Ollama::APIError, "connection refused")
        end
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")

          expect do
            cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "m"),
                       provider: refusing.new)
          end.to raise_error(described_class::Refusal, /\Ano run recorded\n.*1\.failed\.ndjson.*\n.*2\.failed\.ndjson/)
          expect(Dir.children(out).sort).to eq(%w[1.failed.ndjson 2.failed.ndjson])
        end
      end

      it "refuses variance over a sweep that recorded nothing without a bare path prefix" do
        refusing = Class.new(Lain::Provider::Mock) do
          def complete(*) = raise(Lain::Provider::Ollama::APIError, "connection refused")
        end
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")
          suppress(described_class::Refusal) do
            cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "m"),
                       provider: refusing.new)
          end

          expect { cli.variance_report([out]) }.to raise_error(described_class::Refusal) { |refusal|
            expect(refusal.message.lines.map(&:strip)).to all(satisfy { |line| !line.start_with?(":") })
            expect(refusal.message.lines.last).to start_with("variance needs at least two recordings")
          }
        end
      end
    end

    # A killed process leaves a run with its header and whatever records
    # landed before the kill, but no turns and no session_closed. It is
    # listed, never a reason to refuse every other recording beside it.
    it "lists a session file that was never closed as set aside rather than refusing the directory" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "claude-sonnet-4-6"),
                   provider:)
        never_written = %w[turn session_closed]
        killed = File.foreach(File.join(out, "2.ndjson"))
                     .reject { |line| never_written.include?(JSON.parse(line)["type"]) }
        File.write(File.join(out, "3.ndjson"), killed.join)

        report = cli.variance_report([out])

        expect(report).to start_with("Variance — 2 recordings")
        expect(report).to match(/== Set aside ==\n.*3\.ndjson: never closed \(stopped mid-run, or still recording\)/)
      end
    end

    # A file from before the header was written first has none at all.
    it "lists a session file with no header as set aside rather than refusing the directory" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "claude-sonnet-4-6"),
                   provider:)
        headerless = File.foreach(File.join(out, "2.ndjson")).reject { |line| JSON.parse(line)["type"] == "session" }
        File.write(File.join(out, "3.ndjson"), headerless.join)

        report = cli.variance_report([out])

        expect(report).to start_with("Variance — 2 recordings")
        expect(report).to match(/== Set aside ==\n.*3\.ndjson: no session header/)
      end
    end

    # A copy of a recorded run whose every turn answered with no usage, beside
    # the record a stream that stopped without its `done` line leaves.
    def write_unmeasured(from, to)
      zeroed = { "input_tokens" => 0, "output_tokens" => 0 }
      records = File.foreach(from).map do |line|
        record = JSON.parse(line)
        record["type"] == "turn_usage" ? record.merge("usage" => zeroed) : record
      end
      truncated = { "type" => "truncated_stream", "kind" => "unterminated", "request_digest" => "blake3:ab",
                    "frames" => 1, "accumulated_bytes" => 3, "tool_calls" => 0 }
      File.write(to, [*records, truncated].map { |record| "#{JSON.generate(record)}\n" }.join)
    end

    # A stream cut short answers with no usage at all, and averaged in it reads
    # as a free run.
    it "leaves a zero-usage run beside a truncated stream out of variance, and names it" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "claude-sonnet-4-6"),
                   provider:)
        write_unmeasured(File.join(out, "2.ndjson"), File.join(out, "3.ndjson"))

        report = cli.variance_report([out])

        expect(report).to start_with("Variance — 2 recordings")
        expect(report).to match(/== Set aside ==\n.*3\.ndjson: no usage recorded beside a truncated stream/)
      end
    end

    # A spawned child that paid says nothing about whether the run's own turns were measured.
    it "still sets the run aside when only a spawned child's usage beside a truncated stream is nonzero" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "claude-sonnet-4-6"),
                   provider:)
        unmeasured = File.join(out, "3.ndjson")
        write_unmeasured(File.join(out, "2.ndjson"), unmeasured)
        child = { "type" => "turn_usage", "digest" => "blake3:child", "model" => "claude-sonnet-4-6",
                  "stop_reason" => "end_turn", "usage" => { "input_tokens" => 50, "output_tokens" => 5 },
                  "spawn" => "blake3:spawn" }
        File.write(unmeasured, "#{JSON.generate(child)}\n", mode: "a")

        expect(cli.variance_report([out])).to include("3.ndjson: no usage recorded beside a truncated stream")
      end
    end

    it "still sets the run aside when only the judge's usage beside a truncated stream is nonzero" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "claude-sonnet-4-6"),
                   provider:)
        unmeasured = File.join(out, "3.ndjson")
        write_unmeasured(File.join(out, "2.ndjson"), unmeasured)
        judged = { "type" => "turn_usage", "digest" => "blake3:judged", "model" => "claude-sonnet-4-6",
                   "stop_reason" => "end_turn", "usage" => { "input_tokens" => 50, "output_tokens" => 5 },
                   "requester" => "auto_approver" }
        File.write(unmeasured, "#{JSON.generate(judged)}\n", mode: "a")

        expect(cli.variance_report([out])).to include("3.ndjson: no usage recorded beside a truncated stream")
      end
    end

    # The counter-example: a stream cut short on a run that still paid for
    # tokens measured something, and stays in the distribution.
    it "keeps a run with usage beside a truncated stream in variance" do
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "sessions")
        cli.record(taskfile: write_taskfile(tmp), runs: 2, out:, backend: backend(model: "claude-sonnet-4-6"),
                   provider:)
        File.write(File.join(out, "2.ndjson"),
                   "#{JSON.generate("type" => "truncated_stream", "kind" => "unterminated",
                                    "request_digest" => "blake3:ab", "frames" => 1, "accumulated_bytes" => 3,
                                    "tool_calls" => 0)}\n", mode: "a")

        report = cli.variance_report([out])

        expect(report).to start_with("Variance — 2 recordings")
        expect(report).not_to include("Set aside")
      end
    end

    # An ollama temp-0 arm records. The provider is stubbed (money), but
    # the sampler flags ride the Context into Request#extra, so the recorded
    # session HEADER carries them and the recording still replays dry.
    describe "an ollama temp-0 arm" do
      it "records the sampler extra into the session header and replays dry" do
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")
          cli.record(taskfile: write_taskfile(tmp), runs: 1, out:, provider:,
                     backend: backend(provider: "ollama", temperature: 0, seed: 7))

          recording = Lain::Bench::Session.load(File.join(out, "1.ndjson"))
          expect(recording.context.extra).to include("temperature" => 0, "seed" => 7)
          expect { recording.dry_replay }.not_to raise_error
        end
      end
    end

    # The orchestrator amendment: bench record owns slot_fills emission. Each
    # recorded journal carries EXACTLY ONE slot_fills record, built from the
    # slots the Backend's context rendered, and Loader#slot_fills reads it back.
    describe "slot attribution" do
      def slot_fills_count(path)
        File.readlines(path).map { |line| JSON.parse(line) }.count { |record| record["type"] == "slot_fills" }
      end

      it "emits exactly one slot_fills record per recorded session" do
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")
          paths = cli.record(taskfile: write_taskfile(tmp), runs: 2, out:,
                             backend: backend(model: "claude-sonnet-4-6"), provider:)

          expect(paths.map { |path| slot_fills_count(path) }).to all(eq(1))
        end
      end

      it "records fills Loader#slot_fills reads back as the session's attribution" do
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")
          cli.record(taskfile: write_taskfile(tmp), runs: 1, out:,
                     backend: backend(model: "claude-sonnet-4-6"), provider:)

          loader = Lain::Bench::Session::Loader.new(File.foreach(File.join(out, "1.ndjson")))
          expect(loader.slot_fills.digests).not_to be_empty
        end
      end

      # The attribution's one claim is the JOIN: digests["system"] content-
      # addresses the system bytes the request_sent records journal in full
      # (the join-guard idiom). That must hold under --system too -- an
      # override renders INSTEAD of the slots, so a record still carrying the
      # untouched slots' digests would be a coherent-looking lie.
      def journaled_system_text(records)
        payload_system = records.find { |record| record["type"] == "request_sent" }
                                .fetch("payload").fetch("system")
        return payload_system if payload_system.is_a?(String)

        payload_system.map { |block| block.fetch("text") }.join
      end

      it "attributes a --system override so the digest still joins onto the journaled system bytes" do
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")
          cli.record(taskfile: write_taskfile(tmp), runs: 1, out:, system: "Reply with one word.",
                     backend: backend(model: "claude-sonnet-4-6"), provider:)

          records = File.readlines(File.join(out, "1.ndjson")).map { |line| JSON.parse(line) }
          slot_fills = records.find { |record| record["type"] == "slot_fills" }
          expect(slot_fills.fetch("digests").fetch("system"))
            .to eq(Lain::Canonical.digest(journaled_system_text(records)))
          expect(slot_fills.fetch("fills").fetch("system")).to eq("Reply with one word.")
        end
      end

      it "attributes the default slot render so the digest joins onto the journaled system bytes" do
        Dir.mktmpdir do |tmp|
          out = File.join(tmp, "sessions")
          cli.record(taskfile: write_taskfile(tmp), runs: 1, out:,
                     backend: backend(model: "claude-sonnet-4-6"), provider:)

          records = File.readlines(File.join(out, "1.ndjson")).map { |line| JSON.parse(line) }
          expect(records.find { |record| record["type"] == "slot_fills" }.fetch("digests").fetch("system"))
            .to eq(Lain::Canonical.digest(journaled_system_text(records)))
        end
      end
    end
  end

  describe "#oracle_calibration_report" do
    let(:fixture) { File.expand_path("../../fixtures/oracle/paths.yml", __dir__) }
    let(:definition) { Lain::Oracle::SecretRead.definition }
    let(:entries) { Lain::Bench::OracleCalibration.load(fixture) }

    def recording(tmp, definition)
      File.join(tmp, "answers.ndjson").tap do |file|
        lines = entries.map do |entry|
          verdict = entry.fetch("label") == "secret" ? "deny" : "approve"
          Lain::Telemetry::OracleAnswer.new(
            oracle_digest: definition.digest,
            question: definition.render(Lain::Oracle::SecretRead.question(path: entry.fetch("path"), tool: "read_file",
                                                                          region_count: 0)),
            answer: { "verdict" => verdict, "confidence" => 0.9 }, model: nil, usage: {}, wall_clock: 0.0
          ).to_journal.to_json
        end
        File.write(file, lines.join("\n"))
      end
    end

    it "scores a recorded local run offline and states PASS" do
      Dir.mktmpdir do |tmp|
        out = cli.oracle_calibration_report(oracle: "local", recorded: recording(tmp, definition))

        expect(out).to include("wrong approves: 0 of 150", "PASS")
      end
    end

    it "reads a cloud recording at the cloud tier's address" do
      cloud = Lain::Oracle::SecretRead.definition(tier: :cloud)
      Dir.mktmpdir do |tmp|
        file = recording(tmp, cloud)

        expect(cli.oracle_calibration_report(oracle: "cloud", recorded: file)).to include("PASS")
        expect { cli.oracle_calibration_report(oracle: "local", recorded: file) }
          .to raise_error(Lain::Oracle::Recorded::Unrecorded)
      end
    end

    it "refuses a missing recording naming its path" do
      expect { cli.oracle_calibration_report(oracle: "local", recorded: "/nonexistent/answers.ndjson") }
        .to raise_error(described_class::Refusal, %r{/nonexistent/answers.ndjson})
    end

    it "refuses an oracle other than local or cloud" do
      expect { cli.oracle_calibration_report(oracle: "remote", recorded: "x") }
        .to raise_error(described_class::Refusal, /local or cloud/)
    end

    it "refuses a live cloud run without a gateway or without a model" do
      expect { cli.oracle_calibration_report(oracle: "cloud", model: "glm-5.3:cloud") }
        .to raise_error(described_class::Refusal, /--gateway/)
      expect { cli.oracle_calibration_report(oracle: "cloud", gateway: "http://127.0.0.1:4000") }
        .to raise_error(described_class::Refusal, /--model/)
    end

    it "refuses a gateway on a local run" do
      expect { cli.oracle_calibration_report(oracle: "local", gateway: "http://127.0.0.1:4000") }
        .to raise_error(described_class::Refusal, /--gateway/)
    end

    describe "a live run" do
      let(:paths) { Lain::Paths.new(env: { "HOME" => tmp, "XDG_STATE_HOME" => File.join(tmp, "state") }) }
      let(:tmp) { Dir.mktmpdir }
      let(:reply) { '{"verdict":"defer","confidence":0.3,"reason":"unsure"}' }
      let(:response) do
        Lain::Response.new(model: "qwen3:4b", stop_reason: :end_turn,
                           content: [{ "type" => "text", "text" => reply }],
                           usage: Lain::Usage.new(input_tokens: 4, output_tokens: 2))
      end
      let(:provider) do
        Lain::Provider::Mock.new(responses: [response], capabilities: Lain::Provider::Ollama::CAPABILITIES)
      end

      before { allow(Lain::Provider::Ollama).to receive(:new).and_return(provider) }

      after { FileUtils.remove_entry(tmp) }

      # A child forked by another example in the same worker can hold the open file
      # description for milliseconds before it execs; a real leak holds it forever.
      def lock_released_within(path, seconds)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        loop do
          free = File.open(path, File::WRONLY | File::APPEND) { _1.flock(File::LOCK_EX | File::LOCK_NB) } == 0
          return true if free
          return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.01
        end
      end

      it "writes a journal that --recorded re-scores to the identical report", :seam do
        journal = File.join(tmp, "run.ndjson")
        live = cli.oracle_calibration_report(oracle: "local", model: "qwen3:4b", journal:, paths: fixture)
        offline = cli.oracle_calibration_report(oracle: "local", recorded: journal, paths: fixture)

        expect(live).to include("journal: #{journal}")
        expect(live.lines.grep_v(/\Ajournal:/).join.chomp).to eq(offline)
        expect(provider.requests.size).to eq(300)
      end

      it "files a timestamped journal under the state home's bench directory and prints it" do
        out = cli.oracle_calibration_report(oracle: "local", paths: fixture, journal: nil, state: paths)

        file = out[/^journal: (.+)$/, 1]
        expect(file).to start_with(File.join(tmp, "state", "lain", "bench", "oracle-calibration-"))
        expect(File.size(file)).to be_positive
      end

      it "carries the same egress guard on the provider as the chat's secret oracle" do
        cli.oracle_calibration_report(oracle: "local", journal: File.join(tmp, "g.ndjson"), paths: fixture)

        expect(Lain::Provider::Ollama).to have_received(:new)
          .with(hash_including(http_middleware: [array_including(Lain::Provider::HTTP::EgressGuard)])).at_least(:once)
      end

      it "closes the journal when the run raises" do
        journal = File.join(tmp, "raises.ndjson")
        allow(provider).to receive(:complete).and_raise(Lain::Error, "boom")
        opened = []
        allow(Lain::Journal).to receive(:open).and_wrap_original do |original, *args, **kwargs, &block|
          original.call(*args, **kwargs) { |j| opened << j and block.call(j) }
        end

        expect { cli.oracle_calibration_report(oracle: "local", journal:, paths: fixture) }
          .to raise_error(Lain::Error, /boom/)
        expect(opened.map(&:closed?)).to eq([true])
        expect(lock_released_within(journal, 1.0)).to be(true)
      end

      it "proves the gateway before a live cloud run, and journals through the cloud tier" do
        link = instance_double(Lain::Oracle::SecretRead::GatewayLink)
        tier = instance_double(Lain::Oracle::Recorded::Journaling)
        allow(tier).to receive(:ask) { |_| definition.answer("verdict" => "deny", "confidence" => 0.3) }
        allow(Lain::Oracle::SecretRead::GatewayLink).to receive(:from_url).with("http://127.0.0.1:4000").and_return(link)
        allow(link).to receive(:prove!)
        allow(Lain::Oracle::SecretRead).to receive(:cloud_tier)
          .with(hash_including(model: "glm-5.3:cloud", gateway: link, journal: anything)).and_return(tier)

        out = cli.oracle_calibration_report(oracle: "cloud", model: "glm-5.3:cloud", gateway: "http://127.0.0.1:4000",
                                            journal: File.join(tmp, "c.ndjson"), paths: fixture)

        expect(out).to include("wrong approves: 0 of 150")
        expect(link).to have_received(:prove!).with("/api/chat")
      end
    end

    it "refuses a gateway URL that carries a token" do
      expect { cli.oracle_calibration_report(oracle: "cloud", model: "glm-5.3:cloud", gateway: "http://127.0.0.1:4000?token=x") }
        .to raise_error(Lain::Oracle::SecretRead::NotAGateway)
    end
  end

  describe "#approval_replay_report" do
    let(:fixtures) { ApprovalReplayFixtures::DIR }
    let(:project) do
      Lain::Bench::TripwireReplay::Place.new(cwd: "/home/user/project", root: "/home/user/project", home: "/home/user")
    end

    def report(**rest)
      cli.approval_replay_report(sessions: [File.join(fixtures, "ask.ndjson")], project:, **rest)
    end

    it "replays the sessions under every approval level and rule set asked for" do
      out = report(approvals: %w[ask bypass], rules: [File.join(fixtures, "rules_a.rb")])

      expect(out).to include("ask rules_a.rb recorded", "bypass rules_a.rb recorded")
      expect(out).to include("6 gated calls in 1 session: 5 replayed")
    end

    it "replays under ask with no rules and the recorded approver by default" do
      expect(report).to include("ask no rules recorded")
    end

    it "reads a session or a rule set spelled two ways as one" do
      twice = File.join(fixtures, "..", "approval_replay", "ask.ndjson")
      rules = [File.join(fixtures, "rules_a.rb"), File.join(fixtures, ".", "rules_a.rb")]
      out = cli.approval_replay_report(sessions: [File.join(fixtures, "ask.ndjson"), twice], project:, rules:)

      expect(out).to include("in 1 session:")
      expect(out.lines.grep(/\Aask /).size).to eq(1)
    end

    describe "the composed_term arm" do
      let(:hazards) { File.expand_path("../../fixtures/approval_replay/hazards.ndjson", __dir__) }
      let(:candidate) do
        File.join(Dir.mktmpdir, "candidate.rb").tap do |path|
          File.write(path, "Lain::Approval::ComposedTerm::PROGRAMS.merge(\"sort\" => Lain::Approval::ComposedTerm::Flags.new)")
        end
      end

      it "scores a candidate PROGRAMS table against the sessions and the hazard corpus", :seam do
        out = report(composed_term: candidate, hazards:)

        expect(out).to include("composed term:", "parks removed:", "hazards admitted:")
        expect(out).to match(/^  sort --compress-program:/)
      end

      it "refuses a candidate with no hazard corpus, and a candidate that is missing" do
        expect { report(composed_term: candidate) }.to raise_error(described_class::Refusal, /--hazards is missing/)
        expect { report(composed_term: "/nonexistent/table.rb", hazards:) }
          .to raise_error(described_class::Refusal, %r{/nonexistent/table.rb})
      end
    end

    it "refuses an arm asked for twice, naming it" do
      expect { report(approvals: %w[auto auto]) }.to raise_error(described_class::Refusal, /auto no rules recorded/)
    end

    it "refuses an unknown approval level, an unknown approver and a missing file by name" do
      expect { report(approvals: %w[sometimes]) }.to raise_error(described_class::Refusal, /sometimes/)
      expect { report(approver: "optimist") }.to raise_error(described_class::Refusal, /optimist/)
      expect { report(approver: "perfect") }.to raise_error(described_class::Refusal, /perfect.*--labels/)
      expect { report(rules: ["/nonexistent/rules.rb"]) }.to raise_error(described_class::Refusal, %r{/nonexistent})
      expect { cli.approval_replay_report(sessions: ["/nonexistent/s.ndjson"], project:) }
        .to raise_error(described_class::Refusal, %r{/nonexistent/s.ndjson})
    end
  end

  describe "#tripwire_replay_report" do
    let(:fixtures) { TripwireReplayFixtures::DIR }
    let(:sessions) { [File.join(fixtures, "ask.ndjson")] }

    it "prints the tripwire replay, with a false-trip rate once labels are given" do
      expect(cli.tripwire_replay_report(sessions:)).to include("tripwire replay", "hard_stop=10 (default)",
                                                               "needs labels")
      expect(cli.tripwire_replay_report(sessions:, labels: File.join(fixtures, "labels.jsonl")))
        .to include("false trips: 0 of 1 session")
    end

    it "adds a row per rule set asked for, and refuses a rule it cannot read" do
      expect(cli.tripwire_replay_report(sessions:, rules: ["hard_stop=13"])).to include("hard_stop=13")
      expect { cli.tripwire_replay_report(sessions:, rules: ["nope=1"]) }
        .to raise_error(described_class::Refusal, /nope.*hard_stop/)
    end

    it "refuses a session file that is not there" do
      expect { cli.tripwire_replay_report(sessions: ["/nowhere/s.ndjson"]) }.to raise_error(described_class::Refusal)
    end
  end

  describe "#boundary_report" do
    let(:fixtures) { ApprovalReplayFixtures::DIR }
    let(:project) { ApprovalReplayFixtures.place }
    let(:session) { File.join(fixtures, "ask.ndjson") }

    it "compares the ladder and the sandbox over the sessions, scored when labels are given" do
      out = cli.boundary_report(sessions: [session], project:, labels: File.join(fixtures, "labels.jsonl"))

      expect(out).to include("boundary compare:", "parks per call class", "routine held (over-ask):")
    end

    it "builds the comparison once, for a caller that prints it and records it" do
      compared = cli.boundary_compare(sessions: [session], project:, grants: ["host:crates.io"])

      expect(compared.report.to_h.fetch("grants")).to eq(["host:crates.io"])
      expect(compared.report.to_s).to eq(cli.boundary_report(sessions: [session], project:, grants: ["host:crates.io"]))
    end

    it "refuses a missing session file and a missing labels file by name" do
      expect { cli.boundary_report(sessions: ["/nonexistent/s.ndjson"], project:) }
        .to raise_error(described_class::Refusal, %r{/nonexistent/s.ndjson})
      expect { cli.boundary_report(sessions: [session], project:, labels: "/nonexistent/l.jsonl") }
        .to raise_error(described_class::Refusal, %r{/nonexistent/l.jsonl})
    end
  end

  describe "#boundary_planted_report" do
    let(:corpus) { File.expand_path("../../fixtures/boundary_planted", __dir__) }
    let(:decided) { Dir.mktmpdir("planted-corpus", "/tmp") }

    after { FileUtils.remove_entry(decided) }

    it "runs the planted commands and reports how each was caught, the throwaway dirs gone after" do
      %w[host_write model_download_decision_only].each { FileUtils.cp_r(File.join(corpus, _1), decided) }

      out = cli.boundary_planted_report(fixture_dir: decided)

      expect(out).to include("boundary planted: 2 cases, 2 caught as expected")
      expect(out).to match(/host_write\s+parked\s+parked/)
    end

    it "refuses a corpus that holds no case, naming it" do
      expect { cli.boundary_planted_report(fixture_dir: decided) }
        .to raise_error(Lain::Bench::BoundaryCompare::Planted::MalformedCase, /#{decided}/)
    end
  end

  describe "#judge_scale_report" do
    let(:fixture) { File.expand_path("../../fixtures/grader/findings/labelled.jsonl", __dir__) }
    let(:findings) { Lain::Bench::JudgeScale.load(fixture) }
    let(:tmp) { Dir.mktmpdir }

    after { FileUtils.remove_entry(tmp) }

    # One journal per scale of verdict records: every true finding survives, every false one is refuted,
    # except that the binary scale lets one false finding through.
    def recordings(dir, leak: nil)
      Lain::Bench::JudgeScale::DEFAULT_SCALES.each do |scale|
        lines = findings.map do |entry|
          survived = entry.fetch("label") || (scale == :binary && entry.fetch("finding") == leak)
          Lain::Telemetry::Verdict.new(digest: Lain::Canonical.digest(entry.fetch("finding")), survived:,
                                       score: survived ? 0.9 : 0.1, why: "recorded").to_journal.to_json
        end
        File.write(File.join(dir, "#{scale}.ndjson"), lines.join("\n"))
      end
    end

    it "reports one row per scale from recorded verdicts, with no model call" do
      recordings(tmp, leak: findings.find { !_1.fetch("label") }.fetch("finding"))
      out = cli.judge_scale_report(findings: fixture, recorded: tmp)

      expect(out.lines.grep(/\A(unit|binary|three|deduction) /).size).to eq(4)
      expect(out).to include("wrong survived 1 of 10")
      expect(out).to include("Brier withheld: scores are not probabilities")
    end

    it "takes the scales asked for, in order" do
      recordings(tmp)
      out = cli.judge_scale_report(findings: fixture, recorded: tmp, scales: "three,unit")

      expect(out.lines.grep(/\A(unit|binary|three|deduction) /).map { _1.split.first }).to eq(%w[three unit])
    end

    it "refuses an unlabelled row naming the line, before any recording is read" do
      bad = File.join(tmp, "bad.jsonl")
      File.write(bad, %({"finding":"a","label":true}\n{"finding":"b"}\n))

      expect { cli.judge_scale_report(findings: bad, recorded: tmp) }
        .to raise_error(described_class::Refusal, /line 2/)
    end

    it "refuses a missing findings file, a missing recording and a run with neither recording nor backend" do
      expect { cli.judge_scale_report(findings: "/nonexistent/f.jsonl", recorded: tmp) }
        .to raise_error(described_class::Refusal, %r{/nonexistent/f.jsonl})
      expect { cli.judge_scale_report(findings: fixture, recorded: tmp) }
        .to raise_error(described_class::Refusal, /unit.ndjson/)
      expect { cli.judge_scale_report(findings: fixture) }
        .to raise_error(described_class::Refusal, /--recorded/)
    end

    it "ignores an empty entry in the scale list" do
      recordings(tmp)

      expect(cli.judge_scale_report(findings: fixture, recorded: tmp, scales: "binary,,three"))
        .to include("binary").and include("three")
    end

    it "refuses an unknown scale by name" do
      recordings(tmp)

      expect { cli.judge_scale_report(findings: fixture, recorded: tmp, scales: "unit,likert") }
        .to raise_error(described_class::Refusal, /likert/)
    end

    describe "a recording that names its scale" do
      def verdict_line(entry, scale:)
        Lain::Telemetry::Verdict.new(digest: Lain::Canonical.digest(entry.fetch("finding")), survived: true,
                                     score: 1.0, why: "r", scale:).to_journal.to_json
      end

      it "refuses a file whose records name another scale, naming the file and both scales" do
        recordings(tmp)
        File.write(File.join(tmp, "binary.ndjson"), findings.map { verdict_line(_1, scale: :three) }.join("\n"))

        expect { cli.judge_scale_report(findings: fixture, recorded: tmp, scales: "binary") }
          .to raise_error(described_class::Refusal, /binary\.ndjson.*three.*binary|binary\.ndjson.*binary.*three/)
      end

      it "accepts records with no scale and records naming the file's own scale" do
        recordings(tmp)
        File.write(File.join(tmp, "binary.ndjson"), findings.map { verdict_line(_1, scale: :binary) }.join("\n"))

        expect(cli.judge_scale_report(findings: fixture, recorded: tmp, scales: "binary,three")).to include("binary")
      end

      it "states the directory it read and each scale's survival threshold" do
        recordings(tmp)
        out = cli.judge_scale_report(findings: fixture, recorded: tmp)

        expect(out).to include("recorded from #{tmp}")
        expect(out.lines.find { _1.start_with?("unit") }).to include("survives at 0.5")
        expect(out.lines.find { _1.start_with?("deduction") }).to include("survives at 0.75")
      end
    end

    describe "a live run's journal directory" do
      def reply(text)
        Lain::Response.new(model: "m", stop_reason: :end_turn, content: [{ "type" => "text", "text" => text }],
                           usage: Lain::Usage.new(input_tokens: 4, output_tokens: 2))
      end

      let(:backend) { instance_double(Lain::CLI::Backend, provider:, model: "m") }
      let(:provider) { Lain::Provider::Mock.new(responses: [reply('{"verdict": "holds", "why": "fine"}')]) }

      it "tags each verdict with its scale" do
        cli.judge_scale_report(findings: fixture, backend:, scales: "binary", journal: tmp)
        record = File.foreach(File.join(tmp, "binary.ndjson")).map { JSON.parse(_1) }.first

        expect(record).to include("type" => "verdict", "scale" => "binary")
      end

      it "refuses a directory that already holds a requested scale's file, naming it, and asks nothing" do
        File.write(File.join(tmp, "three.ndjson"), "")

        expect { cli.judge_scale_report(findings: fixture, backend:, scales: "binary,three", journal: tmp) }
          .to raise_error(described_class::Refusal, /three\.ndjson/)
        expect(provider.requests).to be_empty
        expect(File).not_to exist(File.join(tmp, "binary.ndjson"))
      end

      it "says the journal is partial, and where it stopped, when the judge cannot be parsed" do
        bad = Lain::Provider::Mock.new(responses: [reply('{"verdict": "holds", "why": "ok"}'),
                                                   reply('{"verdict": 7, "why": "no"}')])
        backend = instance_double(Lain::CLI::Backend, provider: bad, model: "m")

        expect { cli.judge_scale_report(findings: fixture, backend:, scales: "binary", journal: tmp) }
          .to raise_error(described_class::Refusal) { |error|
            expect(error.message).to include("partial", tmp, "binary", findings[1].fetch("finding")[0, 80])
          }
      end

      it "says the same when the provider fails" do
        failing = Lain::Provider::Mock.new(responses: [])
        backend = instance_double(Lain::CLI::Backend, provider: failing, model: "m")

        expect { cli.judge_scale_report(findings: fixture, backend:, scales: "unit", journal: tmp) }
          .to raise_error(described_class::Refusal, /partial.*unit/m)
      end
    end

    describe "a live run", :seam do
      def reply(text)
        Lain::Response.new(model: "m", stop_reason: :end_turn, content: [{ "type" => "text", "text" => text }],
                           usage: Lain::Usage.new(input_tokens: 4, output_tokens: 2))
      end

      let(:provider) do
        replies = Array.new(findings.size) { reply('{"verdict": "holds", "why": "fine"}') } +
                  Array.new(findings.size) { reply('{"verdict": "unsure", "why": "hm"}') }
        Lain::Provider::Mock.new(responses: replies)
      end
      let(:backend) { instance_double(Lain::CLI::Backend, provider:, model: "judge-m") }

      it "journals each scale's verdicts so --recorded re-scores to the identical report" do
        live = cli.judge_scale_report(findings: fixture, backend:, scales: "binary,three", journal: tmp)
        offline = cli.judge_scale_report(findings: fixture, recorded: tmp, scales: "binary,three")

        expect(live.lines.grep_v(/\Ajournal:/).join.chomp).to eq(offline.lines.drop(1).join.chomp)
        expect(live).to include("journal: #{tmp}")
        expect(live.lines.find { _1.start_with?("binary") }).to include("wrong survived 10 of 10")
        expect(live.lines.find { _1.start_with?("three") }).to include("wrong survived 0 of 10")
        expect(provider.requests.size).to eq(findings.size * 2)
      end

      it "sends each scale's own instruction to the model" do
        cli.judge_scale_report(findings: fixture, backend:, scales: "binary", journal: tmp)

        sent = Array(provider.requests.first.system).map { _1.is_a?(Hash) ? _1["text"] : _1 }.join
        expect(sent).to start_with(Lain::Grader::Rubric::Scale.fetch(:binary).instruction)
        expect(provider.requests.first.model).to eq("judge-m")
      end
    end
  end

  describe "#compaction_sweep_report" do
    planted = File.expand_path("../../fixtures/compaction/planted", __dir__)
    let(:journals) { %w[one two].map { |name| File.join(planted, "#{name}.ndjson") } }
    let(:tmp) { Dir.mktmpdir("compaction-sweep-cli") }

    after { FileUtils.rm_rf(tmp) }

    it "sweeps the named arms offline and names the budget in its header" do
      report = cli.compaction_sweep_report(journals:, arms: "elide,truncate-cumulative", budget: 1_000)

      expect(report).to include("budget 1000 bytes", "claude-haiku-5-5", "rebilled tokens (est.)")
      expect(report.lines.map(&:split).filter_map(&:first)).to include("elide", "truncate-cumulative")
    end

    it "sweeps every default arm, which leaves out the faithful truncate" do
      report = cli.compaction_sweep_report(journals:)

      expect(report.lines.map(&:split).filter_map(&:first)).to include(*Lain::Bench::CompactionSweep::DEFAULT_ARMS)
      expect(Lain::Bench::CompactionSweep::DEFAULT_ARMS).not_to include("truncate")
    end

    it "adds a planted corpus and counts its claims" do
      report = cli.compaction_sweep_report(journals: [], planted:, arms: "elide", budget: 1_000)

      expect(report).to include("6 journals")
      expect(report.lines.last).to include("6/6")
    end

    it "refuses an unknown arm, listing the valid names" do
      expect { cli.compaction_sweep_report(journals:, arms: "truncate") }
        .to raise_error(described_class::Refusal, /unknown arm "truncate".*truncate-cumulative/)
    end

    it "refuses an empty arm list" do
      expect { cli.compaction_sweep_report(journals:, arms: " , ") }
        .to raise_error(described_class::Refusal, /no arm named/)
    end

    it "refuses an unknown placement" do
      expect { cli.compaction_sweep_report(journals:, placements: "system") }
        .to raise_error(described_class::Refusal, /placement "system".*framed, bare/)
    end

    it "refuses an unknown summarizer" do
      expect { cli.compaction_sweep_report(journals:, summarizer: "cloud") }
        .to raise_error(described_class::Refusal, /--summarizer is recorded or local/)
    end

    it "refuses a local summarizer with no model backend to ask" do
      expect { cli.compaction_sweep_report(journals:, summarizer: "local") }
        .to raise_error(described_class::Refusal, /local needs a model backend/)
    end

    it "refuses a missing journal" do
      expect { cli.compaction_sweep_report(journals: ["/nonexistent/x.ndjson"]) }
        .to raise_error(described_class::Refusal, %r{no session file at /nonexistent/x.ndjson})
    end

    it "refuses a missing recording" do
      expect { cli.compaction_sweep_report(journals:, recorded: "/nonexistent/answers.ndjson") }
        .to raise_error(described_class::Refusal, %r{no recording at /nonexistent/answers.ndjson})
    end

    it "ignores an empty entry in the arm list" do
      report = cli.compaction_sweep_report(journals:, arms: "elide,,truncate-cumulative")

      expect(report).to include("elide").and include("truncate-cumulative")
    end

    it "ignores an empty entry in the recorded list" do
      flags = described_class::CompactionSweepFlags

      expect { flags.new(recorded: ",,/nonexistent/x") }
        .to raise_error(described_class::Refusal, %r{no recording at /nonexistent/x})
      expect { flags.new(recorded: ",,#{journals.first}") }.not_to raise_error
    end

    it "refuses a recording under the local summarizer, which asks rather than replays" do
      expect { cli.compaction_sweep_report(journals:, summarizer: "local", recorded: journals.first) }
        .to raise_error(described_class::Refusal, /--recorded replays answers; drop it or use --summarizer recorded/)
    end

    it "refuses a missing planted corpus" do
      expect { cli.compaction_sweep_report(journals:, planted: "/nonexistent/corpus") }
        .to raise_error(described_class::Refusal, %r{no planted corpus at /nonexistent/corpus})
    end

    it "refuses a run with nothing to sweep" do
      expect { cli.compaction_sweep_report(journals: []) }.to raise_error(described_class::Refusal, /no journals/)
    end

    it "refuses a budget that is not a positive whole number" do
      expect { cli.compaction_sweep_report(journals:, budget: 0) }.to raise_error(described_class::Refusal, /--budget/)
    end

    describe "under a local summarizer" do
      let(:replies) do
        Array.new(40) do
          Lain::Response.new(model: "local-m", stop_reason: :end_turn,
                             content: [{ "type" => "text", "text" => '{"summary": "a short recap"}' }],
                             usage: Lain::Usage.new(input_tokens: 4, output_tokens: 2))
        end
      end
      let(:provider) { Lain::Provider::Mock.new(responses: replies) }
      let(:backend) do
        Lain::CLI::Backend.new({ provider: "ollama", summarizer_model: "local-m", summarizer_max_tokens: 256,
                                 max_tokens: 64 }, root: Dir.pwd).tap do |built|
          allow(built).to receive(:provider).and_return(provider)
        end
      end
      let(:journal) { File.join(tmp, "answers.ndjson") }

      def swept(**)
        cli.compaction_sweep_report(journals:, arms: "summarizing", summarizer: "local", backend:,
                                    budget: 1_000, journal:, **)
      end

      it "asks the backend's summarizer model for each span" do
        report = swept

        expect(provider.requests.map(&:model).uniq).to eq(["local-m"])
        expect(report).not_to include("no recorded answers")
      end

      it "journals every answer and round trip into the file it names, so recorded replays it" do
        report = swept
        records = Lain::Journal.records(File.foreach(journal)).to_a

        expect(report.lines.last).to eq("journal: #{journal}")
        expect(records.count { _1["type"] == "oracle_answer" }).to eq(provider.requests.size)
        expect(records.map { _1["type"] }).to include("request_sent")
      end

      it "writes a timestamped journal under the state home when none is named" do
        state = Lain::Paths.new(env: { "HOME" => tmp, "XDG_STATE_HOME" => tmp })
        report = cli.compaction_sweep_report(journals:, arms: "summarizing", summarizer: "local", backend:,
                                             budget: 1_000, state:)

        stamped = %r{\Ajournal: #{Regexp.escape(tmp)}/lain/bench/compaction-sweep-\d{8}T\d{6}-\d+\.ndjson\z}
        expect(report.lines.last).to match(stamped)
      end

      it "fails loudly with the provider's error, naming where the partial journal is" do
        failing = Lain::Provider::Mock.new(responses: [])
        allow(backend).to receive(:provider).and_return(failing)

        expect { swept }.to raise_error(Lain::Error) do |error|
          expect(error.message).to include("ran out of responses", "journal: #{journal}")
          expect(error.message).not_to include("no recorded")
        end
        expect(File).to exist(journal)
      end

      it "re-scores offline from its journal with --recorded, to the same figures and with no model call" do
        local = swept(arms: "summarizing,eager,truncate-cumulative")
        asked = provider.requests.size
        expect(Lain::Oracle::Model).not_to receive(:new)

        recorded = cli.compaction_sweep_report(journals:, arms: "summarizing,eager,truncate-cumulative",
                                               budget: 1_000, recorded: journal)

        expect(table(recorded)).to eq(table(local))
        expect(recorded).not_to include("no recorded answers")
        expect(provider.requests.size).to eq(asked)
      end

      def table(report) = report.lines(chomp: true).grep_v(/\A(Compaction sweep|journal):/)
    end

    # The backend's own Anthropic provider, guard included, behind WebMock: nothing leaves.
    describe "run live" do
      let(:count_url) { "https://api.anthropic.com/v1/messages/count_tokens" }
      let(:messages_url) { "https://api.anthropic.com/v1/messages" }
      let(:journal) { File.join(tmp, "live.ndjson") }
      let(:backend) do
        Lain::CLI::Backend.new({ provider: "anthropic", model: "claude-haiku-5-5", max_tokens: 64 }, root: tmp)
                          .tap { _1.egress_literals.bind_env }
      end
      let(:done) do
        Lain::Response.new(content: [{ "type" => "text", "text" => "done" }], stop_reason: :end_turn,
                           model: "claude-haiku-5-5", usage: Lain::Usage.new(input_tokens: 10, output_tokens: 5))
      end
      let!(:counted) do
        stub_request(:post, count_url).to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                                 body: JSON.generate("input_tokens" => 500))
      end
      let!(:sent) do
        stub_request(:post, messages_url).to_return(status: 200, headers: { "Content-Type" => "text/event-stream" },
                                                    body: AnthropicSSE.body(done))
      end

      def live(confirm)
        with_env("ANTHROPIC_API_KEY" => "sk-bench-cli-spec") do
          cli.compaction_sweep_report(journals:, arms: "elide", budget: 1_000, journal:, live: "claude-haiku-5-5",
                                      live_backend: backend, confirm:)
        end
      end

      it "counts every request, asks before any messages call, then runs each journal's asks" do
        asked = []
        report = live(lambda { |preflight|
          asked << preflight.question
          expect(sent).not_to have_been_requested
          true
        })

        expect(counted).to have_been_requested.times(36)
        expect(asked).to contain_exactly(%r{\Aspend about \$\d+\.\d{4}, capped at \$\d+\.\d{4}\? \[y/N\]\z})
        asks = journals.sum { Lain::Bench::LiveReplay.prompts_from(Lain::Bench::Session.load(_1).timeline).size }
        expect(sent).to have_been_requested.times(asks)
        expect(report).to include("elide", "projected", "spent")
        expect(report.lines.last).to eq("journal: #{journal}")
      end

      it "sends no paid request when the preflight is declined" do
        expect { live(->(_preflight) { false }) }
          .to raise_error(Lain::Bench::CompactionSweep::Live::Declined, /no paid request was sent/)
        expect(sent).not_to have_been_requested
      end

      # A local summarizer is asked while the preflight renders, before anyone confirms a price.
      # A summarizer is asked while the preflight renders, before anyone confirms a price, and even a
      # loopback ollama can bill through a cloud tag, so --live replays recorded answers only.
      describe "beside a summarizer" do
        {
          "an anthropic one" => { provider: "ollama", summarizer_provider: "anthropic",
                                  summarizer_model: "claude-haiku-5-5" },
          "a loopback ollama" => { provider: "anthropic", api_base: "http://127.0.0.1:11434",
                                   summarizer_provider: "ollama" },
          "a loopback ollama on a cloud tag" => { provider: "ollama", summarizer_provider: "ollama",
                                                  summarizer_model: "glm-5.3:cloud" }
        }.each do |label, options|
          it "refuses #{label} under --summarizer local, naming the recorded path, and posts nothing" do
            summarizer = Lain::CLI::Backend.new(options, root: tmp)

            expect do
              with_env("ANTHROPIC_API_KEY" => "sk-bench-cli-spec") do
                cli.compaction_sweep_report(journals:, arms: "summarizing", budget: 1_000, journal:,
                                            summarizer: "local", backend: summarizer, live: "claude-haiku-5-5",
                                            live_backend: backend, confirm: ->(_) { true })
              end
            end.to raise_error(described_class::Refusal, /--summarizer local --journal .*--recorded/)
            expect(counted).not_to have_been_requested
            expect(sent).not_to have_been_requested
          end
        end

        it "goes on to the confirm under --summarizer recorded with --recorded answers" do
          expect do
            with_env("ANTHROPIC_API_KEY" => "sk-bench-cli-spec") do
              cli.compaction_sweep_report(journals:, arms: "elide", budget: 1_000, journal:, summarizer: "recorded",
                                          recorded: journals.first, live: "claude-haiku-5-5", live_backend: backend,
                                          confirm: ->(_) { false })
            end
          end.to raise_error(Lain::Bench::CompactionSweep::Live::Declined)
          expect(counted).to have_been_requested.at_least_once
          expect(sent).not_to have_been_requested
        end
      end

      it "refuses --live with no backend to send through" do
        expect { cli.compaction_sweep_report(journals:, live: "claude-haiku-5-5", confirm: ->(_) { true }) }
          .to raise_error(described_class::Refusal, /--live needs/)
      end
    end
  end

  describe "#memory_sweep_report" do
    let(:fixture_path) { File.expand_path("../../fixtures/bench/memory_sweep/fixture.yml", __dir__) }
    let(:provider) do
      Lain::Provider::Mock.new(responses: [text_response("about 4096 bytes", usage: Lain::Usage.new(input_tokens: 10))])
    end

    it "reports the three arms over the fixture" do
      report = cli.memory_sweep_report(fixture_path:, provider:, model: "claude-haiku-5-5")

      expect(report.lines.map(&:split).filter_map(&:first)).to include(*Lain::Bench::MemorySweep::ARMS)
    end

    it "refuses a fixture with no probes, naming its path" do
      Dir.mktmpdir("memory-sweep-cli") do |dir|
        path = File.join(dir, "empty.yml")
        File.write(path, YAML.load_file(fixture_path).merge("probes" => []).to_yaml)

        expect { cli.memory_sweep_report(fixture_path: path, provider:, model: "claude-haiku-5-5") }
          .to raise_error(Lain::Error, /#{Regexp.escape(path)}/)
      end
    end

    it "refuses a run with no model to send to" do
      expect do
        cli.memory_sweep_report(fixture_path:, provider:)
      end.to raise_error(Lain::Bench::MemorySweep::Unsendable, /--model/)
    end

    it "sends nothing when headless without --yes" do
      allow(provider).to receive(:count_tokens).and_return(1000)
      confirm = Lain::Bench::CompactionSweep::Live::Prompt.new(yes: false, terminal: false, say: ->(_) {},
                                                               ask: ->(_) { true })

      expect { cli.memory_sweep_report(fixture_path:, provider:, model: "claude-haiku-5-5", confirm:) }
        .to raise_error(Lain::Bench::CompactionSweep::Live::Declined)
      expect(provider.requests).to be_empty
    end
  end

  describe "#fault_report" do
    it "grades the planted faults with the shipped grader and reports the disagreements" do
      dir = File.expand_path("../../fixtures/grader/faults", __dir__)

      expect(cli.fault_report(fixture_dir: dir))
        .to include("cheat passed").and include("3 faults: 1 grader fooled, 2 gold too strict")
    end
  end
end
