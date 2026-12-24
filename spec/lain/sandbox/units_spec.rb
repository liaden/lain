# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Units do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/home/tester")) } }
  let(:key) { described_class::KEY }
  let(:shield) { ->(&block) { block.call } }
  # What each unit's parts builder answers in turn, the last for every unit after.
  let(:builds) { [[]] }
  let(:builder) do
    ->(**) { Lain::Sandbox::Parts::Fold.new(builds.length > 1 ? builds.shift : builds.first) }
  end

  # RSpec does not rescue these, so 1 let out would end the run with every later example unrun and 0 failures.
  around do |example|
    example.run
  rescue SystemExit, SignalException, NoMemoryError, Async::Cancel => e
    raise "a #{e.class} was let out of the example"
  end

  around do |example|
    Dir.mktmpdir("sandbox-units", "/tmp") do |dir|
      @run = File.realpath(dir)
      example.run
    end
  end

  def mountinfo = Lain::Sandbox::Mountinfo.new("31 2 8:2 / / rw - ext4 /dev/disk rw\n")

  def chat
    @chat ||= begin
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
      Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester",
                                   mounts: mountinfo, probe: instance_double(Lain::Confine::Probe, supports?: false),
                                   parts: builder)
    end
  end

  def units = @units ||= described_class.new(chat: -> { chat })

  def unit_dirs = Dir.glob(File.join(@run, "lain", "sandbox", "*")).map { File.basename(_1) }

  def lease(path = "/srv/lease-1")
    env = Lain::WorkerEnv.new(cwd: path, env: { "A" => "1" })
    Lain::Isolation::Lease.new(worker_env: env, origin: Lain::Isolation::Lease::Origin.new(path:))
  end

  def hold(one = lease, env: one.worker_env, &block) = units.holding(one, env, shield:, &block)

  it "runs the block in a unit of its own, named in the env it is handed and found by it" do
    chat.start
    seen = hold do |env|
      [env.env, unit_dirs, units.for(env.env).root, units.for(env.env).id]
    end

    expect(seen[0]).to eq("A" => "1", key => seen[3])
    expect(seen[1]).to contain_exactly(File.basename(chat.runtime_dir), seen[3])
    expect(seen[2]).to eq("/srv/lease-1")
  end

  it "stops the unit when the block returns, and leaves the chat's" do
    chat.start
    hold { nil }

    expect(unit_dirs).to eq([File.basename(chat.runtime_dir)])
  end

  it "answers the block's value" do
    expect(hold { :answer }).to eq(:answer)
  end

  it "stops the unit when the block raises, and lets the error climb" do
    chat.start
    expect { hold { raise ArgumentError, "boom" } }.to raise_error(ArgumentError, "boom")

    expect(unit_dirs).to eq([File.basename(chat.runtime_dir)])
  end

  it "stops the unit when the block is cancelled" do
    chat.start
    expect { hold { raise Async::Cancel } }.to raise_error(Async::Cancel)

    expect(unit_dirs).to eq([File.basename(chat.runtime_dir)])
  end

  it "starts and stops the unit under the shield it was given" do
    shielded = []
    guard = lambda do |&block|
      shielded << unit_dirs.size
      block.call
    end
    chat.start
    units.holding(lease, lease.worker_env, shield: guard) { nil }

    expect(shielded).to eq([1, 2])
  end

  it "gives each of 2 leases held at once its own unit" do
    chat.start
    names = hold(lease("/srv/lease-1")) do |first|
      hold(lease("/srv/lease-2")) do |second|
        [first.env[key], second.env[key], units.for(first.env).root, units.for(second.env).root]
      end
    end

    expect(names[0]).not_to eq(names[1])
    expect(names[2..]).to eq(%w[/srv/lease-1 /srv/lease-2])
  end

  it "writes at once for an env that names no unit, and holds a named unit's overlay still while it writes" do
    chat.start
    seen = hold do |env|
      lease_unit = units.for(env.env)
      allow(lease_unit).to receive(:writing).and_yield
      [units.writing({}) { :bare }, units.writing(env.env) { :held }, lease_unit]
    end

    expect(seen.first(2)).to eq(%i[bare held])
    expect(seen.last).to have_received(:writing).once
    expect(described_class::NONE.writing({}) { :none }).to eq(:none)
  end

  it "answers the chat's unit for an env that names none" do
    expect(units.for({})).to be(chat)
  end

  it "refuses an env that names a unit it does not hold, instead of running it in the chat's" do
    expect { units.for(key => "gone") }.to raise_error(Lain::Error, /gone/)
  end

  it "refuses an env that names a unit once it has stopped" do
    name = hold { |env| env.env[key] }

    expect { units.for(key => name) }.to raise_error(Lain::Error, /#{name}/)
  end

  it "hands the unit's stop what is unwinding past the block" do
    leased = instance_double(Lain::Sandbox::Unit, id: "u9", root: "/srv/lease-1", parts: [], start: nil, stop: nil)
    allow(chat).to receive(:for_lease).and_return(leased)

    expect { hold { raise ArgumentError, "boom" } }.to raise_error(ArgumentError)
    expect(leased).to have_received(:stop).with(an_instance_of(ArgumentError))
  end

  it "reads the chat's unit at each call" do
    slot = nil
    late = described_class.new(chat: -> { slot })
    slot = chat
    chat.start

    expect(late.holding(lease, lease.worker_env, shield:) { |env| late.for(env.env).root }).to eq("/srv/lease-1")
  end

  it "leaves a lease with no checkout in the env it has, with no unit made" do
    chat.start
    bare = Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: "/srv/app", env: { "A" => "1" }))

    seen = hold(bare) { |env| [env.env, unit_dirs.size] }

    expect(seen).to eq([{ "A" => "1" }, 1])
  end

  describe ".carry" do
    let(:from) { Lain::WorkerEnv.new(cwd: "/a", env: { key => "u1", "L" => "x" }) }
    let(:onto) { Lain::WorkerEnv.new(cwd: "/b", env: { "S" => "y" }) }

    it "keeps the name of the env it is carried from, and the rest of the env it is carried onto" do
      carried = described_class.carry(from:, onto:)

      expect([carried.env, carried.cwd]).to eq([{ "S" => "y", key => "u1" }, "/b"])
    end

    it "answers the env it is carried onto when the other names no unit" do
      bare = Lain::WorkerEnv.new(cwd: "/a", env: {})

      expect(described_class.carry(from: bare, onto:)).to be(onto)
    end
  end

  describe "#blocking" do
    let(:found) do
      [Lain::Sandbox::Packages::Block.new(file: "Gemfile.lock", name: "rexml", version: "2.0.0", state: :waiting,
                                          raw: "rexml", pin_version: "2.0.0")]
    end
    let(:landing) { Lain::Sandbox::Packages::Changes::Landing.new(pins: [], unread: [], read: []) }
    let(:packages) do
      blocks = found
      Class.new(Lain::Sandbox::Packages) do
        define_method(:initialize) { nil }
        define_method(:start) { nil }
        define_method(:stop) { nil }
        define_method(:blocking) { |landing: nil| landing ? [] : blocks }
      end.new
    end

    let(:builds) { [[packages]] }

    it "answers what the packages of the unit that owns a lease's root hold, while the lease runs" do
      chat.start

      expect(hold { units.blocking("/srv/lease-1") }).to eq(found)
    end

    it "keeps answering it once the lease's unit has stopped, since the landing comes after the run" do
      chat.start
      hold { nil }

      expect([units.blocking("/srv/lease-1"), units.blocking("/srv/lease-1", landing:)]).to eq([found, []])
    end

    it "forgets what an earlier lease at the same root held when the next one's unit has no packages" do
      builds.replace([[packages], [packages], []])
      chat.start
      hold { nil }
      hold { nil }

      expect(units.blocking("/srv/lease-1")).to eq([])
    end

    it "answers nothing for a root no lease owns, and NONE answers nothing for any" do
      chat.start
      hold { nil }

      expect([units.blocking("/srv/other"), units.blocking(nil), described_class::NONE.blocking("/srv/lease-1")])
        .to eq([[], [], []])
    end
  end

  describe "#start" do
    it "leaves the unit running past the call, and stops it with the lease it wraps" do
      chat.start
      one = lease
      held = units.start(one, one.worker_env, shield:)
      wrapped = held.leasing(one)
      during = [unit_dirs.size, units.for(held.worker_env.env).root]
      wrapped.release

      expect([during, unit_dirs, one.released?, wrapped.worker_env.env]).to eq(
        [[2, "/srv/lease-1"], [File.basename(chat.runtime_dir)], true, held.worker_env.env]
      )
    end

    it "stops the unit when it fails to start, and lets the error climb" do
      chat.start
      one = lease
      allow(chat).to receive(:for_lease).and_wrap_original do |original, given|
        original.call(given).tap { |unit| allow(unit).to receive(:start).and_raise(Lain::Error, "no bwrap") }
      end

      expect { units.start(one, one.worker_env, shield:) }.to raise_error(Lain::Error, "no bwrap")
      expect(unit_dirs).to eq([File.basename(chat.runtime_dir)])
    end

    it "still releases the lease it wraps when the unit's stop raises" do
      chat.start
      one = lease
      held = units.start(one, one.worker_env, shield:)
      wrapped = held.leasing(one)
      allow(units.for(held.worker_env.env)).to receive(:stop).and_raise(Lain::Error, "a part failed to stop")

      expect { wrapped.release }.to raise_error(Lain::Error, "a part failed to stop")
      expect([wrapped.released?, one.released?]).to eq([true, true])
    end

    it "holds nothing for a lease with no checkout, and NONE holds nothing for any" do
      bare = Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: "/srv/app", env: {}))
      none = described_class::NONE.start(lease, lease.worker_env, shield:)

      expect([units.start(bare, bare.worker_env, shield:).leasing(bare), none.leasing(bare)]).to all(be(bare))
    end
  end

  describe "Deferred" do
    it "starts a unit through the units it reads at the call, since those are made after it" do
      slot = described_class::NONE
      deferred = described_class::Deferred.new { slot }
      early = deferred.start(lease, lease.worker_env, shield:)
      chat.start
      slot = units
      late = deferred.start(lease, lease.worker_env, shield:)

      expect([early.worker_env.env.key?(key), late.worker_env.env.key?(key)]).to eq([false, true])
      late.stop
    end
  end

  describe "NONE" do
    it "hands the block the env as it is, and answers no unit of its own" do
      env = Lain::WorkerEnv.new(cwd: "/a", env: { "A" => "1" })

      expect(described_class::NONE.holding(lease, env, shield:) { _1 }).to be(env)
      expect(described_class::NONE.for(key => "u1")).to be(Lain::Sandbox::Unit::NONE)
    end
  end
end
