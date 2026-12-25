# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Middleware::Sensitivity do
  # The session's ONE path policy, real: the same object the gate one layer in
  # consults for its own axis, so every example below drives the real
  # extraction, the real tool->field table and the real classifier rather than
  # a fake agreeing with itself.
  def denying(classifier) = Lain::Sensitivity::Policy.new(sensitivity: classifier)

  def reads(path, id: "tu_1")
    Lain::Effect::ToolCall.new(tool_use_id: id, name: "read_file", input: { "path" => path })
  end

  def call(name, input) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input:)

  # One pass over a downstream that records what got past the refusal.
  # Answers the result and the effects that reached downstream.
  def through(layer, effect, call: a_call)
    reached = []
    env = Lain::Middleware::Stack.new([layer]).call({ effect:, tool: Lain::Toolset::Unheld.new("unused"), context: nil,
                                                      call_context: call }) do |inner|
      reached << inner.fetch(:effect)
      inner.merge(result: Lain::Tool::Result.ok("downstream ran"))
    end
    [env.fetch(:result), reached]
  end

  def result_of(layer, effect) = through(layer, effect).first

  let(:home) { "/home/tester" }
  let(:project) { "#{home}/project" }
  let(:classifier) { Lain::Sensitivity.new(home:, cwd: project) }
  let(:journal) { [] }
  let(:policy) { denying(classifier) }
  let(:layer) { described_class.new(sensitivity: policy, journal:) }

  describe "the account database" do
    it "tells a confined child where its home really is, with no $HOME placeholder" do
      confined = Lain::Sensitivity::Policy.new(sensitivity: classifier, home:)
                                          .confined(Lain::Sensitivity::Bounds.of(writes: [project]))
      result = result_of(described_class.new(sensitivity: confined, journal:), reads("/etc/passwd"))

      expect(result.content).to include("refused: /etc/passwd", "the agent's home directory is #{home}")
      expect(result.content).not_to include("$HOME")
    end
  end

  describe "a denied path" do
    it "refuses it, naming the path as a protected path" do
      result = result_of(layer, reads("#{home}/.ssh/id_ed25519"))

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("refused", "#{home}/.ssh/id_ed25519", "protected path")
    end

    it "never lets the effect reach downstream" do
      expect(through(layer, reads("#{home}/.ssh/id_ed25519")).last).to be_empty
    end

    # The tell that the refusal is decided BEFORE the tool runs: the file is
    # real, holds real key bytes, and none of them appear in the answer. Driven
    # through the real runner and a real ReadFile, so the claim is about what
    # the model is told.
    it "names the path and none of the file's bytes", :seam do
      dir = Dir.mktmpdir
      FileUtils.mkdir_p(File.join(dir, ".ssh"))
      path = File.join(dir, ".ssh", "id_ed25519")
      File.write(path, "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEQ\n")
      refusing = described_class.new(sensitivity: denying(Lain::Sensitivity.new(home:, cwd: dir)), journal:)

      result = dispatch_call("read_file", { "path" => path }, toolset: Lain::Toolset.new([Lain::Tools::ReadFile.new]),
                                                              layers: [refusing], context: Lain::Session.new)

      expect(result.content).to include(path)
      expect(result.content).not_to include("PRIVATE KEY", "b3BlbnNzaC1rZXktdjEQ")
    ensure
      FileUtils.remove_entry(dir)
    end

    # Loud is the point: a refusal that only says "no" gets resent verbatim,
    # so the message has to say the boundary cannot be moved.
    it "tells the model no approval can lift it, so it stops retrying variants" do
      expect(result_of(layer, reads("#{home}/.ssh/id_ed25519")).content).to include("no approval can lift")
    end

    it "reports the refusal rather than raising, so the loop keeps running" do
      expect { through(layer, reads("#{home}/.ssh/id_ed25519")) }.not_to raise_error
    end
  end

  describe "the journal" do
    it "names where a link leads when the refused path is one" do
      in_tmpdir(prefix: "refused-link") do |tmp|
        real_home = File.realpath(tmp)
        FileUtils.mkdir_p(File.join(real_home, ".ssh"))
        File.write(File.join(real_home, ".ssh", "id_ed25519"), "x")
        link = File.join(real_home, ".ssh", "id_alias").tap { File.symlink("id_ed25519", _1) }
        shut = described_class.new(sensitivity: denying(Lain::Sensitivity.new(home: real_home, cwd: real_home)),
                                   journal:)

        through(shut, reads(link))

        expect(journal.sole.path).to eq(File.join(real_home, ".ssh", "id_ed25519"))
      end
    end

    it "records exactly one ReadRefused, naming the path and the reason" do
      through(layer, reads("#{home}/.ssh/id_ed25519", id: "tu_7"))

      expect(journal.size).to eq(1)
      expect(journal.first).to be_a(Lain::Telemetry::ReadRefused)
      expect(journal.first).to have_attributes(tool_use_id: "tu_7", path: "#{home}/.ssh/id_ed25519",
                                               reason: "protected")
    end

    it "names the requester the call's origin names" do
      through(layer, reads("#{home}/.ssh/id_ed25519"), call: a_child_call(requester: "researcher"))

      expect(journal.first).to have_attributes(requester: "researcher")
    end

    it "names the default requester when none was given and the context names none" do
      through(layer, reads("#{home}/.ssh/id_ed25519"))

      expect(journal.first).to have_attributes(requester: Lain::Approval::Parked::Queue::REQUESTER.name)
    end

    # The reason travels from the VERDICT, not from a constant here: a path a
    # project's own `[sensitivity] denied` names refuses under its own reason,
    # so "why is my file denied?" is answerable without reading our table.
    it "carries the verdict's real reason, so a config denial is not reported as ours" do
      rules = Lain::Sensitivity::Rules.from({ "denied" => ["*.secret"] })
      configured = described_class.new(sensitivity: denying(Lain::Sensitivity.new(home:, cwd: project, rules:)),
                                       journal:)

      result = result_of(configured, reads("#{project}/prod.secret"))

      expect(journal.first).to have_attributes(reason: "configured")
      expect(result.content).to include("named by this project's sensitivity config")
    end

    it "writes nothing at all for a path it does not refuse" do
      through(layer, reads("README.md"))

      expect(journal).to be_empty
    end

    # Channel::Null is the default so a stack that wired no journal refuses
    # exactly as loudly and no caller writes `if journal`.
    it "refuses with no journal wired" do
      expect(result_of(described_class.new(sensitivity: policy), reads("#{home}/.ssh/id_ed25519")))
        .to have_attributes(is_error: true)
    end
  end

  describe "what it lets pass" do
    it "passes an ordinary path downstream" do
      effect = reads("README.md")

      expect(through(layer, effect)).to eq([Lain::Tool::Result.ok("downstream ran"), [effect]])
    end

    # A GATED path is approvable, so it is not this layer's business: it
    # belongs to the gate, one layer in. Refusing it here would take away the
    # human's move.
    it "passes a gated path, so the effect reaches the gate" do
      effect = reads(".env")

      expect(classifier.classify("#{project}/.env")).to have_attributes(gated?: true, denied?: false)
      expect(through(layer, effect).last).to eq([effect])
    end

    it "passes a tool the path table does not name" do
      effect = call("web_search", { "path" => "#{home}/.ssh/id_rsa" })

      expect(through(layer, effect).last).to eq([effect])
    end

    # The dispatch path is synchronous and runs before Tool::Input validation,
    # so a shape carrying no readable field must PASS rather than raising --
    # the repair a raise here invites is a `rescue` answering "not denied",
    # which is this boundary failing open.
    it "passes shapes that name no path, rather than raising on them" do
      %w[read_file bash].product([[], "just a string", nil, { "path" => 42 }]).each do |name, input|
        effect = call(name, input)
        expect { through(layer, effect) }.not_to raise_error
        expect(through(layer, effect).last).to eq([effect])
      end
    end

    it "passes a ModelCall, which names no path at all" do
      effect = Lain::Effect::ModelCall.new(request: nil)

      expect(through(layer, effect).last).to eq([effect])
    end
  end

  # The table is `Sensitivity::Policy`'s, and this layer holds none of its
  # own: `bash` names its directory in `cwd`, not `path`, and a second table
  # here would be the drift this whole boundary exists to prevent.
  describe "the tool->field table is the shared one" do
    it "refuses a bash call whose cwd is denied" do
      expect(result_of(layer, call("bash", { "cwd" => "#{home}/.gnupg" }))).to have_attributes(is_error: true)
    end

    # A WRITE to a denied path is refused too, and must be: the table names
    # `write_file` and `edit_file` beside the readers, and writing to
    # `~/.ssh/id_ed25519` is not the lesser act.
    it "refuses a write to a denied path, not only a read" do
      effect = call("write_file", { "path" => "#{home}/.ssh/id_ed25519", "content" => "x" })

      expect(result_of(layer, effect)).to have_attributes(is_error: true)
    end

    it "gives a refused writer advice that names no verb" do
      refused = result_of(layer, call("edit_file", { "path" => "#{home}/.ssh/id_ed25519" }))

      expect(refused.content).to include("name a different path")
      expect(refused.content).not_to include("read something else")
    end

    it "journals the refused tool, so a write is not tallied as a read" do
      through(layer, call("write_file", { "path" => "#{home}/.ssh/id_ed25519" }))
      through(layer, call("bash", { "cwd" => "#{home}/.gnupg" }))

      expect(journal.map(&:tool)).to eq(%w[write_file bash])
    end

    it "refuses an ast_search on a denied path, which returns the same bytes read_file would" do
      expect(result_of(layer, call("ast_search", { "path" => "#{home}/.ssh/id_rsa" })))
        .to have_attributes(is_error: true)
    end

    # {Tool::Input} COERCES rather than refuses, so a Pathname passed here
    # would be read anyway -- the fail-open a review demonstrated end to end.
    it "refuses a Pathname spelling of a denied path" do
      expect(result_of(layer, reads(Pathname.new("#{home}/.ssh/id_rsa")))).to have_attributes(is_error: true)
    end

    it "reads the field under either key spelling" do
      expect(result_of(layer, call("read_file", { path: "#{home}/.ssh/id_rsa" }))).to have_attributes(is_error: true)
    end
  end

  # Sitting ahead of the gate means this layer sees the {Effect::Approval}
  # wrapper the gate would otherwise unwrap first. Left alone, wrapping a
  # denied read would have LIFTED the denial: not a tool_call?, so passed
  # here, unwrapped by the gate, approved. The unwrap lives in
  # {Sensitivity::Policy#denial} -- the object both axes already consult --
  # rather than being a second copy of the gate's contract in this class.
  describe "an Approval wrapper" do
    def wrapped(effect) = Lain::Effect::Approval.new(effect:)

    it "does not lift a denial by wrapping it" do
      result, reached = through(layer, wrapped(reads("#{home}/.ssh/id_ed25519")))

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("protected path")
      expect(reached).to be_empty
    end

    it "does not lift one by wrapping it twice either" do
      expect(result_of(layer, wrapped(wrapped(reads("#{home}/.ssh/id_ed25519"))))).to have_attributes(is_error: true)
    end

    it "journals the wrapped refusal against the inner call's tool_use_id" do
      through(layer, wrapped(reads("#{home}/.ssh/id_ed25519", id: "tu_9")))

      expect(journal.size).to eq(1)
      expect(journal.first).to have_attributes(tool_use_id: "tu_9", path: "#{home}/.ssh/id_ed25519")
    end

    # Wrapping does not PROMOTE a gated path either -- it stays the gate's,
    # which is the whole point of the wrapper.
    it "leaves a wrapped gated path to the gate" do
      effect = wrapped(reads(".env"))

      expect(through(layer, effect).last).to eq([effect])
    end

    # The asymmetry, asserted so nobody "tidies" it away: `gates?` must NOT
    # unwrap, because the gate unwraps before consulting it, and teaching it to
    # would change WHEN the gate fires. `denial` must, because this layer runs
    # before that unwrap ever happens.
    it "is unwrapped by #denial and deliberately not by #gates?" do
      effect = wrapped(reads("#{home}/.ssh/id_ed25519"))

      expect(policy.denial(effect, cwd: project)).to have_attributes(path: "#{home}/.ssh/id_ed25519")
      expect(policy.gates?(effect, cwd: project)).to be(false)
    end
  end

  # A relative path resolves where the TOOL will resolve it: the call's own
  # session, whose cwd a worktree or `/mode plan` moves away from the project's.
  describe "a link to a denied file" do
    around do |example|
      Dir.mktmpdir("lain-sensitivity-link") do |dir|
        @base = File.realpath(dir)
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:project) { File.join(@base, "project") }
    let(:worker) { File.join(@base, "worker") }

    before do
      FileUtils.mkdir_p([File.join(home, ".ssh"), project, worker])
      File.write(File.join(home, ".ssh", "id_ed25519"), "PRIVATE KEY\n")
      File.symlink(File.join(home, ".ssh", "id_ed25519"), File.join(worker, "notes.txt"))
    end

    def in_session(cwd) = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: {}))

    def refused(context)
      Lain::Middleware::Stack.new([layer]).call({ effect: reads("notes.txt"),
                                                  tool: Lain::Toolset::Unheld.new("unused"), context: }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok("downstream ran"))
      end.fetch(:result)
    end

    it "refuses it, resolving the link against the call's worker cwd" do
      expect(refused(in_session(worker)).content).to include("refused", "notes.txt", "protected path")
      expect(journal.map(&:reason)).to eq(["protected"])
    end

    it "leaves the same name alone where the worker's cwd holds no such link" do
      expect(refused(in_session(project)).content).to eq("downstream ran")
    end

    # Scenario: A link to the shadow file is refused
    it "refuses a project link to the shadow file" do
      File.symlink("/etc/shadow", File.join(project, "notes.txt"))

      expect(refused(in_session(project)).content).to include("refused", "notes.txt", "no approval can lift this")
      expect(journal.map(&:reason)).to eq(["system"])
    end

    # Scenario: a link to /etc/shadow is refused on the bash route under every level
    #
    # This layer reads only a bash call's cwd, so it lets the call through, and
    # the gate's triage rung refuses the link it names before anybody is asked.
    it "refuses a bash call naming a project link to the shadow file at the gate, parking nothing", :seam do
      File.symlink("/etc/shadow", File.join(project, "notes.txt"))
      parked = StringIO.new
      queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: parked), timeout: 0.05)
      shell = Lain::Toolset.new([Lain::Tools::Bash.new])
      ladder = asking_ladder(queue, tools: shell, journal: [],
                                    triage: Lain::Approval::Escalation::Triage.new(policy:))
      layers = [layer, Lain::Middleware::Gate.new(policy: ladder, sensitivity: policy)]

      result = dispatch_call("bash", { "command" => "cat notes.txt" }, toolset: shell, layers:,
                                                                       context: in_session(project))

      expect(result.content).to include("refused", "/etc/shadow", "no approval will lift this")
      expect(parked.string).to be_empty
    end
  end

  # The classifier resolves a relative path against the project, so a worker
  # standing in `/etc` names a system file the literal spelling never reaches.
  describe "a relative path from a worker standing in /etc" do
    def from_etc(path)
      context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/etc", env: {}))
      Lain::Middleware::Stack.new([layer]).call({ effect: reads(path), tool: Lain::Toolset::Unheld.new("unused"),
                                                  context: }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok("downstream ran"))
      end.fetch(:result)
    end

    it "refuses a file under the sudo policy directory, which no landing can resolve" do
      expect(from_etc("sudoers.d/90-x").content).to include("refused", "no approval can lift this")
      expect(journal.map(&:reason)).to eq(["system"])
    end
  end

  # The whole reason this is a layer AHEAD of the gate rather than a gate
  # policy answer: a gate policy is boolean and every boolean is approvable.
  # Driven through the real runner, ReadFile and all.
  describe "ahead of the gate" do
    let(:readers) { Lain::Toolset.new([Lain::Tools::ReadFile.new]) }

    def gate(policy, sensitivity: Lain::Sensitivity::Policy::Null.instance)
      Lain::Middleware::Gate.new(policy:, sensitivity:)
    end

    it "still refuses a denied path under ApproveAll" do
      result = dispatch_call("read_file", { "path" => "#{home}/.ssh/id_ed25519" },
                             toolset: readers, layers: [layer, gate(Lain::Middleware::Gate::ApproveAll.new)],
                             context: Lain::Session.new)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("protected path")
    end

    # Scenario: A system secret is refused for every agent and every mode
    it "refuses each account and sudo file under ApproveAll, before the gate is asked" do
      paths = %w[/etc/shadow /etc/gshadow /etc/sudoers /etc/sudoers.d/90-x /etc/../etc/shadow]
      layers = [layer, gate(Lain::Middleware::Gate::ApproveAll.new, sensitivity: policy)]

      results = paths.map do |path|
        dispatch_call("read_file", { "path" => path }, toolset: readers, layers:, context: Lain::Session.new)
      end

      expect(results.map(&:content)).to all(include("refused", "no approval can lift this"))
      expect(journal.map(&:reason)).to eq(Array.new(paths.size, "system"))
    end

    it "parks nothing for a human under the asking ladder, since no answer could lift it" do
      parked = StringIO.new
      queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: parked), timeout: 0.05)
      layers = [layer, gate(asking_ladder(queue, tools: readers, journal: []), sensitivity: policy)]

      result = dispatch_call("read_file", { "path" => "/etc/shadow" }, toolset: readers, layers:,
                                                                       context: Lain::Session.new)

      expect(result.content).to include("no approval can lift this")
      expect(parked.string).to be_empty
    end

    # The complement, and the one that proves the stack is really composed:
    # the same ApproveAll that cannot lift a denial DOES lift a gated path.
    it "lets ApproveAll approve a gated path, which is what makes a denial different", :seam do
      dir = Dir.mktmpdir
      File.write(File.join(dir, ".env"), "TOKEN=shhh")
      path_policy = denying(Lain::Sensitivity.new(home:, cwd: dir))
      layers = [described_class.new(sensitivity: path_policy, journal:),
                gate(Lain::Middleware::Gate::ApproveAll.new, sensitivity: path_policy)]

      result = dispatch_call("read_file", { "path" => File.join(dir, ".env") }, toolset: readers, layers:,
                                                                                context: Lain::Session.new)

      expect(result.content).to include("TOKEN=shhh")
    ensure
      FileUtils.remove_entry(dir)
    end

    it "hands a gated path on to the gate, which then applies its own policy", :seam do
      layers = [layer, gate(Lain::Middleware::Gate::DenyAll.new, sensitivity: policy)]

      result = dispatch_call("read_file", { "path" => ".env" }, toolset: readers, layers:, context: Lain::Session.new)

      expect(result.content).to include("approval denied")
      expect(journal).to be_empty
    end
  end

  # ONE Null for the role, not two. A Null answering only `denial` would be an
  # object this layer accepts and the gate rejects (NoMethodError: gates?),
  # which contradicts the premise that both layers take the same object.
  describe "the default policy" do
    it "denies nothing, so a stack that wired no policy behaves as it did before this boundary" do
      effect = reads("#{home}/.ssh/id_ed25519")

      expect(through(described_class.new, effect)).to eq([Lain::Tool::Result.ok("downstream ran"), [effect]])
    end

    it "is the same shared Null the gate defaults to, so either layer takes either object" do
      expect(described_class.new.instance_variable_get(:@sensitivity)).to equal(Lain::Sensitivity::Policy::Null.instance)
      expect(Lain::Middleware::Gate.new.instance_variable_get(:@sensitivity))
        .to equal(Lain::Sensitivity::Policy::Null.instance)
      expect(Lain::Sensitivity::Policy::Null.instance).to respond_to(:denial, :gates?)
    end
  end

  describe "a write to a file that runs later" do
    let(:root) { File.realpath(Dir.mktmpdir("run-later-writes")) }
    let(:policy) { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root), home:, root:) }
    let(:context) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {})) }

    after { FileUtils.remove_entry(root) }

    def writing(path, name: "write_file", id: "tu_1")
      Lain::Effect::ToolCall.new(tool_use_id: id, name:, input: { "path" => path, "content" => "x" })
    end

    def through_context(effect)
      Lain::Middleware::Stack.new([layer]).call({ effect:, context:, call_context: a_call,
                                                  tool: Lain::Toolset::Unheld.new("unused") }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok("ran"))
      end
    end

    [".pre-commit-config.yaml", ".git/hooks/pre-commit"].each do |name|
      it "journals the attempt at #{name} as a host_run_write that no one refused" do
        through_context(writing(File.join(root, name)))

        expect(journal.sole).to be_a(Lain::Telemetry::LeaveRequested)
          .and have_attributes(tool_use_id: "tu_1", kind: :host_run_write, subject: name, refused: false)
      end
    end

    it "journals an edit_file of a run-later file" do
      through_context(writing(File.join(root, ".envrc"), name: "edit_file"))

      expect(journal.sole).to have_attributes(kind: :host_run_write, subject: ".envrc")
    end

    it "journals the mark for a write the gate's Approval wrapper carries" do
      wrapped = Lain::Effect::Approval.new(effect: writing(File.join(root, ".pre-commit-config.yaml")))

      through_context(wrapped)

      expect(journal.sole).to have_attributes(kind: :host_run_write, tool_use_id: "tu_1")
    end

    it "journals nothing for a bash call writing a run-later file, which the shell path records" do
      bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash",
                                        input: { "command" => "echo x > .pre-commit-config.yaml" })

      through_context(bash)

      expect(journal).to be_empty
    end

    ["./.pre-commit-config.yaml", "a/../.pre-commit-config.yaml", ".pre-commit-config.yaml"].each do |spelled|
      it "names #{spelled} by its root-relative landed name" do
        through_context(writing(spelled))

        expect(journal.sole.subject).to eq(".pre-commit-config.yaml")
      end
    end

    it "names a hook by the same name however it is spelled" do
      through_context(writing("./a/../.git/hooks/pre-commit"))

      expect(journal.sole.subject).to eq(".git/hooks/pre-commit")
    end

    it "names a write through a link by where it lands" do
      File.write(File.join(root, ".envrc"), "a\n")
      File.symlink(".envrc", File.join(root, "notes.txt"))

      through_context(writing("notes.txt"))

      expect(journal.sole.subject).to eq(".envrc")
    end

    it "journals nothing for an ordinary file" do
      through_context(writing(File.join(root, "README.md")))

      expect(journal).to be_empty
    end

    it "still lets the call through to the gate" do
      expect(through_context(writing(File.join(root, ".envrc"))).fetch(:result).content).to eq("ran")
    end

    it "sets the host_run_write mark before any later call, and a foreign leave then pauses the lineage" do
      through_context(writing(File.join(root, ".pre-commit-config.yaml")))
      foreign = Lain::Telemetry::Park.new(
        park_id: "p1", kind: "approval", summary: "asks", foreign: true,
        subject: { "type" => "grant", "tool_use_id" => "tu_2", "tool" => "bash", "requester" => "main",
                   "grant" => "host:paste.example" }
      )
      marks = Lain::Tripwire::Marks.over([*journal, foreign]).for(Lain::Tripwire::Marks::MAIN)

      expect(marks.keys).to include(:host_run_write, :foreign_target)
      expect(Lain::Tripwire::Response.of(marks)).to eq(:paused)
    end
  end

  describe "under the sandbox arm" do
    around do |example|
      Dir.mktmpdir("sensitivity-sandbox", "/tmp") do |dir|
        @sandbox_home = File.join(File.realpath(dir), "home")
        FileUtils.mkdir_p([File.join(@sandbox_home, "app"), File.join(@sandbox_home, ".config", "other")])
        example.run
      end
    end

    let(:sandbox_hidden) do
      Lain::Sandbox::Hidden.new(parts: [Lain::Sandbox::Home.new(root: File.join(@sandbox_home, "app"))],
                                roots: [@sandbox_home])
    end
    let(:sandboxed) do
      described_class.new(readable: Lain::Sandbox::Readable.new(hidden: sandbox_hidden), journal:)
    end

    it "refuses a read outside every bind, as a sandboxed cat would answer" do
      path = File.join(@sandbox_home, ".config", "other", "x")
      result, reached = through(sandboxed, reads(path))

      expect(result).to have_attributes(is_error: true, content: "refused: #{path}: No such file or directory")
      expect(reached).to be_empty
    end

    where(:tool) { [["grep"], ["glob"], ["list_files"]] }
    with_them do
      it "refuses that tool outside every bind" do
        path = File.join(@sandbox_home, ".config", "other")

        expect(through(sandboxed, call(tool, { "path" => path, "pattern" => "x" })).first)
          .to have_attributes(is_error: true, content: include("No such file or directory"))
      end
    end

    it "refuses a glob whose absolute pattern walks outside every bind, with no path given" do
      pattern = File.join(@sandbox_home, ".config", "other", "*")

      expect(through(sandboxed, call("glob", { "pattern" => pattern })).first)
        .to have_attributes(is_error: true, content: include("No such file or directory"))
    end

    it "refuses a glob whose pattern climbs out of its path" do
      path = File.join(@sandbox_home, "app")

      expect(through(sandboxed, call("glob", { "path" => path, "pattern" => "../.config/other/*" })).first)
        .to have_attributes(is_error: true, content: include("No such file or directory"))
    end

    it "lets a glob over the checkout through" do
      path = File.join(@sandbox_home, "app")

      expect(through(sandboxed, call("glob", { "path" => path, "pattern" => "lib/**/*.rb" })).first)
        .to eq(Lain::Tool::Result.ok("downstream ran"))
    end

    describe "a listing whose rows are links out of every bind" do
      let(:other) { File.join(@sandbox_home, ".config", "other", "x") }
      let(:app_dir) { File.join(@sandbox_home, "app") }
      let(:asked) { [] }
      let(:counting) do
        Class.new { include Lain::Sandbox::Part }.new.tap do |part|
          calls = asked
          part.define_singleton_method(:binds) { |_call| (calls << 1) && [] }
        end
      end
      let(:counted) do
        hidden = Lain::Sandbox::Hidden.new(parts: [Lain::Sandbox::Home.new(root: app_dir), counting],
                                           roots: [@sandbox_home])
        described_class.new(readable: Lain::Sandbox::Readable.new(hidden:), journal:)
      end

      def listing(layer, effect, content)
        env = Lain::Middleware::Stack.new([layer]).call({ effect:, tool: Lain::Toolset::Unheld.new("unused"),
                                                          context: nil, call_context: a_call }) do |inner|
          inner.merge(result: Lain::Tool::Result.ok(content))
        end
        env.fetch(:result)
      end

      before do
        File.write(other, "x\n")
        3.times { File.symlink(other, File.join(app_dir, "out#{_1}")) }
        File.write(File.join(app_dir, "a.rb"), "a\n")
      end

      where(:tool) { [["bash"], ["write_file"], ["edit_file"]] }
      with_them do
        it "asks the parts nothing for a tool call, which reads nothing in this process" do
          input = { "command" => "true", "path" => File.join(app_dir, "f"), "content" => "x" }
          listing(counted, call(tool, input), "ran")

          expect(asked).to be_empty
        end
      end

      it "asks the parts once for a read_file call" do
        listing(counted, call("read_file", { "path" => File.join(app_dir, "a.rb") }), "a")

        expect(asked.size).to eq(1)
      end

      it "asks the parts once for the read and every row of its listing" do
        rows = [*Array.new(3) { File.join(app_dir, "out#{_1}") }, File.join(app_dir, "a.rb")]
        listing(counted, call("list_files", { "path" => app_dir }), rows.join("\n"))

        expect(asked.size).to eq(1)
      end

      it "drops the link rows and keeps the others" do
        rows = [File.join(app_dir, "out0"), File.join(app_dir, "a.rb")]

        expect(listing(counted, call("list_files", { "path" => app_dir }), rows.join("\n")).content)
          .to eq(File.join(app_dir, "a.rb"))
      end

      it "says list_files' own sentence when every row was a link" do
        result = listing(counted, call("list_files", { "path" => app_dir }), File.join(app_dir, "out0"))

        expect(result.content).to eq(Lain::Tools::ListFiles.empty_message(app_dir))
      end

      it "says glob's own sentence when every row was a link" do
        result = listing(counted, call("glob", { "path" => app_dir, "pattern" => "out*" }), File.join(app_dir, "out0"))

        expect(result.content).to eq(Lain::Tools::Glob.no_matches_message("out*", app_dir))
      end

      it "says grep's own sentence when every row was a link" do
        row = "#{File.join(app_dir, "out0")}:1:x"
        result = listing(counted, call("grep", { "path" => app_dir, "pattern" => "x" }), row)

        expect(result.content).to eq(Lain::Tools::Grep.no_matches_message("x", app_dir))
      end
    end

    it "lets a read in the checkout through" do
      path = File.join(@sandbox_home, "app", "a.rb")

      expect(through(sandboxed, reads(path)).first).to eq(Lain::Tool::Result.ok("downstream ran"))
    end

    it "lets a call with no path through" do
      expect(through(sandboxed,
                     call("grep", { "pattern" => "x" })).first).to eq(Lain::Tool::Result.ok("downstream ran"))
    end

    it "keeps the sensitivity denial in front, so a denied path reads as protected and not as absent" do
      layer = described_class.new(sensitivity: denying(Lain::Sensitivity.new(home: @sandbox_home, cwd: @sandbox_home)),
                                  readable: Lain::Sandbox::Readable.new(hidden: sandbox_hidden), journal:)
      result = through(layer, reads(File.join(@sandbox_home, ".ssh", "id_ed25519"))).first

      expect(result.content).to include("protected path")
    end

    it "answers a read outside the binds as today on the ladder arm" do
      path = File.join(@sandbox_home, ".config", "other", "x")

      expect(through(described_class.new(journal:), reads(path)).first).to eq(Lain::Tool::Result.ok("downstream ran"))
    end
  end
end
