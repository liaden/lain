# frozen_string_literal: true

require "rbconfig"
require "tmpdir"

RSpec.describe Lain::Limits do
  let(:names) { [RbConfig.ruby, "-e", "print ENV.keys.join(' ')"] }

  describe ".detect" do
    it "probes systemd-run without a secret-shaped name, and with HOME and PATH" do
      Dir.mktmpdir("limits-stub") do |dir|
        names = stub_printing_names("systemd-run", dir)
        env = { "XDG_RUNTIME_DIR" => "/run/user/9", "PATH" => "#{dir}:#{ENV.fetch("PATH")}" }

        with_env("LAIN_PLANTED_API_KEY" => "x") { described_class.detect(env:) }

        expect(File.read(names).split).to include("HOME", "PATH")
        expect(File.read(names).split).not_to include("LAIN_PLANTED_API_KEY")
      end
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
