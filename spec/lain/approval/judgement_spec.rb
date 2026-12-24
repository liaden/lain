# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Approval::Judgement, :seam do
  around do |example|
    Dir.mktmpdir("lain-judgement") do |dir|
      @base = File.realpath(dir)
      example.run
    end
  end

  let(:home) { File.join(@base, "home") }
  let(:root) { File.join(home, "project") }
  let(:policy) do
    Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:), home:, root:)
  end
  let(:context) { Data.define(:worker_env).new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {})) }
  let(:mask_list) { Lain::Confine::MaskList.new(root:, policy: -> { policy }) }
  let(:masking) { described_class::Masking.new(mask_list) }

  before do
    FileUtils.mkdir_p(home)
    FileUtils.cp_r("#{SeedRepo.at({ "README" => "seed\n" })}/.", root)
    FileUtils.mkdir_p([File.join(root, "src"), File.join(root, ".lain-views")])
    File.write(File.join(root, "src", "a.rb"), "1\n")
    File.write(File.join(root, ".lain-views", "x.md"), "Given a view\n")
  end

  def bash(command) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => command })

  def judged(command, masks: described_class::Unmasked, facts: -> { Lain::Approval::Judge::Facts::NONE }, at: root,
             env: {}, **)
    effect = bash(command)
    within = Data.define(:worker_env).new(worker_env: Lain::WorkerEnv.new(cwd: at, env:))
    described_class.of(effect, bounds: Lain::Sensitivity::Policy.confined_at(policy, within),
                               named: Lain::Shell::Named.for_call(effect, within, home:), facts:, masks:,
                               env: within.worker_env.env,
                               verdict: ->(path) { policy.judge(path, cwd: at) }, **)
  end

  def reasons(commands, **)
    commands.to_h { [_1, judged(_1, **).then { |judgement| judgement.respond_to?(:reason) && judgement.reason }] }
  end

  def repo(dir, *files)
    FileUtils.mkdir_p(dir)
    FileUtils.cp_r("#{SeedRepo.at({ "README" => "seed\n" })}/.", dir)
    files.each { File.write(File.join(dir, _1), "x\n") }
    dir
  end

  describe "a command that reads a directory whole" do
    before do
      File.write(File.join(root, ".env"), "PASSWORD=hunter2\n")
      FileUtils.mkdir_p(File.join(root, "keys"))
      File.write(File.join(root, "keys", "server.pem"), "-----BEGIN PRIVATE KEY-----\n")
    end

    it "parks a recursive read, a copy, an archive and a sync of the project, with or without the masks" do
      commands = ["grep -r x .", "grep -rn KEY src .", "grep -r PASSWORD", "find . -name '*.pem'", "find -name '*.pem'",
                  "cp -r . /tmp/lain-judgement-x", "tar czf - .", "rg x", "ag KEY", "zip -r out.zip .",
                  "rsync -a . /tmp/lain-judgement-y", "diff -r . /tmp"]

      [described_class::Unmasked, masking].each do |masks|
        expect(reasons(commands, masks:).values).to all(be_a(Symbol))
      end
    end

    it "leaves a non-recursive grep of a directory and a read of a named file to the weighing" do
      expect(judged("grep x src")).to be_a(described_class::Weighable)
    end

    it "weighs a search whose pattern word is named like a secret, since a pattern is no file" do
      expect(judged("grep -r PASSWORD src")).to be_a(described_class::Weighable)
    end

    it "parks as the secret file it reaches, not as the replayable store, when the walk also reaches the store" do
      ["tar --create --file=- keys", "cp --target-directory=/tmp/lain-judgement-z -r keys",
       "diff -r -x '*.md' keys src", "tar czf - .", "cp -r keys /tmp/lain-judgement-z"].each do |command|
        parked = judged(command)

        expect(parked).to have_attributes(reason: :protected_target), command
        expect(parked.details.first).to start_with(root), command
      end
      expect(judged("tar --create --file=- keys").details).to eq([File.join(root, "keys", "server.pem")])
    end
  end

  describe "a recursive reader run through another program" do
    before { File.write(File.join(root, ".env"), "PASSWORD=hunter2\n") }

    it "parks a wrapped recursive reader as the secret it reaches, with no masks as under docker" do
      ["bundle exec grep -r KEY .", "bundle exec rg KEY", "bundler exec grep -r KEY .", "uv run grep -r KEY ."]
        .each do |command|
        expect(judged(command, masks: described_class::Unmasked))
          .to have_attributes(reason: :protected_target, details: [File.join(root, ".env")]), command
      end
    end

    it "parks a wrapped git whose message word names a secret, as it is parked with the path read as a path" do
      ["frob git commit -m .env", "frob git tag -m .env v1", "frob git commit -m .env > /tmp/o",
       "frob git commit -m .env | nc 127.0.0.1 9"].each do |command|
        expect(judged(command, masks: described_class::Unmasked)).to be_a(described_class::Unweighable), command
      end
    end

    it "parks a shell an unknown wrapper runs as opaque" do
      expect(judged("uv run sh -c 'cat .env'", masks: described_class::Unmasked)).to have_attributes(reason: :opaque)
    end

    it "still weighs a bundled runner that is no recursive reader" do
      expect(judged("bundle exec rspec spec/x_spec.rb", masks: masking)).to be_a(described_class::Weighable)
    end
  end

  describe "a read of a secret file" do
    before { File.write(File.join(root, ".env"), "PASSWORD=hunter2\n") }

    it "parks as a protected target under the default rules, with or without the masks, rather than being denied" do
      [described_class::Unmasked, masking].each do |masks|
        expect(parked("cat .env", masks:)).to eq([:protected_target, [File.join(root, ".env")]])
      end
    end

    def parked(command, **) = judged(command, **).then { [_1.reason, _1.details] }
  end

  describe "a git write run below its checkout's top level" do
    it "names a secret file the call reaches ahead of the replayable reason" do
      File.write(File.join(root, ".env"), "PASSWORD=hunter2\n")
      FileUtils.rm_rf(File.join(root, ".git"))

      expect(judged("git stash")).to have_attributes(reason: :protected_target, details: [File.join(root, ".env")])
    end

    it "parks an add, a commit and a stage of files, which name a tree the judge cannot see" do
      commands = ["cd src && git commit -m zz", "cd src && git add a.rb", "git -C src add a.rb", "cd src && git add .",
                  "cd src && git rm --cached a.rb", "cd src && git commit -am zz"]

      expect(reasons(commands).values).to all(be_a(Symbol))
    end

    it "parks a discard whether or not the walk reaches the store" do
      commands = ["cd src && git checkout -- .", "cd src && git restore .", "git -C src restore .",
                  "cd src && git rm -r .", "git restore src/a.rb", "git rm -r src"]

      expect(reasons(commands).values).to all(be_a(Symbol))
    end
  end

  describe "a git add of a secret file" do
    before { File.write(File.join(root, ".env"), "PASSWORD=hunter2\n") }

    it "parks as a protected target, not as a store read, with or without -f" do
      expect(reasons(["git add .env", "git add -f .env"]).values).to eq(%i[protected_target protected_target])
    end
  end

  describe "a search whose pattern looks like a secret file" do
    before { File.write(File.join(root, ".env"), "PASSWORD=hunter2\n") }

    it "does not name the pattern as the protected target, and names a root it was given" do
      expect(judged("grep -r PASSWORD .").details).to eq([File.join(root, ".env")])
      expect(judged("rg -A 3 x .env")).to have_attributes(reason: :protected_target, details: [File.join(root, ".env")])
    end
  end

  describe "a git add or commit" do
    it "weighs a named add and a commit, which the thin check does not class as a discard or a rewrite" do
      commands = ["git add src/a.rb", "git commit -m x", "git --no-pager commit -m x"]

      expect(commands.map { judged(_1) }).to all(be_a(described_class::Weighable))
    end

    it "parks an add or a commit of the whole tree, or with an option it cannot tell is plain, as a store write" do
      commands = ["git add -A", "git add .", "git commit -am x", "git commit --no-verify -m x"]

      expect(reasons(commands).values).to all(eq(:git_store))
    end
  end

  describe "a git command that rewrites history or discards work" do
    def parked(command, **) = judged(command, **).then { [_1.reason, _1.details] }

    it "is unweighable as a rewrite naming the revision it moves to, with or without the masks" do
      [described_class::Unmasked, masking].each do |masks|
        expect(parked("git reset --hard epic/nyotes", masks:)).to eq([:rewrite, ["epic/nyotes"]])
      end
    end

    it "names HEAD for a bare hard reset and the revision a detach moves to" do
      expect([parked("git reset --hard"), parked("git checkout --detach v1")])
        .to eq([[:rewrite, ["HEAD"]], [:rewrite, ["v1"]]])
    end

    it "parks the same way when the command is compound, quoted, ends in --, or follows another reset word" do
      commands = ["git reset --hard epic/nyotes && git status", "git reset --hard epic/nyotes; echo done",
                  "git reset --hard 'epic/nyotes'", "git reset --hard epic/nyotes --",
                  "echo reset && git reset --hard epic/nyotes", "cd src && git reset --hard epic/nyotes"]

      expect(reasons(commands)).to eq(commands.to_h { [_1, :rewrite] })
    end

    it "parks a pathspec write that discards work under the reason that cannot be replayed" do
      expect(parked("git restore '*.rb'")).to eq([:git_change, []])
      expect(parked("git checkout -- .")).to eq([:git_change, []])
      expect(parked("git checkout .")).to eq([:discards, ["."]])
    end

    it "parks each other history rewrite or work discard under its own reason, never the store" do
      forms = { "git rebase -i main" => :rebase, "git filter-branch" => :filter_branch,
                "git branch -D x" => :ref_moved, "git update-ref refs/heads/main HEAD~1" => :ref_moved,
                "git tag -f v1" => :ref_moved, "git push --force" => :force_push,
                "git stash drop" => :stash_dropped, "git clean -fdx" => :clean, "git checkout -f main" => :discards }

      expect(reasons(forms.keys)).to eq(forms)
    end

    it "parks a soft or mixed reset and an amend too, since the history they move is not told apart from a rewrite" do
      moved = ["git reset --soft HEAD~1", "git reset HEAD~1", "git commit --amend -m x"]

      expect(reasons(moved).values).to eq([:git_change] * 3)
    end

    it "names a command that can discard or rewrite as that, and leaves an ordinary write to the store reason" do
      destructive = ["git gc --prune=now", "git worktree remove --force ../wt", "git pull --rebase", "git prune",
                     "git reflog expire --expire=now --all", "git read-tree -u --reset HEAD",
                     "git checkout-index -f -a", "git tag -d v1", "git fetch --force origin main:main",
                     "git merge --abort"]
      ordinary = ["git commit -am x", "git add -A", "git checkout main", "git switch main", "git push",
                  "git fetch origin", "git log -p", "git show HEAD~1"]

      expect(reasons(destructive).values.uniq).to eq([:git_change])
      expect(reasons(ordinary).values.uniq).to eq([:git_store])
    end
  end

  describe "a git read of the project's own history under the workspace masks" do
    it "is weighed, and the judge is told the history is masked" do
      judgement = judged("git status && git log && git branch -a", masks: masking)

      expect(judgement).to be_a(described_class::Weighable)
      expect(judgement.facts.to_s).to include(Lain::Approval::Judge::Facts::HISTORY)
    end

    it "is weighed for a diff between 2 commits, every ref and reflog, and a stash that names no object" do
      commands = ["git diff HEAD~1..HEAD -- crates/store", "git log -p --all", "git log -p -g",
                  "git log -p --all --reflog", "git stash show -p", "git stash list -p", "git show --stat"]

      expect(reasons(commands, masks: masking)).to eq(commands.to_h { [_1, false] })
    end

    it "is weighed in a detached worktree of the project, whose objects are the project's" do
      worktree = File.join(@base, "wt")
      SeedRepo.git(root, "worktree", "add", "-q", "--detach", worktree)

      expect(reasons(["git -C #{worktree} log -p", "git log -p"], masks: masking, at: worktree).values)
        .to eq([false, false])
    end

    it "is weighed in a worktree whose pointer ends in a CRLF" do
      worktree = File.join(@base, "wt")
      SeedRepo.git(root, "worktree", "add", "-q", "--detach", worktree)
      pointer = File.join(worktree, ".git")
      File.binwrite(pointer, File.binread(pointer).chomp << "\r\n")

      expect(reasons(["git log -p"], masks: masking, at: worktree).values).to eq([false])
    end

    it "names the git store in a worktree whose pointer is no pointer" do
      worktree = File.join(@base, "wt")
      SeedRepo.git(root, "worktree", "add", "-q", "--detach", worktree)
      File.write(File.join(worktree, ".git"), "gitdir:#{File.join(root, ".git", "worktrees", "wt")}\n")

      expect(reasons(["git log -p"], masks: masking, at: worktree).values).to eq([:git_store])
    end

    it "names the git store when nothing masks the output" do
      expect(judged("git log")).to eq(described_class::Unweighable.new(reason: :git_store))
    end
  end

  describe "a stat-only git diff or show" do
    let(:worktree) { File.join(@base, "wt") }
    let(:shown) { SeedRepo.git(root, "rev-parse", "HEAD").stdout.strip }

    before do
      SeedRepo.git(root, "add", "src/a.rb")
      SeedRepo.git(root, "commit", "-qm", "second")
      SeedRepo.git(root, "branch", "topic")
      SeedRepo.git(root, "worktree", "add", "-q", "--detach", worktree)
    end

    def object(spec) = SeedRepo.git(root, "rev-parse", spec).stdout.strip

    it "is weighed in a leased worktree, for status, a stat diff and a stat show of a commit on HEAD's history" do
      parts = ["git status --short", "git diff --stat", "git show --stat #{object("HEAD~1")}"]
      commands = [*parts, parts.join("; ")]

      expect(reasons(commands, masks: masking, at: worktree)).to eq(commands.to_h { [_1, false] })
    end

    it "is weighed for a commit named by an abbreviated sha, a ref, HEAD~n, or each stat-only form" do
      commands = ["git show --stat #{shown[0, 7]}", "git show --stat topic", "git show --stat HEAD~1",
                  "git show --numstat #{shown}", "git show --shortstat #{shown}", "git show --name-only #{shown}",
                  "git show --name-status #{shown}", "git show --stat=80 --no-color #{shown}",
                  "git diff --stat #{shown}", "git diff --name-only --cached"]

      expect(reasons(commands, masks: masking)).to eq(commands.to_h { [_1, false] })
    end

    it "is weighed for a commit only the reflog still reaches" do
      SeedRepo.git(root, "reset", "-q", "--hard", "HEAD~1")

      expect(judged("git show --stat #{shown[0, 9]}", masks: masking)).to be_a(described_class::Weighable)
    end

    it "walks a sha no ref or reflog reaches, and one that names no object" do
      loose = SeedRepo.git(root, "commit-tree", "HEAD^{tree}", "-m", "loose").stdout.strip
      commands = ["git show --stat #{loose}", "git show --stat #{loose[0, 7]}", "git show --stat deadbeef"]

      expect(reasons(commands, masks: masking)).to eq(commands.to_h { [_1, :git_store] })
    end

    it "walks a reachable sha shown with anything that can print a patch, a body or a blob" do
      sha = shown
      commands = ["git show #{sha}", "git show -p --stat #{sha}", "git show --stat -u #{sha}",
                  "git show --stat -U3 #{sha}", "git show --stat --unified=3 #{sha}",
                  "git show --patch-with-stat #{sha}",
                  "git show --stat --patch-with-raw #{sha}", "git show --stat --word-diff #{sha}",
                  "git show --stat --color-words #{sha}", "git show --stat --format=%B #{sha}",
                  "git show --stat --pretty=format:%s #{sha}", "git show --stat --format=%N #{sha}",
                  "git show --stat '--format=%(describe)' #{sha}", "git show --stat --notes #{sha}",
                  "git show --stat --show-signature #{sha}", "git show --stat -W #{sha}",
                  "git show --stat --function-context #{sha}", "git show --stat --textconv #{sha}",
                  "git show --stat --ext-diff #{sha}", "git show --stat --binary #{sha}",
                  "git show --stat --full-index -p #{sha}", "git show --stat -m #{sha}", "git show --stat --cc #{sha}",
                  "git show --stat -c #{sha}", "git show --stat --raw #{sha}", "git show --stat #{sha} -- README",
                  "git show --stat #{sha}~1", "git show --stat #{sha} && git show #{sha}",
                  "git show --stat #{sha}; echo #{sha}", "git log -p #{sha}"]

      expect(reasons(commands, masks: masking).values).to all(be_a(Symbol))
    end

    it "walks a stat show of a blob, a tree or a tag object, or of a <sha>:<path>" do
      SeedRepo.git(root, "tag", "-a", "v1", "-m", "tagged")
      commands = [object("HEAD:README"), object("HEAD^{tree}"), object("v1"), "#{shown}:README"]
                 .map { "git show --stat #{_1}" }

      expect(reasons(commands, masks: masking).values).to all(be_a(Symbol))
    end

    # rev-list would peel a tag to the commit it reaches, so the object's own type is read first.
    it "walks a stat show of a tag object without asking which commits the refs reach" do
      SeedRepo.git(root, "tag", "-a", "v1", "-m", "tagged")
      tag = object("v1")
      asked = []
      allow(Lain::Shell::Out).to receive(:new).and_wrap_original do |new, *argv, **options|
        asked << argv
        new.call(*argv, **options)
      end

      expect(judged("git show --stat #{tag}", masks: masking).reason).to eq(:git_store)
      expect(asked.flatten).to include("cat-file")
      expect(asked.flatten).not_to include("rev-list")
    end

    it "walks a stat diff or show whose words the walk cannot read literally" do
      commands = ["git diff --stat $(echo -p)", "git diff --stat {-p,}", "git diff --stat \"$FLAG\"",
                  "git diff --stat *", "git show --stat $(echo #{shown})"]

      expect(reasons(commands, masks: masking).values).to all(be_a(Symbol))
    end

    it "walks a stat show or diff under an alias or a -c config" do
      SeedRepo.git(root, "config", "alias.st", "show")
      commands = ["git st --stat #{shown}", "git -c log.showSignature=true show --stat #{shown}",
                  "git -c diff.external=cat diff --stat", "git -c format.pretty=%B show --stat",
                  "git -p show --stat #{shown}", "git --paginate show --stat #{shown}",
                  "git --bare show --stat #{shown}", "git --namespace=x show --stat #{shown}"]

      expect(reasons(commands, masks: masking).values).to all(be_a(Symbol))
    end

    it "names the git store for a stat show of a reachable sha when nothing masks the output" do
      expect(judged("git show --stat #{shown}")).to eq(described_class::Unweighable.new(reason: :git_store))
    end
  end

  describe "a project whose .git is an empty directory inside another repository" do
    let(:parent) { File.join(home, "parent").tap { FileUtils.mkdir_p(_1) } }
    let(:root) { File.join(parent, "project") }

    before do
      FileUtils.mv(File.join(root, ".git"), File.join(parent, ".git"))
      FileUtils.mkdir_p(File.join(root, ".git"))
    end

    it "walks a git read rather than answer it from the outer repository" do
      sha = SeedRepo.git(parent, "rev-parse", "HEAD").stdout.strip
      commands = ["git show --stat #{sha}", "git show --stat HEAD", "git log -p"]

      expect(reasons(commands, masks: masking)).to eq(commands.to_h { [_1, :git_store] })
    end
  end

  describe "a git read the history mask does not cover" do
    it "walks a read of the working tree, which prints a tracked secret deeper than the mask lists" do
      deep = File.join(root, "vendor", "pkg", ".env")
      FileUtils.mkdir_p(File.dirname(deep))
      File.write(deep, "APP_COLOUR=committed\n")
      SeedRepo.git(root, "add", "-f", deep)
      SeedRepo.git(root, "commit", "-q", "-m", "deep env")
      File.write(deep, "APP_COLOUR=edited\n")
      commands = ["git diff", "git grep -n APP_COLOUR", "git diff HEAD~1 -- crates/store", "git diff --cached",
                  "git blame README", "git grep -n APP_COLOUR HEAD", "git status -v && git log",
                  "git log -p | git apply"]

      expect(reasons(commands, masks: masking).values).to all(be_a(Symbol))
    end

    it "walks a read whose environment could point git at another repository" do
      expect(judged("git log -p", masks: masking, env: { "GIT_DIR" => File.join(@base, "other", ".git") }).reason)
        .to eq(:git_store)
      config = { "GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "core.worktree", "GIT_CONFIG_VALUE_0" => "/etc" }
      expect(judged("git log -p", masks: masking, env: config).reason).to eq(:git_store)
      expect(judged("git log -p", masks: masking, env: { "GIT_TRACE_SETUP" => "1" }).reason).to eq(:git_store)
    end

    it "asks git with lain's own git variables deleted and the call's config pair kept" do
      seen = []
      allow(Lain::Isolation::WalkedCheckout).to receive(:of).and_wrap_original do |original, *args|
        original.call(*args).tap do |checkout|
          allow(checkout).to receive(:run).and_wrap_original do |run, *argv, **options|
            seen << options[:env]
            run.call(*argv, **options)
          end
        end
      end
      held = { "GIT_DIR" => File.join(@base, "x"), "GIT_INDEX_FILE" => File.join(@base, "i") }
      held.each { |name, value| ENV[name] = value }
      begin
        judged("git log -p", masks: masking, env: { "GIT_CONFIG_GLOBAL" => "/dev/null" })
      ensure
        held.each_key { ENV.delete(_1) }
      end

      expect(seen).not_to be_empty
      expect(seen).to all(include("GIT_DIR" => nil, "GIT_INDEX_FILE" => nil, "GIT_CONFIG_GLOBAL" => "/dev/null"))
    end

    it "still weighs a read whose environment names only an editor, a pager, an identity or the config pair" do
      harmless = { "GIT_EDITOR" => "true", "GIT_PAGER" => "cat", "GIT_AUTHOR_NAME" => "x", "GIT_OPTIONAL_LOCKS" => "0",
                   "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1" }

      expect(judged("git log -p", masks: masking, env: harmless)).to be_a(described_class::Weighable)
    end

    it "walks a branch, tag or reflog that writes, and weighs one that only lists" do
      writes = ["git branch -D x", "git tag -d x", "git reflog expire --all --expire=now",
                "git branch --edit-description", "git branch topic", "git tag v1", "git reflog delete HEAD@{1}"]
      lists = ["git branch -a", "git branch --list", "git tag -l", "git tag", "git reflog", "git reflog show",
               "git branch -a && git log -p"]

      expect(reasons(writes, masks: masking).values).to all(be_a(Symbol))
      expect(reasons(lists, masks: masking)).to eq(lists.to_h { [_1, false] })
    end

    describe "a git config the call would read" do
      def config(body) = File.join(@base, "gitconfig").tap { File.write(_1, body) }

      def under(file) = { "GIT_CONFIG_GLOBAL" => file, "GIT_CONFIG_NOSYSTEM" => "1" }

      it "walks a read when a diff driver could print a file no mask covers" do
        drivers = ["[diff \"leak\"]\n\ttextconv = cat\n", "[diff \"leak\"]\n\tcommand = cat\n",
                   "[diff]\n\texternal = cat\n"]

        expect(drivers.map { judged("git log -p", masks: masking, env: under(config(_1))).reason })
          .to all(eq(:git_store))
      end

      it "walks a read when git cannot read the config, which might name one" do
        expect(judged("git log -p", masks: masking, env: under(config("[diff \"leak\"\n"))).reason).to eq(:git_store)
      end

      it "walks a read when git cannot even be started to ask" do
        expect(with_env("PATH" => File.join(@base, "no-git")) { judged("git log -p", masks: masking).reason })
          .to eq(:git_store)
      end

      it "weighs a read when the config names no diff driver" do
        expect(judged("git log -p", masks: masking, env: under(config("[core]\n\tpager = cat\n"))))
          .to be_a(described_class::Weighable)
      end
    end

    it "walks a nested repository, a submodule and a repository outside the project" do
      repo(File.join(root, "lib", "pkg"), "x")
      repo(File.join(@base, "other"), "x")
      FileUtils.mkdir_p([File.join(root, "sub"), File.join(root, ".git", "modules", "sub", "objects")])
      File.write(File.join(root, "sub", ".git"), "gitdir: ../.git/modules/sub\n")
      commands = ["git -C lib/pkg log -p", "cd lib/pkg && git log -p", "git -C #{@base}/other log -p",
                  "cd #{@base}/other && git log -p", "git -C sub log -p"]

      expect(reasons(commands, masks: masking)).to eq(commands.to_h { [_1, :git_store] })
    end

    it "walks a read that names an object, a FETCH_HEAD, or reads objects the refs may not reach" do
      commands = ["git show 5ee71863", "git stash show -p feedb37a08e21bc72da45180c231af79a1237341",
                  "git log -p FETCH_HEAD", "git cat-file -p HEAD", "git fsck --unreachable --no-reflogs",
                  "git grep --no-index needle", "git log -p --stdin", "git --git-dir=.git log -p"]

      expect(reasons(commands, masks: masking).values).to all(be_a(Symbol))
    end

    it "weighs merge-base and rev-list as history reads, and walks whatchanged, which is no read-only subcommand" do
      history = ["git merge-base --is-ancestor main HEAD; git rev-list --count main..HEAD"]

      expect(reasons(history, masks: masking).values).to eq([false])
      expect(reasons(["git whatchanged"], masks: masking).values).to all(be_a(Symbol))
      expect(reasons(["git rev-list --alternate-refs HEAD", "git rev-list --indexed-objects"], masks: masking).values)
        .to all(be_a(Symbol))
    end

    it "walks a git write, which the history mask was never about" do
      commands = ["git add -A", "git stash", "git checkout -- ."]

      expect(reasons(commands, masks: masking).values).to all(be_a(Symbol))
    end
  end

  describe "a call whose paths cannot be named" do
    let(:opaque) { "cat $(ls src) | grep x" }

    it "is never weighed on the programs it runs" do
      expect(judged(opaque)).to eq(described_class::Unweighable.new(reason: :opaque))
    end

    describe "that is a short script an interpreter reads from a quoted heredoc" do
      let(:script) { "python3 - <<'EOF'\nprint(1)\nEOF" }
      let(:told) { Lain::Approval::Judge::Facts.new([], script: Lain::Approval::Judge::Facts::Script.of(script)) }

      it "is weighed on the script's facts under the workspace masks" do
        unasked = -> { raise "asked for the call's facts" }

        judgement = judged(script, masks: masking, facts: unasked, script: ->(_script) { told })

        expect(judgement).to eq(described_class::Weighable.new(facts: told, scripted: true))
      end

      it "is not weighed when no sandbox masks what it runs, or no route reads scripts" do
        expect([judged(script, script: ->(_script) { told }), judged(script, masks: masking)])
          .to eq([described_class::Unweighable.new(reason: :opaque)] * 2)
      end

      it "is not weighed as a script when its delimiter is unquoted" do
        unasked = ->(_script) { raise "asked for a script" }

        expect(judged("python3 - <<EOF\nprint(1)\nEOF", masks: masking, script: unasked))
          .to eq(described_class::Unweighable.new(reason: :opaque))
      end
    end
  end

  it "weighs a grep run from a directory the command changes into" do
    expect(judged("cd .lain-views && grep -c Given x.md")).to be_a(described_class::Weighable)
  end

  describe "a recursive grep over a tree holding a secret" do
    let(:tree) { File.join(root, "tree") }

    before do
      FileUtils.mkdir_p(tree)
      File.write(File.join(tree, "a.rb"), "1\n")
    end

    it "weighs it when the session's mask list hides the secret, and its facts say so" do
      File.write(File.join(tree, ".env"), "TOKEN=1\n")

      judgement = judged("grep -rn needle tree", masks: masking)

      expect(judgement).to be_a(described_class::Weighable)
      expect(judgement.facts.to_s)
        .to include(format(Lain::Approval::Judge::Facts::MASKED, paths: File.join(tree, ".env")))
    end

    it "does not weigh it when the call runs unconfined" do
      File.write(File.join(tree, ".env"), "TOKEN=1\n")

      expect(judged("grep -rn needle tree")).to eq(
        described_class::Unweighable.new(reason: :protected_target, details: [File.join(tree, ".env")])
      )
    end

    it "does not weigh a secret deeper than the mask lists" do
      deep = File.join(tree, "vendor", "pkg", ".env")
      FileUtils.mkdir_p(File.dirname(deep))
      File.write(deep, "TOKEN=1\n")

      expect(judged("grep -rn needle tree", masks: masking))
        .to eq(described_class::Unweighable.new(reason: :protected_target, details: [deep]))
    end

    it "weighs a secret at the top level of a pruned directory, which the mask still lists" do
      FileUtils.mkdir_p(File.join(tree, "vendor"))
      File.write(File.join(tree, "vendor", ".env"), "TOKEN=1\n")

      expect(judged("grep -rn needle tree", masks: masking)).to be_a(described_class::Weighable)
    end

    it "does not weigh a secret reached through a link out of the project, which no listing names" do
      elsewhere = File.join(@base, "elsewhere")
      FileUtils.mkdir_p(elsewhere)
      File.write(File.join(elsewhere, ".env"), "TOKEN=1\n")
      File.symlink(elsewhere, File.join(tree, "out"))

      expect(judged("grep -Rn needle tree", masks: masking).reason).to eq(:protected_target)
    end

    it "weighs it when the mask list's listing failed, since a walk masks it" do
      File.write(File.join(tree, ".env"), "TOKEN=1\n")
      failing = Lain::Confine::MaskList.new(root:, policy: -> { policy }, shell_out: ->(*, **) { raise Errno::ENOENT })

      expect(judged("grep -rn needle tree", masks: described_class::Masking.new(failing)))
        .to be_a(described_class::Weighable)
    end

    # The sandbox hides the file on disk, never the index or an object a rev-path reads.
    it "does not weigh a git rev-path to a secret, though the mask hides the file on disk" do
      File.write(File.join(root, ".env"), "TOKEN=1\n")
      SeedRepo.git(root, "add", "-f", ".env")

      expect(reasons(["git show :.env", "git show :0:.env", "git show HEAD:.env"], masks: masking).values)
        .to all(be_a(Symbol))
    end

    it "does not weigh a secret it names outright, though the mask hides it" do
      File.write(File.join(tree, ".env"), "TOKEN=1\n")

      expect(judged("grep -n needle tree/.env", masks: masking).reason).to eq(:protected_target)
    end
  end

  describe "the sandbox as one call asks it" do
    it "covers what the list masks and what lies under it, and no other path" do
      File.write(File.join(root, ".env"), "TOKEN=1\n")
      listing = masking.listing

      expect([listing.covers?(File.join(root, ".env")), listing.covers?(File.join(root, ".env", "x")),
              listing.covers?(File.join(root, "src", "a.rb")), listing.covers?(root)])
        .to eq([true, true, false, false])
    end

    it "lists the masks once for every path it is asked" do
      File.write(File.join(root, ".env"), "TOKEN=1\n")
      allow(mask_list).to receive(:masks).and_call_original
      listing = masking.listing

      3.times { listing.covers?(File.join(root, ".env")) }

      expect(mask_list).to have_received(:masks).once
    end

    it "lists the masks once for a call that names 2 trees holding a secret" do
      FileUtils.mkdir_p([File.join(root, "one"), File.join(root, "two")])
      %w[one two].each { File.write(File.join(root, _1, ".env"), "TOKEN=1\n") }
      allow(mask_list).to receive(:masks).and_call_original

      expect(judged("grep -rn needle one two", masks: masking)).to be_a(described_class::Weighable)
      expect(mask_list).to have_received(:masks).once
    end

    it "covers nothing when no sandbox wraps the call" do
      expect(described_class::Unmasked.listing.covers?(File.join(root, ".env"))).to be(false)
    end
  end

  describe "a recursive grep under a sandbox's own hidden entries" do
    let(:tree) { File.join(root, "tree") }
    let(:shown) { File.join(tree, "shown") }
    let(:sandbox) do
      part = Class.new do
        include Lain::Sandbox::Part

        def initialize(dir) = @dir = dir
        def binds(_call) = ["--bind", @dir, @dir]
      end.new(shown)
      Lain::Sandbox::Hidden.new(parts: [part], roots: [tree])
    end

    around do |example|
      kept = Dir.home
      ENV["HOME"] = home
      example.run
    ensure
      ENV["HOME"] = kept
    end

    before do
      FileUtils.mkdir_p(shown)
      File.write(File.join(tree, "a.rb"), "1\n")
    end

    it "lists the secret the sandbox hides" do
      expect(Dir.home).to eq(home)
      File.write(File.join(tree, ".env"), "TOKEN=1\n")

      expect(judged("grep -rn needle tree", masks: sandbox).facts.to_s)
        .to include(format(Lain::Approval::Judge::Facts::MASKED, paths: File.join(tree, ".env")))
    end

    it "does not list the secret it shows" do
      File.write(File.join(shown, ".env"), "TOKEN=1\n")

      expect(judged("grep -rn needle tree", masks: sandbox))
        .to eq(described_class::Unweighable.new(reason: :protected_target, details: [File.join(shown, ".env")]))
    end
  end

  describe "a grep over a secret in a project that is not a repository" do
    let(:plain) { File.join(@base, "plain") }
    let(:unlisted) do
      Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: plain, root: plain),
                                    home:, root: plain)
    end
    let(:plain_list) { Lain::Confine::MaskList.new(root: plain, policy: -> { unlisted }) }

    before do
      FileUtils.mkdir_p(File.join(plain, "tree"))
      File.write(File.join(plain, "tree", ".env"), "TOKEN=1\n")
    end

    def judged_in_plain
      within = Data.define(:worker_env).new(worker_env: Lain::WorkerEnv.new(cwd: plain, env: {}))
      effect = bash("grep -rn needle tree")
      described_class.of(
        effect, bounds: Lain::Sensitivity::Policy.confined_at(unlisted, within),
                named: Lain::Shell::Named.for_call(effect, within, home:),
                facts: -> { Lain::Approval::Judge::Facts::NONE },
                masks: described_class::Masking.new(plain_list),
                verdict: ->(path) { unlisted.judge(path, cwd: plain) }
      )
    end

    it "is weighed, since a walk masks the secret" do
      expect(judged_in_plain).to be_a(described_class::Weighable)
    end

    it "is not weighed when the walk fails too, so nothing is masked" do
      allow(Dir).to receive(:children).and_call_original
      allow(Dir).to receive(:children).with(plain).and_raise(Errno::EACCES)

      expect(judged_in_plain.reason).to eq(:protected_target)
    end
  end

  it "does not weigh a walk past its bound, and asks for no facts" do
    wide = File.join(root, "wide")
    FileUtils.mkdir_p(wide)
    (Lain::Approval::Judged::Reach::ENTRIES + 1).times { File.write(File.join(wide, "f#{_1}"), "") }

    expect(judged("grep -rn needle wide", masks: masking, facts: -> { raise "asked for facts" }))
      .to eq(described_class::Unweighable.new(reason: :too_many))
  end

  it "does not weigh a call whose resolved stages bar an automatic approval, naming each reason" do
    facts = Lain::Approval::Judge::Facts.new([Lain::Shell::Executable.unresolved("make test")])

    expect(judged("make test", facts: -> { facts }))
      .to eq(described_class::Unweighable.new(reason: :barred, details: facts.bar))
  end

  it "does not weigh a command whose paths cannot be named, and asks for no facts" do
    expect(judged("eval \"$x\"", facts: -> { raise "asked for facts" }))
      .to eq(described_class::Unweighable.new(reason: :opaque))
  end

  it "refuses a reason outside its enumerated set" do
    expect { described_class::Unweighable.new(reason: :tired) }.to raise_error(ArgumentError, /tired/)
  end

  it "is shareable across ractors either way" do
    expect([judged("cat src/a.rb"), judged("eval \"$x\"")]).to all(satisfy { Ractor.shareable?(_1) })
  end
end
