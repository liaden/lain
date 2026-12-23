# frozen_string_literal: true

require "open3"

RSpec.describe Lain::Sandbox::Environment do
  let(:call) { Data.define(:checkout, :none?).new(checkout: :rw, none?: true) }
  let(:host) { { "SKIP" => "ruby-checks", "ANTHROPIC_API_KEY" => "sk-live", "PATH" => "/host/bin", "OTHER" => "x" } }

  let(:state) { Dir.mktmpdir("environment-state") }
  let(:paths) { Lain::Paths.new(env: { "HOME" => state, "XDG_STATE_HOME" => File.join(state, "state") }) }

  after { FileUtils.rm_rf(state) }

  describe ".from" do
    it "refuses a secret-shaped name in the project's pass list with the shared sentence" do
      expect { described_class.from(host, pass: %w[GH_TOKEN], paths:) }
        .to raise_error(Lain::Exec::ChildEnv::Refused, format(Lain::Exec::ChildEnv::REFUSAL, names: "GH_TOKEN"))
    end

    it "refuses a secret-shaped name in LAIN_ENV_PASS" do
      expect { described_class.from(host.merge("LAIN_ENV_PASS" => "SKIP,GH_TOKEN"), pass: [], paths:) }
        .to raise_error(Lain::Exec::ChildEnv::Refused, /GH_TOKEN/)
    end
  end

  describe "#env" do
    it "sets a project-passed name to the host's value" do
      expect(described_class.from(host, pass: %w[SKIP], paths:).env(call)).to include("SKIP" => "ruby-checks")
    end

    it "names lain's pycache prefix, so python loads no bytecode from the checkout" do
      expect(described_class.from(host, pass: [], paths:).env(call))
        .to eq(Lain::Exec::Pycache.env(paths))
    end

    it "keeps lain's pycache prefix over one the human passes" do
      env = host.merge("PYTHONPYCACHEPREFIX" => "/home/h/own")

      expect(described_class.from(env, pass: %w[PYTHONPYCACHEPREFIX], paths:).env(call))
        .to eq(Lain::Exec::Pycache.env(paths))
    end

    it "sets a name LAIN_ENV_PASS lists" do
      env = host.merge("LAIN_ENV_PASS" => "SKIP")

      expect(described_class.from(env, pass: [], paths:).env(call)).to include("SKIP" => "ruby-checks")
    end

    it "sets nothing but the pycache prefix when nothing is passed, so the provider key stays out" do
      expect(described_class.from(host, pass: [], paths:).env(call).keys).to eq(%w[PYTHONPYCACHEPREFIX])
    end

    it "omits a passed name the host does not export" do
      expect(described_class.from(host, pass: %w[ABSENT], paths:).env(call).keys).to eq(%w[PYTHONPYCACHEPREFIX])
    end

    it "leaves a name a part sets to that part, however it is passed" do
      expect(described_class.from(host, pass: %w[PATH SKIP], paths:).env(call).keys).to eq(%w[SKIP PYTHONPYCACHEPREFIX])
    end

    it "refuses a loader variable that is passed, so it never reaches a command" do
      env = host.merge("LD_PRELOAD" => "/evil.so")

      expect { described_class.from(env, pass: %w[LD_PRELOAD SKIP], paths:) }.to raise_error(Lain::Exec::ChildEnv::Refused)
    end
  end

  describe "the names it withholds" do
    let(:parts_names) do
      [*Lain::Sandbox::Toolchains::ENV_NAMES, *Lain::Sandbox::Caches::ENV_NAMES, *Lain::Sandbox::ProxyPart::ENV_NAMES]
    end

    def extra_parts = []

    def env_of(parts, call) = parts.flat_map { _1.env(call).keys }.uniq

    it "is the names real parts set and nothing beyond them and the scrub list" do
      Dir.mktmpdir("owned", "/tmp") do |dir|
        base = File.realpath(dir)
        home = File.join(base, "home")
        host = { "HOME" => home, "PATH" => "/usr/bin", "CARGO_HOME" => File.join(base, "cargo"),
                 "RUSTUP_HOME" => File.join(base, "rustup"), "PRE_COMMIT_HOME" => File.join(base, "pc"),
                 "MISE_CACHE_DIR" => File.join(base, "mise"), "TMPDIR" => File.join(base, "tmp"),
                 "XDG_STATE_HOME" => File.join(base, "state"), "RUSTUP_TOOLCHAIN" => "stable" }
        FileUtils.mkdir_p([home, host["CARGO_HOME"], host["RUSTUP_HOME"], host["TMPDIR"], File.join(home, "app"),
                           File.join(host["RUSTUP_HOME"], "toolchains", "stable")])
        paths = Lain::Paths.new(env: host)
        parts = extra_parts + [Lain::Sandbox::Toolchains.discover(env: host, root: File.join(home, "app"), home:),
                               Lain::Sandbox::Caches.for(root: File.join(home, "app"), paths:, env: host).tap(&:start),
                               Lain::Sandbox::ProxyPart.new(server: Object.new)]
        set = env_of(parts + [described_class.from(host, pass: [], paths:)], call.with(none?: false))

        expect(set).to include("CARGO_HOME", "PATH", "TMPDIR", "HTTPS_PROXY")
        expect(set - described_class::OWNED).to be_empty
        expect(described_class::OWNED - set).to be_empty
        parts.grep(Lain::Sandbox::Caches).each(&:stop)
      end
    end

    it "reaches argv only as lain's pycache prefix when passed, the cache homes and proxy names among them" do
      env = parts_names.to_h { [_1, "/host/#{_1}"] }
      argv = Lain::Sandbox::Argv.for([described_class.from(env, pass: parts_names, paths:)], call.with(none?: true),
                                     term: ["true"], home: "/home/tester")

      expect(argv.each_cons(2).select { _1.first == "--setenv" }.map(&:last)).to eq(%w[PYTHONPYCACHEPREFIX])
      expect(parts_names).to include("CARGO_HOME", "RUSTUP_HOME", "PRE_COMMIT_HOME", "MISE_CACHE_DIR", "HTTPS_PROXY",
                                     "https_proxy")
    end

    it "lets a toolchain location no part sets reach argv" do
      env = { "MISE_DATA_DIR" => "/host/mise", "XDG_DATA_HOME" => "/host/data", "UV_TOOL_DIR" => "/host/uv" }

      expect(described_class.from(env, pass: env.keys, paths:).env(call)).to include(env)
    end

    it "lets a name no part sets through when the project passes it" do
      env = { "LANG" => "C.UTF-8", "TERM" => "xterm", "GIT_CONFIG_GLOBAL" => "/x" }

      expect(described_class.from(env, pass: env.keys, paths:).env(call)).to include(env)
    end
  end

  describe "inside bwrap", :seam do
    before do
      SandboxGate.require!(:userns)
    end

    def run(script, env)
      Dir.mktmpdir do |dir|
        home = File.join(File.realpath(dir), "home")
        FileUtils.mkdir_p(File.join(home, "app"))
        part = described_class.from(env, pass: %w[SKIP], paths:)
        argv = Lain::Sandbox::Argv.for([Lain::Sandbox::Home.new(root: File.join(home, "app")), part], call,
                                       term: ["/bin/sh", "-c", script], home:)
        Open3.capture3(*argv).first
      end
    end

    it "prints a passed name and keeps the provider key out of the environment" do
      out = run('echo "$SKIP"; tr "\0" "\n" </proc/self/environ | grep -c ANTHROPIC || true', host)

      expect(out).to eq("ruby-checks\n0\n")
    end
  end
end
