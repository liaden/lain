# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Parts do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @home, cwd: @home)) } }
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

  def folded(**rest)
    unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home)
    Lain::Sandbox::Parts.standard(unit:, root: checkout, home: @home, sensitivity:, **rest)
  end

  def index_of(fold, klass) = fold.to_a.index { _1.instance_of?(klass) }

  describe ".standard over a checkout with a git dir" do
    it "folds the run-later binds after the Home that binds the checkout writable and after Granted" do
      fold = folded

      expect(index_of(fold, Lain::Sandbox::RunLaterBinds)).to be > index_of(fold, Lain::Sandbox::Home)
      expect(index_of(fold, Lain::Sandbox::RunLaterBinds)).to be > index_of(fold, Lain::Sandbox::Granted)
    end

    it "folds the checkout's decoys last, after the run-later binds" do
      fold = folded

      expect(fold.to_a.last).to be_a(Lain::Sandbox::CheckoutSecrets)
      expect(index_of(fold, Lain::Sandbox::CheckoutSecrets)).to be > index_of(fold, Lain::Sandbox::RunLaterBinds)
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

  describe ".standard probing the host for limits" do
    it "asks the host through the process's child env when it is given no limits" do
      allow(Lain::Limits).to receive(:detect).and_return(Lain::Limits::None)

      folded

      expect(Lain::Limits).to have_received(:detect)
        .with(env: Lain::Exec.child_env(ENV.to_h).compact)
    end

    it "reads the checkout's git layout as the process sees it when it is given no layout" do
      allow(Lain::Sandbox::GitLayout::Reader).to receive(:new).and_call_original

      folded

      expect(Lain::Sandbox::GitLayout::Reader).to have_received(:new).with(root: checkout).at_least(:once)
    end

    it "never asks the host when it is given the limits" do
      allow(Lain::Limits).to receive(:detect).and_raise("the host was probed")

      expect { folded(limits: Lain::Limits::None) }.not_to raise_error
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
