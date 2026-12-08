# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Unit do
  let(:journal) { RecordingChannel.new }
  let(:events) { [] }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: "/home/tester", cwd: "/srv/app") } }
  # 1 filesystem, so no example depends on what is mounted on the box it runs on.
  let(:mounts) { mountinfo }

  # RSpec does not rescue these, so 1 let out would end the run with every later example unrun and 0 failures.
  around do |example|
    example.run
  rescue SystemExit, SignalException, NoMemoryError, Async::Cancel => e
    raise "a #{e.class} was let out of the example"
  end

  around do |example|
    Dir.mktmpdir("sandbox-unit", "/tmp") do |dir|
      @run = File.realpath(dir)
      example.run
    end
  end

  def mountinfo(*rows)
    lines = [[31, 2, "8:2", "/", "/"], *rows].map { |row| "#{row.join(" ")} rw - ext4 /dev/disk rw\n" }
    Lain::Sandbox::Mountinfo.new(lines.join)
  end

  def unit = @unit ||= new_unit

  def new_unit
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run,
                                   "XDG_STATE_HOME" => File.join(@run, "state") })
    given = @given
    keywords = given ? { parts: ->(**) { Lain::Sandbox::Parts::Fold.new(given) } } : {}
    described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:,
                             **keywords)
  end

  # Real config files under a made home and a made project root, so the store is read by the production path.
  def declaring(user: nil, project: nil, trust: true, &)
    Dir.mktmpdir("sandbox-project", "/var/tmp") do |root|
      paths = Lain::Paths.new(env: { "HOME" => @run, "XDG_CONFIG_HOME" => File.join(@run, "config"),
                                     "XDG_STATE_HOME" => File.join(@run, "state"), "XDG_RUNTIME_DIR" => @run })
      raise "HOME is not the made directory" unless paths.home == @run

      write_config(paths.user_config, user) { Lain::Project::Trust.for_user(paths:).grant! }
      dir = Lain::ProjectDir.new(root: File.realpath(root), paths:)
      write_config(dir.config, project) { Lain::Project::Trust.for(project_dir: dir, paths:).grant! if trust }
      chat(File.realpath(root), paths, &)
    end
  end

  def chat(root, paths) = yield(described_class.for_chat(sensitivity:, root:, paths:, journal:, home: @run, mounts:))

  def write_config(path, body)
    return unless body

    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
    yield
  end

  def unit_dirs = Dir.glob(File.join(@run, "lain", "sandbox", "*"))

  def part(name, start: -> {}, stop: -> {})
    events = self.events
    Class.new do
      include Lain::Sandbox::Part

      define_method(:start) { (events << [:start, name]) && start.call }
      define_method(:stop) { (events << [:stop, name]) && stop.call }
    end.new
  end

  def parts(*given) = @given = given

  it "holds the standard parts as a fold, built once" do
    expect(unit.parts).to be_a(Lain::Sandbox::Parts::Fold)
    expect(unit.parts).to equal(unit.parts)
  end

  it "holds a Scope made from a probe of the env the commands are started with, not the process's" do
    found = Lain::Limits::None
    allow(Lain::Limits).to receive(:detect).and_return(found)
    allow(Lain::Sandbox::Scope).to receive(:for).and_call_original

    with_env("XDG_RUNTIME_DIR" => "/run/user/9", "DBUS_SESSION_BUS_ADDRESS" => "unix:path=/x") do
      Lain::Sandbox::Parts.standard(unit:, root: "/srv/app", home: "/home/tester", sensitivity:)
    end

    no_bus = satisfy { |env| !env.key?("DBUS_SESSION_BUS_ADDRESS") }
    reached = a_hash_including("XDG_RUNTIME_DIR" => "/run/user/9").and(no_bus)
    expect(Lain::Limits).to have_received(:detect).with(env: reached)
    expect(Lain::Sandbox::Scope).to have_received(:for).with(limits: found, journal:)
  end

  it "hands a builder itself, its root and its home, and folds what it answers" do
    handed = []
    builder = lambda do |unit:, root:, home:|
      handed << [unit, root, home]
      Lain::Sandbox::Parts::Fold.new([Lain::Sandbox::Home.new(root:)])
    end
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
    made = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:,
                                    parts: builder)

    expect(made.parts).to be_a(Lain::Sandbox::Parts::Fold)
    expect(handed).to eq([[made, "/srv/app", "/home/tester"]])
  end

  it "hands the standard parts every other keyword it was given" do
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
    made = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:,
                                    env: { "LAIN_SPEC_PASSED" => "yes" }, env_pass: %w[LAIN_SPEC_PASSED])

    passed = made.parts.grep(Lain::Sandbox::Environment).sole.env(Lain::CallContext::NONE)
    expect(passed).to eq("LAIN_SPEC_PASSED" => "yes")
  end

  it "keeps the floor and first contact its proxy asks, so a fetch is asked what a command is asked" do
    allow(Lain::Sandbox::Proxy::Server).to receive(:new).and_call_original
    unit.parts

    expect(unit.floor).to be_a(Lain::Sandbox::Proxy::Floor)
    expect(unit.first_contact).to be_a(Lain::Sandbox::FirstContact)
    expect(Lain::Sandbox::Proxy::Server)
      .to have_received(:new).with(hash_including(floor: unit.floor, first_contact: unit.first_contact))
  end

  it "answers the root and journal a part reads" do
    expect([unit.root, unit.journal]).to eq(["/srv/app", journal])
  end

  it "keeps the paths it was built with, which the parts read" do
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })

    expect(described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester",
                                    mounts:).paths)
      .to equal(paths)
  end

  # The only start the Packages part gets in production is the unit's, which Wiring and Units#lit both run before
  # the first call, so HEAD's snapshot is taken before anything a call commits.
  it "starts its Packages part with the unit, so a lockfile change committed in the first call is judged" do
    root = File.join(@run, "app")
    FileUtils.mkdir_p(root)
    lock = ->(*gems) { "GEM\n  remote: https://rubygems.org/\n  specs:\n#{gems.map { "    #{_1}\n" }.join}\n" }
    SeedRepo.derived([:unit_packages], into: root) do |dir|
      File.write(File.join(dir, "Gemfile.lock"), lock.call("rack (3.0.8)"))
      SeedRepo.git(dir, "add", "-A")
      SeedRepo.git(dir, "commit", "-q", "-m", "lock")
    end
    queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new))
    board = Struct.new(:approvals).new(queue)
    paths = Lain::Paths.new(env: { "HOME" => @run, "XDG_STATE_HOME" => File.join(@run, "state"),
                                   "XDG_RUNTIME_DIR" => @run })
    chat = described_class.for_chat(sensitivity:, root: File.realpath(root), paths:, journal:, home: @run, mounts:,
                                    board: -> { board })
    chat.start
    File.write(File.join(root, "Gemfile.lock"), lock.call("rack (3.0.8)", "rexml (2.0.0)"))
    SeedRepo.git(root, "commit", "-qam", "deps")
    packages = chat.parts.grep(Lain::Sandbox::Packages).sole

    notes = packages.after(a_call(call_id: "call-1", root: File.realpath(root)), journal:)
    chat.stop

    expect(notes.sole).to include("rexml 2.0.0 needs approval")
  end

  it "refuses a root that holds the directory the project's approved packages are kept in" do
    root = File.join(@run, "app")
    FileUtils.mkdir_p(root)
    paths = Lain::Paths.new(env: { "HOME" => @run, "XDG_STATE_HOME" => File.join(root, "state"),
                                   "XDG_RUNTIME_DIR" => @run })
    bare = Struct.new(:dirs).new([])

    expect do
      described_class.new(root: File.realpath(root), paths:, dir: described_class::RuntimeDir.for(paths), journal:,
                          grants: -> { bare }, home: @run, mounts:, sensitivity:)
    end.to raise_error(Lain::Error, /--boundary sandbox cannot run.*package store/)
  end

  it "creates its runtime dir, for its user alone, and then starts each part in order" do
    seen = []
    parts(part(:a, start: -> { seen << File.stat(unit.runtime_dir).mode.to_s(8)[-3..] }), part(:b))

    unit.start

    expect([unit_dirs, seen, events]).to eq([[unit.runtime_dir], ["700"], [%i[start a], %i[start b]]])
  end

  it "stops the parts in reverse and removes its runtime dir" do
    parts(part(:a), part(:b))
    unit.start
    events.clear

    unit.stop

    expect([events, unit_dirs]).to eq([[%i[stop b], %i[stop a]], []])
  end

  it "stops only the parts that started" do
    parts(part(:a), part(:b, start: -> { raise "no b" }), part(:c))
    expect { unit.start }.to raise_error("no b")
    events.clear

    unit.stop

    expect([events, unit_dirs]).to eq([[%i[stop a]], []])
  end

  it "journals a part that fails to stop, and stops the rest" do
    parts(part(:a), part(:b, stop: -> { raise IOError, "held" }))
    unit.start

    expect { unit.stop }.not_to raise_error
    expect(journal.events.sole).to have_attributes(class: Lain::Telemetry::CapabilityDegraded, provider: /held/)
    expect([events.last, unit_dirs]).to eq([%i[stop a], []])
  end

  it "raises nothing when the journal is already closed" do
    allow(journal).to receive(:<<).and_raise(IOError, "closed")
    parts(part(:a, stop: -> { raise "late" }))
    unit.start

    expect { unit.stop }.not_to raise_error
  end

  it "names a directory of its own, so 2 chats share none" do
    expect(new_unit.runtime_dir).not_to eq(unit.runtime_dir)
  end

  describe "#for_lease" do
    let(:lease) do
      path = "/srv/lease-7"
      Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: path, env: {}),
                                 origin: Lain::Isolation::Lease::Origin.new(path:))
    end

    it "answers a unit rooted at the lease's checkout, with the chat's journal, grants and home" do
      leased = unit.for_lease(lease)

      expect(leased).to have_attributes(root: "/srv/lease-7", journal:, grants: unit.grants, home: "/home/tester")
    end

    it "shares the chat's approved set, so a lease opens no store of its own" do
      expect(unit.for_lease(lease).approved).to equal(unit.approved)
    end

    it "builds its parts over the lease's checkout, with an overlay of the lease and the chat's probe" do
      handed = []
      builder = lambda do |unit:, root:, home:|
        handed << [unit, root, home]
        Lain::Sandbox::Parts::Fold.new([part(:scope), Lain::Sandbox::Home.new(root:)])
      end
      chat = described_class.for_chat(sensitivity:, root: "/srv/app", paths: unit.paths, journal:,
                                      home: "/home/tester", mounts:, parts: builder, probe: unit.probe)
      leased = chat.for_lease(lease)

      expect(leased.parts.overlay).to be_a(Lain::Sandbox::Overlay)
      expect(handed).to eq([[leased, "/srv/lease-7", "/home/tester"]])
    end

    it "asks the chat's first contact, so a no to a leased child's host is a no to every tool of the chat" do
      leased = unit.for_lease(lease)
      allow(Lain::Sandbox::Proxy::Server).to receive(:new).and_call_original
      leased.parts

      expect(leased.first_contact).to equal(unit.first_contact)
      expect(Lain::Sandbox::Proxy::Server)
        .to have_received(:new).with(hash_including(first_contact: unit.first_contact)).at_least(:once)
    end

    it "hands a lease the probe the chat's unit was given, and a chat given none offers no overlay" do
      given = instance_double(Lain::Confine::Probe)
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
      chat = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:,
                                      probe: given)

      expect([chat.for_lease(lease).probe, unit.probe.supports?(:overlay)]).to eq([given, false])
    end

    it "puts an overlay of the lease after the home, and gives the chat's unit none" do
      parts(part(:scope), Lain::Sandbox::Home.new(root: "/srv/app"), part(:toolchains),
            Lain::Sandbox::ProxyPart.new(server: Object.new))
      leased = unit.for_lease(lease).parts

      expect(leased.map { _1.class.name })
        .to eq([nil, "Lain::Sandbox::Home", "Lain::Sandbox::Overlay", nil, "Lain::Sandbox::ProxyPart"])
      expect(unit.parts.map { _1.class.name }).not_to include("Lain::Sandbox::Overlay")
    end

    it "folds the run-later binds into a lease's parts after its overlay" do
      held = unit.for_lease(lease).parts.map(&:class)

      expect(held.index(Lain::Sandbox::RunLaterBinds)).to be > held.index(Lain::Sandbox::Overlay)
    end

    it "keeps a runtime directory of its own beside the chat's, named by its id" do
      leased = unit.for_lease(lease)
      [unit, leased].each(&:start)

      expect(unit_dirs).to contain_exactly(unit.runtime_dir, leased.runtime_dir)
      expect([leased.id, unit.id]).to eq([File.basename(leased.runtime_dir), File.basename(unit.runtime_dir)])
      expect(leased.id).not_to eq(unit.id)
    end

    it "removes its own directory when it stops, and leaves the chat's" do
      leased = unit.for_lease(lease)
      [unit, leased].each(&:start)
      leased.stop

      expect(unit_dirs).to eq([unit.runtime_dir])
    end

    # Outside /tmp, which the sandbox empties whole.
    it "reads the mounts the chat unit was given, so a lease empties the home's other mounts too" do
      Dir.mktmpdir("sandbox-twin", "/var/tmp") do |dir|
        home = File.join(File.realpath(dir), "home").tap { FileUtils.mkdir_p(_1) }
        twin = File.join(File.dirname(home), "twin").tap { FileUtils.mkdir_p(_1) }
        held = File.join(home, "lease").tap { FileUtils.mkdir_p(_1) }
        seen = mountinfo([61, 31, "259:1", "/me", home], [62, 31, "259:1", "/me", twin])
        made = described_class.for_chat(sensitivity:, root: File.join(home, "app"), journal:, home:, mounts: seen,
                                        paths: Lain::Paths.new(env: { "HOME" => home, "XDG_RUNTIME_DIR" => @run }))
        allow(Lain::Sandbox::Mountinfo).to receive(:read).and_return(mountinfo)
        origin = Lain::Isolation::Lease::Origin.new(path: held)
        leased = made.for_lease(Lain::Isolation::Lease.new(worker_env: lease.worker_env, origin:))

        expect([made.masks, leased.masks]).to eq([[twin], [twin]])
      end
    end

    it "refuses a lease root that is the chat's root, holds it, or is the home or /" do
      %w[/srv/app /srv /home/tester /].each do |path|
        held = Lain::Isolation::Lease.new(worker_env: lease.worker_env,
                                          origin: Lain::Isolation::Lease::Origin.new(path:))

        expect { unit.for_lease(held) }.to raise_error(Lain::Error, /#{Regexp.escape(path)}/), path
      end
    end

    it "refuses a lease root that reaches the chat's root through a link" do
      real = File.join(@run, "app").tap { FileUtils.mkdir_p(_1) }
      link = File.join(@run, "link").tap { File.symlink(real, _1) }
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
      chat = described_class.for_chat(sensitivity:, root: real, paths:, journal:, home: "/home/tester", mounts:)
      held = Lain::Isolation::Lease.new(worker_env: lease.worker_env,
                                        origin: Lain::Isolation::Lease::Origin.new(path: link))

      expect { chat.for_lease(held) }.to raise_error(Lain::Error, /it holds/)
    end

    it "refuses a checkout that shows what the sandbox hides" do
      home = Lain::Isolation::Lease::Origin.new(path: "/home")
      held = Lain::Isolation::Lease.new(worker_env: lease.worker_env, origin: home)

      expect { unit.for_lease(held) }.to raise_error(Lain::Error, /--boundary sandbox cannot run/)
    end
  end

  it "keeps a socket-length limit on the directory beside a bounded one" do
    long = File.join("/tmp", "a" * 80, "sandbox", "x")

    expect { described_class::RuntimeDir.new(long, bounded: true).sibling.start }
      .to raise_error(Lain::Error, /too long/)
  end

  it "makes the directories above it for its user alone" do
    old = File.umask(0o022)
    unit.start

    expect(%w[lain lain/sandbox].map { File.stat(File.join(@run, _1)).mode & 0o777 }).to eq([0o700, 0o700])
  ensure
    File.umask(old)
  end

  it "tightens a directory of its own that others could write" do
    FileUtils.mkdir_p(File.join(@run, "lain", "sandbox"))
    File.chmod(0o777, File.join(@run, "lain", "sandbox"))
    unit.start

    expect(File.stat(File.join(@run, "lain", "sandbox")).mode & 0o777).to eq(0o700)
  end

  it "refuses a directory above it that is another user's" do
    FileUtils.mkdir_p(File.join(@run, "lain"))
    allow(Process).to receive(:euid).and_return(Process.euid + 1)

    expect { unit.start }.to raise_error(Lain::Error, /#{File.join(@run, "lain")} .*not yours/)
    expect(unit_dirs).to be_empty
  end

  it "refuses a link in its place, whoever owns where it leads" do
    FileUtils.mkdir_p([File.join(@run, "lain"), File.join(@run, "elsewhere")])
    File.symlink(File.join(@run, "elsewhere"), File.join(@run, "lain", "sandbox"))

    expect { unit.start }.to raise_error(Lain::Error, /sandbox/)
    expect(Dir.children(File.join(@run, "elsewhere"))).to be_empty
  end

  it "names the path and the reason when its directory cannot be made" do
    File.write(File.join(@run, "lain"), "a file")

    expect { unit.start }.to raise_error(Lain::Error, /#{File.join(@run, "lain")}/)
  end

  it "keeps the runtime dir in lain's state dir when there is no XDG_RUNTIME_DIR" do
    paths = Lain::Paths.new(env: { "HOME" => @run })
    dir = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: @run, mounts:).runtime_dir

    expect(File.dirname(dir)).to eq(File.join(@run, ".local/state/lain/sandbox"))
  end

  it "refuses a state dir too long for a socket beneath it" do
    paths = Lain::Paths.new(env: { "HOME" => File.join(@run, "h" * 80) })
    long = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: @run, mounts:)

    expect { long.start }.to raise_error(Lain::Error, /too long for a socket.*XDG_RUNTIME_DIR/)
  end

  describe "a stop that meets more than a StandardError" do
    def stopping(unwinding = nil, **raised)
      parts(*raised.map { |name, error| part(name, stop: -> { raise error, name.to_s }) })
      unit.start
      unit.stop(unwinding)
    end

    it "journals a ScriptError and goes on" do
      stopping(a: NotImplementedError)

      expect([unit_dirs, journal.events.size]).to eq([[], 1])
    end

    [SystemExit, Interrupt, Async::Cancel].each do |signal|
      it "stops the rest and removes the directory before a #{signal} goes on" do
        expect { stopping(a: KeyError, b: signal) }.to raise_error(signal)
        expect([events.last, unit_dirs]).to eq([%i[stop a], []])
      end
    end

    it "lets an Interrupt yield to the crash it is told is unwinding" do
      expect { stopping(KeyError.new("original"), b: Interrupt) }.not_to raise_error
      expect(unit_dirs).to be_empty
    end

    [SystemExit, Async::Cancel].each do |signal|
      it "never swallows a #{signal} for a crash" do
        expect { stopping(KeyError.new("original"), b: signal) }.to raise_error(signal)
      end

      it "never replaces a #{signal} that is unwinding" do
        expect { stopping(signal.new, b: SystemExit, a: Interrupt) }.not_to raise_error
      end

      it "surfaces a #{signal} over an Interrupt another part raised first" do
        expect { stopping(a: signal, b: Interrupt) }.to raise_error(signal)
      end
    end

    # Returned and never let out, so a regression fails an example rather than ending the run.
    def met(unwinding = nil, *raised)
      @unit = nil
      stops = raised.map { |error| part(:raising, stop: -> { raise error }) }
      parts(part(:first), *stops.reverse)
      unit.start
      unit.stop(unwinding)
    rescue Exception => e # rubocop:disable Lint/RescueException
      e
    end

    it "surfaces the first of 2 Interrupts" do
      raised = [Interrupt.new("first"), Interrupt.new("second")]

      expect(met(nil, *raised)).to be(raised.first)
    end

    it "takes a signal that is no Interrupt for an exit, so neither a crash nor an Interrupt swallows it" do
      term = SignalException.new("TERM")

      expect([met(KeyError.new, term), met(nil, Interrupt.new, term)]).to eq([term, term])
      expect(met(term, SystemExit.new)).not_to be_a(Exception)
    end

    it "surfaces an exit over a ScriptError that is unwinding" do
      exit = SystemExit.new

      expect(met(NotImplementedError.new, exit)).to be(exit)
    end

    [NoMemoryError, SystemStackError].each do |error|
      [SystemExit, Async::Cancel].each do |signal|
        it "surfaces a #{signal} beside a #{error}, whichever part raised first" do
          leaving = signal.new

          expect([met(nil, error.new, leaving), met(nil, leaving, error.new)]).to eq([leaving, leaving])
        end

        it "never swallows a #{signal} for a #{error} that is unwinding" do
          leaving = signal.new

          expect(met(error.new, leaving)).to be(leaving)
        end
      end

      it "surfaces a #{error} that no exit is beside, over an Interrupt" do
        raised = error.new

        expect([met(nil, raised), met(nil, Interrupt.new, raised)]).to eq([raised, raised])
        expect(events.last).to eq(%i[stop first])
      end

      it "lets an Interrupt yield to a #{error} that is unwinding" do
        expect(met(error.new, Interrupt.new)).not_to be_a(Exception)
      end
    end

    it "keeps an Interrupt that is unwinding, over everything but what it always kept" do
      expect(met(Interrupt.new, NoMemoryError.new)).not_to be_a(Exception)
    end

    describe "a part that throws" do
      def throwing(unwinding = nil, *raised)
        @unit = nil
        stops = raised.map { |error| part(:raising, stop: -> { raise error }) }
        parts(part(:first), part(:throwing, stop: -> { throw(:away, :thrown) }), *stops)
        unit.start
        catch(:away) { [:returned, unit.stop(unwinding)] }
      rescue Exception => e # rubocop:disable Lint/RescueException
        e
      end

      it "does not skip the rest, and the throw goes on" do
        expect(throwing).to eq(:thrown)
        expect([events.last, unit_dirs]).to eq([%i[stop first], []])
      end

      [SystemExit, Async::Cancel, Interrupt].each do |signal|
        it "does not swallow a #{signal} another part raised" do
          raised = signal.new

          expect(throwing(nil, raised)).to be(raised)
        end
      end

      it "does not replace what is unwinding" do
        [KeyError.new, SystemExit.new, Async::Cancel.new].each do |unwinding|
          expect(throwing(unwinding)).to be(unwinding)
        end
      end

      it "gives way to an exit another part raised over a crash that is unwinding" do
        raised = SystemExit.new

        expect(throwing(KeyError.new, raised)).to be(raised)
      end
    end

    it "surfaces the first of 2" do
      expect { stopping(a: SystemExit, b: Async::Cancel) }.to raise_error(Async::Cancel)
    end

    # The exception a caller has rescued is in $! and unwinds nothing.
    it "does not take a rescued exception for one unwinding" do
      raised = begin
        raise KeyError, "handled"
      rescue KeyError
        begin
          stopping(b: Interrupt)
        rescue Interrupt => e
          e
        end
      end

      expect(raised).to be_a(Interrupt)
    end
  end

  it "runs each part once when an earlier one throws" do
    ran = []
    catch(:away) { unit.in_turn([1, 2, 3]) { |n| (ran << n) && n < 3 && throw(:away) } }

    expect(ran).to eq([1, 2, 3])
  end

  it "answers nothing for no part" do
    expect(unit.in_turn([]) { raise "asked" }).to eq([])
  end

  it "answers each block's value in part order, and nil where one failed" do
    allow(journal).to receive(:<<).and_return(:written)

    expect(unit.in_turn([1, 2, 3]) { |n| n == 2 ? raise("2") : n }).to eq([1, nil, 3])
  end

  it "answers nil for a part whose Interrupt yielded" do
    answered = nil

    expect { answered = unit.in_turn([1, 2], unwinding: KeyError.new) { |n| n == 1 ? raise(Interrupt) : n } }
      .not_to raise_error
    expect(answered).to eq([nil, 2])
  end

  it "keeps going when its journal fails in any way" do
    allow(journal).to receive(:<<).and_raise(KeyError, "odd")

    expect(unit.in_turn([1, 2]) { |n| n == 1 ? raise("1") : n }).to eq([nil, 2])
  end

  [SystemExit, Async::Cancel].each do |signal|
    it "keeps a #{signal} that comes while it journals a part that failed" do
      raised = signal.new
      allow(journal).to receive(:<<).and_raise(raised)
      ran = []
      answer = [nil, KeyError.new].map do |unwinding|
        unit.in_turn([1, 2], unwinding:) { |n| (ran << n) && raise("failed") }
      rescue SystemExit, Async::Cancel => e
        e
      end

      expect([answer, ran]).to eq([[raised, raised], [1, 2, 1, 2]])
    end
  end

  it "stops each part once, however often it is told" do
    parts(part(:a))
    unit.start
    2.times { unit.stop }

    expect(events).to eq([%i[start a], %i[stop a]])
  end

  describe "a root that would show what the sandbox hides" do
    let(:home) { FileUtils.mkdir_p(File.join(@run, "users", "me")).first }

    # Only ever built: no example starts bwrap over one of these.
    def build(root, home: self.home)
      paths = Lain::Paths.new(env: { "HOME" => home, "XDG_RUNTIME_DIR" => @run })
      described_class.for_chat(sensitivity:, root:, paths:, journal:, home:, mounts:)
    end

    def linked(target) = File.join(@run, "link#{target.hash}").tap { File.symlink(target, _1) }

    %w[/ /home /tmp /mnt /run /root /dev /proc].each do |root|
      it "refuses #{root}, and a link to it" do
        expect { build(root) }.to raise_error(Lain::Error, /root #{Regexp.escape(root)}, /)
        expect { build(linked(root)) }.to raise_error(Lain::Error, /root #{Regexp.escape(root)}, /)
      end
    end

    it "refuses the home and what holds it, linked or not, and spelled with a slash or dots" do
      [home, File.dirname(home)].flat_map { [_1, linked(_1), "#{_1}/", "#{_1}/../#{File.basename(_1)}"] }.each do |root|
        expect { build(root) }.to raise_error(Lain::Error, /would show/)
      end
    end

    it "refuses where a linked home lands, and what holds that" do
      Dir.mktmpdir("sandbox-root", "/var/tmp") do |dir|
        real = FileUtils.mkdir_p(File.join(File.realpath(dir), "users", "me")).first
        link = linked(real)

        [real, File.dirname(real), link].each do |root|
          expect { build(root, home: link) }.to raise_error(Lain::Error, /would show/)
        end
      end
    end

    it "reads dots past a directory that is not there" do
      expect { build("/nope/../home") }.to raise_error(Lain::Error, %r{root /home,})
    end

    it "refuses where a tmpfs root lands" do
      real = FileUtils.mkdir_p(File.join(@run, "var", "roothome")).first
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [linked(real)])

      expect { build(real) }.to raise_error(Lain::Error, /would show/)
    end

    it "refuses what holds only a linked home's own name" do
      Dir.mktmpdir("sandbox-root", "/var/tmp") do |dir|
        names, real = %w[names real].map { FileUtils.mkdir_p(File.join(File.realpath(dir), _1)).first }
        link = File.join(names, "me").tap { File.symlink(real, _1) }

        expect { build(names, home: link) }.to raise_error(Lain::Error, /root #{names}, .*would show #{link},/)
      end
    end

    it "refuses what holds only a linked tmpfs root's own name" do
      names, real = %w[names real].map { FileUtils.mkdir_p(File.join(@run, _1)).first }
      link = File.join(names, "tmp").tap { File.symlink(real, _1) }
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [link])

      expect { build(names) }.to raise_error(Lain::Error, /would show #{link},/)
    end

    it "keeps the case a root is spelled in" do
      [File.join(@run, "users", "ME"), File.join(@run, "USERS")].each { |root| expect(build(root).root).to eq(root) }
    end

    it "binds a root whose name a hidden 1 only begins with" do
      expect(build(home.chop).root).to eq(home.chop)
    end

    %w[/proc/1 /proc/self /proc/sys /dev/shm /dev/shm/app /dev/pts /sys /sys/fs/cgroup].each do |root|
      it "refuses #{root}, which is the kernel's" do
        allow(Lain::Landing).to receive(:real) { |path| path }

        expect { build(root) }.to raise_error(Lain::Error, /root #{root}, /)
      end
    end

    it "refuses what is mounted below one of the kernel's" do
      rows = [[70, 31, "0:8", "/", "/dev"], [71, 70, "0:9", "/", "/dev/shm"]]

      expect { described_class.bindable("/dev/shm/app", "/users/me", mounts: mountinfo(*rows)) }
        .to raise_error(Lain::Error, %r{root /dev/shm/app, })
    end

    it "compares bytes where files of a home that is not ASCII are mounted elsewhere" do
      rows = [[61, 31, "8:2", "/srv/caf\u00e9/me/dev", "/data/caf\u00e9"]]
      bound = ["/srv/caf\u00e9/me", "/srv/caf\u00e9/me".b].map do |spelled|
        described_class.bindable("/srv/app", spelled, mounts: mountinfo(*rows))
      end

      expect(bound).to eq(%w[/srv/app /srv/app])
    end

    it "binds what only begins like one of the kernel's" do
      %w[/system /procs/app /devel/app].each { |root| expect(build(root).root).to eq(root) }
    end

    [["a root of 2 encodings", "/srv/caf\u00e9".b, "/srv/caf\u00e9/me"],
     ["a home of 2 encodings", "/srv/caf\u00e9", "/srv/caf\u00e9/me".b],
     ["bytes that are not text", "/srv/caf\xE9", "/srv/caf\xE9/me".b]].each do |what, root, spelled|
      it "compares bytes: #{what}" do
        expect { described_class.bindable(root, spelled, mounts:) }.to raise_error(Lain::Error, /would show/)
      end
    end

    [["a NUL in the home", "/srv/app", "/srv/a\0b"], ["a NUL in the root", "/srv/a\0b", "/home/tester"],
     ["a home that is not absolute", "/srv/app", "~nobody"], ["a root that is not absolute", "app", "/home/tester"],
     ["a root of a user", "~root", "/home/tester"], ["a home of UTF-16", "/srv/app", "/me".encode("UTF-16LE")],
     ["a root of UTF-16", "/srv/app".encode("UTF-16LE"), "/home/tester"]].each do |what, root, spelled|
      it "refuses, on 1 line, what it cannot compare: #{what}" do
        expect { described_class.bindable(root, spelled, mounts:) }
          .to raise_error(Lain::Error) { expect(_1.message.lines.size).to eq(1) }
      end
    end

    [["root", "/srv/a\0b", "/home/tester"], ["home", "/srv/app", "/srv/a\0b"]].each do |what, root, spelled|
      it "cannot compare a #{what} holding a NUL" do
        expect { described_class::Bindable.new(root, spelled, mounts:) }
          .to raise_error(described_class::Bindable::Uncompared)
      end
    end

    describe "by mount" do
      let(:rows) { [[61, 31, "259:1", "/", "/data/disk"], [210, 31, "259:1", "/me", "/users/me"]] }

      # Only the rule is asked, and no path it is asked about is on the disk: no unit is built.
      def bindable(root, *more, home: "/users/me")
        described_class.bindable(root, home, mounts: mountinfo(*rows, *more))
      end

      it "refuses the home under its other name, and what holds it there" do
        %w[/data/disk/me /data/disk].each do |root|
          expect { bindable(root) }.to raise_error(Lain::Error, %r{root #{root}, .*would show /users/me,})
        end
      end

      it "binds a checkout beside the home there, and one inside it" do
        %w[/data/disk/work/app /data/disk/me/dev/app /data/disk/mel].each { |root| expect(bindable(root)).to eq(root) }
      end

      it "refuses a tmpfs root, /dev and /proc under another name" do
        more = [[70, 31, "0:9", "/", "/proc"], [71, 31, "0:9", "/", "/data/proc"], [72, 31, "0:8", "/", "/dev"],
                [73, 31, "0:8", "/", "/data/dev"], [74, 31, "0:7", "/", "/run"], [75, 31, "0:7", "/", "/data/run"]]
        %w[/data/proc /data/dev /data/run].each do |root|
          expect { bindable(root, *more) }.to raise_error(Lain::Error, /root #{root}, /)
        end
      end

      it "refuses what lies under the kernel's under another name" do
        more = [[70, 31, "0:9", "/", "/proc"], [71, 31, "0:9", "/", "/data/proc"]]

        expect { bindable("/data/proc/1", *more) }.to raise_error(Lain::Error, %r{root /data/proc/1, })
      end

      it "refuses a root that holds another mount of the home" do
        expect { bindable("/data") }.to raise_error(Lain::Error, %r{root /data, .*would show /users/me,})
      end

      it "refuses a root whose filesystem holds the home, where a mount covers it there" do
        expect { bindable("/data/disk", [400, 61, "8:9", "/", "/data/disk/me"]) }
          .to raise_error(Lain::Error, %r{root /data/disk, })
      end

      it "refuses a root that holds a mount of some of the home's files, naming where" do
        expect { bindable("/srv/app", [300, 31, "259:1", "/me/keys", "/srv/app/keys"]) }
          .to raise_error(Lain::Error, %r{root /srv/app, .*would show /srv/app/keys,})
      end

      it "binds a root over a mount of its own files" do
        own = [300, 31, "259:1", "/me/dev/app/lib", "/users/me/dev/app/vendor"]
        whole = [301, 31, "259:1", "/me/dev/app", "/srv/app"]

        expect([bindable("/users/me/dev/app", own), bindable("/srv/app", whole)])
          .to eq(%w[/users/me/dev/app /srv/app])
      end

      describe "a filesystem mounted below the home and again elsewhere" do
        let(:rows) do
          [[210, 31, "259:1", "/me", "/users/me"], [300, 210, "8:9", "/s", "/users/me/keys"],
           [301, 31, "8:9", "/s", "/data/keys"], [302, 31, "8:9", "/", "/srv/disk"]]
        end

        it "is refused as a root, where it reads and above" do
          %w[/data/keys /data /srv/disk /srv/disk/s].each do |root|
            expect { bindable(root) }.to raise_error(Lain::Error, %r{root #{root}, .*would show /})
          end
        end

        it "is refused in a root of the home that another mount of it is made in" do
          expect { bindable("/users/me/dev/app", [303, 210, "8:9", "/s", "/users/me/dev/app/keys"]) }
            .to raise_error(Lain::Error, %r{would show /users/me/dev/app/keys,})
        end

        it "leaves a checkout there bound, beside it, and below it" do
          %w[/data/keys/app /srv/disk/t /users/me/keys /users/me/keys/app].each do |root|
            expect(bindable(root)).to eq(root)
          end
        end

        it "leaves one of 2 mounts of it below the home bound" do
          expect(bindable("/users/me/keys", [304, 210, "8:9", "/s", "/users/me/again"])).to eq("/users/me/keys")
        end

        it "leaves a checkout bound that holds a mount of its own" do
          expect(bindable("/users/me/dev/app", [303, 210, "0:50", "/", "/users/me/dev/app/target"]))
            .to eq("/users/me/dev/app")
        end

        it "leaves a checkout bound where what is mounted below the home is the system's" do
          more = [[303, 210, "8:2", "/", "/users/me/rootfs"], [304, 210, "8:2", "/etc/ssl", "/users/me/ssl"]]

          expect(bindable("/srv/app", *more)).to eq("/srv/app")
        end
      end

      it "refuses where a linked home lands under another name" do
        real = FileUtils.mkdir_p(File.join(@run, "real")).first
        link = linked(real)

        expect { bindable("/data/home", [300, 31, "8:2", real, "/data/home"], home: link) }
          .to raise_error(Lain::Error, %r{root /data/home, })
      end
    end

    it "asks the mounts of the box when it is given none, and refuses when they cannot be read" do
      allow(Lain::Sandbox::Mountinfo).to receive(:read).and_raise(Lain::Error, "cannot read /proc/self/mountinfo")

      expect { described_class.bindable("/srv/app", "/home/tester") }.to raise_error(Lain::Error, /mountinfo/)
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
      expect { described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester") }
        .to raise_error(Lain::Error, /mountinfo/)
    end

    it "reads the mounts once for a unit, however many calls it is asked about" do
      allow(Lain::Sandbox::Mountinfo).to receive(:read).and_return(mounts)
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
      made = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester")
      2.times { [made.parts, made.masks, made.hidden] }

      expect(Lain::Sandbox::Mountinfo).to have_received(:read).once
    end

    describe "on a system with no mountinfo" do
      let(:identity) { Lain::Sandbox::Mountinfo::IDENTITY }

      it "refuses another spelling of the home, of what holds it and of the kernel's" do
        allow(File).to receive(:stat).and_call_original
        { "/firm/home" => home, "/firm/users" => File.dirname(home), "/firm/proc" => "/proc" }.each do |spelled, real|
          allow(File).to receive(:stat).with(spelled).and_return(File.stat(real))
          expect { described_class.bindable(spelled, home, mounts: identity) }
            .to raise_error(Lain::Error, /root #{spelled}, /)
        end
        expect { described_class.bindable("/firm/proc/1", home, mounts: identity) }.to raise_error(Lain::Error)
      end

      it "binds a checkout, and refuses by string as it did" do
        app = FileUtils.mkdir_p(File.join(home, "dev", "app")).first

        expect(described_class.bindable(app, home, mounts: identity)).to eq(app)
        expect { described_class.bindable(home, home, mounts: identity) }.to raise_error(Lain::Error)
      end
    end

    it "says what the root would show, and offers a project directory or the ladder" do
      expect { build(home) }
        .to raise_error(Lain::Error, /root #{home}, .*would show #{home}.*project directory.*--boundary ladder/)
    end

    it "says it on 1 line" do
      expect { build("/") }.to raise_error(Lain::Error) { expect(_1.message.lines.size).to eq(1) }
    end

    it "binds a checkout below one, and one whose name only begins like one" do
      ["/mnt/x/checkout", "/tmp/x/checkout", File.join(home, "dev", "app"), "#{home}2", "/srv/app"].each do |root|
        expect(build(root).root).to eq(root)
      end
    end

    it "starts a unit for a checkout under /mnt and under /tmp" do
      %w[/mnt/x/checkout /tmp/x/checkout].each do |root|
        started = build(root)
        started.start
        expect(File).to exist(started.runtime_dir)
        started.stop
      end
    end
  end

  describe "another mount of the home's files" do
    around { |example| Dir.mktmpdir("sandbox-masks", "/var/tmp") { |dir| (@out = File.realpath(dir)) && example.run } }

    def made(*names) = names.map { FileUtils.mkdir_p(File.join(@out, _1)).first }

    def built(*rows, root: "/srv/app")
      paths = Lain::Paths.new(env: { "HOME" => "/users/me", "XDG_RUNTIME_DIR" => @run })
      home = [210, 31, "259:1", "/me", "/users/me"]
      described_class.for_chat(sensitivity:, root:, paths:, journal:, home: "/users/me", mounts: mountinfo(home, *rows))
    end

    it "is emptied where the home reads there, and nothing else of that mount is" do
      disk, = made("disk/me", "disk/you")

      expect(built([61, 31, "259:1", "/", File.dirname(disk)]).masks).to eq([disk])
    end

    it "is emptied where only some of them read" do
      dev, = made("dev")

      expect(built([61, 31, "259:1", "/me/dev", dev]).masks).to eq([dev])
    end

    it "is left to the directory the sandbox already empties above it" do
      rows = %w[/mnt/disk /home/disk /tmp/disk /run/disk /root/disk /dev/disk /proc/disk /users/me/dev]
             .each_with_index.map { |point, index| [60 + index, 31, "259:1", "/me/dev", point] }

      expect(built(*rows).masks).to eq([])
    end

    it "is emptied where its name only begins like an emptied one's" do
      dev, = made("dev")
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [dev.chop])

      expect(built([61, 31, "259:1", "/me/dev", dev]).masks).to eq([dev])
    end

    it "is emptied once where a filesystem mounted below the home reads, whole or in part" do
      data, part, above = made("data", "part", "disk/s")
      unit = built([300, 210, "8:9", "/s", "/users/me/data"], [301, 31, "8:9", "/s", data],
                   [302, 31, "8:9", "/s/in", part], [303, 31, "8:9", "/", File.dirname(above)],
                   [304, 210, "8:9", "/s", "/users/me/again"])

      expect(unit.masks).to contain_exactly(data, part, above)
    end

    it "is emptied with every directory above it, a file among what it holds" do
      data, = made("data")
      File.write(File.join(data, "rc"), "planted")

      expect(built([300, 210, "259:1", "/me/rc", "/users/me/.netrc"], [301, 31, "259:1", "/me", data]).masks)
        .to eq([data])
    end

    it "is emptied with every directory above it, whatever its name is written in" do
      above, below = made("caf\u00e9", "caf\u00e9/in")

      expect(built([300, 31, "259:1", "/me/a", above], [301, 300, "259:1", "/me/b", below]).masks).to eq([above])
    end

    it "is named once where the home's own filesystem and a mount below the home both lead there" do
      data, = made("data")

      expect(built([300, 210, "259:1", "/me/a", "/users/me/b"], [301, 31, "259:1", "/me/a", data]).masks).to eq([data])
    end

    it "is refused where it is a file of a filesystem mounted below the home, outside /etc" do
      File.write(File.join(@out, "key"), "planted")

      expect { built([300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/key", File.join(@out, "key")]) }
        .to raise_error(Lain::Error, %r{#{@out}/key})
    end

    it "is refused on 1 line, whatever its name holds" do
      File.write(File.join(@out, "a\nb"), "planted")

      expect { built([300, 31, "259:1", "/me/key", "#{@out}/a\\012b"]) }
        .to raise_error(Lain::Error, /mounted at/) { expect(_1.message.lines.size).to eq(1) }
    end

    it "is refused where it is a file beside a directory that is emptied" do
      data, = made("data")
      File.write(File.join(@out, "data.rc"), "planted")

      expect { built([301, 31, "259:1", "/me/d", data], [302, 31, "259:1", "/me/rc", "#{data}.rc"]) }
        .to raise_error(Lain::Error, /#{data}\.rc/)
    end

    describe "where the system's are" do
      def stated(path, like) = allow(File).to receive(:lstat).with(path).and_return(File.lstat(like))

      before do
        allow(File).to receive(:lstat).and_call_original
        stub_const("Lain::Sandbox::Hidden::OWN", [])
      end

      %w[/proc /dev /sys /usr /bin /sbin /lib /lib64 /etc].each do |system|
        it "is left at #{system}, at what is below it but for /etc, and at what holds it" do
          [system, *("#{system}/local" unless system == "/etc")].each do |point|
            stated(point, @out)
            expect(built([300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/", point]).masks).to eq([])
          end
        end

        it "leaves what is mounted of a filesystem that holds #{system}" do
          data, = made("data")
          rows = [[300, 210, "8:9", "/", "/users/me/d"], [301, 31, "8:9", "/v", data]]

          expect([built(*rows), built(*rows, [302, 31, "8:9", "/s", system])].map(&:masks)).to eq([[data], []])
        end

        it "empties all of a filesystem that holds #{system}, where that reads elsewhere" do
          data, = made("data")
          rows = [[300, 210, "8:9", "/", "/users/me/d"], [301, 31, "8:9", "/s", system], [302, 31, "8:9", "/", data]]

          expect(built(*rows).masks).to eq([data])
        end
      end

      it "is left at the root, and at what holds one of them" do
        stub_const("Lain::Sandbox::Unit::Bindable::SYSTEM", [File.join(@out, "a", "b")])
        above, = made("a")
        rows = [[300, 210, "8:2", "/", "/users/me/r"], [301, 210, "8:9", "/", "/users/me/x"],
                [302, 31, "8:9", "/", above]]

        expect(built(*rows).masks).to eq([])
      end

      it "is emptied where a name only begins like one of them" do
        %w[/usr2 /lib32 /etcetera].each do |point|
          stated(point, @out)
          expect(built([300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/", point]).masks).to eq([point])
        end
      end

      it "is emptied at a btrfs top level mounted below the home and again, which holds the home and /usr" do
        data, = made("data")

        expect(built([300, 31, "259:1", "/@/usr", "/usr"], [301, 210, "259:1", "/", "/users/me/top"],
                     [302, 31, "259:1", "/", data]).masks).to eq([data])
      end

      it "is emptied at a directory below /etc, of its own filesystem or of the root's" do
        %w[/etc/vault /etc/ssl].each { stated(_1, @out) }

        expect(built([300, 210, "8:9", "/", "/users/me/vault"], [301, 31, "8:9", "/", "/etc/vault"],
                     [302, 210, "8:2", "/etc/ssl", "/users/me/ssl"]).masks).to contain_exactly("/etc/vault", "/etc/ssl")
      end

      it "is left at a file below /etc, as a container's hosts is" do
        file = File.join(@out, "file").tap { File.write(_1, "") }
        %w[/etc/hosts /etc/resolv.conf].each { stated(_1, file) }

        expect(built([300, 210, "8:9", "/", "/users/me/host"], [301, 31, "8:9", "/d/hosts", "/etc/hosts"],
                     [302, 31, "8:9", "/d/resolv.conf", "/etc/resolv.conf"]).masks).to eq([])
      end

      it "is refused below /etc where it cannot be told what it is" do
        allow(File).to receive(:lstat).with("/etc/vault").and_raise(Errno::EIO)

        expect { built([300, 210, "8:9", "/", "/users/me/v"], [301, 31, "8:9", "/", "/etc/vault"]) }
          .to raise_error(Lain::Error, %r{/etc/vault})
      end

      it "is emptied at /var, where the root and what is mounted there are bound below the home" do
        stated("/var", @out)
        stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [])

        expect(built([300, 31, "8:5", "/", "/var"], [301, 210, "8:2", "/", "/users/me/r"],
                     [302, 301, "8:5", "/", "/users/me/r/var"]).masks).to eq(["/var"])
      end

      it "is emptied there where the home's own filesystem is what is mounted" do
        stated("/usr/local/me", @out)

        expect(built([300, 31, "259:1", "/me/dev", "/usr/local/me"]).masks).to eq(["/usr/local/me"])
      end

      it "refuses a root there that holds it" do
        rows = [[300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/", "/usr/src/app/x"]]

        expect { built(*rows, root: "/usr/src/app") }.to raise_error(Lain::Error, %r{would show /usr/src/app/x,})
      end
    end

    it "compares no more paths for each mount, however many there are" do
      asked = [20, 40].map do |count|
        calls = 0
        counted = ->(real, *paths) { (calls += 1) && real.call(*paths) }
        allow(Lain::Landing).to receive(:under?).and_wrap_original(&counted)
        built(*Array.new(count) { [300 + _1, 210, "0:#{50 + _1}", "/", "/users/me/d#{_1}"] })
        calls
      end

      expect(asked.last).to be <= asked.first * 2
    end

    it "is named by the judge's list, and is shown to no call" do
      dev, = made("dev")
      unit = built([61, 31, "259:1", "/me/dev", dev])

      expect([unit.hidden.hidden.include?(dev), unit.hidden.hides?(dev), unit.hidden.hides?(@out)])
        .to eq([true, true, false])
    end

    it "leaves the checkout bound over it" do
      dev, app = made("dev", "dev/app")
      unit = built([61, 31, "259:1", "/me/dev", dev], root: app)

      expect([unit.masks, unit.root, unit.hidden.hides?(app), unit.hidden.hides?(dev)]).to eq([[dev], app, false, true])
    end

    it "is left where it is the checkout's own, or the checkout itself" do
      app, vendor = made("app", "app/vendor")
      unit = built([61, 31, "259:1", "/me/app", app], [62, 61, "259:1", "/me/app/lib", vendor], root: app)

      expect([unit.masks, unit.hidden.hides?(vendor)]).to eq([[], false])
    end

    it "is refused where it is a file, which no directory can be mounted over, naming it" do
      File.write(File.join(@out, "key"), "planted")

      expect { built([61, 31, "259:1", "/me/key", File.join(@out, "key")]) }
        .to raise_error(Lain::Error, %r{#{@out}/key}) { expect(_1.message.lines.size).to eq(1) }
    end

    it "is passed over where it is not there, or this user cannot reach it" do
      shut, = made("shut/in")
      rows = [[61, 31, "259:1", "/me/a", shut], [62, 31, "259:1", "/me/b", File.join(@out, "none")]]
      File.chmod(0o000, File.dirname(shut))

      expect(built(*rows).masks).to eq([])
    ensure
      File.chmod(0o700, File.dirname(shut))
    end

    it "is refused where it cannot be told what it is" do
      dev, = made("dev")
      allow(File).to receive(:lstat).and_call_original
      allow(File).to receive(:lstat).with(dev).and_raise(Errno::EIO)

      expect { built([61, 31, "259:1", "/me/dev", dev]) }.to raise_error(Lain::Error, /#{dev}/)
    end

    it "is refused by the rule itself, before a unit is built" do
      File.write(File.join(@out, "key"), "planted")
      rows = [[210, 31, "259:1", "/me", "/users/me"], [61, 31, "259:1", "/me/key", File.join(@out, "key")]]

      expect { described_class.bindable("/srv/app", "/users/me", mounts: mountinfo(*rows)) }
        .to raise_error(Lain::Error, /#{@out}/)
    end
  end

  describe "the length of its runtime dir" do
    def dir(bytes, bounded:)
      base = File.join(@run, "lain", "sandbox")
      described_class::RuntimeDir.new(File.join(base, "d" * (bytes - base.bytesize - 1)), bounded:)
    end

    # 107 bytes of sun_path, less 33 for a separator and a socket's name.
    it "is 74 bytes at most in lain's state dir, where a socket's name must still fit" do
      expect { dir(74, bounded: true).start }.not_to raise_error
      expect { dir(75, bounded: true).start }.to raise_error(Lain::Error, /75 bytes, and at most 74 fit/)
    end

    it "is the human's own choice under XDG_RUNTIME_DIR" do
      run = FileUtils.mkdir_p(File.join(@run, "r" * 80)).first
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => run,
                                     "XDG_STATE_HOME" => File.join(@run, "state") })
      long = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:)

      expect { long.start }.not_to raise_error
    end
  end

  it "says nothing when its directory has already gone" do
    parts
    unit.start
    FileUtils.rm_r(unit.runtime_dir)
    unit.stop

    expect(journal.events).to be_empty
  end

  it "journals a directory it cannot remove" do
    parts
    unit.start
    File.write(File.join(unit.runtime_dir, "held"), "")
    File.chmod(0o500, unit.runtime_dir)
    unit.stop

    expect(journal.events.sole).to have_attributes(provider: /#{unit.runtime_dir}/)
  ensure
    File.chmod(0o700, unit.runtime_dir)
  end

  it "lands its root, so the checkout is bound where a linked spelling leads" do
    app = FileUtils.mkdir_p(File.join(@run, "app")).first
    File.symlink(app, File.join(@run, "link"))
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
    linked = described_class.for_chat(sensitivity:, root: File.join(@run, "link"), paths:, journal:,
                                      home: "/home/tester", mounts:)

    expect(linked.root).to eq(app)
  end

  it "hides a home that sits outside the standing tmpfs roots, and where it lands" do
    Dir.mktmpdir("sandbox-home", "/var/tmp") do |dir|
      home = FileUtils.mkdir_p(File.join(File.realpath(dir), "real")).first
      link = File.join(File.dirname(home), "link").tap { File.symlink(home, _1) }
      paths = Lain::Paths.new(env: { "HOME" => link, "XDG_RUNTIME_DIR" => @run })
      made = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: link, mounts:)

      expect(made.hidden.hidden).to include(home)
      expect(made.hidden.hidden).not_to include(link)
    end
  end

  it "hides the home and every other tmpfs root from a call" do
    expect(unit.hidden.hidden).to include("/run", "/root")
    expect(unit.hidden).to be_a(Lain::Sandbox::Hidden)
  end

  describe "its grants" do
    def build(root)
      paths = Lain::Paths.new(env: { "HOME" => @run, "XDG_RUNTIME_DIR" => @run })
      described_class.for_chat(sensitivity:, root:, paths:, journal:, home: "/home/tester", mounts:)
    end

    it "are the project's, as another chat of it recorded them" do
      app = FileUtils.mkdir_p(File.join(@run, "app")).first
      build(app).grants.grant(kind: :host, subject: "crates.io", requester: Lain::Requester.main, by: "human")

      expect(build(app).grants.granted?(:host, "crates.io", requester: "agent")).to be(true)
      expect(build("/srv/app").grants.granted?(:host, "crates.io", requester: "agent")).to be(false)
    end

    it "are read from the file the project's state holds" do
      app = FileUtils.mkdir_p(File.join(@run, "app")).first
      paths = Lain::Paths.new(env: { "HOME" => @run })
      held = FileUtils.mkdir_p(paths.container("grants", key: paths.project_hash(app))).first
      File.write(File.join(held, "grants.ndjson"),
                 JSON.generate(id: "a1", kind: "host", subject: "crates.io", requester: "agent", at: "now",
                               by: "human"))

      expect(build(app).grants.granted?(:host, "crates.io", requester: "agent")).to be(true)
    end

    it "are read for a root only once it is one that can be bound" do
      expect { build("/srv/a\0b") }.to raise_error(Lain::Error, /cannot tell/)
    end

    it "are asked of whoever builds a unit" do
      dir = described_class::RuntimeDir.new(File.join(@run, "unit"))
      paths = Lain::Paths.new(env: { "HOME" => @run })

      expect { described_class.new(root: "/srv/app", paths:, dir:, journal:, home: "/home/tester", mounts:) }
        .to raise_error(ArgumentError, /grants/)
    end

    describe "where a call could write them" do
      def build(root, state:, mounts: self.mounts)
        paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run,
                                       "XDG_STATE_HOME" => state })
        described_class.for_chat(sensitivity:, root:, paths:, journal:, home: "/home/tester", mounts:)
      end

      def dir_of(state) = File.join(state, "lain", "grants")

      def made(*names) = FileUtils.mkdir_p(File.join(@run, *names)).first

      def expect_refused(root, state, dir: dir_of(state), landing: root, **)
        expect { build(root, state:, **) }
          .to raise_error(Lain::Error) { |error|
            expect([error.message.include?(landing), error.message.include?(dir), error.message.lines.size])
              .to eq([true, true, 1])
          }
      end

      it "are refused below the root, there yet or not, naming both" do
        app = made("app")
        expect_refused(app, File.join(app, ".state"))
        FileUtils.mkdir_p(dir_of(File.join(app, ".state")))
        expect_refused(app, File.join(app, ".state"))
      end

      it "are refused where the root is in their directory, or is it" do
        state = made("state")
        inner = FileUtils.mkdir_p(File.join(state, "lain", "grants", "app")).first
        allow(Digest::SHA256).to receive(:hexdigest).and_return("app")

        expect_refused(inner, state)
        expect_refused(FileUtils.mkdir_p(File.join(inner, "deep")).first, state)
      end

      it "are refused through a linked state home, and from a linked root" do
        app = made("app")
        state = made("app", "real")
        link = File.join(@run, "link").tap { File.symlink(state, _1) }
        expect_refused(app, link, dir: dir_of(state))
        root = File.join(@run, "approot").tap { File.symlink(app, _1) }
        expect_refused(root, state, dir: dir_of(state), landing: app)
      end

      it "are refused where they are mounted below the root under another name" do
        app = made("app")
        state = made("elsewhere")
        rows = [[61, 31, "259:1", "/w/app", app], [62, 31, "259:1", "/w/app/state", state]]

        expect_refused(app, state, mounts: mountinfo(*rows))
      end

      it "are refused where the root is mounted inside them under another name" do
        app = made("app")
        state = made("elsewhere")
        rows = [[61, 31, "259:1", "/w", state], [62, 31, "259:1", "/w/lain/grants/x", app]]

        expect_refused(app, state, mounts: mountinfo(*rows))
      end

      it "are refused below the root where what they are on is mounted there" do
        app = made("app")
        state = made("app", "state")

        expect_refused(app, state, mounts: mountinfo([61, 31, "259:9", "/", state]))
      end

      it "are refused where a link to nothing would put them below the root" do
        app = made("app")
        link = File.join(@run, "link").tap { File.symlink(File.join(app, "later"), _1) }

        expect_refused(app, link, dir: dir_of(File.join(app, "later")))
      end

      it "are refused where their directory lands nowhere, naming it" do
        app = made("app")
        allow(Lain::Landing).to receive(:eventual).and_call_original
        allow(Lain::Landing).to receive(:eventual).with(dir_of("/st"), anything)
                                                  .and_raise(Lain::Landing::Dangling, "a link to nothing")

        expect { build(app, state: "/st") }.to raise_error(Lain::Error, /#{dir_of("/st")}.*a link to nothing/)
      end

      it "are refused where it cannot be told where they are" do
        app = made("app")
        loop = File.join(@run, "loop").tap { File.symlink(_1, _1) }

        expect { build(app, state: loop) }.to raise_error(Lain::Error) { expect(_1.message.lines.size).to eq(1) }
      end

      it "are refused where the root is another project's, or lies in it, or is the directory of all" do
        state = made("state")
        other = made("state", "lain", "grants", "0123456789ab")
        deep = made("state", "lain", "grants", "0123456789ab", "deep")

        [other, deep, File.dirname(other)].each do |root|
          expect { build(root, state:) }
            .to raise_error(Lain::Error) { expect(_1.message).to include(root, File.dirname(other)) }
        end
      end

      it "are refused where the project's own directory is a link below the root" do
        app = made("app")
        state = made("state")
        FileUtils.mkdir_p(dir_of(state))
        own = Lain::Paths.new(env: { "HOME" => "/home/tester" }).project_hash(app)
        File.symlink(made("app", "in"), File.join(dir_of(state), own))

        expect_refused(app, state, dir: File.join(app, "in"))
      end

      it "are judged for a unit built with any store, with no word from its builder" do
        app = made("app")
        dir = described_class::RuntimeDir.new(File.join(@run, "unit"))
        paths = Lain::Paths.new(env: { "HOME" => @run })
        built = lambda do |store|
          described_class.new(root: app, paths:, dir:, journal:, home: "/home/tester", mounts:, grants: -> { store })
        end
        inside = Lain::Sandbox::Grants.new(File.join(app, "grants", "x"))
        beside = Lain::Sandbox::Grants.new(File.join(@run, "kept", "x"))

        expect { built.call(inside) }.to raise_error(Lain::Error, /#{app}.*#{File.join(app, "grants")}/)
        expect([built.call(beside).grants, built.call(Lain::Sandbox::Grants::NONE).grants])
          .to eq([beside, Lain::Sandbox::Grants::NONE])
      end

      it "are created by neither the store nor the judging of it" do
        app = made("app")
        expect { build(app, state: File.join(app, ".state")) }.to raise_error(Lain::Error)
        build(app, state: File.join(@run, "kept"))

        expect([Dir.children(app), Dir.exist?(File.join(@run, "kept"))]).to eq([[], false])
      end

      it "are kept beside the root, and where a name only begins like it" do
        app = made("app")
        %w[state app2 ap].each do |name|
          expect(build(app, state: made(name)).grants).to be_a(Lain::Sandbox::Grants)
        end
      end
    end

    it "are not handed to the standard parts as a keyword, which refuses one it does not take" do
      expect { unit.parts }.not_to raise_error
    end
  end

  describe "NONE" do
    it "holds the store that grants nothing" do
      none = described_class::NONE.grants
      none.grant(kind: :host, subject: "crates.io", requester: Lain::Requester.main, by: "human")

      expect([none, none.granted?(:host, "crates.io", requester: "agent")])
        .to eq([Lain::Sandbox::Grants::NONE, false])
    end

    it "starts and stops nothing, and holds no part" do
      none = described_class::NONE

      expect { [none.start, none.stop] }.not_to raise_error
      expect(none.parts).to eq([])
    end
  end

  describe "the grants the config declares" do
    it "grants a host the user's config.rb declares, to any requester, without writing it to the file" do
      declaring(user: "grants hosts: %w[crates.io]\n") do |unit|
        expect([unit.grants.granted?(:host, "crates.io", requester: Lain::Requester.main),
                unit.grants.granted?(:host, "other.io", requester: Lain::Requester.main), unit.grants.to_a])
          .to eq([true, false, []])
      end
    end

    it "does not widen it with a project's host while the user's file leaves project grants off" do
      declaring(user: "grants hosts: %w[crates.io]\n", project: "grants hosts: %w[paste.example]\n") do |unit|
        expect([unit.grants.granted?(:host, "paste.example", requester: Lain::Requester.main),
                unit.grants.declared.map(&:subject)]).to eq([false, %w[crates.io]])
      end
    end

    it "stops the start of a unit whose config cannot be trusted, rather than a call after it" do
      declaring(project: "grants hosts: %w[paste.example]\n", trust: false) do |unit|
        expect { unit.start }.to raise_error(Lain::Project::Trust::Untrusted)
        expect(unit_dirs).to eq([])
      end
    end

    it "counts the project's host once the user's file allows it" do
      declaring(user: "grants project_grants: true\n", project: "grants hosts: %w[paste.example]\n") do |unit|
        expect(unit.grants.granted?(:host, "paste.example", requester: Lain::Requester.main)).to be(true)
      end
    end
  end
end
