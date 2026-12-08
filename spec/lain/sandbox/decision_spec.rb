# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::Decision do
  let(:home) { "/home/h" }

  def call_in(root: "/work/app", grants: [], checkout: :rw)
    Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu", root:, grants:, checkout:)
  end

  def bash(command)
    Lain::Effect::ToolCall.new(tool_use_id: "tu", name: "bash", input: { "command" => command })
  end

  def with_env(overrides)
    saved = ENV.to_h.slice(*overrides.keys)
    ENV.update(overrides)
    yield
  ensure
    overrides.each_key { |key| saved.key?(key) ? ENV[key] = saved[key] : ENV.delete(key) }
  end

  def decide(command, **context) = described_class.for(bash(command), call_in(**context), home:)

  it "keeps an in-checkout build inside" do
    expect(decide("cargo build")).to eq(described_class::Inside.new(checkout: :rw, grants: []))
  end

  it "reports the checkout mode and the grants held" do
    inside = decide("ls", checkout: :ro, grants: ["host:crates.io"])

    expect([inside.checkout, inside.grants]).to eq([:ro, ["host:crates.io"]])
  end

  it "leaves a push once" do
    leave = decide("git push origin main")

    expect(leave).to eq(Lain::Sandbox::Leave.new(kind: :danger, subject: "danger:git push", scope: :once))
  end

  it "leaves a push even when a grant of that subject is held" do
    expect(decide("git push", grants: ["danger:git push"])).to be_a(Lain::Sandbox::Leave)
  end

  it "leaves a chat's write outside its root" do
    leave = decide("cp out.bin /opt/tools/out.bin")

    expect([leave.kind, leave.subject, leave.scope]).to eq([:write, "write:/opt/tools/out.bin", :session])
  end

  it "leaves a leased child's write to the main checkout, which is Inside from the main root" do
    leased = decide("touch /work/app/notes.txt", root: "/leases/7/app")

    expect(leased.subject).to eq("write:/work/app/notes.txt")
    expect(decide("touch /work/app/notes.txt", root: "/work/app")).to be_a(described_class::Inside)
  end

  it "does not leave a read outside the root" do
    expect(decide("cat /etc/hosts")).to be_a(described_class::Inside)
  end

  it "does not treat a sibling of the root as inside it" do
    expect(decide("touch /work/app2/x").subject).to eq("write:/work/app2/x")
  end

  it "keeps a write to a cargo cache dir inside" do
    expect(decide("touch #{home}/.cargo/registry/index")).to be_a(described_class::Inside)
  end

  it "keeps a write to cargo's mutate lock inside, as the box mounts it" do
    Dir.mktmpdir("lain-decision-home") do |made|
      cargo = File.join(made, ".cargo")
      FileUtils.mkdir_p(cargo)
      FileUtils.touch(File.join(cargo, ".package-cache-mutate"))

      expect(described_class.for(bash("touch #{cargo}/.package-cache-mutate"), call_in, home: made))
        .to be_a(described_class::Inside)
    end
  end

  it "spells a home reached through a link as given, since a bash path resolves without landing" do
    Dir.mktmpdir("lain-decision-home") do |made|
      FileUtils.mkdir_p(File.join(made, "real", ".cargo", "registry"))
      File.symlink(File.join(made, "real"), linked = File.join(made, "linked"))
      decide = ->(command) { described_class.for(bash(command), call_in, home: linked) }

      expect(decide.call("touch #{linked}/.cargo/registry/index")).to be_a(described_class::Inside)
      expect(decide.call("cp x #{linked}/.rustup/toolchains/stable/x").subject)
        .to eq("install:#{linked}/.rustup/toolchains")
    end
  end

  it "keeps a write to a tmp file inside" do
    expect(decide("touch /tmp/scratch")).to be_a(described_class::Inside)
  end

  it "keeps a write to bundler's cache inside, though no part mounts it" do
    expect(decide("touch #{home}/.bundle/cache/x")).to be_a(described_class::Inside)
  end

  it "keeps a write to the null device inside" do
    expect(decide("cp build.log /dev/null")).to be_a(described_class::Inside)
  end

  it "leaves a write into a toolchain install path as an install" do
    leave = decide("cp x #{home}/.rustup/toolchains/stable/bin/x")

    expect([leave.kind, leave.subject]).to eq([:install, "install:#{home}/.rustup/toolchains"])
  end

  it "leaves a call naming a render node as a device" do
    leave = decide("clinfo /dev/dri/renderD128")

    expect([leave.kind, leave.subject, leave.scope]).to eq([:device, "device:/dev/dri", :session])
  end

  it "settles a device leave with a held grant" do
    expect(decide("clinfo /dev/dri/renderD128", grants: ["device:/dev/dri"])).to be_a(described_class::Inside)
  end

  it "settles a write leave with a held grant of its subject" do
    expect(decide("touch /opt/x", grants: ["write:/opt/x"])).to be_a(described_class::Inside)
  end

  it "matches the nvidia nodes by prefix" do
    expect(decide("probe /dev/nvidia0").subject).to eq("device:/dev/nvidia")
    expect(decide("probe /dev/nvidiactl").subject).to eq("device:/dev/nvidia")
    expect(decide("probe /dev/kfd").subject).to eq("device:/dev/kfd")
  end

  it "does not take /dev/null or /dev/drift for a device" do
    expect(decide("cat /dev/null")).to be_a(described_class::Inside)
    expect(decide("cat /dev/drift")).to be_a(described_class::Inside)
  end

  it "decides a command it cannot read as inside, because the box holds it" do
    expect(decide("touch $HOME/x")).to be_a(described_class::Inside)
  end

  it "leaves a tool other than bash inside" do
    write = Lain::Effect::ToolCall.new(tool_use_id: "t", name: "read_file", input: { "path" => "/etc/hosts" })

    expect(described_class.for(write, call_in, home:)).to be_a(described_class::Inside)
  end

  it "decides the same under two TMPDIR values" do
    Dir.mktmpdir do |first|
      Dir.mktmpdir do |second|
        answers = [first, second].map { |tmp| with_env("TMPDIR" => tmp) { decide("touch #{first}/x") } }

        expect(answers.uniq.size).to eq(1)
      end
    end
  end

  it "does not leave a read of a toolchain install path" do
    expect(decide("cat #{home}/.rustup/toolchains/x")).to be_a(described_class::Inside)
  end

  it "gives one leave for one command naming two nodes of a family" do
    leave = decide("clinfo /dev/dri/card0 /dev/dri/renderD128")

    expect(leave.subject).to eq("device:/dev/dri")
    expect(decide("clinfo /dev/dri/card0 /dev/dri/renderD128", grants: ["device:/dev/dri"]))
      .to be_a(described_class::Inside)
  end

  it "names the danger before a write leave in the same command" do
    expect(decide("git push && touch /opt/x").subject).to eq("danger:git push")
  end

  it "does not read the command of a tool other than bash" do
    effect = Lain::Effect::ToolCall.new(tool_use_id: "t", name: "grep", input: { "command" => "git push" })

    expect(described_class.for(effect, call_in, home:)).to be_a(described_class::Inside)
  end

  it "raises when the call has no root" do
    expect { described_class.for(bash("ls"), Lain::CallContext::NONE, home:) }.to raise_error(Lain::Error, /no root/)
  end

  it "answers the same for the same inputs, one rebuilt from its recorded members" do
    call = call_in(grants: ["host:a.io"])
    rebuilt = Lain::CallContext.new(**call.to_h)

    effect = bash("touch /opt/y")

    expect(described_class.for(effect, rebuilt, home:)).to eq(described_class.for(effect, call, home:))
  end

  it "defaults home to the process's home" do
    expect(described_class.for(bash("ls"), call_in)).to be_a(described_class::Inside)
  end
end
