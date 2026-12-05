# frozen_string_literal: true

require "open3"

RSpec.describe Lain::Sandbox::Caches do
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:env) { { "HOME" => @home, "TMPDIR" => File.join(@home, "tmp"), "XDG_STATE_HOME" => @state } }
  let(:paths) { Lain::Paths.new(env:) }
  let(:private_dir) { paths.container("sandbox-cache", key: paths.project_hash(checkout)) }
  let(:call) { Lain::CallContext.mint(turn: "d1", index: 0, tool_use_id: "tu_1").with(checkout: :rw) }
  let(:registry) { "index.crates.io-1949cf8c6b5b557f" }
  let(:made) { [] }
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:caches) { build }
  let(:cargo_home) { File.join(@home, ".cargo") }
  let(:leaves) { %w[registry git .package-cache .package-cache-mutate] }

  around do |example|
    Dir.mktmpdir("caches", "/tmp") do |dir|
      base = File.realpath(dir)
      @home = File.join(base, "home")
      @state = File.join(base, "state")
      FileUtils.mkdir_p([checkout, File.join(@home, "tmp")])
      %w[serde unlocked].each { crate(_1) }
      lock("serde")
      example.run
    ensure
      made.each(&:stop)
      system("chmod", "-R", "u+rwX", base) && system("rm", "-rf", base)
      Dir.mkdir(base)
    end
  end

  def build(budget: described_class::BUDGET, env: self.env, root: checkout, shown: [])
    described_class.for(root:, paths: Lain::Paths.new(env:), budget:, env:, journal:, shown:).tap { made << _1 }
  end

  def put(path, text) = File.join(@home, path).tap { FileUtils.mkdir_p(File.dirname(_1)) && File.write(_1, text) }

  def crate(name) = put(".cargo/registry/cache/#{registry}/#{name}-1.0.0.crate", "packed")

  def lock(*names)
    rows = names.map do |name|
      "[[package]]\nname = \"#{name}\"\nversion = \"1.0.0\"\n" \
        "source = \"registry+https://github.com/rust-lang/crates.io-index\"\n" \
        "checksum = \"#{Digest::SHA256.hexdigest("packed")}\"\n"
    end
    File.write(File.join(checkout, "Cargo.lock"), rows.join)
  end

  def words(caches = self.caches) = caches.binds(call)

  def targets(words, *flags)
    words.each_with_index.filter_map { |word, i| words[i + (word == "--tmpfs" ? 1 : 2)] if flags.include?(word) }
  end

  def binds(caches = self.caches)
    words(caches).each_with_index.filter_map do |word, i|
      [words(caches)[i + 2], words(caches)[i + 1]] if word == "--bind"
    end.to_h
  end

  def crates = Dir.children(File.join(private_dir, "registry", "cache", registry)).sort

  def budget(most: 1 << 40, free: 0) = described_class::Budget.new(most:, free:)

  def started(caches = self.caches) = caches.tap(&:start)

  def within(*) = File.join(private_dir, *)

  def degraded = journal.events.grep(Lain::Telemetry::CapabilityDegraded).map(&:capability)

  def restarted(**) = made.each(&:stop) && started(build(**))

  describe "what it binds" do
    it "binds cargo's leaves in an emptied home, and pre-commit's, mise's and the TMPDIR whole" do
      started

      expect(binds).to eq(
        leaves.to_h { [File.join(cargo_home, _1), within(_1.delete_prefix("."))] }.merge(
          File.join(@home, ".cache/pre-commit") => within("pre-commit"),
          File.join(@home, ".cache/mise") => within("mise"), File.join(@home, "tmp") => within("tmp")
        )
      )
      expect(words.take(2)).to eq(["--tmpfs", cargo_home])
      expect(words.grep(/-try\z/)).to eq([])
      expect(degraded).to eq([])
    end

    it "binds nothing before its start, when the directories may not be there" do
      expect([words, caches.env(call), File.exist?(private_dir)]).to eq([[], {}, false])
    end

    it "makes each for its user alone, and answers the directories to a reader of their sizes" do
      old = File.umask(0)
      FileUtils.mkdir_p(private_dir)
      started

      expect(caches.dirs).to match_array(%w[registry git pre-commit mise tmp].map { within(_1) })
      expect([private_dir, *caches.dirs].map { File.stat(_1).mode & 0o777 }).to all(eq(0o700))
      expect(%w[package-cache package-cache-mutate].map { File.stat(within(_1)).mode & 0o777 }).to all(eq(0o600))
    ensure
      File.umask(old)
    end

    it "names the private TMPDIR, on the checkout's filesystem" do
      started

      expect(caches.env(call)).to eq("TMPDIR" => File.join(@home, "tmp"))
      expect(File.stat(within("tmp")).dev).to eq(File.stat(checkout).dev)
    end

    it "binds where the host env moved a cache, and names the move inside" do
      moved = { **env, "CARGO_HOME" => "#{@home}/c", "PRE_COMMIT_HOME" => "#{@home}/p",
                       "MISE_CACHE_DIR" => "#{@home}/m" }
      made = started(build(env: moved))

      expect(binds(made).keys).to include("#{@home}/c/registry", "#{@home}/p", "#{@home}/m", "#{@home}/tmp")
      expect(made.env(call)).to include(moved.slice("CARGO_HOME", "PRE_COMMIT_HOME", "MISE_CACHE_DIR"))
    end

    it "binds where a cache lands and at the link to it, which is gone inside" do
      FileUtils.mv(cargo_home, File.join(@home, "disk"))
      File.symlink(File.join(@home, "disk"), cargo_home)
      started

      expect(binds).to include(File.join(@home, "disk", "registry") => within("registry"),
                               File.join(cargo_home, "registry") => within("registry"))
      expect(targets(words, "--tmpfs")).to contain_exactly(File.join(@home, "disk"), cargo_home)
    end

    it "empties a home outside the emptied roots before it binds there, and leaves out one that is not there" do
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [])
      outside = File.join(File.dirname(@home), "outside")
      env = self.env.merge("PRE_COMMIT_HOME" => outside, "MISE_CACHE_DIR" => "#{outside}-absent")
      FileUtils.mkdir_p(outside)
      made = started(build(env:))

      at = words(made).index(outside)
      expect(words(made)[at - 1, 5]).to eq(["--tmpfs", outside, "--bind", within("pre-commit"), outside])
      expect([binds(made).key?("#{outside}-absent"), degraded]).to eq([false, [:sandbox_cache_mise]])
    end

    it "refuses a state home a sandboxed command can write, and makes nothing there" do
      outside = File.join(@home, "outside").tap { FileUtils.mkdir_p(_1) }
      File.symlink(outside, File.join(checkout, "state"))
      made = build(env: env.merge("XDG_STATE_HOME" => File.join(checkout, "state")))

      expect { made.start }.to raise_error(Lain::Sandbox::Toolchains::Refused, /can write/)
      expect([Dir.children(outside), words(made)]).to eq([[], []])
    end

    it "refuses a state home whose directories hold private files" do
      made = build(env: env.merge("XDG_STATE_HOME" => File.join(@home, ".ssh")))

      expect { made.start }.to raise_error(Lain::Sandbox::Toolchains::Refused)
    end

    it "refuses a private path that holds another tool's home" do
      made = build(env: env.merge("RUSTUP_HOME" => within("registry", "rustup")))

      expect { made.start }.to raise_error(Lain::Sandbox::Toolchains::Refused)
    end

    it "asks the guard of every path it binds, and binds its answer" do
      asked = []
      allow_any_instance_of(Lain::Sandbox::Toolchains::Guard).to receive(:admit).and_wrap_original do |admit, path| # rubocop:disable RSpec/AnyInstance
        asked << path
        admit.call(path)
      end
      link = File.join(@home, "linked-state")
      FileUtils.mkdir_p(@state)
      File.symlink(@state, link)
      made = started(build(env: env.merge("XDG_STATE_HOME" => link)))

      expect(asked.map { File.basename(_1) })
        .to contain_exactly("registry", "git", "package-cache", "package-cache-mutate", "pre-commit", "mise", "tmp")
      expect(asked).to all(start_with(link))
      expect(binds(made).values).to all(start_with(@state))
    end

    it "leaves the human's caches hidden to the unit, though it mounts over their paths" do
      hidden = Lain::Sandbox::Hidden.new(parts: [Lain::Sandbox::Home.new(root: checkout), started],
                                         roots: Lain::Sandbox::Argv.roots(@home))

      expect([".cargo", ".cargo/registry", ".cargo/credentials.toml", ".cache/pre-commit", "tmp"].map do |name|
        hidden.hides?(File.join(@home, name))
      end).to all(be(true))
      expect(hidden.hides?(checkout)).to be(false)
    end
  end

  describe "a place it leaves out" do
    def left(name, variable, value, **)
      started(build(env: env.merge(variable => value), **)) && degraded == [:"sandbox_cache_#{name}"]
    end

    {
      "the checkout" => -> { checkout }, "what holds the checkout" => -> { File.dirname(checkout) },
      "a directory of the checkout" => -> { File.join(checkout, "tmp") }, "the home" => -> { @home },
      "what holds the home" => -> { File.dirname(@home) }, "the state home" => -> { @state },
      "a directory of the state home" => -> { File.join(@state, "lain", "x") }, "the root" => -> { "/" },
      "the rustup home" => -> { File.join(@home, ".rustup") },
      "a directory of the rustup home" => -> { File.join(@home, ".rustup", "tmp") },
      "the mise installs" => -> { File.join(@home, ".local/share/mise/installs/x") },
      "what holds the mise installs" => -> { File.join(@home, ".local/share") },
      "a uv tool" => -> { File.join(@home, ".local/share/uv/tools/pre-commit") },
      "linuxbrew" => -> { "/home/linuxbrew/.linuxbrew/tmp" },
      "/usr" => -> { "/usr" }, "/usr/lib" => -> { "/usr/lib" }, "/etc" => -> { "/etc" }, "/proc" => -> { "/proc/1" },
      "/dev" => -> { "/dev/shm" }, "/boot" => -> { "/boot" }, "/sys" => -> { "/sys/fs" },
      "/lib, which lands in /usr" => -> { "/lib" }
    }.each do |label, place|
      it "is the TMPDIR that is #{label}, by name" do
        expect(left("tmp", "TMPDIR", instance_exec(&place))).to be(true)
        expect(binds(made.last).keys).not_to include(instance_exec(&place))
        expect(made.last.env(call)).to eq({})
      end
    end

    it "is the TMPDIR that is the home, with nothing else in it to find" do
      elsewhere = File.join(File.dirname(@home), "elsewhere")
      moved = %w[CARGO_HOME RUSTUP_HOME MISE_DATA_DIR UV_TOOL_DIR PRE_COMMIT_HOME MISE_CACHE_DIR]
      env = { **self.env, **moved.to_h { [_1, File.join(elsewhere, _1)] }, "TMPDIR" => @home }
      root = File.join(File.dirname(@home), "root").tap { FileUtils.mkdir_p(_1) }
      started(build(env:, root:))

      expect(degraded).to eq([:sandbox_cache_tmp])
    end

    it "is the /tmp default, when the home is in it" do
      started(build(env: env.except("TMPDIR")))

      expect(degraded).to eq([:sandbox_cache_tmp])
    end

    it "is a place that holds what another part shows" do
      shown = [File.join(@home, "tmp", "tool")]

      expect(left("tmp", "TMPDIR", File.join(@home, "tmp"), shown:)).to be(true)
    end

    it "is each of 2 places where 1 holds the other, however they are spelled" do
      File.symlink(cargo_home, File.join(@home, "link"))
      started(build(env: env.merge("PRE_COMMIT_HOME" => File.join(@home, "link", "a", "b"))))

      expect(degraded).to contain_exactly(:sandbox_cache_cargo, :"sandbox_cache_pre-commit")
      expect(binds(made.last).keys).to contain_exactly(File.join(@home, ".cache/mise"), File.join(@home, "tmp"))
    end

    it "is the CARGO_HOME in the TMPDIR, which would have covered it" do
      started(build(env: env.merge("CARGO_HOME" => File.join(@home, "tmp", "c"))))

      expect(degraded).to contain_exactly(:sandbox_cache_cargo, :sandbox_cache_tmp)
    end

    it "is not cargo's for the bin the toolchains show in it" do
      started(build(shown: [File.join(cargo_home, "bin")]))

      expect(degraded).to eq([])
    end
  end

  describe "seeding" do
    it "reseeds when the lock changes, and only then" do
      started
      expect(crates).to eq(["serde-1.0.0.crate"])
      File.write(within("registry", "fetched"), "kept")
      restarted
      expect(File.exist?(within("registry", "fetched"))).to be(true)

      lock("unlocked")
      restarted
      expect(crates).to eq(["unlocked-1.0.0.crate"])
    end

    it "is done again after a start that died between the old cache and the new" do
      started.stop
      stamp = File.read(within("registry.stamp"))
      lock("unlocked")
      allow(File).to receive(:rename).and_wrap_original do |rename, from, to|
        from.include?("seeding-") ? raise(Errno::EIO) : rename.call(from, to)
      end
      expect { build.start }.to raise_error(Lain::Error)
      RSpec::Mocks.space.proxy_for(File).reset

      lock("serde")
      expect(File.exist?(within("registry.stamp")) && File.read(within("registry.stamp"))).not_to eq(stamp)
      started(build)
      expect(crates).to eq(["serde-1.0.0.crate"])
    end

    it "copies nothing when the lock is as it was" do
      started.stop
      allow_any_instance_of(described_class::CargoSeed).to receive(:fill).and_call_original # rubocop:disable RSpec/AnyInstance
      restarted

      expect_any_instance_of(described_class::CargoSeed).not_to receive(:fill) # rubocop:disable RSpec/AnyInstance
      restarted
    end

    it "leaves the cache when the lock goes" do
      started
      File.delete(File.join(checkout, "Cargo.lock"))
      restarted

      expect(crates).to eq(["serde-1.0.0.crate"])
    end

    it "starts with no host cache at all" do
      FileUtils.rm_rf(cargo_home)

      expect(binds(started).size).to eq(7)
    end

    it "copies no credentials, config or source, and never writes the human's cache" do
      %w[credentials credentials.toml config.toml].each { put(".cargo/#{_1}", "token") }
      put(".cargo/registry/src/#{registry}/serde-1.0.0/.netrc", "token")
      entries = -> { Dir.glob("#{@home}/.c*/**/*").map { [_1, File.lstat(_1).mtime] } }

      expect { started }.not_to(change(&entries))
      expect(Dir.children(within("registry"))).to eq(["cache"])
    end

    it "does not write or delete through a link a command left in the private cache" do
      outside = put("outside/kept", "kept")
      started
      FileUtils.rm_rf(within("registry", "cache"))
      File.symlink(File.dirname(outside), within("registry", "cache"))
      File.symlink(File.dirname(outside), within("tmp", "out"))
      lock("unlocked")
      2.times { restarted }

      expect(crates).to eq(["unlocked-1.0.0.crate"])
      expect([Dir.children(File.dirname(outside)), File.read(outside)]).to eq([["kept"], "kept"])
    end

    it "leaves the old cache, and nothing half made, when a seed fails" do
      started.stop
      lock("unlocked")
      allow(IO).to receive(:copy_stream).and_raise(Errno::ENOSPC)

      expect { build.start }.to raise_error(Lain::Error, /#{Regexp.escape(private_dir)}.*No space left/)
      expect([crates, Dir.glob(within("seeding-*"))]).to eq([["serde-1.0.0.crate"], []])
    end

    it "starts pre-commit empty and journals it when its db cannot be read" do
      File.write(File.join(checkout, ".pre-commit-config.yaml"),
                 "repos: [{repo: 'https://h/x', rev: v1, hooks: [{id: x}]}]\n")
      put(".cache/pre-commit/db.db", "junk" * 500)
      started

      expect([Dir.children(within("pre-commit")), degraded]).to eq([[], [:"sandbox_cache_seed_pre-commit"]])
      expect(binds.keys).to include(File.join(@home, ".cache/pre-commit"))
    end

    it "binds the same directories for 2 chats of 1 project" do
      expect(binds(started)).to eq(binds(started(build)))
    end
  end

  describe "what is left of an earlier chat" do
    def hostile(*dir)
      FileUtils.mkdir_p(within(*dir, "shut", "in"))
      File.write(within(*dir, "shut", "in", "f"), "x")
      File.symlink(@home, within(*dir, "out"))
      File.mkfifo(within(*dir, "pipe"))
      File.chmod(0, within(*dir, "shut", "in"))
      File.chmod(0, within(*dir, "shut"))
    end

    it "is emptied out of the TMPDIR and dropped with the cache it replaced, whatever its modes" do
      started
      %w[tmp stale-1 seeding-1 deleting-1].each { hostile(_1) }
      File.chmod(0, within("stale-1"))
      restarted

      expect(Dir.children(within("tmp"))).to eq([])
      expect(Dir.children(private_dir).grep(/-1\z/)).to eq([])
      expect(File.directory?(checkout)).to be(true)
    end

    it "is deeper than a path can name" do
      started
      name = "d" * 255 # 20 levels of the longest name pass PATH_MAX; 1500 short ones made the shell setup quadratic
      command = "i=0; while [ $i -lt 20 ]; do mkdir #{name}; cd -P #{name}; i=$((i+1)); done; echo x > f"
      system("/bin/sh", "-c", command, chdir: within("tmp"), exception: true)
      restarted

      expect(Dir.children(within("tmp"))).to eq([])
    end

    it "stays while another chat holds the cache" do
      first = started
      File.write(within("tmp", "theirs"), "x")
      lock("unlocked")
      2.times { started(build).stop }
      expect(Dir.glob(within("stale-*")).size).to eq(1)
      expect(File.exist?(within("tmp", "theirs"))).to be(true)

      first.stop
      started(build)
      expect([Dir.glob(within("stale-*")), Dir.children(within("tmp"))]).to eq([[], []])
    end

    it "stays while the 1 chat that started alone, and so held it whole, still runs" do
      started
      second = build.tap(&:start)
      caches.stop
      File.write(within("tmp", "theirs"), "x")
      started(build)

      expect([second.dirs.size, File.exist?(within("tmp", "theirs"))]).to eq([5, true])
    end

    it "goes at the start after one that failed, which holds nothing" do
      expect { build(budget: budget(most: 1)).start }.to raise_error(described_class::Full)
      stale = within("stale-1").tap { Dir.mkdir(_1) }
      started

      expect(File.exist?(stale)).to be(false)
    end

    it "is a directory made shut, which a start opens again, with a link in its place left alone" do
      started
      File.chmod(0, within("registry"))
      restarted

      expect(File.stat(within("registry")).mode & 0o777).to eq(0o700)
      expect(crates).to eq(["serde-1.0.0.crate"])
    end

    it "is a lock file made shut, which a start opens again" do
      started
      File.chmod(0, within("package-cache"))
      restarted

      expect(File.stat(within("package-cache")).mode & 0o777).to eq(0o600)
    end

    it "is no link, directory or second name where a lock file should be" do
      outside = put("outside", "x").tap { File.chmod(0o644, _1) }
      FileUtils.mkdir_p(private_dir)
      [-> { File.symlink(outside, _1) }, -> { Dir.mkdir(_1) }, -> { File.link(outside, _1) },
       -> { File.mkfifo(_1) }].each do |make|
        FileUtils.rm_rf(within("package-cache"))
        make.call(within("package-cache"))
        expect { build.start }.to raise_error(Lain::Error, /package-cache: .*run `chmod/)
      end
      expect(File.stat(outside).mode & 0o777).to eq(0o644)
    end

    it "is no link where a private directory should be" do
      outside = File.join(@home, "outside").tap { FileUtils.mkdir_p(_1) }
      File.chmod(0o755, outside)
      FileUtils.mkdir_p(private_dir)
      File.symlink(outside, within("mise"))

      expect { build.start }.to raise_error(Lain::Error, /mise/)
      expect(File.stat(outside).mode & 0o777).to eq(0o755)
    end
  end

  describe "what a model can write in the checkout" do
    names = %w[Cargo.lock .pre-commit-config.yaml]
    ["", " ", "<<<<<<< HEAD\n", "\xFF", "package = 3\n", "x = #{"[" * 100_000}"].each do |text|
      it "starts over a Cargo.lock and a hook config of #{text[0, 12].inspect}" do
        names.each { File.binwrite(File.join(checkout, _1), text) }

        expect(binds(started).size).to eq(7)
      end
    end

    it "is named when it seeds nothing" do
      File.write(File.join(checkout, "Cargo.lock"), "<<<<<<< HEAD\n")
      File.write(File.join(checkout, ".pre-commit-config.yaml"), "a: [")
      started

      expect(degraded).to contain_exactly(:sandbox_cache_seed_registry, :"sandbox_cache_seed_pre-commit")
    end

    it "is named with each environment that is left out" do
      File.write(File.join(checkout, ".pre-commit-config.yaml"),
                 "repos: [{repo: 'https://h/x', rev: v1, hooks: [{id: x}]}]\n")
      put(".cache/pre-commit/repoaaa/py_env/lib/key.pem", "x")
      db = File.join(@home, ".cache/pre-commit/db.db")
      system("/usr/bin/python3", "-c", <<~PY, db, File.join(@home, ".cache/pre-commit/repoaaa"), exception: true)
        import sqlite3, sys
        db = sqlite3.connect(sys.argv[1])
        db.execute("CREATE TABLE repos (repo TEXT, ref TEXT, path TEXT)")
        db.execute("INSERT INTO repos VALUES ('https://h/x', 'v1', ?)", (sys.argv[2],))
        db.commit()
      PY
      started

      expect(journal.events.sole).to have_attributes(capability: :"sandbox_cache_seed_pre-commit",
                                                     provider: %r{https://h/x.*v1.*key\.pem})
    end
  end

  describe "the budget" do
    it "refuses a full cache by its directory and size, with no seed and no retry" do
      started.stop
      File.write(within("registry", "big"), "x" * 300_000)
      lock("unlocked")

      expect { build(budget: budget(most: 200_000)).start }
        .to raise_error(described_class::Full, /#{Regexp.escape(private_dir)} .*\b\d{6} bytes.*200000/)
      expect(crates).to eq(["serde-1.0.0.crate"])
    end

    it "names a command that works, and the other chats to close first" do
      started.stop
      FileUtils.mkdir_p(within("registry", "shut", "in"))
      File.write(within("registry", "big"), "x" * 300_000)
      File.chmod(0, within("registry", "shut"))
      message = begin
        build(budget: budget(most: 200_000)).start
      rescue described_class::Full => e
        e.message
      end

      expect(message).to include("close the project's other chats")
      system(message[/`([^`]+)`/, 1], exception: true)
      expect(File.exist?(private_dir)).to be(false)
    end

    it "counts what a command closed, by descriptor, and opens it" do
      started.stop
      FileUtils.mkdir_p(within("registry", "shut", "in"))
      File.write(within("registry", "shut", "in", "big"), "x" * 300_000)
      File.chmod(0, within("registry", "shut"))

      expect { build(budget: budget(most: 200_000)).start }.to raise_error(described_class::Full, /\b\d{6} bytes/)
    end

    it "starts over a closed directory that is under the budget, keeping the bits it had" do
      started.stop
      FileUtils.mkdir_p(within("mise", "shut"))
      File.chmod(0o055, within("mise", "shut"))
      started(build)

      expect(File.stat(within("mise", "shut")).mode & 0o777).to eq(0o755)
    end

    it "judges no TMPDIR another chat is using, and the one that is no one's is empty" do
      started
      FileUtils.mkdir_p(within("tmp", "shut"))
      File.write(within("tmp", "big"), "x" * 300_000)
      File.chmod(0, within("tmp", "shut"))
      second = build(budget: budget(most: 200_000)).tap(&:start)

      expect(second.dirs.size).to eq(5)
      expect(File.stat(within("tmp", "shut")).mode & 0o777).to eq(0)
    end

    it "judges the TMPDIR's siblings while another chat is using them" do
      started
      File.write(within("mise", "big"), "x" * 300_000)

      expect { build(budget: budget(most: 200_000)).start }.to raise_error(described_class::Full)
    end

    it "stops counting at the first name past it" do
      started.stop
      50.times { File.write(within("mise", "f#{_1}"), "x" * 20_000) }
      allow(File).to receive(:lstat).and_call_original
      expect { build(budget: budget(most: 100_000)).start }.to raise_error(described_class::Full)

      expect(File).to have_received(:lstat).at_most(30).times
    end

    it "asks the disk the caches are on what is free" do
      allow(Lain::Shell::Out).to receive(:new).and_call_original
      started

      expect(Lain::Shell::Out).to have_received(:new).with("/usr/bin/df", "-Pk", private_dir, anything)
    end

    it "counts a directory it cannot open even after a chmod as over" do
      started.stop
      FileUtils.mkdir_p(within("mise", "shut"))
      File.chmod(0, within("mise", "shut"))
      allow_any_instance_of(described_class::Tree).to receive(:reopened).and_return(false) # rubocop:disable RSpec/AnyInstance

      expect { build.start }.to raise_error(described_class::Full, /cannot enter/)
    end

    it "counts what is deeper than a path can name as over" do
      started.stop
      command = "i=0; while [ $i -lt 600 ]; do mkdir dddddddddd; cd -P dddddddddd; i=$((i+1)); done"
      system("/bin/sh", "-c", command, chdir: within("registry"), exception: true)

      expect { build.start }.to raise_error(described_class::Full, /cannot enter/)
    end

    it "counts each empty file as a block" do
      started.stop
      200.times { File.write(within("registry", "empty#{_1}"), "") }

      expect { build(budget: budget(most: 400_000)).start }.to raise_error(described_class::Full)
    end

    it "refuses a disk with too little free, by the directory and what is free" do
      expect { build(budget: budget(free: 1 << 60)).start }
        .to raise_error(described_class::Full, /#{Regexp.escape(private_dir)} .*\b\d{6,} bytes free/)
    end

    it "counts no file a link in the cache leads to, and passes over what is neither file nor directory" do
      started.stop
      File.symlink(put("large", "x" * 300_000), within("registry", "link"))
      File.mkfifo(within("registry", "pipe"))
      File.binwrite(within("registry").b + "/\xFF".b, "x")

      expect(binds(restarted(budget: budget(most: 200_000))).size).to eq(7)
    end

    it "is told at the unit's start" do
      started.stop
      allow(Lain::Sandbox::Parts).to receive(:standard).and_return([build(budget: budget(most: 1))])
      unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, home: @home, journal: RecordingChannel.new,
                                          paths: Lain::Paths.new(env: env.merge("XDG_RUNTIME_DIR" => @state)))

      expect { unit.start }.to raise_error(described_class::Full, /#{Regexp.escape(private_dir)}/)
    ensure
      unit&.stop
    end
  end

  describe "another chat that is seeding" do
    def seeding
      FileUtils.mkdir_p(private_dir)
      File.open(within("seed.lock"), File::RDWR | File::CREAT, 0o600) do |file|
        file.flock(File::LOCK_EX)
        yield
      end
    end

    it "is waited for while it holds the lock" do
      started.stop
      waited = nil
      thread = seeding do
        Thread.new { build.start }.tap do |second|
          sleep 0.3
          waited = second.alive?
        end
      end

      expect([waited, thread.join(10).nil?]).to eq([true, false])
    end

    # A command can write what each of these reads, so none is bounded but by its own limits.
    it "holds the lock over no copy, no count and no delete, and asks for it twice" do
      held = false
      locks = 0
      during = []
      allow_any_instance_of(Lain::FileLock).to receive(:hold).and_wrap_original do |hold, **rest, &block| # rubocop:disable RSpec/AnyInstance
        locks += 1
        hold.call(**rest) { |note| (held = true) && block.call(note) }
      ensure
        held = false
      end
      { IO => :copy_stream, Psych => :safe_load, Lain::Ext::Toml => :parse,
        Lain::Shell::Out => :new }.each do |owner, name|
        allow(owner).to receive(name).and_wrap_original do |call, *args, **rest, &block|
          during << name if held
          call.call(*args, **rest, &block)
        end
      end
      allow_any_instance_of(described_class::Tree).to receive(:used).and_wrap_original do |used, *args, **rest| # rubocop:disable RSpec/AnyInstance
        during << :used if held
        used.call(*args, **rest)
      end
      allow_any_instance_of(described_class::Tree).to receive(:delete).and_wrap_original do |delete, *args| # rubocop:disable RSpec/AnyInstance
        during << :delete if held
        delete.call(*args)
      end
      started
      File.write(within("tmp", "theirs"), "x")
      lock("unlocked")
      restarted

      expect([during, locks, crates]).to eq([[], 4, ["unlocked-1.0.0.crate"]])
    end

    it "is asked once when there is nothing to seed" do
      File.delete(File.join(checkout, "Cargo.lock"))
      allow(Lain::FileLock).to receive(:new).and_call_original
      started

      expect(Lain::FileLock).to have_received(:new).once
    end

    it "leaves the seed it was beaten to, when it seeded the same" do
      other = nil
      allow_any_instance_of(described_class::CargoSeed).to receive(:fill).and_wrap_original do |fill, dest| # rubocop:disable RSpec/AnyInstance
        fill.call(dest)
        (other = build) && other.start unless other
      end
      started
      File.write(within("registry", "theirs"), "x")

      expect([crates, Dir.glob(within("{seeding,stale}-*"))]).to eq([["serde-1.0.0.crate"], []])
    end

    it "keeps the caches as they are when it is late only to the swap" do
      started.stop
      lock("unlocked")
      calls = 0
      allow_any_instance_of(Lain::FileLock).to receive(:hold).and_wrap_original do |hold, **rest, &block| # rubocop:disable RSpec/AnyInstance
        (calls += 1) > 1 ? raise(described_class::Late) : hold.call(**rest, &block)
      end
      started(build)

      expect([crates, degraded, binds(made.last).size]).to eq([["serde-1.0.0.crate"], [:sandbox_cache_seed], 7])
      expect(Dir.glob(within("seeding-*"))).to eq([])
    end

    it "says what a late launch goes on with" do
      started.stop
      stub_const("#{described_class}::LONGEST_WAIT", 0.1)
      seeding { started(build) }

      expect(journal.events.last.provider)
        .to match(/held the lock.*#{Regexp.escape(private_dir)}.*so this one seeded nothing/)
      expect(journal.events.last.provider).not_to include("still seeding")
    end

    it "leaves a late launch the caches another chat is using" do
      started
      stub_const("#{described_class}::LONGEST_WAIT", 0.1)
      second = build
      seeding { second.start }

      expect(binds(second).size).to eq(7)
    end

    it "leaves a late launch nothing while another chat may be emptying them" do
      started.stop
      stub_const("#{described_class}::LONGEST_WAIT", 0.1)
      File.open(within("held.lock"), File::RDWR) do |file|
        file.flock(File::LOCK_EX)
        seeding { started(build) }
      end

      expect(words(made.last)).to eq([])
    end

    it "is told of, and after the longest wait the launch goes on with the caches as they are" do
      started.stop
      lock("unlocked")
      stub_const("#{described_class}::PATIENCE", 0.05)
      stub_const("#{described_class}::LONGEST_WAIT", 0.3)
      seeding { started(build) }

      expect(degraded).to eq(%i[sandbox_cache_wait sandbox_cache_seed])
      expect(journal.events.first.provider).to include("waiting on", within("seed.lock"))
      expect([crates, binds(made.last).size]).to eq([["serde-1.0.0.crate"], 7])
    end

    it "leaves the launch no cache where there is none yet" do
      stub_const("#{described_class}::LONGEST_WAIT", 0.1)
      seeding { started }

      expect(words).to eq([])
    end

    it "is waited for at most 30 s" do
      expect([described_class::LONGEST_WAIT, described_class::PATIENCE]).to match([30, be < 30])
    end
  end

  describe "the standard parts" do
    def unit(**env)
      paths = Lain::Paths.new(env: self.env.merge({ "XDG_RUNTIME_DIR" => @state }, env))
      Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, home: @home, journal:, paths:)
    end

    it "put the caches in the state home the unit was built with, and journal to its journal" do
      built = unit
      caches = built.parts.grep(described_class).sole
      stub_const("#{described_class}::LONGEST_WAIT", 0.05)
      FileUtils.mkdir_p(private_dir)
      File.open(within("seed.lock"), File::RDWR | File::CREAT) do |file|
        file.flock(File::LOCK_EX)
        caches.start
      end

      expect(degraded).to include(:sandbox_cache_seed)
    ensure
      caches&.stop
    end

    it "keep the caches off the unit's runtime directory, where parts bind sockets" do
      built = unit("XDG_RUNTIME_DIR" => File.join(@home, "run"))
      env = { "HOME" => @home, "TMPDIR" => File.dirname(built.runtime_dir) }
      caches = with_env(env) { built.parts.grep(described_class).sole.tap(&:start) }

      expect(degraded).to include(:sandbox_cache_tmp)
    ensure
      caches&.stop
    end
  end

  describe "nothing mounted under a writable bind" do
    def tool(dir)
      put_program(File.join(dir, "node", "20.0.0", "bin", "node"))
      File.write(File.join(checkout, "mise.toml"), "[tools]\nnode = \"20.0.0\"\n")
    end

    def put_program(path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\necho ran\n")
      File.chmod(0o755, path)
    end

    def rust(home)
      name = "1.85.0-x86_64-unknown-linux-gnu"
      FileUtils.mkdir_p(File.join(home, "toolchains", name, "bin"))
      File.write(File.join(home, "settings.toml"), "default_toolchain = \"#{name}\"\nversion = \"12\"\n")
    end

    # The words of both parts, in their order; nil where the toolchains refuse the layout.
    def both(env)
      env = { **self.env, "PATH" => "#{env.fetch("CARGO_HOME", cargo_home)}/bin:/usr/bin:/bin" }.merge(env).compact
      tools = Lain::Sandbox::Toolchains.discover(env:, root: checkout, home: @home)
      caches = started(build(env:, shown: Lain::Sandbox::Parts.targets(tools.binds(call))))
      [Lain::Sandbox::Home.new(root: checkout), caches, tools].flat_map { _1.binds(call) }
    rescue Lain::Sandbox::Toolchains::Refused
      nil
    end

    def under(words)
      writable = targets(words, "--bind")
      targets(words, "--bind", "--ro-bind-try", "--ro-bind", "--tmpfs").select do |target|
        writable.any? { _1 != target && Lain::Landing.under?(target, _1) }
      end
    end

    it "holds in the default layout" do
      put_program(File.join(cargo_home, "bin", "cargo"))

      expect(under(both({}))).to eq([])
    end

    it "holds with mise's data in its default cache" do
      tool(File.join(@home, ".cache/mise/installs"))
      words = both("MISE_DATA_DIR" => File.join(@home, ".cache/mise"))

      expect(under(words)).to eq([])
      expect(words).to include(File.join(@home, ".cache/mise/installs/node/20.0.0"))
    end

    it "holds with mise's data in cargo's home" do
      tool(File.join(cargo_home, "registry/installs"))
      words = both("MISE_DATA_DIR" => File.join(cargo_home, "registry"))

      expect(under(words)).to eq([])
    end

    it "holds with rustup's home in cargo's" do
      put_program(File.join(cargo_home, "bin", "rustup"))
      rust(File.join(cargo_home, "git"))

      expect(under(both("RUSTUP_HOME" => File.join(cargo_home, "git")))).to eq([])
    end

    it "holds with no TMPDIR and an install under /tmp" do
      Dir.mktmpdir("mise", "/tmp") do |dir|
        tool(File.join(dir, "installs"))

        expect(under(both("TMPDIR" => nil, "MISE_DATA_DIR" => dir))).to eq([])
      end
    end

    # What the real wiring builds, as data: each directory between a writable bind and a mount beneath it must be a
    # mount itself, or a command could move it and have the next call's mountpoint made somewhere else.
    def argv(env)
      env = moved_env(env)
      with_env(env) do
        unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, home: @home, journal:, paths: Lain::Paths.new(env:))
        unit.parts.grep(described_class).each { |part| (made << part) && part.start }
        parts = unit.parts.grep_v(Lain::Sandbox::Scope)
        Lain::Sandbox::Argv.for(parts, call, term: ["true"], home: @home, masks: unit.masks)
      end
    end

    def moved_env(env)
      names = %w[CARGO_HOME RUSTUP_HOME PRE_COMMIT_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_CONFIG_HOME
                 MISE_CACHE_DIR MISE_DATA_DIR UV_TOOL_DIR TMPDIR RUSTUP_TOOLCHAIN DBUS_SESSION_BUS_ADDRESS]
      names.to_h { [_1, nil] }.merge(self.env, env, "PATH" => "#{@home}/.cargo/bin:/usr/bin:/bin",
                                                    "XDG_RUNTIME_DIR" => File.join(@state, "run"))
    end

    def mounted(argv)
      words = { "--tmpfs" => 1, "--bind" => 2, "--ro-bind" => 2, "--ro-bind-try" => 2, "--bind-try" => 2 }
      argv.each_with_index.filter_map { |word, i| [word, argv[i + words[word]]] if words.key?(word) }
    end

    def loose(argv)
      ways = [->(path) { Lain::Landing.lexical(path) }, ->(path) { Lain::Confine::Profile.landing(path) }]
      ways.flat_map { |way| movable(mounted(argv).map { |word, dest| [word, way.call(dest)] }) }
    end

    def movable(mounts)
      mounts.each_with_index.flat_map do |(_, dest), at|
        over, above = mounts.take(at).select { |_, dir| dir != dest && Lain::Landing.under?(dest, dir) }
                            .max_by { |_, dir| dir.size }
        over == "--bind" ? (between(above, dest) - mounts.map(&:last)).map { [dest, _1] } : []
      end
    end

    def between(above, dest)
      dirs = [File.dirname(dest)]
      dirs << File.dirname(dirs.last) until dirs.last == above
      dirs - [above]
    end

    it "leaves cargo's place out of a layout where its home holds another tool's, beneath no leaf" do
      put_program(File.join(cargo_home, "bin", "rustup"))
      rust(File.join(cargo_home, "rustup"))
      argv("RUSTUP_HOME" => File.join(cargo_home, "rustup"))

      expect(degraded).to eq([:sandbox_cache_cargo])
    end

    it "is judged by a rule that sees a mount 2 levels beneath a writable bind" do
      bind = ->(word, dest) { [word, dest, dest] }
      good = [*bind["--bind", "/w"], *bind["--ro-bind", "/w/a"], *bind["--ro-bind", "/w/a/b"]]
      bad = [*bind["--bind", "/w"], *bind["--ro-bind", "/w/a/b"]]
      apart = [*bind["--bind", "/w"], "--tmpfs", "/w/a", *bind["--ro-bind", "/w/a/b/c"]]

      expect([loose(good), loose(bad).uniq, loose(apart)]).to eq([[], [["/w/a/b", "/w/a"]], []])
    end

    {
      "the default" => [], "no TMPDIR" => [["TMPDIR", nil]],
      "mise in its cache" => [["MISE_DATA_DIR", ".cache/mise"]],
      "mise in cargo's home" => [["MISE_DATA_DIR", ".cargo/mise"]],
      "mise in the registry" => [["MISE_DATA_DIR", ".cargo/registry/mise"]],
      "rustup in cargo's home" => [["RUSTUP_HOME", ".cargo/rustup"]],
      "rustup in the registry" => [["RUSTUP_HOME", ".cargo/registry/rustup"]],
      "pre-commit in cargo's home" => [["PRE_COMMIT_HOME", ".cargo/a/b"]],
      "pre-commit in the registry" => [["PRE_COMMIT_HOME", ".cargo/registry/a"]],
      "cargo's home in the TMPDIR" => [["CARGO_HOME", "tmp/c/d"]],
      "mise's cache in pre-commit's" => [["MISE_CACHE_DIR", ".cache/pre-commit/m/n"]],
      "the state home in the TMPDIR" => [["XDG_STATE_HOME", "tmp/state"]],
      "the state home in cargo's home" => [["XDG_STATE_HOME", ".cargo/state"]],
      "the TMPDIR in the checkout" => [["TMPDIR", "dev/app/a/tmp"]],
      "a cache home above both" => [["XDG_CACHE_HOME", ".cargo"]],
      "uv's tools in the TMPDIR" => [["UV_TOOL_DIR", "tmp/a/uv"]]
    }.each do |label, moved|
      it "holds in the argv of #{label}" do
        put_program(File.join(cargo_home, "bin", "cargo"))
        env = moved.to_h { |name, path| [name, path && File.join(@home, path)] }
        tool(File.join(@home, env.key?("MISE_DATA_DIR") ? moved.first.last : ".local/share/mise", "installs"))
        rust(env["RUSTUP_HOME"] || File.join(@home, ".rustup"))

        expect(loose(argv(env))).to eq([])
      end
    end

    it "refuses a launch whose mise is in the TMPDIR" do
      put_program(File.join(cargo_home, "bin", "cargo"))
      tool(File.join(@home, "tmp/m", "installs"))
      rust(File.join(@home, ".rustup"))

      expect { argv("MISE_DATA_DIR" => File.join(@home, "tmp/m")) }.to raise_error(Lain::Sandbox::Toolchains::Refused)
    end

    %w[registry git registry/cache .package-cache].each do |leaf|
      it "holds in the argv of a cargo bin that is a link into #{leaf}" do
        landing = File.join(cargo_home, leaf, "t", "u", "bin")
        put_program(File.join(landing, "cargo"))
        File.symlink(landing, File.join(cargo_home, "bin"))

        expect(loose(argv({}))).to eq([])
        expect(degraded).to eq([:sandbox_cache_cargo])
      end
    end

    it "holds in the argv of a cargo home that is a link, and of a bin that is one beside the leaves" do
      put_program(File.join(cargo_home, "elsewhere", "bin", "cargo"))
      File.symlink(File.join(cargo_home, "elsewhere", "bin"), File.join(cargo_home, "bin"))
      FileUtils.mv(cargo_home, File.join(@home, "disk"))
      File.symlink(File.join(@home, "disk"), cargo_home)

      expect(loose(argv({}))).to eq([])
    end

    it "holds in generated layouts" do
      random = Random.new(138)
      put_program(File.join(cargo_home, "bin", "cargo"))
      rust(File.join(@home, ".rustup"))
      tool(File.join(@home, ".local/share/mise/installs"))
      names = %w[tmp a a/b a/b/c .cargo .cargo/registry .cargo/git .cargo/bin .cache .cache/pre-commit .cache/mise
                 .rustup .local/share .local/share/uv/tools]
      dirs = names.map { File.join(@home, _1) }
      dirs += [@state, "/tmp", checkout, File.join(checkout, "t")]
      variables = %w[CARGO_HOME PRE_COMMIT_HOME MISE_CACHE_DIR TMPDIR RUSTUP_HOME MISE_DATA_DIR UV_TOOL_DIR
                     XDG_CACHE_HOME]
      layouts = Array.new(150) { variables.sample(3, random:).to_h { |name| [name, dirs.sample(random:)] } }

      tried = layouts.filter_map do |layout|
        words = both(layout)
        made.each(&:stop).clear
        FileUtils.rm_rf(private_dir)
        [layout, under(words)] if words
      end
      expect(tried.reject { _2.empty? }).to eq([])
      expect(tried.size).to be > 50
    end
  end

  describe "in the sandbox", :seam do
    before do
      absent_binary("bwrap cannot make a user namespace on this host") unless
        system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--", "true", %i[out err] => File::NULL)
    end

    def run(script, *after, caches: self.caches)
      argv = Lain::Sandbox::Argv.for([Lain::Sandbox::Home.new(root: checkout), caches, *after], call,
                                     term: ["/bin/sh", "-c", script], home: @home)
      Open3.capture2e(*argv).first
    end

    def host = Dir.glob("#{@home}/**/*", File::FNM_DOTMATCH).sort

    it "lists only the crates the lock names" do
      started

      expect(run("ls #{@home}/.cargo/registry/cache/*")).to eq("serde-1.0.0.crate\n")
    end

    it "lets a command write its caches and its TMPDIR, and none of it reaches the human's" do
      started
      before = host
      run("for d in .cargo/registry .cargo/git .cache/pre-commit .cache/mise; do echo x > #{@home}/$d/new; done; " \
          "echo x > $TMPDIR/new; echo x > #{@home}/.cargo/new")

      expect(caches.dirs.map { File.exist?(File.join(_1, "new")) }).to all(be(true))
      expect(host).to eq(before)
      expect(run("ls -A #{@home}/.cargo").split).to match_array(leaves)
    end

    it "shares cargo's lock between 2 calls" do
      started
      held = "#{@home}/.cargo/.package-cache"
      script = "exec 9>#{held}; flock -x 9; echo held; read -r _"
      parts = [Lain::Sandbox::Home.new(root: checkout), caches]
      argv = Lain::Sandbox::Argv.for(parts, call, home: @home, term: ["/bin/sh", "-c", script])
      Open3.popen2e(*argv) do |input, out, _|
        out.gets
        expect(run("flock -n -x #{held} true; echo $?")).to eq("1\n")
        input.puts
      end
      expect(run("flock -n -x #{held} true; echo $?")).to eq("0\n")
    end

    it "keeps a command from moving any mountpoint, so no later call is shown what it chose" do
      program = put(".cargo/bin/cargo", "#!/bin/sh\necho ran\n").tap { File.chmod(0o755, _1) }
      started
      tools = Lain::Sandbox::Toolchains.discover(env: { **env, "PATH" => File.dirname(program) }, root: checkout,
                                                 home: @home)
      before = host
      mounted = [".cargo", ".cargo/bin", *leaves.map { ".cargo/#{_1}" }, ".cache/pre-commit", ".cache/mise", "tmp"]
      out = run("cd #{@home}; for f in #{mounted.join(" ")}; do mv $f z 2>/dev/null && echo moved $f; done; " \
                "mv #{program} z 2>/dev/null && echo moved it", tools)

      expect(out).to eq("")
      expect(run(program, tools)).to eq("ran\n")
      expect(host).to eq(before)
    end

    it "makes nothing on the host for a command that leaves a link to it" do
      victim = File.join(@home, "victim").tap { FileUtils.mkdir_p(_1) }
      env = self.env.merge("PRE_COMMIT_HOME" => File.join(cargo_home, "a", "b"))
      caches = started(build(env:))
      before = host
      run("cd #{cargo_home}; for f in a bin registry; do mv $f z$f; ln -s /oldroot#{victim} $f; done", caches:)
      run("echo next", caches:)

      expect(host).to eq(before)
    end

    it "fails a call whose private directory is gone, and shows nothing of the human's" do
      put(".cargo/credentials.toml", "SECRET")
      started
      FileUtils.rm_rf(within("registry"))
      out = run("cat #{@home}/.cargo/credentials.toml; echo ran")

      expect(out).to include("bwrap: Can't find source path")
      expect(out).not_to match(/SECRET|^ran/)
    end

    it "shows nothing of the human's in a home outside the emptied roots, with its private directory gone" do
      Dir.mktmpdir("caches", "/var/tmp") do |outside|
        File.write(File.join(outside, "credentials.toml"), "SECRET")
        caches = started(build(env: env.merge("CARGO_HOME" => outside)))
        expect(run("cat #{outside}/credentials.toml", caches:)).to include("No such file")
        FileUtils.rm_rf(private_dir)

        expect(run("cat #{outside}/credentials.toml; echo ran", caches:)).not_to match(/SECRET|^ran/)
      end
    end
  end
end
