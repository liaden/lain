# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::CLI::Doctor do
  let(:home) { Dir.mktmpdir("lain-doctor-home") }
  let(:paths) { Lain::Paths.new(env: { "HOME" => home }) }
  let(:fence_ok) do
    ["{\"abi\":9,\"reap\":true,\"private_net\":false,\"rights\":{\"unix_sockets\":\"enforced\"}}", true]
  end
  let(:answers) { { "bwrap" => ["", true], "lain-fence" => fence_ok, "strace" => ["strace 6.1", true] } }
  let(:bwrap) { Lain::Confine::Bwrap.new(fence: "/x/lain-fence", bwrap: "/x/bwrap", strace: "/x/strace") }
  let(:probe_factory) do
    lambda { |journal|
      Lain::Confine::Probe.new(fence: "/x/lain-fence", bwrap:, journal:, ptrace_scope: -> { "1\n" },
                               runner: ->(argv) { answers.fetch(File.basename(argv.first)) })
    }
  end
  let(:box) { -> { Lain::Isolation::HostBox::EnvOnly } }

  after { FileUtils.rm_rf(home) }

  def report = described_class.new(paths:, probe_factory:, box:).report

  def seed_cache(key, bytes)
    dir = File.join(paths.state_home, "sandbox-cache", key, "registry")
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "blob"), "x" * bytes)
  end

  describe "a box without user namespaces" do
    before { answers["bwrap"] = ["bwrap: No permissions to create new namespace", false] }

    it "prints the sysctl line and the AppArmor alternative" do
      text = report

      expect(text).to include(Lain::Sandbox::Gap::SYSCTL, Lain::Sandbox::Gap::PROFILE)
      expect(text).to match(/bwrap\s+missing.*No permissions to create new namespace/)
    end

    it "says the verifier gets the env scrub only and what that does not stop" do
      expect(report).to include(Lain::Isolation::HostBox::EnvOnly::NOTICE.provider)
    end
  end

  describe "a box that can sandbox" do
    let(:box) { -> { instance_double(Lain::Isolation::HostBox, confined?: true) } }

    it "prints each layer with its state and no gap" do
      text = report

      expect(text).to match(/bwrap\s+ok/)
      expect(text).to match(/overlay\s+(ok|missing)/)
      expect(text).not_to include(Lain::Sandbox::Gap::SYSCTL)
      expect(text).to include("verifier: sandboxed")
    end
  end

  describe "the private caches" do
    it "lists each project's cache with its size and says dropping one is safe" do
      seed_cache("aaaa", 3000)
      seed_cache("bbbb", 5000)
      text = report

      expect(text).to match(/aaaa\s+3000 bytes/)
      expect(text).to match(/bbbb\s+5000 bytes/)
      expect(text).to include("safe to drop")
    end

    it "counts a link to a directory outside the container as the link alone" do
      outside = Dir.mktmpdir("lain-doctor-outside")
      File.binwrite(File.join(outside, "big"), "x" * 100_000)
      FileUtils.mkdir_p(File.join(paths.state_home, "sandbox-cache", "cccc"))
      File.symlink(outside, File.join(paths.state_home, "sandbox-cache", "cccc", "away"))

      expect(report).to match(/cccc\s+\d{1,3} bytes/)
    ensure
      FileUtils.rm_rf(outside)
    end

    it "says there are none when nothing was seeded, and creates nothing" do
      expect(report).to include("no private caches")
      expect(File.exist?(File.join(paths.state_home, "sandbox-cache"))).to be(false)
    end
  end
end
