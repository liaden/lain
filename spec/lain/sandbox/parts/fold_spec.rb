# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Parts::Fold do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: "/home/tester", cwd: "/srv/app") } }
  let(:mounts) { Lain::Sandbox::Mountinfo.new("31 2 8:2 / / rw - ext4 /dev/disk rw\n") }
  let(:call) { a_call(call_id: "call-1", tool_use_id: "tu_1") }

  around do |example|
    Dir.mktmpdir("sandbox-fold", "/tmp") do |dir|
      @run = File.realpath(dir)
      example.run
    end
  end

  def unit_over(**)
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run,
                                   "XDG_STATE_HOME" => File.join(@run, "state") })
    Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:, **)
  end

  def home_only = ->(root:, **) { described_class.new([Lain::Sandbox::Home.new(root:)]) }

  it "refuses a keyword the standard parts do not take, naming it" do
    unit = unit_over

    expect { Lain::Sandbox::Parts.standard(unit:, root: "/srv/app", home: "/home/tester", sensitivity:, sensitivty: nil) }
      .to raise_error(ArgumentError, /sensitivty/)
  end

  it "refuses a unit built with a keyword the standard parts do not take, naming it" do
    unit = unit_over(sensitivty: sensitivity)

    expect { unit.parts }.to raise_error(ArgumentError, /sensitivty/)
  end

  it "holds its parts in the order it was given and enumerates them" do
    home = Lain::Sandbox::Home.new(root: "/srv/app")
    scope = Lain::Sandbox::Scope.for(limits: Lain::Limits::None, journal:)

    fold = described_class.new([scope, home])

    expect(fold.to_a).to eq([scope, home])
    expect(fold.map(&:class)).to eq([Lain::Sandbox::Scope, Lain::Sandbox::Home])
  end

  describe "in a unit built with a fold holding only a Home" do
    let(:unit) { unit_over(parts: home_only) }

    it "answers a null proxy, overlay and gh that add nothing to a call" do
      nulls = [unit.parts.proxy, unit.parts.overlay, unit.parts.gh]

      expect(nulls.map(&:class)).to eq([Lain::Sandbox::ProxyPart::None, Lain::Sandbox::Overlay::None,
                                        Lain::Sandbox::GhShim::None])
      expect(nulls.flat_map { [_1.binds(call), _1.env(call), _1.fence_args(call), _1.prefix(call)] })
        .to all(be_empty)
    end

    it "stops a null part with nothing to stop" do
      expect([unit.parts.proxy, unit.parts.overlay, unit.parts.gh].map(&:stop)).to all(be_nil)
    end

    it "answers the floor and first contact a fetch asks with no proxy, and holds a write still by yielding it" do
      expect(unit.floor).to be_a(Lain::Sandbox::Proxy::Floor)
      expect(unit.first_contact).to eq(Lain::Sandbox::Proxy::Server::REFUSE)
      expect(unit.writing { :written }).to eq(:written)
    end

    it "reads as a lease with no overlay on" do
      expect(unit.parts.overlay).not_to be_active
    end
  end

  it "answers the real parts a fold holds, not a null one" do
    proxy = Lain::Sandbox::Parts.proxy(unit_over)

    expect(described_class.new([proxy]).proxy).to equal(proxy)
  end
end
