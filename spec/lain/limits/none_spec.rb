# frozen_string_literal: true

RSpec.describe Lain::Limits::None do
  it "returns the argv and env unchanged" do
    plan = described_class.wrap(%w[true], env: { "A" => "1" })

    expect(plan).to eq(Lain::Limits::Plan.new(argv: %w[true], env: { "A" => "1" }))
  end

  it "says it runs unlimited" do
    expect(described_class.note).to eq("no user bus: running unlimited")
  end

  it "reports nothing unsupported, like a scope with nothing asked" do
    expect(described_class.unsupported(env: {})).to eq([])
  end

  describe "Lain::Limits.detect" do
    it "answers None when systemd-run is missing" do
      runner = ->(*) { raise Errno::ENOENT, "systemd-run" }

      expect(Lain::Limits.detect(env: { "XDG_RUNTIME_DIR" => "/run/user/1" }, runner:)).to be(described_class)
    end

    it "probes with the env it was given" do
      seen = nil
      runner = lambda do |env, *|
        seen = env
        ["", instance_double(Process::Status, success?: true)]
      end
      given = { "XDG_RUNTIME_DIR" => "/run/user/1", "PATH" => "/bin" }
      Lain::Limits.detect(env: given, runner:)

      expect(seen).to eq(given)
    end

    it "answers None when XDG_RUNTIME_DIR is unset, without probing" do
      runner = ->(*) { raise "must not probe" }

      expect(Lain::Limits.detect(env: {}, runner:)).to be(described_class)
    end

    it "answers None when the probe scope fails" do
      runner = ->(*) { ["boom", instance_double(Process::Status, success?: false)] }

      expect(Lain::Limits.detect(env: { "XDG_RUNTIME_DIR" => "/run/user/1" }, runner:)).to be(described_class)
    end

    it "answers a Scope when the probe scope succeeds, probing once" do
      calls = []
      runner = lambda do |*argv, **|
        calls << argv
        ["", instance_double(Process::Status, success?: true)]
      end

      found = Lain::Limits.detect(env: { "XDG_RUNTIME_DIR" => "/run/user/1" }, runner:)

      expect([found, calls.size]).to match([a_kind_of(Lain::Limits::Scope), 1])
    end
  end
end
