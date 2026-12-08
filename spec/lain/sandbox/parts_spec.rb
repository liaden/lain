# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Parts do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run"),
                           "XDG_STATE_HOME" => File.join(@home, "state") })
  end

  around do |example|
    socket_tmpdir("sandbox-parts") do |dir|
      @home = File.join(dir, "home")
      FileUtils.mkdir_p(checkout)
      with_env("HOME" => @home) do
        raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

        SeedRepo.git(checkout, "init", "-q", "-b", "main")
        example.run
      end
    end
  end

  def folded
    unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home)
    Lain::Sandbox::Parts.standard(unit:, root: checkout, home: @home, sensitivity:)
  end

  def index_of(fold, klass) = fold.to_a.index { _1.instance_of?(klass) }

  describe ".standard over a checkout with a git dir" do
    it "folds the run-later binds after the Home that binds the checkout writable and after Granted" do
      fold = folded

      expect(index_of(fold, Lain::Sandbox::RunLaterBinds)).to be > index_of(fold, Lain::Sandbox::Home)
      expect(index_of(fold, Lain::Sandbox::RunLaterBinds)).to be > index_of(fold, Lain::Sandbox::Granted)
    end

    it "folds the git dir after Granted" do
      fold = folded

      expect(index_of(fold, Lain::Sandbox::GitDir)).to be > index_of(fold, Lain::Sandbox::Granted)
    end

    it "is a Fold, and holds a null part for what it was given no way to reach" do
      fold = folded

      expect(fold).to be_a(Lain::Sandbox::Parts::Fold)
      expect(fold.gh).to be_a(Lain::Sandbox::GhShim::None)
      expect(fold.overlay).to be_a(Lain::Sandbox::Overlay::None)
    end
  end

  describe ".for_lease" do
    it "folds the overlay after the Home it is mounted over and before everything else" do
      lease = Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: checkout, env: {}),
                                         origin: Lain::Isolation::Lease::Origin.new(path: checkout))
      probe = instance_double(Lain::Confine::Probe, supports?: true)
      base = folded

      fold = described_class.for_lease(lease:, probe:, parts: base)

      expect(index_of(fold, Lain::Sandbox::Overlay)).to eq(index_of(fold, Lain::Sandbox::Home) + 1)
      expect(fold.reject { _1.equal?(fold.overlay) }).to eq(base.to_a)
      expect(fold.overlay).to be_a(Lain::Sandbox::Overlay)
    end
  end
end
