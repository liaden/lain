# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Unit do
  let(:journal) { RecordingChannel.new }
  let(:events) { [] }
  let(:sensitivity) { -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/srv/app")) } }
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
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run,
                                   "XDG_STATE_HOME" => File.join(@run, "state") })
    made = described_class.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:,
                                    env: { "LAIN_SPEC_PASSED" => "yes" }, env_pass: %w[LAIN_SPEC_PASSED])

    passed = made.parts.grep(Lain::Sandbox::Environment).sole.env(Lain::CallContext::NONE)
    expect(passed).to eq("LAIN_SPEC_PASSED" => "yes", **Lain::Exec::Pycache.env(paths))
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

    where(:signal) { [[SystemExit], [Interrupt], [Async::Cancel]] }
    with_them do
      it "stops the rest and removes the directory before that signal goes on" do
        expect { stopping(a: KeyError, b: signal) }.to raise_error(signal)
        expect([events.last, unit_dirs]).to eq([%i[stop a], []])
      end
    end

    it "lets an Interrupt yield to the crash it is told is unwinding" do
      expect { stopping(KeyError.new("original"), b: Interrupt) }.not_to raise_error
      expect(unit_dirs).to be_empty
    end

    where(:signal) { [[SystemExit], [Async::Cancel]] }
    with_them do
      it "never swallows it for a crash" do
        expect { stopping(KeyError.new("original"), b: signal) }.to raise_error(signal)
      end

      it "never replaces it when unwinding" do
        expect { stopping(signal.new, b: SystemExit, a: Interrupt) }.not_to raise_error
      end

      it "surfaces that signal over an Interrupt another part raised first" do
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
      where(:signal) { [[SystemExit], [Async::Cancel]] }
      with_them do
        it "surfaces that signal beside a #{error}, whichever part raised first" do
          leaving = signal.new

          expect([met(nil, error.new, leaving), met(nil, leaving, error.new)]).to eq([leaving, leaving])
        end

        it "never swallows that signal for a #{error} that is unwinding" do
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

      where(:signal) { [[SystemExit], [Async::Cancel], [Interrupt]] }
      with_them do
        it "does not swallow that signal when another part raised it" do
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

  where(:signal) { [[SystemExit], [Async::Cancel]] }
  with_them do
    it "keeps that signal when it comes while it journals a part that failed" do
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
