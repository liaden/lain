# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe Lain::Limits::Scope do
  let(:parent_env) do
    ENV.to_h.slice("XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS", "PATH", "HOME")
  end

  describe "#wrap" do
    it "keeps the bus variables and a caller's extra key" do
      env = { "XDG_RUNTIME_DIR" => "/run/user/9", "DBUS_SESSION_BUS_ADDRESS" => "unix:path=/x", "LAIN_SLOW" => "1" }

      expect(described_class.new(memory_max: "1G").wrap(%w[true], env:).env).to eq(env)
    end

    it "returns a frozen env so the plan is shareable" do
      plan = described_class.new.wrap(%w[true], env: { "A" => "1" })

      expect(Ractor.shareable?(plan)).to be(true)
    end

    it "has no note, like a box that can scope" do
      expect(described_class.new.note).to be_nil
    end

    it "names the slice and each requested property, and ends in the argv" do
      argv = described_class.new(cpu_weight: 50, memory_max: "8G").wrap(%w[echo hi], env: {}).argv

      expect(argv).to eq(%w[systemd-run --user --scope --quiet --slice=lain.slice -p CPUWeight=50 -p MemoryMax=8G --
                            echo hi])
    end

    it "omits properties left nil" do
      argv = described_class.new.wrap(%w[true], env: {}).argv

      expect(argv).to eq(%w[systemd-run --user --scope --quiet --slice=lain.slice -- true])
    end
  end

  describe "#unsupported with a runner" do
    def status(success) = instance_double(Process::Status, success?: success)

    it "names the properties whose file the probe scope did not find, in one run" do
      calls = []
      runner = lambda do |*argv|
        calls << argv
        ["io_weight\n", status(true)]
      end
      scope = described_class.new(cpu_weight: 50, io_weight: 50, runner:)

      expect([scope.unsupported(env: {}), calls.size]).to eq([[:io_weight], 1])
    end

    it "reports every requested property when the probe scope cannot start" do
      runner = ->(*) { ["", status(false)] }
      scope = described_class.new(cpu_weight: 50, memory_max: "1G", runner:)

      expect(scope.unsupported(env: {})).to eq(%i[cpu_weight memory_max])
    end

    it "checks one file per requested property inside the probe" do
      script = nil
      runner = lambda do |*argv|
        script = argv.last
        ["", status(true)]
      end
      described_class.new(cpu_weight: 50, memory_max: "1G", runner:).unsupported(env: {})

      expect(script.scan("test -e").size).to eq(2)
    end
  end

  describe "on a box with a user bus", :seam do
    before do
      _out, status = Open3.capture2e(parent_env, "systemd-run", "--user", "--scope", "true")
      skip "no systemd user bus (systemd-run --user --scope true fails)" unless status.success?
    end

    def own_cgroup = "p=$(cut -d: -f3 /proc/self/cgroup)"

    def run_in_scope(scope, script)
      plan = scope.wrap(["sh", "-c", script], env: parent_env)
      Open3.capture2e(plan.env, *plan.argv)
    end

    it "puts the command under lain.slice with the limits set" do
      script = "#{own_cgroup}; echo $p; cat /sys/fs/cgroup$p/memory.max /sys/fs/cgroup$p/cpu.weight"
      out, status = run_in_scope(described_class.new(cpu_weight: 50, memory_max: "8G"), script)

      path, memory, weight = out.lines.map(&:strip)
      expect([status.success?, path, memory,
              weight]).to match([true, %r{/lain\.slice/[^/]+\.scope\z}, "8589934592", "50"])
    end

    it "lands inside the user manager's tree" do
      out, = run_in_scope(described_class.new(cpu_weight: 50), "cut -d: -f3 /proc/self/cgroup")

      expect(out.strip).to include("/user@#{Process.uid}.service/")
    end

    it "reports io_weight as unsupported exactly when the cgroup has no io.weight" do
      scope = described_class.new(cpu_weight: 50, io_weight: 50)
      out, status = run_in_scope(scope, "#{own_cgroup}; test -e /sys/fs/cgroup$p/io.weight && echo has || echo none")

      expect([status.success?,
              scope.unsupported(env: parent_env).include?(:io_weight)]).to eq([true, out.strip == "none"])
    end

    it "reports nothing unsupported when every property exists" do
      expect(described_class.new(cpu_weight: 50, memory_max: "1G").unsupported(env: parent_env)).to eq([])
    end
  end

  it "starts systemd-run without a secret-shaped name, and with HOME and PATH" do
    Dir.mktmpdir("scope-stub") do |dir|
      names = stub_printing_names("systemd-run", dir)

      with_env("LAIN_PLANTED_API_KEY" => "x") do
        described_class.new(cpu_weight: 50).unsupported(env: { "PATH" => "#{dir}:#{ENV.fetch("PATH")}" })
      end

      expect(File.read(names).split).to include("HOME", "PATH")
      expect(File.read(names).split).not_to include("LAIN_PLANTED_API_KEY")
    end
  end
end
