# frozen_string_literal: true

RSpec.describe Lain::Bench::HotPaths do
  let(:row_names) do
    %w[
      render_chat_10 render_cold_10 bash_true_none bash_true_traced bash_true_workspace
      bash_true_sandbox bash_true_sandbox_proxied bash_true_ro bash_true_rw bash_true_sandbox_masked
      mask_list_warm request_1000
      request_guarded_1000
      journal_small journal_1000 journal_chained_small journal_chained_1000 mask_first_output wire_ready
      secrets_for_warm history_scan_launch history_scan_relaunch journal_turn
      journal_records_typed
      mask_lockfile_100k
    ]
  end

  def row(name, median, skipped: nil, spread: 0.5)
    Lain::Bench::HotPaths::Row.new(name:, median_ms: skipped ? nil : median, spread_ms: skipped ? nil : spread, reps: 3,
                                   skipped:)
  end

  describe "#rows at a tiny size" do
    shared = nil
    let(:rows) do
      shared ||= NetworkAccess.permit { described_class.new(turns: 10, reps: 1, sizes: [1_000]).rows.freeze }
    end

    it "returns one row per measured path, in the table's order", :seam do
      expect(rows.map(&:name)).to eq(row_names)
    end

    it "gives every row a median and a spread, or a reason it was skipped", :seam do
      expect(rows).to all(satisfy { |r|
        r.skipped.nil? ? [r.median_ms, r.spread_ms].all?(Float) : r.skipped.is_a?(String)
      })
    end

    it "reports the repetitions it was asked for", :seam do
      expect(rows.reject(&:skipped).map(&:reps)).to all(eq(1))
    end
  end

  describe "the journal_turn row" do
    it "syncs once per turn it measures, as the session's journal does", :seam do
      synced = 0
      allow(Lain::Journal).to receive(:open).and_wrap_original do |open, *args, **options, &block|
        open.call(*args, **options) do |journal|
          allow(journal).to(receive(:sync).and_wrap_original { |sync| (synced += 1) && sync.call })
          block.call(journal)
        end
      end

      row = described_class.new(turns: 10, reps: 1, sizes: [1_000]).send(:journal_turn_row)

      expect(synced).to eq(row.reps)
    end
  end

  describe "the mask list row" do
    it "lists a real checkout's ignored secrets, while the bash rows keep their stub", :seam do
      Dir.mktmpdir("hot-path-mask-spec") do |dir|
        masks = described_class::Corpus.mask_list(File.realpath(dir))

        expect(masks.masks.map { File.basename(_1.path) }).to include(".env")
        expect(described_class.const_get(:Bash)::NoMasks.new.masks).to eq([])
      end
    end
  end

  describe "the mask_lockfile_100k row" do
    it "masks the planted secret and leaves its placeholder", :seam do
      masked = described_class::Corpus.masked_lockfile(100_000)

      expect(masked).not_to include(described_class::Corpus::LOCKFILE_SECRET)
      expect(masked).to include("<redacted:1>")
    end
  end

  describe "the history rows' fixtures" do
    it "hold sensitive values the scan finds, in a repository built under a fresh directory", :seam do
      Dir.mktmpdir("hot-path-history-spec") do |dir|
        root = FileUtils.mkdir_p(File.join(File.realpath(dir), "repo")).first
        described_class::Corpus.history_repo(root, paths: 30, sensitive: 3, refs: 4)
        paths = described_class::Corpus.state(File.join(dir, "state"))

        expect(described_class::Corpus.literals(root, paths:).split.known.size).to be >= 3
      end
    end

    it "time the secret source the board builds, which remembers its set", :seam do
      built = []
      allow(Lain::CLI::Wiring::BoardBuild).to receive(:secrets).and_wrap_original do |original, **options|
        original.call(**options).tap do |secrets|
          built << secrets
          allow(secrets).to receive(:for).and_call_original
        end
      end

      described_class.new(turns: 10, reps: 1, sizes: [1_000]).send(:history_rows)

      expect(built).to contain_exactly(an_instance_of(Lain::Sensitivity::Secrets::Remembered))
      expect(built.first).to have_received(:for).at_least(2).times
    end

    it "keep every pointer file under a state home of their own, never the user's", :seam do
      given = []
      allow(Lain::Sensitivity::HistoryLiterals).to receive(:new).and_wrap_original do |original, **options|
        given << options[:paths]
        original.call(**options)
      end

      described_class.new(turns: 10, reps: 1, sizes: [1_000]).send(:history_rows)

      expect(given).not_to be_empty
      user = Lain::Paths.new.state_home
      outside = satisfy { |home| home.is_a?(String) && !"#{home}/".start_with?("#{user}/") }
      expect(given.map { _1&.state_home }).to all(outside)
    end
  end

  describe "the guarded request row" do
    it "posts through an egress guard bound to this process's secrets source", :seam do
      built = []
      allow(Lain::Provider::HTTP::EgressGuard).to receive(:new).and_wrap_original do |original, app, options|
        original.call(app, options).tap { built << options.fetch(:literals) }
      end

      NetworkAccess.permit { described_class.new(turns: 10, reps: 1, sizes: [1_000]).send(:request_rows) }

      expect(built).not_to be_empty
      expect(built).to all(be_a(Lain::Sensitivity::Secrets::Source))
    end
  end

  describe "a box without bwrap" do
    let(:probe) do
      instance_double(Lain::Confine::Probe, fence_gap: nil, fence_unstartable?: false).tap do |probe|
        allow(probe).to receive(:supports?) { |layer| layer != :bwrap }
      end
    end

    it "skips the workspace and every sandbox row by name and measures none of their time", :seam do
      rows = NetworkAccess.permit { described_class.new(turns: 10, reps: 1, sizes: [1_000], probe:).send(:bash_rows) }
      names = %w[bash_true_workspace bash_true_sandbox bash_true_sandbox_proxied bash_true_ro bash_true_rw
                 bash_true_sandbox_masked]
      confined = rows.select { |row| names.include?(row.name) }

      expect(confined).to all(have_attributes(skipped: "no bwrap", median_ms: nil))
      expect(confined.size).to eq(6)
    end
  end

  describe "a box whose lain-fence cannot run the build's own code" do
    let(:probe) do
      instance_double(Lain::Confine::Probe, fence_gap: nil, fence_unstartable?: false, supports?: true)
    end

    around do |example|
      Dir.mktmpdir("hot-path-fence") do |dir|
        @target = dir
        saved = ENV.fetch("CARGO_TARGET_DIR", nil)
        ENV["CARGO_TARGET_DIR"] = dir
        example.run
      ensure
        ENV["CARGO_TARGET_DIR"] = saved
      end
    end

    def bash_rows
      NetworkAccess.permit { described_class.new(turns: 10, reps: 1, sizes: [1_000], probe:).send(:bash_rows) }
    end

    # Without the fence every bash row would time an exit of 127, which reads as fast.
    it "skips every bash row when the fence is missing", :seam do
      expect(bash_rows).to all(have_attributes(skipped: /no lain-fence/, median_ms: nil))
      expect(bash_rows.size).to eq(8)
    end

    # An older fence rejects a flag the launcher passes and exits 125, which reads as fast too.
    it "skips every bash row when the fence is older than its sources", :seam do
      fence = File.join(@target, "release", "lain-fence")
      FileUtils.mkdir_p(File.dirname(fence))
      File.write(fence, "#!/bin/sh\nexit 125\n")
      File.chmod(0o755, fence)
      File.utime(Time.at(0), Time.at(0), fence)

      expect(bash_rows).to all(have_attributes(skipped: /stale lain-fence/, median_ms: nil))
      expect(bash_rows.size).to eq(8)
    end
  end

  describe "the sandbox row's call", :seam do
    it "runs true through the sandbox exec, in the scratch repository" do
      Dir.mktmpdir("hot-path-sandbox") do |dir|
        scratch = File.realpath(dir)
        bash = described_class.const_get(:Bash).new(probe: described_class::Corpus.probe, scratch:)
        skip(bash.unavailable("sandbox")) if bash.unavailable("sandbox")
        argv = []
        allow(Lain::Sandbox::Argv).to receive(:for).and_wrap_original do |original, *args, **given|
          original.call(*args, **given).tap { argv << _1 }
        end

        capture = bash.caller_for("sandbox").call

        expect(capture.exit_status).to eq(0)
        expect(argv.sole).to include("/usr/bin/bwrap", scratch).and end_with("/bin/sh", "-c", "true")
      end
    end
  end

  describe "the sandbox row's checkout secrets", :seam do
    it "binds a decoy over a secret file in the scratch repository, as a chat's unit does" do
      Dir.mktmpdir("hot-path-secret") do |dir|
        scratch = File.realpath(dir)
        File.write(File.join(scratch, ".env"), "SECRET=1\n")
        bash = described_class.const_get(:Bash).new(probe: described_class::Corpus.probe, scratch:)
        skip(bash.unavailable("sandbox")) if bash.unavailable("sandbox")
        argv = []
        allow(Lain::Sandbox::Argv).to receive(:for).and_wrap_original do |original, *args, **given|
          original.call(*args, **given).tap { argv << _1 }
        end

        bash.caller_for("sandbox").call

        expect(argv.sole.each_cons(3).select { _1.first == "--ro-bind" }.map(&:last))
          .to include(File.join(scratch, ".env"))
      ensure
        bash&.close
      end
    end
  end

  describe "the masked sandbox row", :seam do
    it "runs in a call over a checkout of about 30 secret files 2 and 3 deep, each bound over with a decoy" do
      Dir.mktmpdir("hot-path-masked-row") do |dir|
        scratch = File.realpath(dir)
        secrets = described_class::Corpus.masked_checkout(scratch)
        bash = described_class.const_get(:Bash).new(probe: described_class::Corpus.probe, scratch:)
        skip(bash.unavailable("sandbox_masked")) if bash.unavailable("sandbox_masked")
        argv = []
        allow(Lain::Sandbox::Argv).to receive(:for).and_wrap_original do |original, *args, **given|
          original.call(*args, **given).tap { argv << _1 }
        end

        bash.caller_for("sandbox_masked").call

        expect(secrets.size).to be_between(28, 32)
        expect(secrets.map { _1.count("/") }.uniq.sort).to eq([2, 3])
        expect(argv.sole.each_cons(3).select { _1.first == "--ro-bind" }.map(&:last))
          .to include(*secrets.map { File.join(scratch, _1) })
      ensure
        bash&.close
      end
    end
  end

  describe "the proxied sandbox row", :seam do
    def bash_for(scratch) = described_class.const_get(:Bash).new(probe: described_class::Corpus.probe, scratch:)

    def argvs
      argv = []
      allow(Lain::Sandbox::Argv).to receive(:for).and_wrap_original do |original, *args, **given|
        original.call(*args, **given).tap { argv << _1 }
      end
      argv
    end

    def units_left = Dir.glob(File.join(@run, "lain", "sandbox", "*"))

    around do |example|
      socket_tmpdir("hot-path-proxied") do |dir|
        @scratch = File.realpath(File.join(dir, "checkout").tap { Dir.mkdir(_1) })
        @run = File.join(dir, "run").tap { Dir.mkdir(_1, 0o700) }
        with_env("XDG_RUNTIME_DIR" => @run) { example.run }
      end
    end

    it "is skipped by name while no proxy part is among the unit's parts" do
      home_only = ->(root:, **) { Lain::Sandbox::Parts::Fold.new([Lain::Sandbox::Home.new(root:)]) }
      allow(Lain::Sandbox::Unit).to(receive(:for_chat).and_wrap_original do |made, **kept|
        made.call(**kept, parts: home_only)
      end)
      bash = bash_for(@scratch)
      skip(bash.unavailable("sandbox")) if bash.unavailable("sandbox")

      expect(bash.unavailable("sandbox_proxied")).to include("no proxy part")
      expect(bash.unavailable("sandbox")).to be_nil
    end

    it "is skipped by name when the runtime dir is too long for a socket beneath it" do
      long = File.join(@run, "d" * 80).tap { FileUtils.mkdir_p(_1) }
      bash = bash_for(@scratch)
      skip(bash.unavailable("sandbox")) if bash.unavailable("sandbox")

      with_env("XDG_RUNTIME_DIR" => long) do
        expect(bash_for(@scratch).unavailable("sandbox_proxied")).to include("too long for a socket")
      end
    end

    it "runs true with the forwarder up, and leaves nothing of the unit once closed" do
      bash = bash_for(@scratch)
      skip(bash.unavailable("sandbox_proxied")) if bash.unavailable("sandbox_proxied")
      argv = argvs

      capture = bash.caller_for("sandbox_proxied").call
      running = units_left.size
      bash.close

      expect(capture.exit_status).to eq(0)
      expect(argv.sole).to include("--forward", "--no-unix-sockets")
      expect([running, units_left]).to eq([1, []])
    end

    it "runs the plain sandbox row in no call, with no forwarder and no unit started" do
      bash = bash_for(@scratch)
      skip(bash.unavailable("sandbox")) if bash.unavailable("sandbox")
      argv = argvs

      capture = bash.caller_for("sandbox").call

      expect(capture.exit_status).to eq(0)
      expect(argv.sole).not_to include("--forward")
      expect(units_left).to eq([])
    end
  end

  describe "the checkout rows' calls", :seam do
    around do |example|
      Dir.mktmpdir("hot-path-checkout") do |dir|
        @scratch = File.realpath(dir)
        example.run
      ensure
        @bash&.close
      end
    end

    def bash = @bash ||= described_class.const_get(:Bash).new(probe: described_class::Corpus.probe, scratch: @scratch)

    def argvs
      argv = []
      allow(Lain::Sandbox::Argv).to receive(:for).and_wrap_original do |original, *args, **given|
        original.call(*args, **given).tap { argv << _1 }
      end
      argv
    end

    def slots
      built = []
      allow(Lain::Agent::SnapshotSlot).to receive(:new).and_wrap_original do |original, *args, **given|
        original.call(*args, **given).tap do |slot|
          allow(slot).to receive(:prime).and_call_original
          built << slot
        end
      end
      built
    end

    it "runs the ro row with the checkout bound read-only and primes no snapshot" do
      skip(bash.unavailable("ro")) if bash.unavailable("ro")
      argv = argvs
      built = slots

      capture = bash.caller_for("ro").call

      expect(capture.exit_status).to eq(0)
      expect(argv.sole.each_cons(3).to_a).to include(["--ro-bind", @scratch, @scratch])
      expect(built).to be_empty
    end

    it "runs the rw row with the checkout writable and primes the round's snapshot once per call" do
      skip(bash.unavailable("rw")) if bash.unavailable("rw")
      argv = argvs
      built = slots
      staged = 0
      allow(Lain::Workspace::Snapshot).to receive(:new).and_wrap_original do |original, *args, **given|
        staged += 1
        original.call(*args, **given)
      end
      call = bash.caller_for("rw")

      captures = [call.call, call.call]

      expect(captures.map(&:exit_status)).to eq([0, 0])
      expect(argv.last.each_cons(3).to_a).to include(["--bind", @scratch, @scratch])
      expect(built.sole).to have_received(:prime).twice
      expect(staged).to eq(1)
    end
  end

  describe "the sandbox rows' state", :seam do
    around do |example|
      socket_tmpdir("hot-path-real-state") do |dir|
        @real = File.realpath(dir)
        @scratch = File.realpath(FileUtils.mkdir_p(File.join(@real, "checkout")).first)
        @real_state = FileUtils.mkdir_p(File.join(@real, "state")).first
        @run = File.join(@real, "run").tap { Dir.mkdir(_1, 0o700) }
        with_env("HOME" => @real, "XDG_STATE_HOME" => @real_state, "XDG_RUNTIME_DIR" => @run) { example.run }
      ensure
        @bash&.close
      end
    end

    it "writes nothing under the user's state directory from the plain and rw rows" do
      @bash = described_class.const_get(:Bash).new(probe: described_class::Corpus.probe, scratch: @scratch)
      skip(@bash.unavailable("rw")) if @bash.unavailable("rw")
      expect(Dir.home).to eq(@real)

      %w[sandbox rw].each { @bash.caller_for(_1).call }
      state_home = @bash.send(:unit).paths.state_home

      left = Dir.glob(File.join(@real_state, "**", "*"), File::FNM_DOTMATCH) - [File.join(@real_state, ".")]
      expect(left).to eq([])
      expect(state_home).not_to start_with(@real_state)
    end
  end

  describe "the workspace row's call", :seam do
    around do |example|
      Dir.mktmpdir("hot-path-scratch") do |dir|
        @scratch = File.realpath(dir)
        system(SeedRepo::SCRUB, "git", "init", "-q", @scratch, exception: true)
        example.run
      end
    end

    let(:journal) { RecordingChannel.new }
    let(:bash) do
      described_class.const_get(:Bash).new(probe: described_class::Corpus.probe, scratch: @scratch, journal:)
    end

    it "runs under the workspace profile, as its sandbox record says" do
      bash.caller_for("workspace").call

      expect(journal.events.grep(Lain::Telemetry::Exec).map { _1.plan["profile"].to_sym }).to eq([:workspace])
    end

    it "primes the snapshot slot it is handed when its profile writes the root" do
      slot = Lain::Agent::SnapshotSlot.new(root: @scratch)
      allow(slot).to receive(:prime)

      bash.caller_for("workspace", snapshots: -> { slot }).call

      expect(slot).to have_received(:prime)
    end

    it "gives each row bash_rows builds a git repository to run in" do
      roots = []
      real = described_class.const_get(:Bash)
      spy = lambda { |**options|
        roots << File.directory?(File.join(options.fetch(:scratch), ".git"))
        real.new(**options)
      }
      NetworkAccess.permit { described_class.new(turns: 10, reps: 1, sizes: [1_000], bash: spy).send(:bash_rows) }

      expect(roots).to eq([true, true])
    end

    # What the profile grants is not visible from a run that writes nothing, so it is read off the profile.
    it "writes the scratch repository, never the checkout it ran from, and pays its git seals" do
      profile = bash.send(:profiles, "workspace").for(bash.send(:request_for, "workspace"))

      expect(profile.write_dirs).to include(@scratch)
      expect(profile.write_dirs.none? { Lain::Landing.under?(Dir.pwd, _1) }).to be(true)
      expect(profile.sealed.map(&:path)).to include(File.join(@scratch, ".git", "config"))
    end
  end

  describe "bin/hot-path-bench" do
    bench = File.expand_path("../../../bin/hot-path-bench", __dir__)
    before { load bench unless defined?(HotPathBench) }

    it "budgets every checkout row" do
      expect(HotPathBench::CEILINGS.values_at("bash_true_ro", "bash_true_rw")).to all(be_a(Numeric).and(be_positive))
    end

    it "names no row after the removed reader profile" do
      table = File.expand_path("../../../lib/lain/bench/hot_paths.rb", __dir__)

      expect([bench, table].map { File.read(_1).lines.grep(/reader/) }).to eq([[], []])
    end

    it "measures every shell-read row without raising", :seam do
      measured = HotPathBench.shell_read_rows(described_class.new(turns: 10, reps: 1, sizes: [1_000]))

      expect(measured.map(&:name)).to eq(HotPathBench::SHELL_SHAPES.keys)
      expect(measured).to all(have_attributes(skipped: nil, reps: HotPathBench::SHELL_REPS))
    end
  end

  describe "the measured fixture" do
    it "pins what a render is measured over, so a card cannot change it unseen" do
      expect(described_class::Corpus.cold_request(turns: 10).digest)
        .to eq("blake3:a066b3e75500cc44fb5f32e34f651e20af2179e7e18e8d98974fc84329d659de")
    end
  end

  describe "the clock" do
    it "times each repetition with the injected clock" do
      ticks = [0.0, 0.001, 0.0, 0.003, 0.0, 0.002].each
      timed = described_class.new(turns: 10, reps: 3, sizes: [1_000], clock: -> { ticks.next })

      expect(timed.measure(3) { nil }).to have_attributes(median_ms: 2.0, spread_ms: 1.0, reps: 3)
    end
  end

  describe described_class::Sweep do
    it "takes each row's median across the runs and their spread as the layout noise" do
      merged = described_class.merge([[row("a", 10.0)], [row("a", 12.0)], [row("a", 11.0)]])

      expect(merged).to contain_exactly(have_attributes(name: "a", median_ms: 11.0, spread_ms: 2.0))
    end

    it "keeps a row skipped when any run skipped it" do
      merged = described_class.merge([[row("a", 10.0)], [row("a", 0, skipped: "no bwrap")]])

      expect(merged.first).to have_attributes(skipped: "no bwrap", median_ms: nil)
    end
  end

  describe described_class::Log do
    let(:log) do
      described_class.new(rows: [row("a", 1.5), row("b", 0, skipped: "no bwrap")], sha: "abc123",
                          loadavg: "0.10 0.20 0.30", workers: "12")
    end

    it "reads back what it wrote" do
      expect(described_class.parse(log.dump)).to eq(log)
    end

    it "names the sha, the loadavg and the worker count" do
      expect(log.dump).to include("abc123", "0.10 0.20 0.30", "12")
    end
  end

  describe described_class::Records do
    let(:dir) { Dir.mktmpdir("hot-path-records") }

    after { FileUtils.rm_rf(dir) }

    it "keeps the last 3 logs" do
      records = described_class.new(dir:)
      5.times { |i| records.write("log #{i}") }

      expect(records.texts).to eq(["log 2", "log 3", "log 4"])
    end

    it "creates its directory" do
      nested = File.join(dir, "deeper", "logs")
      described_class.new(dir: nested).write("one")

      expect(Dir.children(nested).size).to eq(1)
    end
  end

  describe described_class::Check do
    let(:ceilings) { { "render_chat_10k" => 40.0, "bash_true_workspace" => 10.0 } }

    def logs(chat, workspace = [5.0, 5.0, 5.0])
      chat.zip(workspace).map do |c, r|
        [row("render_chat_10k", c),
         r.is_a?(String) ? row("bash_true_workspace", 0, skipped: r) : row("bash_true_workspace", r)]
      end
    end

    it "passes when each row is at or under its ceiling in at least 2 of 3 logs" do
      expect(described_class.new(ceilings).failures(logs([39.0, 45.0, 40.0]))).to be_empty
    end

    it "names the row, its ceiling and the 3 medians when it is over in 2 of 3" do
      expect(described_class.new(ceilings).failures(logs([41.0, 42.0, 30.0])))
        .to eq(["render_chat_10k is over its 40.0 ms ceiling in 2 of 3 logs (medians 41.0, 42.0, 30.0 ms)"])
    end

    it "does not count a skipped row as a pass" do
      expect(described_class.new(ceilings).failures(logs([1.0, 1.0, 1.0], ["no bwrap", "no bwrap", 5.0])))
        .to eq(["bash_true_workspace is under its 10.0 ms ceiling in only 1 of 3 logs " \
                "(medians skipped: no bwrap, skipped: no bwrap, 5.0 ms)"])
    end

    it "fails on fewer than 3 logs" do
      expect(described_class.new(ceilings).failures(logs([1.0, 1.0, 1.0]).first(2)))
        .to include("need 3 recorded logs, found 2")
    end

    it "fails on a row whose ceiling is not seeded yet" do
      expect(described_class.new({ "render_chat_10k" => nil }).failures(logs([1.0, 1.0, 1.0])))
        .to eq(["render_chat_10k has no ceiling; seed it from 3 quiet-box logs"])
    end
  end
end
