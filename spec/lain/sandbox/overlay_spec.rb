# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::Overlay, :seam do
  let(:supported) { true }
  let(:dropped) { "none of them are in the lease.*dropped when its hold ends" }
  let(:settling) { true }
  let(:probe) { instance_double(Lain::Confine::Probe, supports?: supported) }
  let(:lease) do
    Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: leased, env: {}),
                               origin: Lain::Isolation::Lease::Origin.new(path: leased))
  end
  let(:overlay) { described_class.new(lease:, probe:, tmp: @tmp, **(settling ? {} : { keep: false })) }
  let(:journal) { [] }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:exec) do
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
    unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: leased, paths:, journal:, home: @home)
    allow(Lain::Sandbox::Parts).to receive(:standard)
      .and_return([Lain::Sandbox::Home.new(root: leased), overlay])
    Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit }))
  end
  let(:leased) { File.join(@home, "dev", "lease").tap { FileUtils.mkdir_p(_1) } }

  around do |example|
    Dir.mktmpdir("sandbox-overlay", "/tmp") do |dir|
      @home = File.join(File.realpath(dir), "home")
      @tmp = File.join(File.realpath(dir), "upper").tap { FileUtils.mkdir_p(_1) }
      example.run
    end
  end

  before do
    absent_binary("bwrap cannot make an overlay on this host") unless
      system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--overlay-src", "/usr",
             "--tmp-overlay", "/mnt", "--", "true", %i[out err] => File::NULL)
  end

  def run(command, id: "call-1", checkout: :rw)
    call = Lain::CallContext.new(call_id: id, tool_use_id: "t", checkout:, root: leased)
    Lain::CallContext.within(call) do
      exec.call(command:, cwd: leased, env: {}, timeout: 10)
    end
  end

  def lease_files
    Dir.glob("**/*", File::FNM_DOTMATCH, base: leased).reject { _1.end_with?("/.") || _1 == "." }.sort
  end

  def started
    overlay.start
    yield
  ensure
    overlay.stop
  end

  describe "a call that writes a.rb and deletes b.rb" do
    before do
      File.write(File.join(leased, "b.rb"), "b\n")
      FileUtils.mkdir_p(File.join(leased, "dd"))
      File.write(File.join(leased, "dd", "old"), "old\n")
    end

    it "lands in the lease as the call ends, deletions included and no whiteout" do
      started do
        run("echo a > a.rb && rm b.rb && rm -r dd && mkdir dd && echo n > dd/new && mkdir sub && ln -s a.rb sub/ln")

        expect(lease_files).to eq(%w[a.rb dd dd/new sub sub/ln])
        expect(File.readlink(File.join(leased, "sub", "ln"))).to eq("a.rb")
        expect(lease_files.map { File.lstat(File.join(leased, _1)).chardev? }).to all(be(false))
        expect(run("cat a.rb; test -e b.rb || echo gone").stdout).to eq("a\ngone\n")
      end
    end

    it "keeps what a pipeline's stages wrote, each in an upper of its own" do
      started do
        run("echo a | cat > p.rb; cat p.rb | cat > q.rb")

        expect(File.read(File.join(leased, "q.rb"))).to eq("a\n")
      end
    end

    it "keeps the writes of 10 calls in a row, none refused for a busy mount" do
      started do
        results = Array.new(10) { |i| run("echo #{i} >> log; wc -l < log") }

        expect(results.map { _1.stderr.strip }).to all(be_empty)
        expect(File.read(File.join(leased, "log")).lines.size).to eq(10)
      end
    end

    it "runs 2 calls of one lease one after the other, and both succeed" do
      started do
        first = Thread.new { run("sleep 0.3; echo x > x.rb; cat x.rb", id: "one") }
        sleep 0.1
        second = Thread.new { run("echo y > y.rb; cat y.rb", id: "two") }

        expect([first.value.stdout, second.value.stdout]).to eq(%W[x\n y\n])
        expect(lease_files).to include("x.rb", "y.rb")
      end
    end

    it "leaves no directory in the tmpdir the overlay uses once the lease's unit has stopped" do
      started { run("echo a > a.rb") }

      expect(Dir.children(@tmp)).to be_empty
    end

    context "when the caller settles each call itself" do
      let(:settling) { false }

      it "leaves the lease as it was until the call is kept" do
        started do
          run("echo a > a.rb && rm b.rb")

          expect(lease_files).to eq(%w[b.rb dd dd/old])
        end
      end

      it "puts the lease back when undone, with no whiteout in it" do
        started do
          run("echo a > a.rb && rm b.rb && rm -r dd")
          overlay.undo

          expect(lease_files).to eq(%w[b.rb dd dd/old])
          expect(File.read(File.join(leased, "b.rb"))).to eq("b\n")
          expect(run("test -e a.rb || echo absent").stdout).to eq("absent\n")
        end
      end

      it "copies the writes into the lease when kept" do
        started do
          run("echo a > a.rb && rm b.rb && rm -r dd && mkdir dd && echo n > dd/new")
          overlay.keep

          expect(lease_files).to eq(%w[a.rb dd dd/new])
          expect(lease_files.map { File.lstat(File.join(leased, _1)).chardev? }).to all(be(false))
        end
      end

      it "keeps nothing a second time" do
        started do
          run("echo a > a.rb")
          overlay.keep
          run("rm a.rb")
          overlay.undo

          expect(File).to exist(File.join(leased, "a.rb"))
        end
      end
    end
  end

  context "when the caller settles each call itself" do
    let(:settling) { false }

    it "lets what a call builds in target/ stay when the call is undone" do
      FileUtils.mkdir_p(File.join(leased, "target"))
      started do
        run("echo built > target/out && echo src > s.rb")
        overlay.undo

        expect(lease_files).to eq(%w[target target/out])
      end
    end

    it "refuses to keep a link out of the lease, and keeps none of the other writes" do
      started do
        run("echo a > a.rb && ln -s /etc/passwd evil")

        expect { overlay.keep }.to raise_error(Lain::Error, /evil.*outside the lease/)
        expect(lease_files).to be_empty
      end
    end
  end

  it "refuses a call's link out of the lease as the call ends, tells the call so, and keeps none of its writes" do
    started do
      result = run("echo a > a.rb && ln -s /etc/passwd evil")

      expect(result.stderr).to match(/evil.*outside the lease.*#{dropped}/)
      expect(lease_files).to be_empty
      expect(run("echo b > b.rb").stderr).not_to include("outside the lease")
      expect(lease_files).to eq(%w[b.rb])
    end
  end

  it "refuses a call's FIFO as the call ends, tells the call so, and keeps none of its writes" do
    started do
      result = run("echo a > a.rb && mkfifo ff")

      expect(result.stderr).to match(/ff.*neither a file.*#{dropped}/)
      expect(lease_files).to be_empty
    end
  end

  describe "a call that leaves a directory it cannot be written into, or a file it cannot be read from" do
    after { FileUtils.chmod_R(0o700, leased) }

    it "keeps the directory's files and every other write, and the directory's own mode" do
      started do
        result = run("mkdir ro && echo f > ro/f && chmod 555 ro && echo z > z.rb")

        expect(result.stderr).to be_empty
        expect(lease_files).to eq(%w[ro ro/f z.rb])
        expect(File.stat(File.join(leased, "ro")).mode & 0o777).to eq(0o555)
      end
    end

    it "keeps a nested directory under a parent that is read-only too, whatever order their modes are set in" do
      started do
        result = run("mkdir -p p/c && echo f > p/c/f && chmod 555 p/c && chmod 500 p")

        expect(result.stderr).to be_empty
        expect([File.stat(File.join(leased, "p")).mode & 0o777, File.stat(File.join(leased, "p/c")).mode & 0o777])
          .to eq([0o500, 0o555])
        expect(lease_files).to eq(%w[p p/c p/c/f])
      end
    end

    it "refuses the whole keep under a parent nothing can enter, since its files cannot be reached" do
      started do
        result = run("mkdir -p p/c && echo f > p/c/f && echo a > a.rb && chmod 000 p")

        expect(result.stderr).to match(/stopped.*part of the lease may already have changed/)
        expect(lease_files).to be_empty
      end
    end

    it "refuses the whole keep for a file it cannot read, naming it, and keeps the writes waiting" do
      started do
        result = run("echo a > a.rb && echo s > s && chmod 000 s")

        expect(result.stderr).to match(/\bs\b.*cannot be read.*#{dropped}/)
        expect(lease_files).to be_empty
        expect { overlay.keep }.to raise_error(Lain::Error, /cannot be read/)
        overlay.undo
        expect(Dir.glob("#{@tmp}/*/*")).to be_empty
      end
    end

    it "keeps the writes waiting when the copy stops partway, and tells the call" do
      started do
        copied = 0
        allow(FileUtils).to receive(:cp).and_wrap_original do |original, *args, **options|
          copied += 1
          raise Errno::ENOSPC, "no room" if copied == 2

          original.call(*args, **options)
        end
        result = run("echo 1 > one && echo 2 > two")

        expect(result.stderr).to match(/stopped.*no room.*may already have changed.*dropped when its hold/)
        expect(Dir.glob("#{@tmp}/*/*")).not_to be_empty
        overlay.undo
        expect(Dir.glob("#{@tmp}/*/*")).to be_empty
      end
    end

    it "leaves no stage directory behind when a read-only directory was kept, or was left waiting" do
      started do
        run("mkdir ro && echo f > ro/f && chmod 555 ro")

        expect(Dir.glob("#{@tmp}/*/*")).to be_empty
      end
      expect(Dir.children(@tmp)).to be_empty
    end
  end

  context "when the caller settles each call itself and a read-only directory waits" do
    let(:settling) { false }

    it "leaves nothing in the tmpdir once the overlay has stopped" do
      started { run("mkdir ro && echo f > ro/f && chmod 555 ro") }

      expect(Dir.children(@tmp)).to be_empty
    end
  end

  it "mounts nothing for a call that may not write" do
    started do
      call = instance_double(Lain::CallContext, checkout: :ro, call_id: "x")

      expect([overlay.prefix(call), overlay.binds(call)]).to eq([[], []])
    end
  end

  describe "a box whose bwrap mounts no overlay" do
    let(:supported) { false }

    it "is not active, adds no words and leaves a call's writes to the snapshot" do
      started do
        call = instance_double(Lain::CallContext, checkout: :rw, call_id: "x")

        expect([overlay.active?, overlay.prefix(call), overlay.binds(call)]).to eq([false, [], []])
        run("echo a > a.rb")

        expect(lease_files).to eq(%w[a.rb])
        expect { overlay.undo }.not_to raise_error
      end
    end
  end

  describe "#writing" do
    it "waits for the call that holds the overlay, and holds the next call out" do
      started do
        call = instance_double(Lain::CallContext, checkout: :rw, call_id: "held")
        overlay.prefix(call)
        order = Queue.new
        writer = Thread.new { overlay.writing { order << :wrote } }
        sleep 0.05
        order << :call_ended
        overlay.after(call)
        writer.join

        expect([order.pop, order.pop]).to eq(%i[call_ended wrote])
      end
    end
  end

  describe "in a lease's unit, found by the env its worker is handed" do
    let(:chat_root) { File.join(@home, "dev", "chat").tap { FileUtils.mkdir_p(_1) } }
    let(:shield) { ->(&block) { block.call } }
    let(:real_probe) { Lain::Confine::Probe.new(fence: Lain::Confine::Bwrap.fence_binary, journal:) }
    let(:chat) do
      paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run") })
      Lain::Sandbox::Unit.for_chat(sensitivity:, root: chat_root, paths:, journal:, home: @home, probe: chosen_probe)
    end
    let(:chosen_probe) { real_probe }
    let(:units) { Lain::Sandbox::Units.new(chat: -> { chat }) }
    let(:sandbox) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units:) }

    before do
      allow(Dir).to receive(:tmpdir).and_return(@tmp)
      allow(Lain::Sandbox::Parts).to receive(:standard).and_return([Lain::Sandbox::Home.new(root: leased)])
    end

    def held(&block)
      origin = Lain::Isolation::Lease::Origin.new(path: leased)
      env = Lain::WorkerEnv.new(cwd: leased, env: {})
      units.holding(Lain::Isolation::Lease.new(worker_env: env, origin:), env, shield:, &block)
    end

    def overlay_of(env) = units.for(env.env).parts.grep(described_class).first

    def ran(env, command, id: "c#{rand(1_000_000)}")
      call = Lain::CallContext.new(call_id: id, tool_use_id: "t", checkout: :rw, root: leased)
      Lain::CallContext.within(call) do
        sandbox.call(command:, cwd: leased, env: env.env, timeout: 10)
      end
    end

    def edit(env, path, from, to)
      session = Lain::Session.new(worker_env: env).record_read(path)
      invocation = Lain::Tool::Invocation.new(tool_use_id: "tu", context: session)
      Lain::Tools::EditFile.new(units:).call({ path:, old_string: from, new_string: to }, invocation)
    end

    it "keeps a call that writes a.rb and deletes b.rb in the lease, with no whiteout, and none of it in the tmpdir" do
      File.write(File.join(leased, "b.rb"), "b\n")
      held do |env|
        ran(env, "echo a > a.rb && rm b.rb")

        expect(lease_files).to eq(%w[a.rb])
        expect(Dir.children(@tmp).flat_map { Dir.children(File.join(@tmp, _1)) }).to be_empty
      end
    end

    it "leaves the lease's writes in it, and the tmpdir empty, once the unit has stopped" do
      held { |env| ran(env, "echo a > a.rb") }

      expect(lease_files).to eq(%w[a.rb])
      expect(Dir.children(@tmp)).to be_empty
    end

    it "lets edit_file see what bash wrote, and bash see what edit_file wrote" do
      path = File.join(leased, "f.txt")
      File.write(path, "one\n")
      held do |env|
        ran(env, "echo two > f.txt")
        edit(env, path, "two", "three")

        expect(ran(env, "cat f.txt").stdout).to eq("three\n")
        expect(File.read(path)).to eq("three\n")
      end
    end

    it "keeps an edit_file of the lease waiting for a running call, and lands it after, never in the lower mounted" do
      File.write(File.join(leased, "f.txt"), "one\n")
      held do |env|
        call = Thread.new { ran(env, "sleep 0.4; echo during > during.txt") }
        sleep 0.15
        edited = Thread.new { edit(env, File.join(leased, "f.txt"), "one", "two") }
        sleep 0.1
        expect(File.read(File.join(leased, "f.txt"))).to eq("one\n")
        call.join
        edited.join

        expect(File.read(File.join(leased, "f.txt"))).to eq("two\n")
        expect(File.read(File.join(leased, "during.txt"))).to eq("during\n")
      end
    end

    context "when bwrap mounts no overlay" do
      let(:chosen_probe) { instance_double(Lain::Confine::Probe) }

      before do
        allow(chosen_probe).to receive(:supports?) do |layer|
          journal << Lain::Telemetry::CapabilityDegraded.new(capability: layer, requirer: "x", provider: "none")
          false
        end
      end

      it "journals overlay degraded and runs the call with no overlay mounted" do
        held do |env|
          ran(env, "echo a > a.rb")
          expect(overlay_of(env)).not_to be_active
        end

        expect(journal.map(&:capability)).to eq([:overlay])
        expect(lease_files).to eq(%w[a.rb])
      end
    end

    it "builds no overlay for the chat's own unit, which is what --isolation none runs in" do
      expect(chat.parts.map(&:class)).not_to include(described_class)
    end
  end

  it "is no part of the chat's own sandbox" do
    run = File.join(@home, "run")
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => run })
    unit = instance_double(Lain::Sandbox::Unit, journal:, runtime_dir: File.join(run, "unit"), paths:,
                                                grants: Lain::Sandbox::Grants.new(File.join(@home, "grants")),
                                                remake_runtime_dir: nil, mounts: Lain::Sandbox::Mountinfo::IDENTITY)
    parts = Lain::Sandbox::Parts.standard(unit:, root: leased, home: @home, sensitivity:)

    expect(parts.map(&:class)).not_to include(described_class)
    expect(Lain::Sandbox::Argv.for(parts, Lain::CallContext::NONE, term: %w[true], home: @home)).not_to include(
      "--overlay"
    )
  end
end
