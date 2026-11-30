# frozen_string_literal: true

require "open3"
require "securerandom"

RSpec.describe Lain::Sandbox::Scope do
  let(:journal) { RecordingChannel.new }
  let(:bus) { Lain::Limits::Scope.new }
  let(:parent) { Lain::Role.new(name: :parent, only: [], limits: { memory_max: "4G", cpu_weight: 100 }) }
  let(:child) { Lain::Role.new(name: :child, only: [], limits: { memory_max: "8G", tasks_max: 256 }) }
  let(:modest) { Lain::Role.new(name: :modest, only: [], limits: { memory_max: "1G" }) }
  let(:bare) { Lain::Role.new(name: :bare, only: []) }
  let(:roles) do
    table = { parent:, child:, modest:, bare: }
    Object.new.tap do |catalog|
      catalog.define_singleton_method(:fetch) { |name| table.fetch(name) { raise Lain::Role::Catalog::Unknown, name.to_s } }
    end
  end
  let(:systemctl) { [] }
  let(:answers) { Hash.new(true) }
  let(:runner) do
    lambda do |_env, *argv|
      systemctl << argv
      [answers[argv[2]] ? "" : "no such luck", instance_double(Process::Status, success?: answers[argv[2]])]
    end
  end

  def call(role: nil, name: "worker", spawn: nil)
    requester = role ? Lain::Requester.new(name:, role:) : Lain::Requester.main
    origin = role ? Lain::CallContext::Origin.child(requester:, spawn:) : Lain::CallContext::Origin::MAIN
    Lain::CallContext.new(call_id: "c", tool_use_id: "t", origin:)
  end

  def part(limits: bus, ceiling: {}, id: "ab12cd")
    described_class.for(limits:, roles:, ceiling:, id:, runner:, journal:)
  end

  def slice_of(words) = words.grep(/\A--slice=/).first.delete_prefix("--slice=")

  def leaf(slice) = slice[/\Alain-ab12cd-(\h{12})\.slice\z/, 1]

  def set_properties = systemctl.select { _1[2] == "set-property" }

  it "scopes nothing, and asks systemd nothing, where an agent's limits are empty" do
    [call, call(role: "bare"), call(role: "stranger")].each { expect(part.prefix(_1)).to eq([]) }

    expect(systemctl).to eq([])
  end

  it "puts a limited agent's command in its own slice, with no property on the scope" do
    words = part(ceiling: parent.limits).prefix(call)

    expect(words).to eq(%W[/usr/bin/systemd-run --user --scope --quiet --collect --description=lain
                           --slice=lain-ab12cd-#{leaf(slice_of(words))}.slice])
  end

  it "sets the limits on the agent's slice once, before its first scope, and not again for its next calls" do
    scoped = part(ceiling: parent.limits)
    slice = slice_of(scoped.prefix(call))
    2.times { scoped.prefix(call) }

    expect(systemctl).to eq([%W[/usr/bin/systemctl --user set-property --runtime #{slice} CPUWeight=100
                                MemoryMax=#{4 * (1024**3)}]])
  end

  it "gives each agent its own slice and its own limits" do
    scoped = part
    first = slice_of(scoped.prefix(call(role: "modest", name: "one")))
    other = slice_of(scoped.prefix(call(role: "child", name: "two")))

    expect([first == other, set_properties.map { _1.drop(5) }])
      .to eq([false, [["MemoryMax=#{1024**3}"], ["MemoryMax=#{8 * (1024**3)}", "TasksMax=256"]]])
  end

  it "holds a child to its spawner's MemoryMax when it asks for more, and keeps a tighter one" do
    scoped = part(ceiling: parent.limits)
    scoped.prefix(call(role: "child", name: "one"))
    scoped.prefix(call(role: "modest", name: "two"))

    expect(set_properties.map { _1.drop(5) }).to eq([["CPUWeight=100", "MemoryMax=#{4 * (1024**3)}", "TasksMax=256"],
                                                     ["CPUWeight=100", "MemoryMax=#{1024**3}"]])
  end

  it "holds a child whose role the catalog does not know to the ceiling" do
    part(ceiling: parent.limits).prefix(call(role: "stranger"))

    expect(set_properties.map { _1.drop(5) }).to eq([["CPUWeight=100", "MemoryMax=#{4 * (1024**3)}"]])
  end

  describe "the slices" do
    let(:odd) { ["a--b", "-x", "x-", "_", "__init__", "A" * 300, "agent"] }

    it "name 1 slice per unit and 1 per agent under it, by a digest, so no name reaches a unit name" do
      scoped = part(ceiling: parent.limits)
      slices = odd.map { slice_of(scoped.prefix(call(role: "child", name: _1))) }

      expect(slices).to all(match(/\Alain-ab12cd-\h{12}\.slice\z/))
      expect(slices.uniq.size).to eq(odd.size)
    end

    it "tell 2 children of 1 name apart by their spawn, and name the same spawn the same" do
      scoped = part(ceiling: parent.limits)
      one, two = %w[x y].map { Lain::Canonical.digest(_1) }
      slices = [one, two, one].map { slice_of(scoped.prefix(call(role: "child", spawn: _1))) }

      expect([slices[0] == slices[1], slices[0] == slices[2]]).to eq([false, true])
    end

    it "take the leaf from a digest of the spawn, not from its text" do
      spawn = Lain::Canonical.digest("x")
      words = part(ceiling: parent.limits).prefix(call(role: "child", spawn:))

      expect(slice_of(words)).not_to include(spawn.split(":").last[0, 12])
    end
  end

  describe "when the limits cannot be set" do
    let(:answers) { Hash.new(false) }

    it "runs the call unscoped and journals 1 degraded record, naming the slice, for all its calls" do
      scoped = part(ceiling: parent.limits)
      3.times do
        expect(scoped.prefix(call)).to eq([])
        scoped.after(call, journal:)
      end

      expect(journal.events.map { [_1.class, _1.capability, _1.provider] })
        .to match([[Lain::Telemetry::CapabilityDegraded, :limits, /lain-ab12cd-\h{12}\.slice.*no such luck/]])
      expect(set_properties.size).to eq(1)
    end

    it "runs unscoped where systemctl cannot be started" do
      boom = ->(*) { raise Errno::ENOENT, "systemctl" }

      expect(described_class.for(limits: bus, roles:, ceiling: parent.limits, id: "ab12cd", runner: boom, journal:)
                      .prefix(call))
        .to eq([])
    end
  end

  describe "units" do
    it "are told apart by their id, so 2 chats never share a slice" do
      one = slice_of(part(ceiling: parent.limits, id: "aaaaaa").prefix(call))
      two = slice_of(part(ceiling: parent.limits, id: "bbbbbb").prefix(call))

      expect([one, two]).to match([/\Alain-aaaaaa-/, /\Alain-bbbbbb-/])
    end

    it "get a fresh id each, where none is given" do
      made = Array.new(2) { described_class.for(limits: bus, roles:, ceiling: parent.limits, runner:, journal:) }

      expect(made.map { slice_of(_1.prefix(call)) }.uniq.size).to eq(2)
    end
  end

  describe "an agent's calls at once" do
    let(:answers) { Hash.new(true) }

    it "set its slice once across fibers, and every one of them gets the scope" do
      calls = []
      slow = lambda do |env, *argv|
        calls << argv
        sleep 0
        runner.call(env, *argv)
      end
      scoped = described_class.for(limits: bus, roles:, ceiling: parent.limits, id: "ab12cd", runner: slow, journal:)
      words = Sync { Array.new(4) { Async { scoped.prefix(call) } }.map(&:wait) }

      expect([calls.size, words.uniq.size, words.first]).to match([1, 1, a_kind_of(Array).and(include(/--slice=/))])
    end

    it "share one failure across fibers, each running unscoped, with 1 record" do
      answers.default = false
      slow = lambda do |env, *argv|
        sleep 0
        runner.call(env, *argv)
      end
      scoped = described_class.for(limits: bus, roles:, ceiling: parent.limits, id: "ab12cd", runner: slow, journal:)
      words = Sync { Array.new(3) { Async { scoped.prefix(call).tap { scoped.after(call, journal:) } } }.map(&:wait) }

      expect([words.uniq, journal.events.size]).to eq([[[]], 1])
    end

    it "set its slice once across threads" do
      gate = Queue.new
      held = lambda do |env, *argv|
        gate.pop
        runner.call(env, *argv)
      end
      scoped = described_class.for(limits: bus, roles:, ceiling: parent.limits, id: "ab12cd", runner: held, journal:)
      threads = Array.new(4) { Thread.new { scoped.prefix(call) } }
      Thread.pass until threads.all? { _1.status == "sleep" }
      4.times { gate << :go }
      words = threads.map(&:value)

      expect([set_properties.size, words.uniq.size]).to eq([1, 1])
    end
  end

  describe "on a host with no user bus" do
    let(:none) { part(limits: Lain::Limits::None, ceiling: parent.limits) }

    it "runs commands unscoped, and sets nothing" do
      expect([none.prefix(call(role: "child")), systemctl]).to eq([[], []])
    end

    it "journals the degraded limits once, naming why" do
      2.times { none.after(call, journal:) }

      expect(journal.events.map { [_1.class, _1.capability, _1.provider] })
        .to eq([[Lain::Telemetry::CapabilityDegraded, :limits, Lain::Limits::None.note]])
    end

    it "stops nothing" do
      none.prefix(call)
      none.stop

      expect(systemctl).to eq([])
    end
  end

  it "journals nothing where scopes work" do
    scoped = part(ceiling: parent.limits)
    scoped.prefix(call)
    scoped.after(call, journal:)

    expect(journal.events).to eq([])
  end

  it "adds no bind, env or fence word" do
    expect([part.binds(call), part.env(call), part.fence_args(call)]).to eq([[], {}, []])
  end

  describe "#stop" do
    it "stops the unit's own slice, then removes what it set on each agent's, and nothing else" do
      scoped = part(ceiling: parent.limits)
      slices = [call(role: "child", name: "one"), call(role: "child", name: "two")].map { slice_of(scoped.prefix(_1)) }
      systemctl.clear
      scoped.stop

      expect(systemctl).to eq([%w[/usr/bin/systemctl --user stop lain-ab12cd.slice],
                               *slices.map { %W[/usr/bin/systemctl --user revert #{_1}] }])
    end

    it "does nothing for a unit that never set a slice" do
      part.stop

      expect(systemctl).to eq([])
    end

    it "runs a call made after it unscoped, and sets nothing" do
      scoped = part(ceiling: parent.limits)
      scoped.stop
      scoped.prefix(call)

      expect(systemctl).to eq([])
      expect(scoped.prefix(call)).to eq([])
    end

    it "still reverts what it set when the stop fails, and journals 1 degraded record without raising" do
      answers["stop"] = false
      scoped = part(ceiling: parent.limits)
      slice = slice_of(scoped.prefix(call))
      systemctl.clear

      expect { scoped.stop }.not_to raise_error
      expect(systemctl.map { _1[2] }).to eq(%w[stop revert])
      expect(journal.events.map { [_1.class, _1.capability, _1.provider] })
        .to match([[Lain::Telemetry::CapabilityDegraded, :limits, /stop lain-ab12cd\.slice.*no such luck/]])
      expect(slice).to start_with("lain-ab12cd-")
    end

    it "journals 1 record where each command cannot even start, and still tries the rest" do
      calls = []
      boom = lambda do |_env, *argv|
        calls << argv[2]
        raise Errno::ENOENT, "systemctl" unless argv[2] == "set-property"

        ["", instance_double(Process::Status, success?: true)]
      end
      scoped = described_class.for(limits: bus, roles:, ceiling: parent.limits, id: "ab12cd", runner: boom, journal:)
      scoped.prefix(call)

      expect { scoped.stop }.not_to raise_error
      expect([calls, journal.events.size]).to eq([%w[set-property stop revert], 1])
    end

    it "does not run a second time" do
      scoped = part(ceiling: parent.limits)
      scoped.prefix(call)
      scoped.stop
      systemctl.clear
      scoped.stop

      expect(systemctl).to eq([])
    end
  end

  describe "through bwrap and a real user bus", :seam do
    let(:unit_id) { SecureRandom.hex(6) }
    let(:live) { described_class.for(limits: Lain::Limits.detect, roles:, ceiling: parent.limits, id: unit_id, journal:) }
    let(:slice) { "lain-#{unit_id}.slice" }

    around do |example|
      Dir.mktmpdir do |dir|
        @home = File.join(File.realpath(dir), "home")
        FileUtils.mkdir_p(File.join(@home, "app"))
        with_env("HOME" => @home) do
          raise "HOME is not the made directory" unless Dir.home == @home

          example.run
        end
      ensure
        live.stop
      end
    end

    before do
      absent_binary("no user bus for systemd-run --user") unless Lain::Limits.detect.is_a?(Lain::Limits::Scope)
      absent_binary("bwrap cannot make a user namespace on this host") unless
        system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--", "true", %i[out err] => File::NULL)
    end

    def argv(script, **who)
      Lain::Sandbox::Argv.for([live, Lain::Sandbox::Home.new(root: File.join(@home, "app"))], call(**who),
                              term: ["/bin/sh", "-c", script], home: @home)
    end

    def show(unit, *props)
      Open3.capture2e("/usr/bin/systemctl", "--user", "show", unit, *props.flat_map { ["-p", _1] }).first
    end

    it "shares 1 MemoryMax between an agent's commands, in slices that are gone after stop" do
      script = 'p=$(cut -d: -f3 /proc/self/cgroup); echo "$p"; cat "/sys/fs/cgroup$p/../memory.max"'
      ran = Array.new(2) { Open3.capture2e(*argv(script, role: "child", name: "dev")).first.lines(chomp: true).last(2) }
      live.stop

      expect(ran).to all(match([%r{/lain\.slice/#{slice}/lain-#{unit_id}-\h{12}\.slice/[^/]+\.scope\z},
                                (4 * (1024**3)).to_s]))

      expect([show(slice, "ActiveState"),
              Dir.glob("#{ENV.fetch("XDG_RUNTIME_DIR")}/systemd/user.control/lain-#{unit_id}*")])
        .to eq(["ActiveState=inactive\n", []])
    end

    it "keeps the command text and a --setenv value out of the unit and the journal" do
      marker = "T175MARK#{SecureRandom.hex(6)}"
      env_part = Class.new { include Lain::Sandbox::Part }.new
      env_part.define_singleton_method(:env) { |_call| { "T175ENV" => marker } }
      words = Lain::Sandbox::Argv.for([live, env_part, Lain::Sandbox::Home.new(root: File.join(@home, "app"))],
                                      call(role: "child", name: "dev"),
                                      term: ["/bin/sh", "-c", "sleep 2 # #{marker}"], home: @home)
      runner = Thread.new { Open3.capture2e(*words) }
      sleep 1
      shown = Open3.capture2e("/usr/bin/systemctl", "--user", "show", "-p", "Slice", "-p", "Description",
                              "-p", "ExecStart", "run-*.scope").first
      units = shown.split("\n\n").grep(/lain-#{unit_id}-/)
      runner.join
      logged = Open3.capture2e("/usr/bin/journalctl", "--user", "--since", "-30s", "--no-pager", "-o", "cat").first

      expect(units).to match([/Description=lain\n/])
      expect(units.join + logged).not_to include(marker)
    end
  end
end
