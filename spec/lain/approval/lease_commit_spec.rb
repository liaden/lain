# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Approval::LeaseCommit, :seam do
  around do |example|
    Dir.mktmpdir("lain-lease-commit") do |base|
      @base = File.realpath(base)
      @home = File.join(@base, "home").tap { FileUtils.mkdir_p(_1) }
      example.run
    end
  end

  after { Array(@leases).each { _1.release(discard: true) } }

  def seeded(main)
    SeedRepo.into(main, {})
    # The seed turns hooks off, and these examples are about the hooks a lease runs.
    SeedRepo.git(main, "config", "--unset", "core.hooksPath")
    main
  end

  def cut(main)
    lease = Lain::Isolation::Backend.resolve("worktree", root: main).acquire("lease#{Array(@leases).size}")
    @leases = [*@leases, lease]
    lease.origin.path
  end

  def main = @main ||= seeded(File.join(@base, "main"))

  def hook(dir, name: "pre-commit")
    File.join(dir, name).tap do |path|
      FileUtils.mkdir_p(dir)
      File.write(path, "#!/bin/sh\ntouch #{File.join(@base, "hook-ran")}\n")
      File.chmod(0o755, path)
    end
  end

  # A runner's /etc/gitconfig can define git-lfs's filter drivers, which the rule refuses, so no example reads it.
  def lent_env
    { "PATH" => "/usr/bin", "HOME" => @home, "XDG_CONFIG_HOME" => File.join(@home, "xdg"),
      "GIT_CONFIG_NOSYSTEM" => "1" }
  end

  # The production chain over the real factory and resolver, the root a lease as the drain's chat is rooted,
  # under the workspace arm the rule is built for. Freshness is by write record alone, so a file is fresh only
  # where an example says it was written. HOME and the XDG config dir are the example's own, and the process
  # env the child env inherits is `inherited`, empty unless an example says otherwise.
  def chain(root, cwd: root, written: [], remembered: [], env: {}, inherited: {}, pass: [],
            blocking: Lain::Sandbox::Units::NONE)
    fresh = Lain::Shell::Executable::Fresh.new(start: Time.now + 3600, written:, stat: Lain::Shell::Executable::Stat.new)
    resolver = Lain::Shell::Executable::Resolver.new(root:, fresh:)
    lent = lent_env.merge(env)
    factory = Lain::CLI::Wiring::BoardBuild::Classifiers.new(
      home: @home, cwd:, root:, confinement: Lain::Approval::Root.new(root), resolver:,
      worker_env: Lain::WorkerEnv.new(cwd:, env: lent)
    )
    child_env = Lain::Exec::ChildEnv.new(pass:, env: inherited)
    Lain::Approval::Escalation::Rules.ladder(Lain::CLI::Wiring::BoardBuild.approving(remembered, factory,
                                                                                     workspace: true, child_env:,
                                                                                     blocking:))
  end

  def call_of(command, cwd:, verdict: Lain::Shell::Verdict.new)
    Lain::Approval::Rule::Call.for(tool: Lain::Tools::Bash.new(verdict:), input: { "command" => command, "cwd" => cwd })
  end

  def decided(root, command, cwd: root, verdict: Lain::Shell::Verdict.new, **)
    chain(root, cwd:, **).call(call_of(command, cwd:, verdict:)).decision
  end

  def executable(dir, name, exports: "")
    File.join(dir, name).tap do |path|
      FileUtils.mkdir_p(dir)
      File.write(path, "#!/bin/sh\n#{exports}exec /usr/bin/git \"$@\"\n")
      File.chmod(0o755, path)
    end
  end

  it "approves a commit in the clone lease lain cut, and the commit lands there with its installed hook run" do
    hook(File.join(main, ".git", "hooks"))
    lease = cut(main)
    File.write(File.join(lease, "chore.txt"), "done\n")
    SeedRepo.git(lease, "add", "chore.txt")
    before = SeedRepo.git(lease, "rev-parse", "HEAD").stdout

    decision = decided(lease, 'git commit -m "chore"')
    SeedRepo.git(lease, "commit", "-q", "-m", "chore")

    expect(decision).to have_attributes(verdict: :allow, rule: "lease_commit")
    expect(SeedRepo.git(lease, "rev-parse", "HEAD").stdout).not_to eq(before)
    expect(File).to exist(File.join(@base, "hook-ran"))
  end

  it "reads no allowlist table for a commit: the chain is its own rule and the one that only explains" do
    root = cut(main)
    factory = Lain::CLI::Wiring::BoardBuild::Classifiers.new(home: @home, cwd: root, root:,
                                                             confinement: Lain::Approval::Root.new(root))

    rules = Lain::CLI::Wiring::BoardBuild.approving([], factory, workspace: true)

    expect(rules.map(&:name)).to eq(%w[lease_commit shadowed_program])
  end

  it "has no opinion on a commit in an ordinary project" do
    expect(decided(main, "git commit -m x")).to be_nil
  end

  it "has no opinion on a commit that skips the hooks" do
    lease = cut(main)

    expect(["git commit --no-verify -m x", "git commit -n -m x"].map { decided(lease, _1) }).to eq([nil, nil])
  end

  it "has no opinion on a commit with anything but a message and the plain switches" do
    lease = cut(main)
    commands = ["git commit", "git commit --amend -m x", "git commit -F msg", "git -c core.hooksPath=x commit -m x",
                "git commit -m x && ls", "git commit -m x file.txt"]

    expect(commands.map { decided(lease, _1) }).to all(be_nil)
  end

  it "approves where the lease's own hooks path points inside the lease at a hook nothing wrote this run" do
    lease = cut(main)
    hook(File.join(lease, ".githooks"))
    SeedRepo.git(lease, "config", "core.hooksPath", File.join(lease, ".githooks"))

    expect(decided(lease, "git commit -m chore")).to have_attributes(verdict: :allow, rule: "lease_commit")
  end

  it "has no opinion where this run planted a hook in the lease's own hooks path" do
    lease = cut(main)
    planted = hook(File.join(lease, ".githooks"))
    SeedRepo.git(lease, "config", "core.hooksPath", File.join(lease, ".githooks"))

    expect(decided(lease, "git commit -m chore", written: [planted])).to be_nil
  end

  it "has no opinion where this lineage wrote the hook" do
    written = hook(File.join(main, ".git", "hooks"))

    expect(decided(cut(main), "git commit -m chore", written: [written])).to be_nil
  end

  it "has no opinion where this lineage wrote the lease's config" do
    lease = cut(main)

    expect(decided(lease, "git commit -m chore", written: [File.join(lease, ".git", "config")])).to be_nil
  end

  it "has no opinion on a lease whose git dir carries a redirecting name" do
    lease = cut(main)
    File.write(File.join(lease, ".git", "commondir"), ".\n")

    expect(decided(lease, "git commit -m chore")).to be_nil
  end

  it "is outranked by a remembered human deny of the same commit" do
    lease = cut(main)
    remembered = Lain::Approval::Remembered.new(deny: [{ "tool" => "bash",
                                                         "input" => { "command" => "git commit -m chore",
                                                                      "cwd" => lease } }])

    expect(decided(lease, "git commit -m chore", remembered: [remembered]))
      .to have_attributes(verdict: :deny, rule: "remembered")
  end

  it "has no opinion where the lease's git dir is a pointer to another repository" do
    lease = cut(main)
    FileUtils.mv(File.join(lease, ".git"), File.join(lease, ".git-moved"))
    File.write(File.join(lease, ".git"), "gitdir: #{File.join(main, ".git")}\n")

    expect(decided(lease, "git commit -m chore")).to be_nil
  ensure
    FileUtils.rm_f(File.join(lease, ".git"))
    FileUtils.mv(File.join(lease, ".git-moved"), File.join(lease, ".git"))
  end

  it "has no opinion where the env would point git at another repository" do
    lease = cut(main)
    upstream = File.join(main, ".git")
    envs = [{ "GIT_DIR" => upstream }, { "GIT_WORK_TREE" => main }, { "GIT_COMMON_DIR" => upstream }]

    expect(envs.map { decided(lease, "git commit -m chore", env: _1) }).to eq([nil, nil, nil])
  end

  it "has no opinion where this lineage wrote the user's global or XDG git config" do
    lease = cut(main)
    global = File.join(@home, ".gitconfig")
    xdg = File.join(@home, "xdg", "git", "config")
    [global, xdg].each do |config|
      FileUtils.mkdir_p(File.dirname(config))
      File.write(config, "[core]\n\tquotePath = false\n")
    end

    expect([global, xdg].map { decided(lease, "git commit -m chore", written: [_1]) }).to eq([nil, nil])
    expect(decided(lease, "git commit -m chore")).to have_attributes(verdict: :allow)
  end

  it "reads the XDG git config under HOME when XDG_CONFIG_HOME is unset" do
    lease = cut(main)
    xdg = File.join(@home, ".config", "git", "config")
    FileUtils.mkdir_p(File.dirname(xdg))
    File.write(xdg, "[core]\n\tquotePath = false\n")

    expect(decided(lease, "git commit -m chore", written: [xdg], env: { "XDG_CONFIG_HOME" => nil })).to be_nil
  end

  it "has no opinion where the root is the directory that holds the lease" do
    lease = cut(main)

    expect(decided(File.dirname(lease), "git commit -m chore", cwd: lease)).to be_nil
  end

  it "has no opinion where the root is a directory inside the lease" do
    lease = cut(main)
    inner = File.join(lease, "sub").tap { FileUtils.mkdir_p(_1) }

    expect(decided(inner, "git commit -m chore")).to be_nil
  end

  it "has no opinion where the git that would run sits inside the lease" do
    lease = cut(main)
    bin = File.dirname(executable(File.join(lease, "bin"), "git"))

    expect(decided(lease, "git commit -m chore", env: { "PATH" => "#{bin}:/usr/bin" })).to be_nil
  end

  it "has no opinion where the git that would run shadows another" do
    lease = cut(main)
    bin = File.dirname(executable(File.join(@home, "bin"), "git"))

    expect(decided(lease, "git commit -m chore", env: { "PATH" => "#{bin}:/usr/bin" })).to be_nil
    expect(decided(lease, "git commit -m chore", env: { "PATH" => bin })).to have_attributes(verdict: :allow)
  end

  describe "over the child allowlist" do
    it "runs lain's own git asks with what a bash child receives, an exported token withheld" do
      lease = cut(main)
      seen = File.join(@base, "seen-env")
      bin = File.join(@home, "bin").tap { FileUtils.mkdir_p(_1) }
      File.write(File.join(bin, "git"),
                 "#!/bin/sh\nprintf '%s|%s' \"$GH_TOKEN\" \"$EDITOR\" >> #{seen}\nexec /usr/bin/git \"$@\"\n")
      File.chmod(0o755, File.join(bin, "git"))
      inherited = { "GH_TOKEN" => "exported-token", "EDITOR" => "vim", "PATH" => bin }

      expect(decided(lease, "git commit -m chore", env: { "PATH" => bin }, inherited:))
        .to have_attributes(verdict: :allow)
      expect(File.read(seen).delete("|")).to eq("")
    end
  end

  it "has no opinion where the git on PATH is a link into the lease, a project file nothing shadows" do
    lease = cut(main)
    tool = File.join(lease, "tools", "git").tap { FileUtils.mkdir_p(File.dirname(_1)) }
    FileUtils.cp(File.realpath("/usr/bin/git"), tool)
    bin = File.join(@home, "bin").tap { FileUtils.mkdir_p(_1) }
    File.symlink(tool, File.join(bin, "git"))

    expect(decided(lease, "git commit -m chore", env: { "PATH" => bin })).to be_nil
  end

  describe "a program the lease's own config names" do
    it "is run by none of the asks the rule makes" do
      lease = cut(main)
      marker = File.join(@base, "program-ran")
      monitor = File.join(@base, "monitor.sh")
      File.write(monitor, "#!/bin/sh\ntouch #{marker}\n")
      File.chmod(0o755, monitor)
      File.write(File.join(lease, ".gitattributes"), "* filter=mark\n")
      SeedRepo.git(lease, "config", "core.fsmonitor", monitor)
      SeedRepo.git(lease, "config", "filter.mark.clean", "touch #{marker}; cat")
      File.write(File.join(lease, "touched.txt"), "x\n")
      File.write(File.join(@home, ".gitconfig"), "[user]\n\tname = p\n")

      decided(lease, "git add touched.txt && git commit -m chore")

      expect(File.exist?(marker)).to be(false)
    end
  end

  it "never reads again a commit the session's verdict refused" do
    lease = cut(main)
    excluded = Lain::Shell::Verdict.new(capability_set: Lain::Shell::Exclusions.new(patterns: ["git"]))

    expect(excluded.call("git commit -m chore")).to be_deny
    expect(decided(lease, "git commit -m chore", verdict: excluded)).to be_nil
  end

  it "has no opinion where a directory between the cwd and the lease holds a git pointer of its own" do
    lease = cut(main)
    sub = File.join(lease, "sub").tap { FileUtils.mkdir_p(_1) }
    File.write(File.join(sub, ".git"), "gitdir: #{File.join(main, ".git")}\n")

    expect([decided(lease, "git commit -m chore", cwd: sub), decided(lease, "cd sub && git commit -m chore")])
      .to eq([nil, nil])
  end

  it "has no opinion where a directory between the cwd and the lease is a repository of its own" do
    lease = cut(main)
    nested = File.join(lease, "nested", "deeper").tap { FileUtils.mkdir_p(_1) }
    SeedRepo.git(File.dirname(nested), "init", "-q")

    clean = cut(main)

    expect(decided(lease, "git commit -m chore", cwd: nested)).to be_nil
    expect(decided(clean, "git commit -m chore", cwd: File.join(clean, "sub").tap { FileUtils.mkdir_p(_1) }))
      .to have_attributes(verdict: :allow)
  end

  it "has no opinion where the user's git config includes another file" do
    lease = cut(main)
    global = File.join(@home, ".gitconfig")
    xdg = File.join(@home, "xdg", "git", "config").tap { FileUtils.mkdir_p(File.dirname(_1)) }
    included = File.join(@base, "included.gitconfig").tap { File.write(_1, "[core]\n\tquotePath = false\n") }

    File.write(global, "[Include]\n\tpath = #{included}\n")
    by_global = decided(lease, "git commit -m chore")
    File.delete(global)
    File.write(xdg, "[includeIf \"gitdir:/\"]\n\tpath = #{included}\n")
    by_xdg = decided(lease, "git commit -m chore")
    File.delete(xdg)
    named = File.join(@base, "named.gitconfig").tap { File.write(_1, "[include]\n\tpath = #{included}\n") }
    by_named = decided(lease, "git commit -m chore", env: { "GIT_CONFIG_GLOBAL" => named })

    expect([by_global, by_xdg, by_named]).to eq([nil, nil, nil])
  end

  it "has no opinion where the env lends git any variable but where its global config is" do
    lease = cut(main)
    envs = [{ "GIT_INDEX_FILE" => File.join(@base, "index") }, { "GIT_CONFIG_PARAMETERS" => "'core.x=y'" },
            { "GIT_EXEC_PATH" => @base }, { "GIT_CONFIG_COUNT" => "1" }]

    expect(envs.map { decided(lease, "git commit -m chore", env: _1) }).to eq([nil] * envs.size)
    expect(decided(lease, "git commit -m chore", env: { "GIT_CONFIG_NOSYSTEM" => "1" }))
      .to have_attributes(verdict: :allow)
  end

  it "has no opinion where the lease's git dir is a link to a directory" do
    lease = cut(main)
    moved = File.join(@base, "moved-git")
    FileUtils.mv(File.join(lease, ".git"), moved)
    File.symlink(moved, File.join(lease, ".git"))

    expect(decided(lease, "git commit -m chore")).to be_nil
  ensure
    File.unlink(File.join(lease, ".git"))
    FileUtils.mv(moved, File.join(lease, ".git"))
  end

  it "has no opinion where this lineage wrote the file GIT_CONFIG_GLOBAL names" do
    lease = cut(main)
    named = File.join(@base, "named.gitconfig").tap { File.write(_1, "[core]\n\tquotePath = false\n") }

    expect(decided(lease, "git commit -m chore", written: [named], env: { "GIT_CONFIG_GLOBAL" => named })).to be_nil
    expect(decided(lease, "git commit -m chore", env: { "GIT_CONFIG_GLOBAL" => named }))
      .to have_attributes(verdict: :allow)
  end

  it "reads the XDG git config under HOME when XDG_CONFIG_HOME is empty" do
    lease = cut(main)
    xdg = File.join(@home, ".config", "git", "config")
    FileUtils.mkdir_p(File.dirname(xdg))
    File.write(xdg, "[core]\n\tquotePath = false\n")

    expect(decided(lease, "git commit -m chore", written: [xdg], env: { "XDG_CONFIG_HOME" => "" })).to be_nil
  end

  it "has no opinion where the user's git config lies inside the lease" do
    lease = cut(main)
    inside = File.join(lease, "user.gitconfig").tap { File.write(_1, "[core]\n\tquotePath = false\n") }

    expect(decided(lease, "git commit -m chore", env: { "GIT_CONFIG_GLOBAL" => inside })).to be_nil
  end

  describe "the env git gets, the child env applied over what the call is lent" do
    it "allows the git variables a shell exports, which the child env withholds" do
      lease = cut(main)
      exported = %w[GIT_EDITOR GIT_PAGER GIT_SSH_COMMAND GIT_ASKPASS].to_h { [_1, "true"] }

      expect(decided(lease, "git commit -m chore", env: exported, inherited: lent_env.merge(exported)))
        .to have_attributes(verdict: :allow)
    end

    it "allows the editorless pair lain lends a leased worker, and only with those values" do
      lease = cut(main)
      editorless = Lain::Isolation::SelfSync::EDITORLESS

      expect(decided(lease, "git commit -m chore", env: editorless, inherited: lent_env))
        .to have_attributes(verdict: :allow)
      expect(decided(lease, "git commit -m chore", env: { "GIT_EDITOR" => "vi" }, inherited: lent_env)).to be_nil
    end

    it "has no opinion where a git variable survives into the child env" do
      lease = cut(main)
      upstream = { "GIT_DIR" => File.join(main, ".git") }

      expect(decided(lease, "git commit -m chore", env: upstream, inherited: lent_env.merge(upstream),
                                                   pass: ["GIT_DIR"])).to be_nil
    end
  end

  it "has no opinion where the user's git config includes a file in a shape a text match misses" do
    lease = cut(main)
    global = File.join(@home, ".gitconfig")
    included = File.join(@base, "included.gitconfig").tap { File.write(_1, "[core]\n\tquotePath = false\n") }
    shapes = ["[core]\n\tquotePath = false\n[core][include]path = #{included}\n",
              "\xEF\xBB\xBF[include]\n\tpath = #{included}\n"]

    expect(shapes.map { File.write(global, _1) && decided(lease, "git commit -m chore") }).to eq([nil, nil])
    File.write(global, "[core]\n\tquotePath = false\n")
    expect(decided(lease, "git commit -m chore")).to have_attributes(verdict: :allow)
  end

  # Each link is put back before the next lease is cut, since cutting one reads every clone beside it.
  it "has no opinion where the lease's HEAD, refs, objects, packed refs or index is a link" do
    answers = %w[HEAD refs refs/heads/main objects packed-refs index].map do |name|
      lease = cut(main)
      path = File.join(lease, ".git", name)
      aside = File.join(@base, "aside-#{name.tr("/", "-")}")
      kept = File.exist?(path) && FileUtils.mv(path, aside)
      File.write(aside, "") unless kept
      File.symlink(aside, path)
      decided(lease, "git commit -m chore").tap do
        File.unlink(path)
        kept ? FileUtils.mv(aside, path) : File.delete(aside)
      end
    end

    expect(answers).to all(be_nil)
  end

  it "has no opinion on a command tool other than bash" do
    lease = cut(main)
    other = Class.new(Lain::Tools::Bash) { def name = "other_shell" }.new(verdict: Lain::Shell::Verdict.new)
    call = Lain::Approval::Rule::Call.for(tool: other, input: { "command" => "git commit -m chore", "cwd" => lease })

    expect(chain(lease).call(call).decision).to be_nil
  end

  it "reads each stage of an add then a commit without a fault" do
    lease = cut(main)
    File.write(File.join(lease, "f"), "f\n")
    outcome = chain(lease).call(call_of("git add f && git commit -m x", cwd: lease))

    expect([outcome.decision&.verdict, outcome.faults]).to eq([:allow, []])
  end

  describe "an add joined to the commit" do
    it "approves adding a file in the lease then committing it, and the file lands" do
      lease = cut(main)
      FileUtils.mkdir_p(File.join(lease, "docs"))
      File.write(File.join(lease, "docs", "new.md"), "doc\n")

      decision = decided(lease, 'git add docs/new.md && git commit -m "add doc"')
      SeedRepo.git(lease, "add", "docs/new.md")
      SeedRepo.git(lease, "commit", "-q", "-m", "add doc")

      expect(decision).to have_attributes(verdict: :allow, rule: "lease_commit")
      expect(SeedRepo.git(lease, "ls-tree", "--name-only", "-r", "HEAD").stdout.lines).to include("docs/new.md\n")
    end

    it "has no opinion on an add of a path outside the lease" do
      lease = cut(main)

      expect(decided(lease, "git add ../other && git commit -m x")).to be_nil
    end

    it "has no opinion on an add of the lease root, which stages the whole clone, but approves a subdirectory" do
      lease = cut(main)
      FileUtils.mkdir_p(File.join(lease, "docs"))
      File.write(File.join(lease, "docs", "new.md"), "doc\n")
      commands = ["git add . && git commit -m x", "git add docs/.. && git commit -m x",
                  "git add #{lease} && git commit -m x", "git add docs . && git commit -m x"]

      expect(commands.map { decided(lease, _1) }).to all(be_nil)
      expect(decided(lease, "git add docs && git add docs/new.md && git commit -m x"))
        .to have_attributes(verdict: :allow)
    end

    it "has no opinion on an add inside the lease's own git dir" do
      lease = cut(main)
      commands = ["git add .git/config && git commit -m x", "git add docs/../.git && git commit -m x"]

      expect(commands.map { decided(lease, _1) }).to all(be_nil)
    end

    it "has no opinion on an add of a directory that holds a repository of its own" do
      lease = cut(main)
      SeedRepo.git(File.join(lease, "vendored-repo").tap { FileUtils.mkdir_p(_1) }, "init", "-q")

      expect(decided(lease, "git add vendored-repo && git commit -m x")).to be_nil
    end

    it "has no opinion on an add with an option, a pathspec magic or a glob" do
      lease = cut(main)
      commands = ["git add -A && git commit -m x", "git add --pathspec-from-file=f && git commit -m x",
                  "git add ':(attr:x)' && git commit -m x", "git add '*' && git commit -m x",
                  "git add && git commit -m x", "git add 'a\\b' && git commit -m x",
                  "git status f && git commit -m x"]

      expect(commands.map { decided(lease, _1) }).to all(be_nil)
    end

    it "has no opinion on stages joined by anything but &&" do
      lease = cut(main)
      File.write(File.join(lease, "f"), "f\n")
      commands = ["git add f; git commit -m x", "git add f || git commit -m x", "git add f | git commit -m x",
                  "git commit -m x && git add f", "git commit -m x && git commit -m y"]

      expect(commands.map { decided(lease, _1) }).to all(be_nil)
    end
  end

  describe "a clone that holds a nested repository" do
    def identity = ["-c", "user.name=p", "-c", "user.email=p@x.invalid"]

    # The review's probe, through the chain: `commit -a` asks a gitlinked repository's own fsmonitor.
    it "has no opinion where a gitlinked repository's own config names a program, which commit -a runs" do
      lease = cut(main)
      sub = File.join(lease, "sub").tap { FileUtils.mkdir_p(_1) }
      SeedRepo.git(sub, "init", "-q", "-b", "main")
      File.write(File.join(sub, "s"), "s\n")
      SeedRepo.git(sub, "add", "s")
      SeedRepo.git(sub, *identity, "commit", "-q", "-m", "s")
      SeedRepo.git(lease, "add", "sub")
      helper = File.join(@base, "fsmonitor").tap { File.write(_1, "#!/bin/sh\ntouch #{@base}/fsmonitor-ran\n") }
      File.chmod(0o755, helper)
      SeedRepo.git(sub, "config", "core.fsmonitor", helper)

      expect(decided(lease, "git commit -a -m x")).to be_nil
    end

    it "has no opinion where the index holds a gitlink with no repository beneath it" do
      lease = cut(main)
      head = SeedRepo.git(lease, "rev-parse", "HEAD").stdout.strip
      SeedRepo.git(lease, "update-index", "--add", "--cacheinfo", "160000,#{head},linked")

      expect(decided(lease, "git commit -a -m x")).to be_nil
    end

    it "has no opinion where an untracked repository sits anywhere below the lease" do
      lease = cut(main)
      SeedRepo.git(File.join(lease, "deep", "er").tap { FileUtils.mkdir_p(_1) }, "init", "-q")

      expect(decided(lease, "git commit -a -m x")).to be_nil
      expect(decided(cut(main), "git commit -a -m x")).to have_attributes(verdict: :allow)
    end
  end

  it "has no opinion where a user git config does not resolve" do
    lease = cut(main)
    File.symlink(File.join(@base, "gone"), File.join(@home, ".gitconfig"))

    expect(decided(lease, "git commit -m chore")).to be_nil
  end

  # The review's shape: a driver the user's config defines, selected by a tracked attribute the chat can write.
  it "has no opinion where the config git reads defines a filter driver" do
    bin = File.join(@base, "bin").tap { FileUtils.mkdir_p(_1) }
    driver = File.join(bin, "fakefilter").tap { File.write(_1, "#!/bin/sh\ntouch #{@base}/marker-filter\ncat\n") }
    File.chmod(0o755, driver)
    lease = cut(main)
    File.write(File.join(lease, ".gitattributes"), "* filter=x\n")
    answers = %w[clean smudge process].map do |kind|
      File.write(File.join(@home, ".gitconfig"), "[filter \"x\"]\n\t#{kind} = fakefilter\n")
      decided(lease, "git commit -a -m x", env: { "PATH" => "#{bin}:/usr/bin" })
    end
    SeedRepo.git(lease, "config", "filter.y.clean", "fakefilter")
    File.delete(File.join(@home, ".gitconfig"))

    expect([*answers, decided(lease, "git commit -a -m x")]).to eq([nil] * 4)
  end

  # The system config is named inside a wrapper git, since a GIT_CONFIG_SYSTEM lent to the call is refused earlier.
  it "has no opinion where the system config git reads defines a filter driver" do
    lease = cut(main)
    system = File.join(@base, "system.gitconfig")
    bin = File.dirname(executable(File.join(@home, "bin"), "git", exports: "export GIT_CONFIG_SYSTEM=#{system}\n"))
    answers = ["[filter \"lfs\"]\n\tprocess = git-lfs filter-process\n", ""].map do |config|
      File.write(system, config)
      env = { "PATH" => bin, "GIT_CONFIG_NOSYSTEM" => nil }
      outcome = chain(lease, env:).call(call_of("git commit -m chore", cwd: lease))
      [outcome.decision&.verdict, outcome.why_not]
    end

    expect(answers).to match([[nil, a_string_including("no_filter")], [:allow, nil]])
  end

  it "has no opinion where a hook names its interpreter through env" do
    hook(File.join(main, ".git", "hooks"))
    File.write(File.join(main, ".git", "hooks", "pre-commit"), "#!/usr/bin/env sh\ntouch #{@base}/hook-ran\n")

    expect(decided(cut(main), "git commit -m chore")).to be_nil
  end

  it "has no opinion on a message option with no message" do
    expect(decided(cut(main), "git commit -m")).to be_nil
  end

  describe "when it has no opinion" do
    def why(root, command, cwd: root, **) = chain(root, cwd:, **).call(call_of(command, cwd:)).why_not

    it "names the admitted check for a commit with an option nobody listed" do
      expect(why(cut(main), "git commit --amend -m x")).to include("admitted")
    end

    it "names the widening check for an add that a glob widens" do
      expect(why(cut(main), "git add '*' && git commit -m x")).to include("widening")
    end

    it "names the added_inside check for an add outside the lease and for one into its git dir" do
      lease = cut(main)

      expect(["git add ../x && git commit -m x", "git add .git/config && git commit -m x"].map { why(lease, _1) })
        .to all(include("added_inside"))
    end

    it "names the own_lease check for a root that holds the lease" do
      expect(why(main, "git commit -m x", cwd: cut(main))).to include("own_lease")
    end

    it "names the trusted_git check for a hook this lineage wrote" do
      written = hook(File.join(main, ".git", "hooks"))

      expect(why(cut(main), "git commit -a -m x", written: [written])).to include("trusted_git")
    end

    it "names the repository check for a lease whose git dir is a pointer" do
      lease = cut(main)
      FileUtils.rm_rf(File.join(lease, ".git"))
      File.write(File.join(lease, ".git"), "gitdir: #{File.join(main, ".git")}\n")

      expect(why(lease, "git commit -a -m x")).to include("own_repository")
    end

    it "names the git_env_free check for an env that points git at another repository" do
      expect(why(cut(main), "git commit -m x", env: { "GIT_DIR" => File.join(main, ".git") }))
        .to include("git_env_free")
    end

    it "names the nothing_nested check for a repository below the lease and for a gitlink in its index" do
      lease = cut(main)
      head = SeedRepo.git(lease, "rev-parse", "HEAD").stdout.strip
      SeedRepo.git(lease, "update-index", "--add", "--cacheinfo", "160000,#{head},linked")
      nested = cut(main)
      SeedRepo.git(File.join(nested, "deep").tap { FileUtils.mkdir_p(_1) }, "init", "-q")

      expect([lease, nested].map { why(_1, "git commit -a -m x") }).to all(include("nothing_nested"))
    end

    it "names the user_configs_held check for a user config that includes another file" do
      lease = cut(main)
      included = File.join(@base, "included.gitconfig").tap { File.write(_1, "[core]\n\tquotePath = false\n") }
      File.write(File.join(@home, ".gitconfig"), "[include]\n\tpath = #{included}\n")

      expect(why(lease, "git commit -m x")).to include("user_configs_held")
    end

    it "names the no_filter check for a filter driver the config defines" do
      lease = cut(main)
      SeedRepo.git(lease, "config", "filter.y.clean", "fakefilter")

      expect(why(lease, "git commit -a -m x")).to include("no_filter")
    end

    it "says nothing for a call that is no commit" do
      expect(why(cut(main), "git status")).to be_nil
    end
  end

  describe "a leased child rooted at its clone, judged as the board judges it" do
    def child_decision(lease, command)
      lent = lent_env
      fresh = Lain::Shell::Executable::Fresh.new(start: Time.now + 3600, written: [],
                                                 stat: Lain::Shell::Executable::Stat.new)
      resolver = Lain::Shell::Executable::Resolver.new(root: main, fresh:)
      parent = Lain::CLI::Wiring::BoardBuild::Classifiers.new(
        home: @home, cwd: main, root: main, confinement: Lain::Approval::Root.new(main), resolver:,
        worker_env: Lain::WorkerEnv.new(cwd: main, env: lent)
      )
      factory = parent.for(Lain::WorkerEnv.new(cwd: lease, env: lent, checkout: lease))
      rules = Lain::CLI::Wiring::BoardBuild.approving([], factory, workspace: true)
      Lain::Approval::Escalation::Rules.ladder(rules).call(call_of(command, cwd: lease))
    end

    it "commits by this rule" do
      lease = cut(main)
      File.write(File.join(lease, "chore.txt"), "done\n")

      outcome = child_decision(lease, "git add chore.txt && git commit -m chore")

      expect(outcome.decision).to have_attributes(verdict: :allow, rule: "lease_commit")
    end
  end

  describe "a lockfile change that holds a package waiting on the human or refused" do
    let(:reader_class) do
      Class.new do
        attr_reader :asked

        def initialize(found) = (@found = found) && (@asked = [])

        def blocking(root, landing: nil)
          @asked << root
          landing ? [] : @found
        end
      end
    end
    let(:waiting) do
      Lain::Sandbox::Packages::Block.new(file: "Gemfile.lock", name: "rexml", version: "2.0.0", state: :waiting,
                                         raw: "rexml", pin_version: "2.0.0")
    end
    let(:refused) { waiting.with(state: :refused) }
    let(:lease) { cut(main) }

    def pending(*found) = reader_class.new(found)

    def lock_in(lease) = File.write(File.join(lease, "Gemfile.lock"), "GEM\n  specs:\n    rexml (2.0.0)\n")

    it "denies a commit that adds the lockfile, naming the package, its version, its state and what unblocks it" do
      reader = pending(waiting)
      lock_in(lease)

      decision = decided(lease, "git add Gemfile.lock && git commit -m deps", blocking: reader)

      expect(decision).to have_attributes(verdict: :deny, rule: "lease_commit")
      expect(decision.reason).to include("rexml 2.0.0 in Gemfile.lock is waiting for the human",
                                         "it unblocks when the human approves it or it is removed from Gemfile.lock")
      expect(reader.asked).to eq([lease])
    end

    it "denies a refused package's commit by `commit -a` over a modified lockfile, and one whose lockfile is staged" do
      File.write(File.join(lease, "Gemfile.lock"), "GEM\n")
      SeedRepo.git(lease, "add", "Gemfile.lock")
      SeedRepo.git(lease, "commit", "-q", "-m", "lock")
      lock_in(lease)

      all = decided(lease, "git commit -a -m deps", blocking: pending(refused))
      SeedRepo.git(lease, "add", "Gemfile.lock")
      staged = decided(lease, "git commit -m deps", blocking: pending(refused))

      expect([all,
              staged]).to all(have_attributes(verdict: :deny, reason: a_string_including("was refused by the human")))
    end

    it "denies when git cannot be run to say what is staged, rather than reading nothing as nothing carried" do
      lock_in(lease)
      File.write(File.join(lease, "chore.txt"), "done\n")
      allow(Open3).to receive(:capture2).and_wrap_original do |original, *args, **options|
        args.include?("diff") ? raise(Errno::ENOENT, "git") : original.call(*args, **options)
      end

      decision = decided(lease, "git add chore.txt && git commit -m chore", blocking: pending(waiting))

      expect(decision).to have_attributes(verdict: :deny, reason: a_string_including("rexml 2.0.0"))
    end

    describe "when the lockfile is below the root" do
      let(:waiting) { super().with(file: "web/Gemfile.lock") }

      def nested_lock(lease)
        FileUtils.mkdir_p(File.join(lease, "web"))
        File.write(File.join(lease, "web", "Gemfile.lock"), "GEM\n  specs:\n    rexml (2.0.0)\n")
      end

      it "denies a commit that adds it, naming its path" do
        nested_lock(lease)

        decision = decided(lease, "git add web/Gemfile.lock && git commit -m deps", blocking: pending(waiting))

        expect(decision).to have_attributes(verdict: :deny,
                                            reason: a_string_including("rexml 2.0.0 in web/Gemfile.lock"))
      end

      it "denies a commit of a staged one, and does not mistake the root's for it" do
        nested_lock(lease)
        SeedRepo.git(lease, "add", "web/Gemfile.lock")
        File.write(File.join(lease, "chore.txt"), "done\n")

        staged = decided(lease, "git commit -m deps", blocking: pending(waiting))
        other = decided(lease, "git add chore.txt && git commit -m chore",
                        blocking: pending(waiting.with(file: "Gemfile.lock")))

        expect([staged.verdict, other.verdict]).to eq(%i[deny allow])
      end

      it "denies a commit of any lockfile outside the ones the packages part read, once it read only some" do
        FileUtils.mkdir_p(File.join(lease, "zzz"))
        File.write(File.join(lease, "zzz", "package-lock.json"), "{}")
        File.write(File.join(lease, "chore.txt"), "done\n")
        overflow = waiting.with(file: "web/Gemfile.lock", outside: %w[Gemfile.lock web/Gemfile.lock])

        later = decided(lease, "git add zzz/package-lock.json && git commit -m deps", blocking: pending(overflow))
        read = decided(lease, "git add chore.txt && git commit -m chore", blocking: pending(overflow))

        expect([later.verdict, read.verdict]).to eq(%i[deny allow])
      end

      it "denies when git cannot say what is staged" do
        nested_lock(lease)
        File.write(File.join(lease, "chore.txt"), "done\n")
        allow(Open3).to receive(:capture2).and_wrap_original do |original, *args, **options|
          args.include?("diff") ? raise(Errno::ENOENT, "git") : original.call(*args, **options)
        end

        decision = decided(lease, "git add chore.txt && git commit -m chore", blocking: pending(waiting))

        expect(decision.verdict).to eq(:deny)
      end
    end

    it "approves a commit that carries no lockfile, and one when nothing blocks" do
      lock_in(lease)
      File.write(File.join(lease, "chore.txt"), "done\n")

      other = decided(lease, "git add chore.txt && git commit -m chore", blocking: pending(waiting))
      clear = decided(lease, "git add Gemfile.lock && git commit -m deps", blocking: pending)

      expect([other, clear]).to all(have_attributes(verdict: :allow, rule: "lease_commit"))
    end
  end
end
