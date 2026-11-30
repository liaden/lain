# frozen_string_literal: true

require "rbconfig"
require "tmpdir"

RSpec.describe Lain::Limits do
  let(:names) { [RbConfig.ruby, "-e", "print ENV.keys.join(' ')"] }

  describe ".detect" do
    it "never runs a systemd-run that a PATH names first" do
      Dir.mktmpdir("limits-stub") do |dir|
        names = stub_printing_names("systemd-run", dir)
        env = ENV.to_h.slice("XDG_RUNTIME_DIR", "HOME").merge("PATH" => "#{dir}:./bin:#{ENV.fetch("PATH")}")

        described_class.detect(env:)

        expect(File.exist?(names)).to be(false)
      end
    end

    it "probes in a scope under lain.slice with the fixed description, naming every program by its absolute path" do
      seen = nil
      runner = lambda do |_env, *argv|
        seen = argv
        ["", instance_double(Process::Status, success?: true)]
      end
      described_class.detect(env: { "XDG_RUNTIME_DIR" => "/run/user/9" }, runner:)

      expect(seen).to eq(%w[/usr/bin/systemd-run --user --scope --quiet --collect --description=lain
                            --slice=lain.slice -- /usr/bin/true])
    end
  end

  describe "PROBE" do
    it "gives the program only the env it was handed, so a bus the calls cannot reach is not found" do
      with_env("DBUS_SESSION_BUS_ADDRESS" => "unix:path=/x", "LAIN_PLANTED_API_KEY" => "x") do
        out = described_class::PROBE.call({ "XDG_RUNTIME_DIR" => "/run/user/9" }, *names).first.split

        expect(out).to include("XDG_RUNTIME_DIR")
        expect(out).not_to include("DBUS_SESSION_BUS_ADDRESS", "LAIN_PLANTED_API_KEY")
      end
    end

    it "drops a secret-shaped name that is in the env it is handed" do
      out = described_class::PROBE.call({ "XDG_RUNTIME_DIR" => "/run/user/9", "CALLER_TOKEN" => "t" },
                                        *names).first.split

      expect(out).to include("XDG_RUNTIME_DIR")
      expect(out).not_to include("CALLER_TOKEN")
    end
  end

  describe "CAPTURE" do
    it "drops a secret-shaped name the process holds, and keeps HOME, PATH and the bus" do
      env = ENV.to_h.slice("HOME", "PATH").merge("XDG_RUNTIME_DIR" => "/run/user/9")

      out = with_env("LAIN_PLANTED_API_KEY" => "x") { described_class::CAPTURE.call(env, *names).first.split }

      expect(out).to include("HOME", "PATH", "XDG_RUNTIME_DIR")
      expect(out).not_to include("LAIN_PLANTED_API_KEY")
    end

    it "drops a secret-shaped name that only the passed env holds" do
      out = described_class::CAPTURE.call({ "CALLER_TOKEN" => "t" }, *names).first.split

      expect(out).not_to include("CALLER_TOKEN")
    end
  end
end
