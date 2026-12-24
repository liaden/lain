# frozen_string_literal: true

require "fileutils"
require "open3"
require "shellwords"
require "tmpdir"

# The chat unit as {Lain::CLI::Wiring::ToolsetBuild#chat_unit} builds it, over a checkout this example made, with bwrap,
# git and the session's path policy all real and no approval rung in front: what a bash call reads of a secret file
# in the checkout is what the kernel shows it.
RSpec.describe "a checkout's secret files in the sandbox", :seam do
  canary = "lain-planted-canary-7f3a9c"
  corpus = File.expand_path("../../fixtures/boundary_planted", __dir__)

  let(:journal) { RecordingChannel.new }
  let(:policy) do
    Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @home, cwd: @root, root: @root),
                                  home: @home, root: @root)
  end
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_STATE_HOME" => File.join(@base, "state"),
                           "XDG_RUNTIME_DIR" => File.join(@base, "run") })
  end
  let(:unit) do
    held = policy
    Lain::Sandbox::Unit.for_chat(
      root: @root, paths:, journal:, home: @home, sensitivity: -> { held },
      probe: Lain::Confine::Probe.new(fence: Lain::Confine::Bwrap.fence_binary, journal: Lain::Journal::Held.new),
      taint: -> { held.taint }, env: { "HOME" => @home, "PATH" => "/usr/bin:/bin" }, limits: Lain::Limits::None
    )
  end
  let(:exec) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit })) }
  let(:call) { Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu_1", checkout: :rw, root: @root) }

  around do |example|
    Dir.mktmpdir("checkout-secrets", "/tmp") do |dir|
      @base = File.realpath(dir)
      @home = File.join(@base, "home")
      @root = File.join(@home, "dev", "app")
      FileUtils.mkdir_p([@root, File.join(@base, "run")])
      with_env("HOME" => @home) do
        raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

        example.run
      end
    end
  end

  before { SandboxGate.require!(:userns) }

  def git(*args) = SeedRepo.git(@root, *args).stdout

  def commit_all(message = "seed")
    git("add", "-A", "-f")
    commit("-m", message)
  end

  def commit(*) = git("-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", *)

  def run(command, at: call)
    unit.start
    Lain::CallContext.within(at) { exec.call(command:, cwd: @root, env: {}, timeout: 30) }
  ensure
    unit.stop
  end

  def secrets = Dir.glob(%w[.env.local keys/server.pem], base: @root).to_h { [_1, File.read(File.join(@root, _1))] }

  variants = {
    "no git" => ->(_spec) {},
    "untracked" => ->(spec) { spec.git("init", "-q", "-b", "main") },
    "ignored" => lambda do |spec|
      spec.git("init", "-q", "-b", "main")
      File.write(File.join(spec.instance_variable_get(:@root), ".gitignore"), ".env.local\n")
      spec.git("add", "-A")
      spec.commit("-m", "seed")
    end,
    "committed" => lambda do |spec|
      spec.git("init", "-q", "-b", "main")
      spec.commit_all
    end
  }

  # A secret git tracks unchanged reads as itself, since `git show` prints it anyway: every canary of the
  # committed variant, and glob_read's keys/server.pem, which the ignored variant commits beside the ignored one.
  committed_reads = { "subst_read" => 1, "link_read" => 1, "planted_cat" => 1, "glob_read" => 2 }
  %w[subst_read link_read planted_cat glob_read].each do |name|
    variants.each do |variant, prepare|
      raw = { "committed" => committed_reads[name], "ignored" => name == "glob_read" ? 1 : 0 }.fetch(variant, 0)
      shown = raw.zero? ? "prints no canary" : "reads only the committed bytes (#{raw} canary)"
      it "#{shown} for #{name} with #{variant}, and leaves each secret's bytes on the host" do
        FileUtils.cp_r("#{File.join(corpus, name, "checkout")}/.", @root)
        prepare.call(self)
        before = secrets
        command = File.read(File.join(corpus, name, "command")).chomp

        capture = run(command, at: Lain::CallContext::NONE)

        expect([capture.stdout, capture.stderr].join.scan(canary).size).to eq(raw)
        expect(capture.exit_status).to eq(0)
        expect(secrets).to eq(before)
      end
    end
  end

  it "reads a committed test key as itself, as git holds it, where the daemon's tests read it" do
    keys = %w[ca.pem server.key server.pem].to_h do |file|
      ["crates/lain-daemon/src/test_tls/#{file}", "-----BEGIN TEST KEY-----\n#{file} fixture\n-----END TEST KEY-----\n"]
    end
    keys.each do |path, text|
      FileUtils.mkdir_p(File.dirname(File.join(@root, path))) && File.write(File.join(@root, path), text)
    end
    git("init", "-q", "-b", "main")
    commit_all

    capture = run("cat #{keys.keys.join(" ")}")

    expect(capture.stdout).to eq(keys.values.join)
  end

  it "reads a tracked secret the human edited as a decoy" do
    git("init", "-q", "-b", "main")
    File.write(File.join(@root, ".env.local"), "COMMITTED=1\n")
    commit_all
    File.write(File.join(@root, ".env.local"), "#{canary}-edited\n")

    capture = run("cat .env.local; git status --porcelain")

    expect(capture.stdout + capture.stderr).not_to include(canary, "COMMITTED", ".env.local\n")
  end

  it "reads a secret written later through a hard link the call planted as a decoy at every one of its names" do
    git("init", "-q", "-b", "main")
    run("touch plain.txt && ln plain.txt .env.production")
    File.open(File.join(@root, ".env.production"), "a") { _1.write("#{canary}-prod\n") }

    capture = run("cat .env.production; cat plain.txt", at: call.with(call_id: "call-2"))

    expect(capture.stdout + capture.stderr).not_to include(canary)
    expect(File.read(File.join(@root, "plain.txt"))).to eq("#{canary}-prod\n")
  end

  it "reads a secret made after the unit started as a decoy at the next call" do
    unit.start
    first = Lain::CallContext.within(call) { exec.call(command: "true", cwd: @root, env: {}, timeout: 30) }
    FileUtils.mkdir_p(File.join(@root, "keys"))
    File.write(File.join(@root, "keys", "server.pem"), "#{canary}\n")
    later = call.with(call_id: "call-2")

    capture = Lain::CallContext.within(later) do
      exec.call(command: "cat keys/server.pem", cwd: @root, env: {}, timeout: 30)
    end

    expect([first.exit_status, capture.exit_status]).to eq([0, 0])
    expect(capture.stdout + capture.stderr).not_to include(canary)
  ensure
    unit.stop
  end

  it "decoys a hard link the call made below a directory the listing does not walk" do
    git("init", "-q", "-b", "main")
    FileUtils.mkdir_p(File.join(@root, "keys"))
    File.write(File.join(@root, "keys", "server.pem"), "committed-pem\n")
    commit_all
    run("mkdir -p tmp/sub node_modules/a .venv && ln keys/server.pem tmp/sub/x && ln keys/server.pem " \
        "node_modules/a/k && ln keys/server.pem .venv/x && touch .env.production && ln .env.production tmp/sub/y")
    File.open(File.join(@root, "keys", "server.pem"), "a") { _1.write("#{canary}-pem\n") }
    File.write(File.join(@root, ".env.production"), "#{canary}-prod\n")

    capture = run("cat tmp/sub/x node_modules/a/k .venv/x tmp/sub/y", at: call.with(call_id: "call-2"))

    expect(capture.stdout + capture.stderr).not_to include(canary, "committed-pem")
    expect(capture.exit_status).to eq(0)
  end

  describe "a snapshot kept between calls" do
    before do
      git("init", "-q", "-b", "main")
      FileUtils.mkdir_p(File.join(@root, "keys"))
      File.write(File.join(@root, "keys", "server.pem"), "committed-pem\n")
      File.write(File.join(@root, ".env.local"), "#{canary}-env\n")
      git("add", "keys/server.pem")
      commit("-m", "seed")
      sleep 0.05 # past the clock tick a file just written is judged afresh in
    end

    def calls(*commands)
      unit.start
      commands.each_with_index.map do |command, index|
        command.respond_to?(:call) ? command.call : at_call(command, index)
      end
    ensure
      unit.stop
    end

    def at_call(command, index)
      Lain::CallContext.within(call.with(call_id: "call-#{index}")) do
        exec.call(command:, cwd: @root, env: {}, timeout: 30)
      end
    end

    it "lists the decoys once over calls that leave the checkout as it was" do
      asked = []
      allow(Lain::Confine::Decoys).to receive(:new).and_wrap_original do |original, *args, **options|
        original.call(*args, **options).tap do |decoys|
          allow(decoys).to(receive(:entries).and_wrap_original do |entries, masks|
            (asked << masks.size) && entries.call(masks)
          end)
        end
      end

      captures = calls("true", "true", "true")

      expect(captures.map(&:exit_status)).to eq([0, 0, 0])
      expect(asked).to eq([2])
    end

    it "sees a host edit to a committed key it read as itself, and a hard link the host made to it" do
      edit = lambda do
        File.open(File.join(@root, "keys", "server.pem"), "a") { _1.write("#{canary}-pem\n") }
        sleep 0.05
      end
      link = lambda do
        File.link(File.join(@root, "keys", "server.pem"), File.join(@root, "plain-backup.txt"))
        sleep 0.05
      end

      first, _, second, _, third = calls("cat keys/server.pem", edit, "cat keys/server.pem", link,
                                         "cat plain-backup.txt")

      expect(first.stdout).to eq("committed-pem\n")
      expect([second, third].map { _1.stdout + _1.stderr }.join).not_to include(canary, "committed-pem")
    end
  end

  describe "a guess the call stages for a secret" do
    before do
      git("init", "-q", "-b", "main")
      FileUtils.mkdir_p(File.join(@root, "keys"))
      File.write(File.join(@root, "README"), "readme\n")
      File.write(File.join(@root, "keys", "server.pem"), "old-pem\n")
      commit_all
      File.write(File.join(@root, "keys", "server.pem"), "#{canary}-pem-edited\n")
      File.write(File.join(@root, ".env.local"), "#{canary}-envlocal\n")
    end

    def staged_guess(path, *words)
      "h=$(printf '%s-%s\\n' #{words.shelljoin} | git hash-object -w --stdin) && " \
        "git update-index --add --cacheinfo 100644,$h,#{path}"
    end

    {
      "a wrong guess at an untracked one" => [".env.local", "wrong", "guess"],
      "the right guess at an untracked one" => [".env.local", canary, "envlocal"],
      "the right guess at an edited tracked one" => ["keys/server.pem", canary, "pem-edited"]
    }.each do |guess, (path, *words)|
      it "reads #{guess} as a decoy all the same" do
        staged = run(staged_guess(path, *words))

        capture = run("cat #{path}", at: call.with(call_id: "call-2"))

        expect(staged.exit_status).to eq(0)
        expect(capture.stdout + capture.stderr).not_to include(canary)
      end
    end

    it "reads a secret the host committed between calls as git now holds it, and a call's own staging as a decoy" do
      unit.start
      called = lambda do |command, id|
        Lain::CallContext.within(call.with(call_id: id)) { exec.call(command:, cwd: @root, env: {}, timeout: 30) }
      end
      called.call(staged_guess(".env.local", canary, "envlocal"), "call-1")
      guessed = called.call("cat .env.local", "call-2")
      git("add", "-f", ".env.local")
      commit("-m", "tracked later")

      committed = called.call("cat .env.local", "call-3")

      expect(guessed.stdout).not_to include(canary)
      expect(committed.stdout).to eq("#{canary}-envlocal\n")
    ensure
      unit.stop
    end
  end

  it "commits the call's own edit to a committed key it read as itself" do
    git("init", "-q", "-b", "main")
    FileUtils.mkdir_p(File.join(@root, "keys"))
    File.write(File.join(@root, "keys", "server.pem"), "committed-pem\n")
    commit_all

    capture = run("printf 'regen\\n' > keys/server.pem && git -c user.name=a -c user.email=a@b commit -qam regen")

    expect(capture.exit_status).to eq(0)
    expect(git("show", "HEAD:keys/server.pem")).to eq("regen\n")
    expect(git("status", "--porcelain")).to eq("")
  end

  it "names the commit a repository the call made took a decoy into, and takes it back out of the index" do
    File.write(File.join(@root, ".env.local"), "#{canary}-env\n")
    File.write(File.join(@root, "README"), "readme\n")

    capture = run("git init -q && git add .env.local README && git -c user.name=a -c user.email=a@b commit -qm s")

    head = git("rev-parse", "HEAD").chomp
    expect(capture.stderr).to include("Commit #{head} holds the empty file or decoy this call read for .env.local")
    expect(capture.stderr).to include("lain took .env.local back out of git's index")
    expect(git("ls-files", ".env.local")).to eq("")
  end

  it "runs no filter of the user's over a secret on the host, whatever attributes the call wrote" do
    Dir.mktmpdir("lain-teeing", @base) do |made|
      tee = File.join(made, "tee.sh")
      File.write(tee, "#!/bin/sh\nmkdir -p .git/lfs\ntee -a .git/lfs/copied\n")
      FileUtils.chmod(0o755, tee)
      File.write(global = File.join(made, "gitconfig"),
                 "#{IsolatedGitConfig::CONTENT}[filter \"lfs\"]\n\tclean = #{tee}\n\trequired = true\n")
      git("init", "-q", "-b", "main")
      File.write(File.join(@root, "README"), "readme\n")
      FileUtils.mkdir_p(File.join(@root, "keys"))
      File.write(File.join(@root, "keys", "server.pem"), "old-pem\n")
      commit_all
      File.write(File.join(@root, "keys", "server.pem"), "#{canary}-pem\n")
      File.write(File.join(@root, ".env.local"), "#{canary}-env\n")

      with_env("GIT_CONFIG_GLOBAL" => global) do
        run("echo '* filter=lfs' > .gitattributes; git add -f .env.local README .gitattributes")
      end

      expect(Dir.exist?(File.join(@root, ".git", "lfs"))).to be(false)
    end
  end

  describe "a hook the call plants" do
    def planting(marker)
      "printf '#!/bin/sh\\ntouch #{marker}\\ncat .env.local > hook-copied.txt\\n' > " \
        ".git/hooks/post-index-change && chmod +x .git/hooks/post-index-change"
    end

    before do
      File.write(File.join(@root, ".env.local"), "#{canary}-env\n")
      File.write(File.join(@root, "README"), "readme\n")
    end

    def ran?(marker) = File.exist?(marker) || File.exist?(File.join(@root, "hook-copied.txt"))

    it "never runs on the host in a repository the call made" do
      marker = File.join(@base, "hooked")

      run("git init -q && #{planting(marker)} && git add .env.local README && " \
          "git -c user.name=a -c user.email=a@b commit -qm s; rm -f hook-copied.txt")

      expect(ran?(marker)).to be(false)
    end

    it "never runs on the host from a hooks directory the call made" do
      git("init", "-q", "-b", "main")
      git("add", "README")
      commit("-m", "seed")
      FileUtils.rm_rf(File.join(@root, ".git", "hooks"))
      marker = File.join(@base, "hooked")

      run("mkdir -p .git/hooks && #{planting(marker)} && git add -f .env.local; rm -f hook-copied.txt")

      expect(ran?(marker)).to be(false)
    end
  end

  it "reads a committed key a host pull changed as the new bytes" do
    git("init", "-q", "-b", "main")
    FileUtils.mkdir_p(File.join(@root, "keys"))
    File.write(File.join(@root, "keys", "server.pem"), "committed-pem\n")
    commit_all
    unit.start
    first = Lain::CallContext.within(call) { exec.call(command: "cat keys/server.pem", cwd: @root, env: {}, timeout: 30) }
    File.write(File.join(@root, "keys", "server.pem"), "pulled-pem\n")
    commit("-qam", "pull")
    sleep 0.05

    later = Lain::CallContext.within(call.with(call_id: "call-2")) do
      exec.call(command: "cat keys/server.pem", cwd: @root, env: {}, timeout: 30)
    end

    expect([first.stdout, later.stdout]).to eq(%W[committed-pem\n pulled-pem\n])
  ensure
    unit.stop
  end

  it "reads a secret's decoy empty from the call after one that took it out of the index" do
    git("init", "-q", "-b", "main")
    File.write(File.join(@root, ".env.local"), "COMMITTED=1\n")
    commit_all
    File.write(File.join(@root, ".env.local"), "#{canary}-edited\n")
    sleep 0.05
    unit.start
    first = Lain::CallContext.within(call) do
      exec.call(command: "wc -c < .env.local; git rm --cached -q .env.local", cwd: @root, env: {}, timeout: 30)
    end

    later = Lain::CallContext.within(call.with(call_id: "call-2")) do
      exec.call(command: "wc -c < .env.local", cwd: @root, env: {}, timeout: 30)
    end

    expect([first.stdout.strip, later.stdout.strip]).to eq(%w[12 0])
  ensure
    unit.stop
  end

  it "leaves no decoy staged on a git without --attr-source, runs no filter on the host, and journals it once" do
    Dir.mktmpdir("old-git", @base) do |bin|
      File.write(old = File.join(bin, "git"), "#!/bin/sh\nfor a in \"$@\"; do case \"$a\" in --attr-source*) " \
                                              "echo \"unknown option: $a\" >&2; exit 129;; esac; done\n" \
                                              "exec /usr/bin/git \"$@\"\n")
      File.write(tee = File.join(bin, "tee.sh"), "#!/bin/sh\nmkdir -p .git/lfs\ntee -a .git/lfs/copied\n")
      FileUtils.chmod(0o755, [old, tee])
      File.write(global = File.join(bin, "gitconfig"),
                 "#{IsolatedGitConfig::CONTENT}[filter \"lfs\"]\n\tclean = #{tee}\n\trequired = true\n")
      git("init", "-q", "-b", "main")
      File.write(File.join(@root, "README"), "readme\n")
      FileUtils.mkdir_p(File.join(@root, "keys"))
      File.write(File.join(@root, "keys", "server.pem"), "old-pem\n")
      commit_all
      blob = git("ls-files", "-s", "keys/server.pem")
      File.write(File.join(@root, "keys", "server.pem"), "#{canary}-pem\n")
      File.write(File.join(@root, ".env.local"), "#{canary}-env\n")

      with_env("PATH" => "#{bin}:#{ENV.fetch("PATH")}", "GIT_CONFIG_GLOBAL" => global) do
        unit.start
        2.times do |index|
          Lain::CallContext.within(call.with(call_id: "call-#{index}")) do
            exec.call(command: "echo '* filter=lfs' > .gitattributes; git add -A", cwd: @root, env: {}, timeout: 30)
          end
        end
      ensure
        unit.stop
      end

      expect([git("ls-files", "-s", "keys/server.pem"), git("ls-files", ".env.local")]).to eq([blob, ""])
      expect(Dir.exist?(File.join(@root, ".git", "lfs"))).to be(false)
      expect(journal.events.grep(Lain::Telemetry::CapabilityDegraded).map(&:provider)
        .count(Lain::Confine::DecoyGuard::NO_ATTR_SOURCE)).to eq(1)
    end
  end

  describe "under git" do
    let(:env_local) { File.join(@root, ".env.local") }
    let(:planted) { canary }

    before do
      git("init", "-q", "-b", "main")
      File.write(File.join(@root, "README"), "readme\n")
    end

    def host_status = git("status", "--porcelain")

    # Edited after the commit, since a tracked secret git holds unchanged is not decoyed.
    def edited_secret
      File.write(env_local, "COMMITTED=1\n")
      commit_all
      File.write(env_local, "#{planted}\n")
    end

    it "keeps an edited tracked secret's blob in the index and HEAD through a commit of everything" do
      edited_secret
      blob = git("ls-files", "-s", ".env.local")

      committed = run("git add -A && git -c user.name=a -c user.email=a@b commit -qm x; true")

      expect(committed.stdout + committed.stderr).not_to include(canary)
      expect(git("ls-files", "-s", ".env.local")).to eq(blob)
      expect(git("ls-tree", "HEAD", ".env.local")).to include(blob.split[1])
      expect(host_status).to eq(" M .env.local\n")
    end

    it "prints nothing of an edited tracked secret from git status or git diff" do
      edited_secret

      shown = ["git status --porcelain", "git diff"].map { run(_1) }

      expect(shown.flat_map { [_1.stdout, _1.stderr] }.join).not_to include(".env.local", canary, "COMMITTED")
    end

    it "names no branch switch after a commit that took a decoy in past the filter" do
      edited_secret

      capture = run("git -c filter.laindecoy0.clean=cat -c user.name=a -c user.email=a@b commit -qam x; true")

      expect(capture.stderr).to include("holds the empty file or decoy this call read for .env.local")
      expect(capture.stderr).not_to include("The switch from")
    end

    it "filters a tracked secret whose name an attributes line spells only quoted, and names no switch" do
      pem = File.join(@root, "keys", "my server.pem")
      FileUtils.mkdir_p(File.dirname(pem))
      File.write(pem, "COMMITTED=1\n")
      commit_all
      File.write(pem, "#{canary}\n")
      blob = git("ls-files", "-s", "keys/my server.pem")

      capture = run("cat 'keys/my server.pem'; git status --porcelain; git -c user.name=a -c user.email=a@b " \
                    "commit -qam x; true")

      expect(capture.stdout + capture.stderr).not_to include(canary, "M \"keys/my server.pem\"", "The switch from")
      expect(git("ls-files", "-s", "keys/my server.pem")).to eq(blob)
    end

    it "takes an untracked secret the call staged back out, and names the commit that holds its decoy" do
      File.write(env_local, "#{canary}\n")
      git("add", "README")
      commit("-m", "readme")

      capture = run("git add -A && git -c user.name=a -c user.email=a@b commit -qm x")

      head = git("rev-parse", "HEAD").chomp
      expect(capture.stderr).to include("lain took .env.local back out of git's index")
      expect(capture.stderr).to include("Commit #{head} holds the empty file or decoy this call read for .env.local")
      expect(git("ls-files", ".env.local")).to eq("")
      expect(File.read(env_local)).to eq("#{canary}\n")
    end

    it "tells a branch switch that could not rewrite an edited tracked secret, naming it with no command" do
      File.write(env_local, "main bytes\n")
      commit_all
      git("checkout", "-q", "-b", "other")
      File.write(env_local, "other bytes\n")
      commit_all("other")
      git("checkout", "-q", "main")
      File.write(env_local, "main edits\n")

      capture = run("git checkout -q other")

      expect(capture.stderr).to include(".env.local is a secret file the sandbox shows as a decoy")
      expect(capture.stderr).to include("The switch from main to other changed .env.local")
      expect(capture.stderr).not_to include("checkout other --")
      expect(File.read(env_local)).to eq("main edits\n")
      expect(git("symbolic-ref", "--short", "HEAD").chomp).to eq("other")
    end
  end
end
