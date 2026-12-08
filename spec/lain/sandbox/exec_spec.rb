# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Exec, :seam do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: checkout) } }
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:unit) do
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
    extra = @extra
    keywords = extra ? { parts: ->(root:, **) { fold(Lain::Sandbox::Home.new(root:), *extra) } } : {}
    Lain::Sandbox::Unit.for_chat(root: checkout, paths:, sensitivity:, journal:, home: @home, **keywords)
  end
  let(:exec) { described_class.new(inner: Lain::Exec::Local.new, units: units_of(unit)) }

  before do
    SandboxGate.require!(:userns)
  end

  # RSpec does not rescue these, so 1 let out would end the run with every later example unrun and 0 failures.
  around do |example|
    example.run
  rescue SystemExit, SignalException, NoMemoryError, Async::Cancel => e
    raise "a #{e.class} was let out of the example"
  end

  around do |example|
    Dir.mktmpdir("sandbox-exec", "/tmp") do |dir|
      @home = File.join(File.realpath(dir), "home")
      FileUtils.mkdir_p([checkout, File.join(@home, ".ssh")])
      File.write(File.join(@home, ".ssh", "id_ed25519"), "key\n")
      example.run
    end
  end

  def units_of(chat) = Lain::Sandbox::Units.new(chat: -> { chat })

  def run(command, timeout: 10, cwd: checkout, **) = exec.call(command:, cwd:, env: {}, timeout:, **)

  # A part recording each after call, beside the ones the unit holds.
  def recording(called, notes: [])
    Class.new do
      include Lain::Sandbox::Part

      define_method(:after) { |call, journal:, **| (called << [call, journal]) && notes }
    end.new
  end

  def with_parts(*extra) = @extra = extra

  def fold(*parts) = Lain::Sandbox::Parts::Fold.new(parts)

  it "runs a command under bwrap with the checkout at its real path and the rest of the home absent" do
    capture = run("pwd; test -e #{@home}/.ssh || echo no .ssh")

    expect([capture.exit_status, capture.stdout]).to eq([0, "#{checkout}\nno .ssh\n"])
  end

  describe "the proxy's refusals in the call's exec record" do
    let(:refusal) { Lain::Sandbox::Proxy::Server::Refusal.new(host: "evil.example", klass: :no_grant, reason: "no") }
    let(:server) do
      Struct.new(:refusals) do
        def listen(_call) = nil
        def close(_call) = refusals
        def stop = nil
      end.new([refusal])
    end
    let(:proxy) do
      Class.new(Lain::Sandbox::ProxyPart) do
        def binds(_call) = []
        def arm(_call) = nil
        def env(_call) = {}
        def fence_args(_call) = []

        private

        def refusal_note(_refusal) = "worded some other way"
      end.new(server:)
    end

    it "holds the host and class of each refusal, and not the notes parts say beside them" do
      with_parts(proxy, recording([], notes: ["proxy refused other.example (no_grant): not the proxy's"]))
      draft = Lain::Telemetry::Exec::Draft.new(tool_use_id: "tu_1")
      Lain::Telemetry::Exec::Draft.within(draft) { run("true") }

      expect(draft.record.observed["proxy_refusals"]).to eq([{ "host" => "evil.example", "class" => "no_grant" }])
    end
  end

  it "adds the boundary and the parts that bound the call to the call's exec record" do
    draft = Lain::Telemetry::Exec::Draft.new(tool_use_id: "tu_1")
    Lain::Telemetry::Exec::Draft.within(draft) { run("true") }

    expect(draft.record).to have_attributes(
      plan: a_hash_including("boundary" => "sandbox", "parts" => include("home", "proxy_part")),
      observed: { "proxy_refusals" => [] }
    )
  end

  describe "a call whose env names a lease's unit" do
    let(:leased) { File.join(@home, "dev", "lease").tap { FileUtils.mkdir_p(_1) } }
    let(:lease) do
      Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: leased, env: {}),
                                 origin: Lain::Isolation::Lease::Origin.new(path: leased))
    end
    let(:units) { units_of(unit) }
    let(:shield) { ->(&block) { block.call } }
    let(:leasing) { described_class.new(inner: Lain::Exec::Local.new, units:) }

    def held(command, cwd: leased, **, &block)
      unit.start
      units.holding(lease, lease.worker_env, shield:) do |worker|
        capture = leasing.call(command:, cwd:, env: worker.env, timeout: 10, **)
        block ? yield(capture, worker) : capture
      end
    ensure
      unit.stop
    end

    it "runs in the lease's checkout with the chat's absent" do
      capture = held("pwd; ls #{checkout}")

      expect(capture.stdout).to eq("#{leased}\n")
      expect(capture.stderr).to include("No such file or directory")
    end

    it "keeps the unit's name out of the command's env" do
      expect(held("env").stdout).not_to include(Lain::Sandbox::Units::KEY)
    end

    it "runs in the chat's unit when the env names none" do
      expect(run("pwd").stdout).to eq("#{checkout}\n")
    end

    it "refuses a call whose env names a unit that is gone, rather than run it in the chat's" do
      expect { leasing.call(command: "pwd", cwd: checkout, env: { Lain::Sandbox::Units::KEY => "gone" }, timeout: 10) }
        .to raise_error(Lain::Error, /gone/)
    end

    it "hands the inner exec the env without the unit's name" do
      inner = instance_double(Lain::Exec::Local, call: Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: ""))
      unit.start
      units.holding(lease, lease.worker_env.with(env: { "A" => "1" }), shield:) do |worker|
        described_class.new(inner:, units:).call(command: "true", cwd: leased, env: worker.env, timeout: 1)
      end

      expect(inner).to have_received(:call).with(hash_including(env: { "A" => "1" }))
    ensure
      unit.stop
    end

    it "refuses the chat's checkout as a cwd of the lease's unit" do
      expect { held("true", cwd: checkout) }.to raise_error(Lain::Error, /REFUSED/)
    end
  end

  it "runs each stage of a term in the sandbox" do
    File.write(File.join(checkout, "words"), "b\na\n")

    expect(run(Lain::Shell::Term.of(%w[cat words], %w[sort])).stdout).to eq("a\nb\n")
    expect(run(Lain::Shell::Term.of(["cat", File.join(@home, ".ssh", "id_ed25519")])).exit_status).not_to eq(0)
  end

  it "starts a call where its cwd lands when the cwd is spelled through a link" do
    link = File.join(File.dirname(@home), "link")
    File.symlink(checkout, link)

    expect(run("pwd -P", cwd: link).stdout).to eq("#{checkout}\n")
  end

  it "writes the checkout for a read-write call" do
    run("touch new_file")

    expect(File).to exist(File.join(checkout, "new_file"))
  end

  it "reads the call off the fiber, so a read-only one cannot write the checkout" do
    capture = Lain::CallContext.within(Lain::CallContext::NONE.with(checkout: :ro)) { run("touch new_file") }

    expect(capture.stderr).to include("Read-only file system")
    expect(File).not_to exist(File.join(checkout, "new_file"))
  end

  it "runs each part's after step once, in part order, with the call and the unit's journal" do
    called = []
    with_parts(recording(called), recording(called))
    call = Lain::CallContext::NONE.with(tool_use_id: "tu_1")

    Lain::CallContext.within(call) { run("true") }

    expect(called).to eq([[call, journal], [call, journal]])
  end

  it "hands each part's after step the finished capture" do
    seen = []
    with_parts(Class.new do
      include Lain::Sandbox::Part

      define_method(:after) { |_call, **kept| (seen << kept.slice(:capture)) && [] }
    end.new)

    capture = run("echo out")

    expect(seen).to eq([{ capture: }])
  end

  it "hands the after step no capture when the call timed out" do
    seen = []
    with_parts(Class.new do
      include Lain::Sandbox::Part

      define_method(:after) { |_call, **kept| (seen << kept.slice(:capture)) && [] }
    end.new)

    expect { run("sleep 5", timeout: 0.2) }.to raise_error(Lain::Exec::Timeout)
    expect(seen).to eq([{ capture: nil }])
  end

  it "ends the result with the parts' notes on a line of their own, and leaves them out of the size" do
    with_parts(recording([], notes: ["first"]), recording([], notes: ["sec\nond"]))

    expect(run("echo out; printf err >&2"))
      .to have_attributes(stdout: "out\n", stderr: "err\n[ran: in the workspace sandbox; first; sec\\nond]\n", size: 7)
  end

  it "adds no line when no part has a note" do
    expect(run("echo out")).to have_attributes(stderr: "", size: 4)
  end

  describe "a result near and over the bash tool's ceiling" do
    let(:line) { "[ran: in the workspace sandbox; kept]\n" }

    around { |example| Dir.mktmpdir("sandbox-spill", "/tmp") { |dir| (@spill = File.realpath(dir)) && example.run } }

    def bash(exec) = Lain::Tools::Bash.new(exec:, spill: Lain::Tool::Spill.new(dir: @spill))

    def result(size)
      with_parts(recording([], notes: ["kept"]))
      command = "head -c #{size} /dev/zero | tr '\\0' a; exit 3"
      dispatch_call("bash", { "command" => command }, toolset: Lain::Toolset.new([bash(exec)]),
                                                      context: Lain::Session.new(worker_env: env)).content
    end

    def env = Lain::WorkerEnv.default.with(cwd: checkout)

    def kept = Dir.glob(File.join(@spill, "*")).map { File.size(_1) }

    it "shows 16379 bytes whole, then the note" do
      shown = result(16_379)

      expect(shown).to start_with("exit status: 3").and include("a" * 16_379).and end_with(line)
    end

    [16_389, 49_152].each do |size|
      it "spills #{size} bytes whole, and ends with the note" do
        shown = result(size)

        expect(shown).to include("exit status: 3").and end_with(line)
        expect(kept).to eq([size])
      end
    end
  end

  it "ends a timeout's report with the notes" do
    with_parts(recording([], notes: ["kept"]))

    expect { run("echo out; sleep 5", timeout: 1) }
      .to raise_error(Lain::Exec::Timeout, /out.*\n\[ran: in the workspace sandbox; kept\]\n\z/m)
  end

  it "runs a part's after step once when the call times out" do
    called = []
    with_parts(recording(called))

    expect { run("sleep 5", timeout: 1) }.to raise_error(Lain::Exec::Timeout)
    expect(called.size).to eq(1)
  end

  it "runs a part's after step when the inner exec raises" do
    called = []
    with_parts(recording(called))
    inner = instance_double(Lain::Exec::Local)
    allow(inner).to receive(:call).and_raise(IOError, "gone")

    expect do
      described_class.new(inner:, units: units_of(unit)).call(command: "true", cwd: checkout, env: {}, timeout: 1)
    end
      .to raise_error(IOError, "gone")
    expect(called.size).to eq(1)
  end

  it "runs a part's after step when the call is cancelled" do
    called = []
    with_parts(recording(called))

    finished = Sync do |task|
      running = task.async { run("sleep 5") }
      task.sleep(0.2)
      running.stop
      :finished
    end

    expect([called.size, finished]).to eq([1, :finished])
  end

  it "journals a part whose after step raises, keeps the result and runs the next part's" do
    called = []
    broken = Class.new do
      include Lain::Sandbox::Part

      def after(_call, **) = raise("no report")
    end.new
    with_parts(broken, recording(called))

    expect(run("echo out").stdout).to eq("out\n")
    expect(called.size).to eq(1)
    expect(journal.events.sole).to have_attributes(class: Lain::Telemetry::CapabilityDegraded, provider: /no report/)
  end

  it "keeps the timeout when a part's after step and the journal both raise" do
    broken = Class.new do
      include Lain::Sandbox::Part

      def after(_call, **) = raise("no report")
    end.new
    with_parts(broken)
    allow(journal).to receive(:<<).and_raise(IOError, "closed")

    expect { run("sleep 5", timeout: 1) }.to raise_error(Lain::Exec::Timeout)
  end

  it "runs every part's after step, and journals a ScriptError" do
    called = []
    broken = Class.new do
      include Lain::Sandbox::Part

      def after(_call, **) = raise(NotImplementedError, "after")
    end.new
    with_parts(broken, recording(called))

    expect(run("echo out").stdout).to eq("out\n")
    expect([called.size, journal.events.size]).to eq([1, 1])
  end

  describe "a part whose after step does more than fail" do
    let(:called) { [] }

    def raising(signal)
      Class.new do
        include Lain::Sandbox::Part

        define_method(:after) { |_call, **| raise(signal, "after") }
      end.new
    end

    [SystemExit, Async::Cancel, Interrupt].each do |signal|
      it "runs the other parts' after steps before a #{signal} goes on" do
        with_parts(raising(signal), recording(called))

        expect { run("true") }.to raise_error(signal)
        expect(called.size).to eq(1)
      end

      it "surfaces a #{signal} over a timeout, which is a result" do
        with_parts(raising(signal), recording(called))

        expect { run("sleep 5", timeout: 1) }.to raise_error(signal)
        expect(called.size).to eq(1)
      end
    end

    it "runs the other parts' after steps before a throw goes on" do
      with_parts(Class.new do
        include Lain::Sandbox::Part

        def after(_call, **) = throw(:away, :thrown)
      end.new, recording(called))

      expect([catch(:away) { run("true") }, called.size]).to eq([:thrown, 1])
    end

    it "keeps what is unwinding over a throw" do
      with_parts(Class.new do
        include Lain::Sandbox::Part

        def after(_call, **) = throw(:away, :thrown)
      end.new)

      expect { catch(:away) { crashing(Async::Cancel.new) } }.to raise_error(Async::Cancel)
    end

    def crashing(error)
      inner = instance_double(Lain::Exec::Local)
      allow(inner).to receive(:call).and_raise(error)
      described_class.new(inner:, units: units_of(unit)).call(command: "true", cwd: checkout, env: {}, timeout: 1)
    end

    it "lets an Interrupt yield to a crash that is unwinding" do
      with_parts(raising(Interrupt))

      expect { crashing(IOError.new("gone")) }.to raise_error(IOError, "gone")
    end

    it "does not swallow a SystemExit for a crash" do
      with_parts(raising(SystemExit))

      expect { crashing(IOError.new("gone")) }.to raise_error(SystemExit)
    end

    it "keeps a cancel that is unwinding" do
      with_parts(raising(Interrupt))

      expect { crashing(Async::Cancel.new) }.to raise_error(Async::Cancel)
    end
  end

  describe "a note beside bytes that are not ASCII" do
    def told(command, **)
      with_parts(recording([], notes: ["kept caf\u00e9"]))
      dispatch_call("bash", { "command" => command, "timeout" => 1 },
                    toolset: Lain::Toolset.new([Lain::Tools::Bash.new(exec:)]),
                    context: Lain::Session.new(worker_env: Lain::WorkerEnv.default.with(cwd: checkout)))
    end

    it "ends a result that holds the same letter" do
      result = told("printf 'caf\\303\\251' >&2")

      expect([result.is_error, result.content])
        .to match([false, /caf\u00e9\n\[ran: in the workspace sandbox; kept caf\u00e9\]\n\z/])
    end

    it "keeps the encoding the inner exec's text came in" do
      with_parts(recording([], notes: ["kept caf\u00e9"]))
      outcomes = ["caf\u00e9", "caf\u00e9".b].map do |stderr|
        capture = Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr:)
        inner = instance_double(Lain::Exec::Local, call: capture)
        described_class.new(inner:, units: units_of(unit)).call(command: "true", cwd: checkout, env: {},
                                                                timeout: 1).stderr
      end

      expect(outcomes.map(&:encoding)).to eq([Encoding::UTF_8, Encoding::BINARY])
      expect(outcomes.first.b).to eq(outcomes.last)
    end

    it "leaves a high byte that is not text to the tool's own refusal" do
      expect(told("printf '\\377' >&2").content).to match(/not .*text|UTF-8/i)
    end

    it "ends a timeout that printed a high byte" do
      result = told("printf '\\377'; sleep 5")

      expect([result.is_error, result.content]).to match([true, /timed out.*; kept caf\u00e9\]\n\z/m])
    end

    it "ends a timeout that printed the same letter" do
      expect(told("printf 'caf\\303\\251'; sleep 5").content).to match(/caf\u00e9.*; kept caf\u00e9\]\n\z/m)
    end
  end

  it "starts the note's line after text that ends 1, and adds no line before the first" do
    with_parts(recording([], notes: ["kept"]))
    line = "[ran: in the workspace sandbox; kept]\n"

    expect(["true", "echo err >&2", "printf err >&2"].map { run(_1).stderr })
      .to eq([line, "err\n#{line}", "err\n#{line}"])
  end

  describe "a timeout" do
    let(:timeout) { Lain::Exec::Timeout.new("ran out") }
    let(:inner) { instance_double(Lain::Exec::Local).tap { |local| allow(local).to receive(:call).and_raise(timeout) } }

    def raised
      described_class.new(inner:, units: units_of(unit)).call(command: "true", cwd: checkout, env: {}, timeout: 1)
    rescue Lain::Exec::Timeout => e
      e
    end

    it "is the inner exec's own when no part has a note" do
      expect(raised).to be(timeout)
    end

    it "is caused by the inner exec's when a part has 1" do
      with_parts(recording([], notes: ["kept"]))

      expect([raised.cause, raised.message]).to match([timeout, /; kept\]\n\z/])
    end
  end

  it "keeps what a stage discards" do
    quiet = Lain::Shell::Term::Stage.new(argv: ["/bin/sh", "-c", "echo out; echo err >&2"], discards: [:stderr])
    term = Lain::Shell::Term.new(pipelines: [Lain::Shell::Term::Pipeline.new(stages: [quiet])])

    expect(run(term)).to have_attributes(stdout: "out\n", stderr: "")
  end

  it "adds no line for a part whose after step failed" do
    with_parts(Class.new do
      include Lain::Sandbox::Part

      def after(_call, **) = raise("no report")
    end.new)

    expect(run("true").stderr).to eq("")
  end

  it "runs in the checkout beside a private directory bound at ~/.cargo, and refuses a cwd under it" do
    cache = FileUtils.mkdir_p(File.join(@home, "cache", "cargo")).first
    cargo = FileUtils.mkdir_p(File.join(@home, ".cargo", "registry")).first
    private_cargo = Class.new do
      include Lain::Sandbox::Part

      define_method(:binds) { |_call| ["--bind", cache, File.dirname(cargo)] }
    end.new
    with_parts(private_cargo)

    expect(run("touch #{File.dirname(cargo)}/made").exit_status).to eq(0)
    expect(Dir.children(cache)).to eq(["made"])
    [cargo, File.dirname(cargo)].each { |cwd| expect { run("true", cwd:) }.to raise_error(Lain::Error, /REFUSED/) }
  end

  describe "a target spelled through a link" do
    let(:dev) { File.dirname(checkout) }
    let(:devl) { File.join(@home, "devl").tap { File.symlink(dev, _1) } }

    def bound(*words)
      part = Class.new do
        include Lain::Sandbox::Part

        define_method(:binds) { |_call| words }
      end.new
      with_parts(part)
    end

    # What bwrap would do with the same words, so a change that shows the directory again fails on what it loses.
    def refuses_and_loses_nothing(cwd)
      expect { run("touch MARK", cwd:) }.to raise_error(Lain::Error, /REFUSED/)
      allow(Lain::Sandbox::Hidden).to receive(:new).and_return(instance_double(Lain::Sandbox::Hidden, hides?: false))
      run("touch MARK", cwd:)
      expect(File).not_to exist(File.join(cwd, "MARK"))
    end

    it "is refused for a linked directory bound at its link" do
      bound("--bind", devl, devl)
      refuses_and_loses_nothing(dev)
    end

    it "is refused for a directory bound at a link to it" do
      bound("--bind", dev, devl)
      refuses_and_loses_nothing(devl)
    end

    it "is refused for a layer at a link" do
      bound("--overlay-src", devl, "--tmp-overlay", devl)
      refuses_and_loses_nothing(dev)
    end

    it "is refused for a linked ~/.cargo, with ~/.cargo/registry bound after it" do
      real = FileUtils.mkdir_p(File.join(@home, "real", "registry")).first
      cargo = File.join(@home, ".cargo").tap { File.symlink(File.dirname(real), _1) }
      registry = File.join(cargo, "registry")
      bound("--bind", cargo, cargo, "--bind", registry, registry)

      [real, File.dirname(real)].each { |cwd| expect { run("true", cwd:) }.to raise_error(Lain::Error, /REFUSED/) }
    end

    it "is refused when the checkout became a link after the unit was built" do
      unit
      File.rename(checkout, File.join(@home, "moved"))
      File.symlink(dev, checkout)

      refuses_and_loses_nothing(checkout)
    end
  end

  it "empties another mount of the home's files, and the checkout in it still reads" do
    Dir.mktmpdir("sandbox-mounts", "/var/tmp") do |dir|
      twin = File.realpath(dir)
      app = FileUtils.mkdir_p(File.join(twin, "app")).first
      File.write(File.join(twin, "key"), "planted\n")
      text = [[31, 2, "8:2", "/", "/"], [61, 31, "259:1", "/me", @home], [62, 31, "259:1", "/me", twin]]
             .map { |row| "#{row.join(" ")} rw - ext4 /dev/disk rw\n" }.join
      paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
      made = Lain::Sandbox::Unit.for_chat(root: app, paths:, sensitivity:, journal:, home: @home,
                                          mounts: Lain::Sandbox::Mountinfo.new(text))

      capture = described_class.new(inner: Lain::Exec::Local.new, units: units_of(made))
                               .call(command: "touch made; ls -A ..; cat ../key", cwd: app, env: {}, timeout: 10)

      expect([capture.stdout, capture.stderr, File.exist?(File.join(app, "made"))])
        .to match(["app\n", /No such file/, true])
      expect { described_class.new(inner: Lain::Exec::Local.new, units: units_of(made)).call(command: "true", cwd: twin, env: {}, timeout: 5) }
        .to raise_error(Lain::Error, /REFUSED/)
    end
  end

  it "hands the inner exec the directory it checked" do
    link = File.join(File.dirname(@home), "link").tap { File.symlink(checkout, _1) }
    inner = instance_double(Lain::Exec::Local, call: Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: ""))
    described_class.new(inner:, units: units_of(unit)).call(command: "true", cwd: link, env: {}, timeout: 1)

    expect(inner).to have_received(:call).with(hash_including(cwd: checkout))
  end

  it "runs with a home that is a link outside the tmpfs roots, and shows nothing of it" do
    Dir.mktmpdir("sandbox-linked", "/var/tmp") do |dir|
      real = FileUtils.mkdir_p(File.join(File.realpath(dir), "real", "app")).first
      File.write(File.join(File.dirname(real), "key"), "planted\n")
      link = File.join(File.realpath(dir), "home").tap { File.symlink(File.dirname(real), _1) }
      paths = Lain::Paths.new(env: { "HOME" => link, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
      made = Lain::Sandbox::Unit.for_chat(root: File.join(link, "app"), paths:, sensitivity:, journal:, home: link)

      capture = described_class.new(inner: Lain::Exec::Local.new, units: units_of(made))
                               .call(command: "pwd; cat ../key #{link}/key", cwd: real, env: {}, timeout: 10)

      expect([capture.stdout, capture.stderr]).to match(["#{real}\n", /No such file/])
    end
  end

  describe "a cwd the sandbox does not show" do
    let(:victim) { File.join(checkout, "keep.txt").tap { File.write(_1, "keep") } }
    let(:other) { FileUtils.mkdir_p(File.join(@home, "other")).first }
    let(:sweep) { "touch made; find . -name keep.txt -delete" }

    before { victim }

    # The inner exec is a double that takes no message, so a call that reached it would raise another error.
    def refusal(cwd)
      described_class.new(inner: instance_double(Lain::Exec::Local), units: units_of(unit))
                     .call(command: sweep, cwd:, env: {}, timeout: 5)
    rescue Lain::Error => e
      e.message
    end

    it "is refused beside the checkout, with nothing spawned" do
      expect(refusal(other)).to include("REFUSED", other, checkout)
    end

    it "leaves the checkout's file when the real exec is asked" do
      expect { run(sweep, cwd: other) }.to raise_error(Lain::Error, /REFUSED/)
      expect([File.exist?(victim), File.exist?(File.join(other, "made"))]).to eq([true, false])
    end

    it "is refused at each directory above the checkout, where a write would vanish" do
      expect(refusal(File.dirname(checkout))).to include("REFUSED", File.dirname(checkout), checkout)
      expect(refusal(@home)).to include("REFUSED", @home, checkout)
      expect(refusal("/tmp")).to include("REFUSED", "/tmp", checkout)
    end

    it "is refused in the sandbox's own /dev, where a write would vanish" do
      expect(refusal("/dev/shm")).to include("REFUSED", "/dev/shm", checkout)
    end

    it "is refused through a link that leads there" do
      link = File.join(checkout, "out").tap { File.symlink(other, _1) }

      expect(refusal(link)).to include("REFUSED", link, checkout)
    end

    it "is an error result through the bash tool" do
      answer = dispatch_call("bash", { "command" => sweep, "cwd" => other },
                             toolset: Lain::Toolset.new([Lain::Tools::Bash.new(exec:)]),
                             context: Lain::Session.new(worker_env: Lain::WorkerEnv.default.with(cwd: checkout)))

      expect([answer.is_error, File.exist?(victim)]).to eq([true, true])
    end

    it "runs where the sandbox shows the directory: the checkout, below it and outside the tmpfs roots" do
      below = FileUtils.mkdir_p(File.join(checkout, "lib")).first

      expect([checkout, below, "/usr", "/"].map { run("pwd", cwd: _1).stdout })
        .to eq(["#{checkout}\n", "#{below}\n", "/usr\n", "/\n"])
    end

    it "runs nothing when the cwd is deleted under the call" do
      gone = FileUtils.mkdir_p(File.join(checkout, "gone")).first
      asked = 0
      racing = Class.new do
        include Lain::Sandbox::Part

        define_method(:binds) { |_call| (asked += 1) > 1 ? (FileUtils.rm_rf(gone) && []) : [] }
      end.new
      with_parts(racing)

      expect(run("find . -name keep.txt -delete; find / -name keep.txt -delete", cwd: gone).exit_status).not_to eq(0)
      expect(File).to exist(victim)
    end

    it "fails in bwrap rather than running elsewhere when the check and the mounts disagree" do
      allow(Lain::Sandbox::Hidden).to receive(:new).and_return(instance_double(Lain::Sandbox::Hidden, hides?: false))

      capture = run(sweep, cwd: other)

      expect([capture.exit_status, capture.stderr, File.exist?(victim)]).to match([1, /Can't chdir/, true])
    end
  end

  it "runs in a checkout whose root is spelled through a link" do
    link = File.join(File.dirname(@home), "link").tap { File.symlink(checkout, _1) }
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
    linked = Lain::Sandbox::Unit.for_chat(root: link, paths:, sensitivity:, journal:, home: @home)

    capture = described_class.new(inner: Lain::Exec::Local.new, units: units_of(linked))
                             .call(command: "touch new_file; pwd", cwd: link, env: {}, timeout: 10)

    expect([capture.stdout, File.exist?(File.join(checkout, "new_file"))]).to eq(["#{checkout}\n", true])
  end

  it "shows no secret of a home spelled through a link that lands outside the tmpfs roots" do
    Dir.mktmpdir("sandbox-home", "/var/tmp") do |dir|
      real = FileUtils.mkdir_p(File.join(File.realpath(dir), "real")).first
      key = File.join(real, "key").tap { File.write(_1, "planted\n") }
      link = File.join(@home, "linked").tap { File.symlink(real, _1) }
      paths = Lain::Paths.new(env: { "HOME" => link, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
      unit = Lain::Sandbox::Unit.for_chat(root: checkout, paths:, sensitivity:, journal:, home: link)

      capture = described_class.new(inner: Lain::Exec::Local.new, units: units_of(unit))
                               .call(command: "cat #{key} #{link}/key", cwd: checkout, env: {}, timeout: 10)

      expect([capture.stdout, capture.exit_status]).to eq(["", 1])
    end
  end

  describe "lain's own environment" do
    let(:script) do
      "tr '\\0' '\\n' < /proc/1/environ; echo --; tr '\\0' '\\n' < /proc/self/environ; echo --; env; " \
        "cat /proc/*/environ | tr '\\0' '\\n'"
    end

    # Kept by name by the child's allowlist, so only an emptied spawn drops it.
    def seen(planted = "LAIN_PLANTED_MARK", env: {})
      with_env(planted => "planted-value") do
        exec.call(command: script, cwd: checkout, env:, timeout: 10)
      end
    end

    it "is in no process the command can read" do
      expect(seen).to have_attributes(exit_status: 0, stdout: /--/)
      expect(seen.stdout).not_to match(/PLANTED|planted-value|^HOME=|^TMPDIR=/)
    end

    it "is in none of them for a name the caller lends either" do
      expect(seen(env: { "LAIN_LENT_MARK" => "lent" }).stdout).not_to include("LENT")
    end

    it "is in none of them behind the real lain-fence" do
      fence = Lain::Confine::Bwrap.fence_binary
      absent_binary("lain-fence is not built at #{fence}") unless File.executable?(fence)
      fenced = Class.new do
        include Lain::Sandbox::Part

        define_method(:binds) { |_call| ["--ro-bind", fence, fence] }
        def fence_args(_call) = %w[--exec-dir / --read-dir /]
      end.new
      with_parts(fenced)

      expect(seen).to have_attributes(exit_status: 0, stdout: /--/)
      expect(seen.stdout).not_to match(/PLANTED|planted-value/)
    end

    it "gives the command what a part sets, and only that" do
      setting = Class.new do
        include Lain::Sandbox::Part

        def env(_call) = { "PART_SET" => "yes" }
      end.new
      with_parts(setting)

      expect(run("env").stdout.lines.map { _1[/\A\w+/] } - %w[PWD SHLVL _]).to eq(["PART_SET"])
    end
  end

  it "answers for the inner exec what a caller asks before a call" do
    inner = Lain::Exec::Local.new
    outer = described_class.new(inner:, units: units_of(unit))

    expect([outer.child_env, outer.takes_term?(Lain::Shell::Term.of(%w[a], %w[b]))]).to eq([inner.child_env, true])
  end
end

# Nothing here starts bwrap: the inner exec only asks for the argv.
RSpec.describe Lain::Sandbox::Exec, "what it checks before a launch" do
  around { |example| Dir.mktmpdir("sandbox-check") { |dir| (@home = File.realpath(dir)) && example.run } }

  let(:checkout) { File.join(@home, "dev", "app") }
  let(:spawned) { [] }
  let(:inner) do
    Class.new do
      def initialize(spawned) = @spawned = spawned

      def call(command:, launch:, **)
        @spawned << launch.call(command)
        Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
      end
    end.new(spawned)
  end
  let(:deep) { File.join(checkout, "a", "b") }

  def units_of(chat) = Lain::Sandbox::Units.new(chat: -> { chat })

  def fold(*parts) = Lain::Sandbox::Parts::Fold.new(parts)

  before do
    FileUtils.mkdir_p(deep)
    covers = deep
    part = Class.new do
      include Lain::Sandbox::Part

      define_method(:binds) { |_call| ["--tmpfs", covers] }
    end.new
    @parts = ->(root:, **) { fold(Lain::Sandbox::Home.new(root:), part) }
  end

  def run(command: Lain::Shell::Term.of(%w[true]), **)
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
    sensitivity = -> { Lain::Sensitivity.new(home: @home, cwd: checkout) }
    unit = Lain::Sandbox::Unit.for_chat(root: checkout, paths:, sensitivity:, journal: [], home: @home, parts: @parts)
    described_class.new(inner:, units: units_of(unit)).call(command:, cwd: checkout, env: {}, timeout: 5, **)
  end

  def swap
    FileUtils.mv(File.join(checkout, "a"), File.join(checkout, "moved"))
    File.symlink("moved", File.join(checkout, "a"))
  end

  it "launches what lands where it says" do
    expect([run.exit_status, spawned.size]).to eq([0, 1])
  end

  it "judges the mounts once for a pipeline, since every stage mounts the same paths" do
    allow(Lain::Sandbox::Pinning).to receive(:check).and_call_original
    run(command: Lain::Shell::Term.of(%w[true], %w[true], %w[true]))

    expect(Lain::Sandbox::Pinning).to have_received(:check).once
  end

  it "refuses what a command moved, as a result, spawning nothing" do
    swap
    sink = +""
    capture = run(stderr_sink: sink)

    expect([capture.exit_status, spawned]).to eq([Lain::Shell::Pipeline::NOT_PERMITTED, []])
    expect(capture.stderr).to start_with("lain: REFUSED by the sandbox").and include(" a/b,", " a is a link")
    expect(sink).to eq(capture.stderr)
  end

  it "names a refused path relative to the lease's root, not the chat's" do
    swap
    chat_root = File.join(@home, "dev", "chat").tap { FileUtils.mkdir_p(_1) }
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
    sensitivity = -> { Lain::Sensitivity.new(home: @home, cwd: chat_root) }
    chat = Lain::Sandbox::Unit.for_chat(sensitivity:, root: chat_root, paths:, journal: [], home: @home, parts: @parts)
    units = units_of(chat)
    lease = Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: checkout, env: {}),
                                       origin: Lain::Isolation::Lease::Origin.new(path: checkout))
    chat.start
    capture = units.holding(lease, lease.worker_env, shield: ->(&block) { block.call }) do |worker|
      described_class.new(inner:, units:).call(command: Lain::Shell::Term.of(%w[true]), cwd: checkout,
                                               env: worker.env, timeout: 5)
    end

    expect(capture.stderr).to include(" a/b,")
  ensure
    chat&.stop
  end

  it "refuses mounts it cannot read the same way" do
    part = Class.new do
      include Lain::Sandbox::Part

      def binds(_call) = ["--made-up", "/x"]
    end.new
    @parts = ->(root:, **) { fold(Lain::Sandbox::Home.new(root:), part) }

    expect([run.exit_status, run.stderr, spawned])
      .to match([Lain::Shell::Pipeline::NOT_PERMITTED, /\Alain: REFUSED .*--made-up/, []])
  end
end

RSpec.describe Lain::Sandbox::Exec, "on a box with no user namespaces" do
  around { |example| Dir.mktmpdir("sandbox-gap") { |dir| (@home = File.realpath(dir)) && example.run } }

  let(:gap) do
    Lain::Sandbox::Gap::Missing.new(reason: "no user namespaces",
                                    lead: "needs bwrap with user namespaces: run lain doctor",
                                    fixes: ["the sysctl", "the profile"])
  end
  let(:marker) { File.join(@home, "ran") }
  let(:command) { "touch #{marker}; echo hi" }

  def gapped(host_ask: nil, **)
    described_class.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units::NONE, gap:, host_ask:, **)
  end

  def gapped_run(**) = gapped(**).call(command:, cwd: @home, env: {}, timeout: 10)

  it "refuses bash naming lain doctor and the fixes, and runs nothing" do
    expect { gapped_run }
      .to raise_error(Lain::Error, /needs bwrap with user namespaces: run lain doctor.*the sysctl.*the profile/m)
    expect(File.exist?(marker)).to be(false)
  end

  it "refuses when the human declines the unsandboxed run, and runs nothing" do
    asked = []
    host_ask = lambda { |sentence, _digest|
      asked << sentence
      false
    }

    expect { gapped_run(host_ask:) }.to raise_error(Lain::Error, /declined/)
    expect([asked.size, File.exist?(marker)]).to eq([1, false])
  end

  it "says nobody could be asked, not that the human declined, when the answer is nil" do
    expect { gapped_run(host_ask: ->(_sentence, _digest) {}) }
      .to raise_error(Lain::Error, /nobody could be asked/)
    expect(File.exist?(marker)).to be(false)
  end

  it "puts the command in what it asks" do
    asked = []
    gapped_run(host_ask: ->(sentence, _digest) { asked << sentence })

    expect(asked.first).to include("; echo hi")
  end

  it "masks what the call's own env makes secret, in what it asks and in the digest it hands over" do
    known = "plainvalue-7731"
    asked = []
    host_ask = lambda { |sentence, digest|
      asked << [sentence, digest]
      true
    }
    gapped(host_ask:, secrets: ->(env) { [env.fetch("WORKER_TOKEN")] })
      .call(command: "echo #{known}", cwd: @home, env: { "WORKER_TOKEN" => known }, timeout: 10)

    expect(asked.first.first).not_to include(known)
    expect(asked.first.last).to eq(gap.digest("echo #{known}", secrets: [known]))
  end

  it "runs the call bare, saying so with the reason, when the human approves" do
    capture = gapped_run(host_ask: ->(_sentence, _digest) { true })

    expect([capture.stdout, File.exist?(marker)]).to eq(["hi\n", true])
    expect(capture.stderr).to end_with("[ran: unsandboxed, no limits; no user namespaces]\n")
  end

  it "journals the one exec record of an approved bash call as unsandboxed, with the reason" do
    journal = RecordingChannel.new
    bash = Lain::Tools::Bash.new(exec: gapped(host_ask: ->(_sentence, _digest) { true }), journal:)

    bash.call({ command: "echo hi", cwd: @home }, Lain::Tool::Invocation.new(tool_use_id: "tu_gap"))

    expect(journal.events.grep(Lain::Telemetry::Exec).sole)
      .to have_attributes(tool_use_id: "tu_gap",
                          plan: a_hash_including("boundary" => "sandbox", "sandbox" => "none",
                                                 "reason" => "no user namespaces"))
  end

  it "asks once for each call" do
    asked = 0
    host_ask = lambda { |_sentence, _digest|
      asked += 1
      true
    }
    2.times { gapped_run(host_ask:) }

    expect(asked).to eq(2)
  end
end
