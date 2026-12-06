# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require "stringio"
require "tmpdir"

# A parked call's records are written from two fibers: the requester's, which carries the call, and the
# answering surface's, which does not. Every one must still name the same call, through the real runner,
# queue, gate and journal.
RSpec.describe "the call id on a call's journal records", :seam do
  let(:io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io:) }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal:) }
  let(:runs) { [] }
  let(:tool) do
    seen = runs
    Class.new(Lain::Tool) do
      def name = "dangerous"
      def description = "the dangerous tool"
      def requires_approval? = true
      def input_schema = { type: :object, properties: { text: { type: :string } }, required: [] }
      define_method(:perform) { |input, _invocation| (seen << input) && Lain::Tool::Result.ok("ran") }
    end.new
  end
  let(:toolset) { Lain::Toolset.new([tool]) }

  def response(id)
    use = { "type" => "tool_use", "id" => id, "name" => "dangerous", "input" => { "text" => "x" } }
    Lain::Response.new(content: [use], stop_reason: :tool_use)
  end

  def run_parked(id, head: "parent-head", origin: Lain::CallContext::Origin::MAIN)
    gate = Lain::Middleware::Gate.new(policy: asking_ladder(queue, tools: toolset, journal:))
    runner = Lain::Agent::ToolRunner.new(handler: Lain::Effect::Handler::Live.new, toolset:, origin:, head: -> { head },
                                         middleware: Lain::Middleware::Stack.new([gate]))
    Sync do |task|
      run = task.async { runner.run(response(id), context: nil) }
      task.async { queue.dequeue.approve(surface: "tty") }.wait
      run.wait
    end
  end

  def records = Lain::Journal.records(io.string.lines).to_a

  def parks_of(id) = records.select { _1["type"] == "park" && _1.dig("subject", "tool_use_id") == id }

  def answers_to(parks)
    records.select { _1["type"] == "answer" && parks.map { |park| park["park_id"] }.include?(_1["park_id"]) }
  end

  it "names one call id in the call's park, no spawn, and answers it by the park's id" do
    run_parked("tu_a")
    parks = parks_of("tu_a")

    expect(parks.map { _1.dig("subject", "call_id") }.compact.uniq.size).to eq(1)
    expect(parks).to all(satisfy { |record| !record.key?("spawn") })
    expect(answers_to(parks).size).to eq(1)
  end

  it "separates a parent's call from a child's call that repeats its tool_use_id" do
    run_parked("ollama-tool-0")
    child = Lain::CallContext::Origin.child(requester: "kid", spawn: "spawn-digest")
    run_parked("ollama-tool-0", head: "child-head", origin: child)
    parks = parks_of("ollama-tool-0")

    expect(parks.map { _1.dig("subject", "call_id") }.uniq.size).to eq(2)
    expect(parks.map { _1["spawn"] }).to eq([nil, "spawn-digest"])
    expect(answers_to(parks).size).to eq(2)
  end

  describe "one parked bash call run contained" do
    around do |example|
      Dir.mktmpdir("stamp") do |dir|
        @root = File.realpath(dir)
        system(SeedRepo::SCRUB, "git", "init", "-q", @root, exception: true)
        FileUtils.mkdir_p(File.join(@root, "tmp"))
        File.write(File.join(@root, ".env"), "API_TOKEN=ghp_#{SecureRandom.alphanumeric(36)}\n")
        example.run
      end
    end

    let(:fence) { Lain::Confine::Bwrap.fence_binary }
    let(:fresh) { Lain::Shell::Executable::Fresh.for_lineage([]) }
    let(:policy) { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: Dir.home, cwd: @root)) }
    let(:taint) { Lain::Sensitivity::Taint.new }
    let(:known) { Struct.new(:known) { def for_reads(_context) = known }.new([]) }
    let(:box) do
      masks = Lain::Confine::MaskList.new(root: @root, policy: -> { policy }, taint: -> { taint })
      probe = Lain::Confine::Probe.new(fence:, journal:)
      Lain::Confine::Sandbox.new(root: @root, home: Dir.home, masks:, probe:, fence:, journal:, workspace: true,
                                 tmpdir: File.join(@root, "tmp"), fresh:, taint: -> { taint }, secrets: -> { known })
    end
    let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 30, containment: box.containment) }
    let(:bash) do
      resolver = Lain::Shell::Executable::Resolver.new(root: @root, fresh:)
      exec = box.wrap(Lain::Exec::Local.new, requirer: "spec")
      Lain::Tools::Bash.new(exec:, journal:, resolver:, verdict: Lain::Shell::Verdict.new(home: Dir.home))
    end
    let(:toolset) { Lain::Toolset.new([bash]) }
    let(:runner) do
      scan = Lain::Approval::Disclosure::Scanner.over(policy)
      ladder = asking_ladder(queue, tools: toolset, journal:)
      layers = [Lain::Middleware::ParsedCommand.new(home: Dir.home, scan:), Lain::Middleware::Gate.new(policy: ladder)]
      Lain::Agent::ToolRunner.new(handler: Lain::Effect::Handler::Live.new, toolset:, display: journal,
                                  middleware: Lain::Middleware::Stack.new(layers))
    end
    let(:bash_use) do
      { "type" => "tool_use", "id" => "tu_bash", "name" => "bash", "input" => { "command" => "cat .env" } }
    end
    let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @root, env: ENV.to_h, checkout: @root)) }

    before do
      skip("bwrap or strace is not installed") unless %w[/usr/bin/bwrap /usr/bin/strace].all? { File.executable?(_1) }
      skip("lain-fence is not built at #{fence}") unless File.executable?(fence)
      skip("the box cannot contain a call: #{box.containment.because}") unless box.containment.able?
      box.prime
    end

    def run_parked_bash
      Sync do |task|
        run = task.async { runner.run(Lain::Response.new(content: [bash_use], stop_reason: :tool_use), context: session) }
        task.async { queue.dequeue.approve(surface: "tty") }.wait
        run.wait
      end
    end

    it "stamps every record naming the call with one call id and no spawn" do
      run_parked_bash
      about = records.select { (_1["tool_use_id"] || _1["ref"]) == "tu_bash" }

      types = about.map { _1["type"] }.uniq
      parks = parks_of("tu_bash")

      expect(types).to include("tool_called", "escalation", "exec")
      expect(types & %w[sandbox exec_resolution shell_arm exec_record]).to be_empty
      expect(parks.map { _1.dig("subject", "call_id") }).to eq([about.first["call_id"]])
      expect(answers_to(parks).size).to eq(1)
      expect(about.map { _1["call_id"] }.uniq.size).to eq(1)
      expect(about).to all(include("call_id" => a_string_starting_with("blake3:")))
      expect(about).to all(satisfy { |record| !record.key?("spawn") })
    end
  end

  describe "a read parked for a secret release and deferred by the secret surface" do
    around do |example|
      Dir.mktmpdir("stamp-read") do |dir|
        @root = File.realpath(dir)
        File.write(File.join(@root, "config.txt"), "token: ghp_aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5\n")
        example.run
      end
    end

    let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 0.3) }
    let(:policy) do
      Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: @root,
                                                                       rules: Lain::Sensitivity::Rules.empty))
    end
    let(:oracle) do
      Struct.new(:definition) do
        def ask(_inputs) = definition.answer("verdict" => "approve", "confidence" => 0.99, "reason" => "scripted")
      end.new(Lain::Oracle::SecretRead.definition)
    end
    let(:surface) do
      Lain::Approval::Parked::SecretSurface.new(oracle:, threshold: 0.8, journal:, audit_rate: 0.0,
                                                path_gate: Lain::Approval::Parked::PathGate.new(policy))
    end

    it "stamps the deferral, written from the surface's fiber, with the read's call id" do
      boundary = Lain::Middleware::RedactSecretReads.new(identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []),
                                                         ledger: Lain::Sensitivity::Ledger.new, queue:, journal:)
      toolset = Lain::Toolset.new([Lain::Tools::ReadFile.new])
      runner = Lain::Agent::ToolRunner.new(handler: Lain::Effect::Handler::Live.new, toolset:, display: journal,
                                           middleware: Lain::Middleware::Stack.new([boundary]))
      use = { "type" => "tool_use", "id" => "tu_read", "name" => "read_file", "input" => { "path" => "config.txt" } }
      context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @root, env: {}))
      Sync do |task|
        watcher = task.async { surface.watch(queue) }
        runner.run(Lain::Response.new(content: [use], stop_reason: :tool_use), context:)
      ensure
        watcher&.stop
      end
      about = records.select { (_1["tool_use_id"] || _1["ref"]) == "tu_read" }

      expect(parks_of("tu_read")).not_to be_empty
      expect(about.map { _1["type"] }).to include("approval_surface_deferred")
      expect(about.map { _1["call_id"] }.uniq.size).to eq(1)
      expect(about).to all(include("call_id" => a_string_starting_with("blake3:")))
    end
  end
end
