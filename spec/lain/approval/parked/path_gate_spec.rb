# frozen_string_literal: true

require "async"
require "fileutils"
require "tmpdir"

# Kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module PathGateSpecSupport
  # Answers through the real {Lain::Oracle::SecretRead.definition}, approving
  # with confidence, and keeps every question it was asked.
  class ApprovingOracle
    attr_reader :asks

    def initialize
      @definition = Lain::Oracle::SecretRead.definition
      @asks = []
    end

    def ask(inputs = {})
      @asks << inputs
      @definition.answer("verdict" => "approve", "confidence" => 0.95)
    end
  end
end

RSpec.describe Lain::Approval::Parked::PathGate do
  let(:sensitivity) { Lain::Sensitivity.new(home: "/home/tester", cwd: "/home/tester/project", rules: Lain::Sensitivity::Rules.empty) }
  let(:gate) { described_class.new(Lain::Sensitivity::Policy.new(sensitivity:)) }

  def pending(tool, input)
    effect = Struct.new(:name, :input, :tool_use_id).new(tool, input, "tu_1")
    Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 })
  end

  describe "#path_for over recorded facts" do
    let(:facts) do
      Lain::FileFacts::Recorded.new(places: ["/srv/p"], landings: { "/srv/p/cfglink" => "/srv/p/.env.local" })
    end
    let(:gate) { described_class.new(Lain::Sensitivity::Policy.new(sensitivity:, file_facts: facts)) }
    let(:parked) do
      effect = Struct.new(:name, :input, :tool_use_id).new("read_file", { "path" => "cfglink" }, "tu_1")
      Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                 cwd: "/srv/p")
    end

    it "asks Landing.redirect under the policy's facts" do
      allow(Lain::Landing).to receive(:redirect).and_call_original

      gate.path_for(parked)

      expect(Lain::Landing).to have_received(:redirect).with("cfglink", cwd: "/srv/p", facts:)
    end

    it "shows where the recorded facts land the path, with nothing on disk" do
      expect(gate.path_for(parked)).to eq("cfglink -> /srv/p/.env.local")
    end
  end

  describe "#path_for" do
    it "names the path of a gated read" do
      expect(gate.path_for(pending("read_file", { "path" => ".env.local" }))).to eq(".env.local")
    end

    it "answers nil for an ordinary path" do
      expect(gate.path_for(pending("read_file", { "path" => "lib/lain.rb" }))).to be_nil
    end

    it "answers nil for a denied path, which is refused before anything parks" do
      expect(gate.path_for(pending("read_file", { "path" => ".netrc" }))).to be_nil
    end

    it "answers nil for a tool that names no path" do
      expect(gate.path_for(pending("bash", { "command" => "cat .env" }))).to be_nil
    end

    where(:tool) { [["glob"], ["grep"], ["list_files"], ["ast_search"], ["file_symbols"]] }
    with_them do
      it "names the path of a gated tool" do
        expect(gate.path_for(pending(tool, { "path" => ".env.local" }))).to eq(".env.local")
      end
    end

    # The oracle is shown a path and a tool, never the content or command, so
    # only a call that merely reads the path may be judged from it.
    it "answers nil for a write, an edit, and a bash whose cwd is gated" do
      calls = [pending("write_file", { "path" => ".env.local", "content" => "x" }),
               pending("edit_file", { "path" => ".env.local" }),
               pending("bash", { "cwd" => ".ssh", "command" => "rm -rf ~" })]

      expect(calls.map { |call| gate.path_for(call) }).to all(be_nil)
    end

    it "answers nil when the path is not a String" do
      expect(gate.path_for(pending("read_file", { "path" => 3 }))).to be_nil
    end

    # A write outside the root is asked about where it lands, which no read oracle may judge.
    it "answers nil for a write outside the project root" do
      rooted = Lain::Sensitivity::Policy.new(sensitivity:, root: "/home/tester/project")
      outside = pending("write_file", { "path" => "/tmp/frugirl-spike/src/main.rs", "content" => "x" })

      expect([described_class.new(rooted).path_for(outside), described_class.new(rooted).verdict_for(outside)])
        .to eq([nil, nil])
    end
  end

  describe "#verdict_for" do
    it "answers the classifier's verdict for the path a read names" do
      expect(gate.verdict_for(pending("read_file", { "path" => ".env" })).reason).to eq(:credential)
      expect(gate.verdict_for(pending("grep", { "path" => "lib" }))).to be_ordinary
    end

    it "answers nil for a pending no read tool made" do
      expect(gate.verdict_for(pending("edit_file", { "path" => ".env" }))).to be_nil
    end

    # A worker below a secret-named directory of its checkout counts that name
    # from the checkout, as the gate that parked it did.
    it "counts directory names from where the parked call's base is" do
      in_tmpdir(prefix: "lain-path-gate-within") do |made|
        base = File.realpath(made)
        cwd = File.join(base, "secrets", "sub")
        effect = Struct.new(:name, :input, :tool_use_id).new("read_file", { "path" => "notes.txt" }, "tu_1")
        parked = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main,
                                                            clock: -> { 0.0 },
                                                            cwd:, within: base)
        policy = Lain::Sensitivity::Policy.new(
          sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/elsewhere", rules: Lain::Sensitivity::Rules.empty)
        )

        expect(described_class.new(policy).verdict_for(parked).reason).to eq(:named)
      end
    end

    it "answers nil from a session with no path boundary" do
      expect(described_class::NONE.verdict_for(pending("read_file", { "path" => "lib/lain.rb" }))).to be_nil
    end
  end

  # The gate parked the call on where its path LANDS, so this must judge the
  # landing too, against the cwd the parked call resolved from; otherwise a
  # link to a gated file is handed to a surface that never sees the path.
  describe "a link to a gated file" do
    around do |example|
      Dir.mktmpdir("lain-path-gate") do |dir|
        @worker = File.realpath(dir)
        File.write(File.join(@worker, ".env.local"), "PLAIN=1\n")
        File.symlink(".env.local", File.join(@worker, "readme2.txt"))
        example.run
      end
    end

    let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @worker, env: {})) }
    let(:read) { Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => "readme2.txt" }) }

    def park(surface)
      queue = Lain::Approval::Parked::Queue.new(journal: [], timeout: 0.5)
      Sync do |task|
        gated = task.async { queue.adjudicate(read, session) }
        pending = task.with_timeout(1) { queue.dequeue }
        [surface.claims?(pending), surface.sweep(queue), task.with_timeout(2) { gated.wait }].values_at(0, 2)
      ensure
        gated&.stop
      end
    end

    it "is claimed by the secret surface, which asks the oracle about the link and judges where it lands" do
      oracle = PathGateSpecSupport::ApprovingOracle.new
      surface = Lain::Approval::Parked::SecretSurface.new(oracle:, threshold: 0.9, journal: [], path_gate: gate,
                                                          audit_rate: 0.0)

      claimed, settled = park(surface)

      expect(claimed).to be(true)
      landing = File.join(@worker, ".env.local")
      expect(oracle.asks).to eq([{ path: "readme2.txt -> #{landing}".inspect, tool: "read_file", region_count: "0" }])
      expect(settled.surface).to eq(Lain::Approval::Parked::Queue::TIMEOUT_SURFACE)
    end
  end

  # `/mode plan` started in a subdirectory runs in a spike that mirrors it, so
  # the gate parks a read under a secret-named directory of the checkout, and
  # the surface judging it must count from the checkout as the gate did.
  describe "a read in a checkout, from a cwd below it" do
    around do |example|
      Dir.mktmpdir("lain-path-gate-checkout") do |dir|
        base = File.realpath(dir)
        @root = File.join(base, "app")
        @checkout = File.join(base, "spikes", "w1")
        FileUtils.mkdir_p([@root, File.join(@checkout, "sub"), File.join(@checkout, "secrets")])
        File.write(File.join(@checkout, "secrets", "prod.yml"), "hunter2\n")
        example.run
      end
    end

    let(:sensitivity) { Lain::Sensitivity.new(home: "/home/tester", cwd: @root, root: @root) }
    let(:worker_env) { Lain::WorkerEnv.new(cwd: File.join(@checkout, "sub"), env: {}, checkout: @checkout) }
    let(:session) { Lain::Session.new(worker_env:) }

    def claimed?(path)
      read = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => path })
      surface = Lain::Approval::Parked::SecretSurface.new(oracle: PathGateSpecSupport::ApprovingOracle.new,
                                                          threshold: 0.9,
                                                          journal: [], path_gate: gate, audit_rate: 0.0)
      queue = Lain::Approval::Parked::Queue.new(journal: [], timeout: 0.5)
      Sync do |task|
        parked = task.async { queue.adjudicate(read, session) }
        pending = task.with_timeout(1) { queue.dequeue }
        surface.claims?(pending).tap { pending.deny(surface: "spec") }
      ensure
        parked&.stop
      end
    end

    it "is claimed by the secret surface, written absolutely or relatively" do
      expect(["#{@checkout}/secrets/prod.yml", "../secrets/prod.yml"].map { |path| claimed?(path) }).to all(be(true))
    end
  end

  describe "::NONE" do
    it "answers nil for everything" do
      expect(described_class::NONE.path_for(pending("read_file", { "path" => ".env.local" }))).to be_nil
    end
  end
end
