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

      expect(argv).to eq(%w[/usr/bin/systemd-run --user --scope --quiet --collect --description=lain
                            --slice=lain.slice -p CPUWeight=50 -p MemoryMax=8G -- echo hi])
    end

    it "omits properties left nil" do
      argv = described_class.new.wrap(%w[true], env: {}).argv

      expect(argv).to eq(%w[/usr/bin/systemd-run --user --scope --quiet --collect --description=lain
                            --slice=lain.slice -- true])
    end
  end

  describe "#settings" do
    it "names each requested property as systemctl set-property takes it" do
      scope = described_class.new(cpu_weight: 50, memory_max: 1024, tasks_max: 9)

      expect(scope.settings).to eq(%w[CPUWeight=50 MemoryMax=1024 TasksMax=9])
    end

    it "is empty when nothing is requested" do
      expect(described_class.new.settings).to eq([])
    end
  end

  describe "on a box with a user bus", :seam do
    before do
      _out, status = Open3.capture2e(parent_env, Lain::Limits::SYSTEMD_RUN, "--user", "--scope", Lain::Limits::TRUE_PROGRAM)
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
  end
end
