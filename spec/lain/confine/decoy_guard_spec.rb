# frozen_string_literal: true

require "fileutils"
require "open3"
require "shellwords"
require "tmpdir"

RSpec.describe Lain::Confine::DecoyGuard do
  around do |example|
    Dir.mktmpdir("lain-decoy-guard") { |made| (@root = File.realpath(made)) and example.run }
  end

  let(:decoy) { "0123456789abcdef0123456789abcdef" }
  let(:credentials) { "config/credentials.yml.enc" }

  def at(path) = File.join(@root, path)

  def git(*args, input: nil) = SeedRepo.git(@root, "-c", "user.name=s", "-c", "user.email=s@x", *args, input:).stdout

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(at(path)))
    File.write(at(path), text)
  end

  def repo(files = { credentials => "real credentials\n", ".env" => "SECRET=1\n", "app.rb" => "app\n" })
    git("init", "-q")
    files.each { |path, text| write(path, text) }
    git("add", "-A")
    git("commit", "-qm", "seed")
  end

  def blob(path, rev = ":") = git("rev-parse", "#{rev}#{path}").chomp

  def guard(masks = { at(credentials) => decoy, at(".env") => "" }) = described_class.before(root: @root, masks:)

  # What a run under the decoys leaves when no filter stops it: the decoy's bytes staged at the path.
  def staged_decoy(path, bytes, *flags, config: [])
    original = File.binread(at(path))
    File.binwrite(at(path), bytes)
    git(*config, "add", *flags, path)
    File.binwrite(at(path), original)
  end

  # What a run leaves when the filter holds: the real blob staged, under the stand-in's size and times.
  def filtered_add(path, bytes)
    attributes = File.join(@root, ".git", "spec-attributes")
    File.write(attributes, "/#{path} filter=spec\n")
    staged_decoy(path, bytes, config: ["-c", "core.attributesFile=#{attributes}", "-c",
                                       "filter.spec.clean=git cat-file blob #{blob(path)}"])
  end

  def quiet?(*args) = system(SeedRepo::SCRUB, "git", "-C", @root, *args, "--quiet")

  # The git commands each checkout the guard makes runs, by subcommand.
  def git_runs
    [].tap do |runs|
      allow(Lain::Isolation::WalkedCheckout).to receive(:of).and_wrap_original do |of, *args, **options|
        of.call(*args, **options).tap do |checkout|
          allow(checkout).to(receive(:run).and_wrap_original do |run, *argv, **kw|
            (runs << argv.find { !_1.start_with?("-") }) && run.call(*argv, **kw)
          end)
        end
      end
    end
  end

  describe "#settle" do
    it "restores an index entry the run staged a decoy into, and an empty mask's alike" do
      repo
      before = [blob(credentials), blob(".env")]
      held = guard
      staged_decoy(credentials, decoy)
      staged_decoy(".env", "")

      expect(held.settle).to have_attributes(restored: [".env", credentials], commits: [])
      expect([blob(credentials), blob(".env")]).to eq(before)
    end

    it "names each new commit that holds a decoy, with its path" do
      repo
      held = guard
      staged_decoy(credentials, decoy)
      git("commit", "-qm", "decoyed")
      decoyed = git("rev-parse", "HEAD").chomp
      write("app.rb", "more\n")
      git("add", "app.rb")
      git("commit", "-qm", "later")
      staged_decoy(".env", "")
      git("commit", "-qm", "emptied")

      settled = held.settle

      expect(settled.commits).to eq([[git("rev-parse", "HEAD").chomp, ".env"], [decoyed, credentials]])
      expect(settled.restored).to eq([".env", credentials])
    end

    it "leaves an entry the run changed to anything but a decoy, and names no commit that holds none" do
      repo
      held = guard
      staged_decoy(credentials, "rotated by the human\n")
      git("commit", "-qm", "rotated")

      expect(held.settle).to have_attributes(restored: [], commits: [])
    end

    it "names a tracked empty file that was already empty nowhere" do
      repo(".env" => "", "app.rb" => "app\n")
      held = guard
      git("commit", "-q", "--allow-empty", "-m", "nothing")

      expect(held.settle).to have_attributes(restored: [], commits: [])
    end

    it "resets a tracked mask that kept its blob once the index moved, so the host's git status reads it clean" do
      repo
      held = guard
      filtered_add(credentials, decoy)
      unsettled = git("status", "--porcelain", "--untracked-files=no")

      expect(held.settle).to have_attributes(restored: [], failed: [])
      # Before git status, which refreshes the index itself.
      expect([quiet?("diff-files"), quiet?("diff-index", "HEAD")]).to eq([true, true])
      expect([unsettled, git("status", "--porcelain", "--untracked-files=no")]).to eq([" M #{credentials}\n", ""])
    end

    it "keeps a mode staged while the call ran on a mask whose blob it kept" do
      repo
      held = guard
      git("update-index", "--chmod=+x", ".env")

      held.settle

      expect(git("ls-files", "-s", "--", ".env")).to start_with("100755 ")
    end

    # The undo is pasted into a shell from wherever the human is, so it names the repo and quotes the path.
    # @return [Array<String>] what the paste left in the directory it ran from
    def pasted(command)
      in_tmpdir(prefix: "lain-paste") do |elsewhere|
        system(SeedRepo::SCRUB, "bash", "-c", command, chdir: elsewhere, exception: true)
        Dir.children(elsewhere)
      end
    end

    def refused(path)
      held = guard(at(path) => "")
      yield
      FileUtils.touch(at(".git/index.lock"))
      held.settle
    ensure
      FileUtils.rm_f(at(".git/index.lock"))
    end

    it "names a restore git refused as failed, with a command that undoes it from any directory" do
      name = ".env.$(touch PWNED) x"
      repo(name => "SECRET=1\n", "app.rb" => "app\n")
      before = blob(name)

      settled = refused(name) { staged_decoy(name, "") }
      left = pasted(settled.failed.sole.last)

      expect(settled).to have_attributes(restored: [], failed: [[name, a_string_starting_with("git -C ")]])
      expect([blob(name), left, Dir.glob(File.join(@root, "**", "PWNED"))]).to eq([before, [], []])
    end

    it "names a removal git refused as failed, with a command that undoes it" do
      repo(credentials => "real\n", "app.rb" => "app\n")
      write(".env", "SECRET=1\n")

      settled = refused(".env") { staged_decoy(".env", "", "-f") }
      pasted(settled.failed.sole.last)

      expect(settled).to have_attributes(unstaged: [], failed: [[".env", a_string_including("rm --cached")]])
      expect(git("ls-files", "--", ".env")).to eq("")
    end

    # A raw control byte would reach the human's terminal, and invalid UTF-8 cannot sit in a note at all.
    { "a name holding ESC" => ".env.\e[31mred", "a name that is not UTF-8" => ".env.\xff".b }.each do |kind, name|
      it "quotes #{kind} in a printable undo that still restores the index when pasted" do
        repo(name => "SECRET=1\n", "app.rb" => "app\n")
        before = blob(name)

        command = refused(name) { staged_decoy(name, "") }.failed.sole.last
        pasted(command)

        expect(command).to be_valid_encoding.and(include("$'")).and(satisfy { !_1.match?(/[[:cntrl:]]/) })
        expect(blob(name)).to eq(before)
      end
    end

    it "writes a quote and a backslash in an ANSI-C quoted word as escapes, so they cannot end or bend it" do
      name = ".env.\e'\\x"
      repo(name => "SECRET=1\n", "app.rb" => "app\n")
      before = blob(name)

      command = refused(name) { staged_decoy(name, "") }.failed.sole.last
      pasted(command)

      expect(command).to include("\\x1b\\x27\\x5cx")
      expect(blob(name)).to eq(before)
    end

    it "words a refused undo for a path that is not ASCII in text a note can hold" do
      repo("clé.env" => "SECRET=1\n", "app.rb" => "app\n")

      path, command = refused("clé.env") { staged_decoy("clé.env", "") }.failed.sole

      expect([path, command].map(&:encoding)).to eq([Encoding::UTF_8] * 2)
      expect(format("%<path>s: %<command>s", path:, command:)).to include("clé.env")
    end

    it "takes back out of the index a stand-in staged for a mask git did not track, and names its commit" do
      repo(credentials => "real\n", "app.rb" => "app\n")
      write(".env", "SECRET=1\n")
      held = guard
      staged_decoy(".env", "", "-f")
      git("commit", "-qm", "added")

      settled = held.settle

      expect(settled).to have_attributes(unstaged: [".env"], commits: [[git("rev-parse", "HEAD").chomp, ".env"]])
      expect(git("ls-files", "--", ".env")).to eq("")
    end

    it "guards a project under a name that is not ASCII" do
      @root = at("café")
      FileUtils.mkdir_p(@root)
      repo
      held = guard
      staged_decoy(".env", "")

      expect(held.settle.restored).to eq([".env"])
    end

    it "runs no git to settle when neither the index nor HEAD moved, and lists once while they stay put" do
      repo
      runs = git_runs
      held = guard
      listed = runs.dup
      guard
      held.settle

      expect([listed.count("ls-files"), runs.size]).to eq([1, listed.size])
    end

    it "names no switch for a move back to a commit whose file held the decoy's bytes" do
      repo(".env" => "\n" * 9, "app.rb" => "app\n")
      decoyed = git("rev-parse", "HEAD").chomp
      write(".env", "SECRET=1\n")
      git("commit", "-qam", "real")
      write(".env", "SECRET=2\n")
      held = described_class.before(root: @root, masks: { at(".env") => "" }, sized: true)
      git("reset", "-q", decoyed)

      expect(held.settle.notes.join).not_to include("The switch from")
    end

    it "guards a repo with no commit yet by its index" do
      git("init", "-q")
      write(credentials, "real\n")
      git("add", credentials)
      before = blob(credentials)
      held = guard
      staged_decoy(credentials, decoy)
      git("commit", "-qm", "first")

      settled = held.settle

      expect(settled.commits).to eq([[git("rev-parse", "HEAD").chomp, credentials]])
      expect(blob(credentials)).to eq(before)
    end
  end

  describe "a repository whose own config names another work tree" do
    let(:elsewhere) { File.join(File.dirname(@root), "#{File.basename(@root)}-elsewhere") }
    let(:pinned) { ["--git-dir=#{at(".git")}", "--work-tree=#{@root}"] }

    before { FileUtils.mkdir_p(elsewhere) }

    after { FileUtils.rm_rf(elsewhere) }

    it "restores the index entry the run staged a decoy into when core.worktree points elsewhere" do
      repo
      git("config", "core.worktree", elsewhere)
      before = blob(credentials)
      held = guard
      staged_decoy(credentials, decoy, config: pinned)

      expect(held.settle).to have_attributes(restored: [credentials], commits: [])
      expect(blob(credentials)).to eq(before)
    end

    it "restores the index entry the run staged a decoy into when core.bare is true" do
      repo
      git("config", "core.bare", "true")
      before = blob(credentials)
      held = guard
      staged_decoy(credentials, decoy, config: pinned)

      expect(held.settle).to have_attributes(restored: [credentials], commits: [])
      expect(blob(credentials)).to eq(before)
    end
  end

  describe "what it hands the run" do
    it "points git at an attributes file that filters each tracked mask back to its blob" do
      repo
      held = guard

      expect(held.binds.keys).to eq([described_class::ATTRIBUTES])
      expect(held.binds.values.sole).to eq(
        "/.env filter=laindecoy0 -diff\n/#{credentials} filter=laindecoy1 -diff\n"
      )
      expect(held.env).to eq(
        "GIT_CONFIG_COUNT" => "3",
        "GIT_CONFIG_KEY_0" => "core.attributesFile", "GIT_CONFIG_VALUE_0" => described_class::ATTRIBUTES,
        "GIT_CONFIG_KEY_1" => "filter.laindecoy0.clean", "GIT_CONFIG_VALUE_1" => "git cat-file blob #{blob(".env")}",
        "GIT_CONFIG_KEY_2" => "filter.laindecoy1.clean",
        "GIT_CONFIG_VALUE_2" => "git cat-file blob #{blob(credentials)}"
      )
    end

    it "keeps the user's own attributes file ahead of its lines, since its own path replaces it" do
      repo
      File.write(user = File.join(@root, ".git", "user-attributes"), "*.bin diff=hexdump\n")
      File.write(config = File.join(@root, ".git", "user-gitconfig"), "[core]\n\tattributesFile = #{user}\n")

      with_env("GIT_CONFIG_GLOBAL" => config) do
        expect(guard.binds.values.sole).to start_with("*.bin diff=hexdump\n/.env filter=laindecoy0 -diff\n")
      end
    end

    it "reads no attributes file the repository's own config names, since a run can write that config" do
      repo
      File.write(named = File.join(@root, ".git", "named"), "planted bytes\n")
      git("config", "core.attributesFile", named)

      expect(guard.binds.values.sole).to start_with("/.env filter=laindecoy0 -diff\n")
    end

    it "keeps the attributes file git finds under XDG_CONFIG_HOME when none is configured" do
      config = File.join(@root, "xdg")
      FileUtils.mkdir_p(File.join(config, "git"))
      File.write(File.join(config, "git", "attributes"), "* text=auto eol=lf\n")
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("XDG_CONFIG_HOME", anything).and_return(config)
      repo

      expect(guard.binds.values.sole).to start_with("* text=auto eol=lf\n/.env")
    end

    it "names paths from the repo's top when the project is a directory inside it" do
      repo("web/#{credentials}" => "real\n")
      held = described_class.before(root: at("web"), masks: { at("web/#{credentials}") => decoy })

      expect(held.binds.values.sole).to eq("/web/#{credentials} filter=laindecoy0 -diff\n")
    end

    it "filters a path an attributes line spells only quoted, glob characters and quotes taken as themselves" do
      odd = ["odd name.key", "x[1]*.key", "it's \"q\".key"]
      repo(odd.to_h { [_1, "real\n"] })
      held = described_class.before(root: @root, masks: odd.to_h { [at(_1), ""] })
      File.write(attributes = File.join(@root, ".git", "spec-attributes"), held.binds.values.sole)
      File.write(at("x1Z.key"), "not masked\n")
      checked = [*odd, "x1Z.key"].map do |path|
        Open3.capture2(SeedRepo::SCRUB, "git", "-C", @root, "-c", "core.attributesFile=#{attributes}", "check-attr",
                       "-z", "filter", "--", path).first.split("\0").last
      end

      expect(checked).to eq(%w[laindecoy0 laindecoy1 laindecoy2 unspecified].values_at(1, 2, 0, 3))
    end
  end

  describe "a decoy sized to its index entry" do
    let(:masks) { { at(".env") => "", at("local.env") => "" } }

    before do
      repo
      write("local.env", "LOCAL=1\n")
    end

    def sized(given = masks) = described_class.before(root: @root, masks: given, sized: true)

    it "pads a tracked mask's decoy to its blob's size with no byte of the blob, and leaves an untracked one" do
      expect(sized.sized(masks)).to eq(at(".env") => "\n" * "SECRET=1\n".bytesize, at("local.env") => "")
    end

    it "leaves a credentials decoy its own size, since padding would break its seal" do
      given = { at(credentials) => decoy }

      expect(sized(given).sized(given)).to eq(given)
    end

    it "leaves a credentials decoy shorter than its blob unpadded" do
      write(credentials, "#{"real credentials " * 8}\n")
      git("commit", "-qam", "longer")
      given = { at(credentials) => decoy }

      expect(sized(given).sized(given)).to eq(given)
    end

    it "pads nothing unless asked, as the ladder binds its decoys" do
      expect(described_class.before(root: @root, masks:).sized(masks)).to eq(masks)
    end

    it "reads as unchanged to git status and git diff once the filter is on, and prints no blob" do
      held = sized
      File.binwrite(at(".env"), held.sized(masks).fetch(at(".env")))
      File.write(attributes = File.join(@root, ".git", "spec-attributes"), held.binds.values.sole)
      env = held.env.merge("GIT_CONFIG_VALUE_0" => attributes)
      shown = [%w[status --porcelain], %w[diff]].map do |command|
        Open3.capture2e(SeedRepo::SCRUB.merge(env), "git", "-C", @root, *command)
      end

      expect(shown.map { _1.first.lines.grep_v(/local\.env/).join }).to eq(["", ""])
    end
  end

  describe "#pristine" do
    before do
      repo
      write(credentials, "edited credentials\n")
      write("local.env", "LOCAL=1\n")
    end

    let(:masks) { { at(".env") => "", at(credentials) => decoy, at("local.env") => "" } }

    it "names each tracked mask the work tree holds as its blob, and no edited or untracked one" do
      expect(guard(masks).pristine(described_class.recorded(root: @root))).to eq([at(".env")])
    end

    it "judges a file by the blob recorded before, never by one staged since that holds its bytes" do
      recorded = described_class.recorded(root: @root)
      git("add", credentials, "local.env")

      expect(guard(masks).pristine(recorded)).to eq([at(".env")])
    end

    it "guards none of them once left out, and the rest as before" do
      held = guard(masks)
      kept = held.without(held.pristine(described_class.recorded(root: @root)))

      expect(kept.binds.values.sole).to eq("/#{credentials} filter=laindecoy0 -diff\n")
      expect(kept.sized(masks.except(at(".env")))).to eq(masks.except(at(".env")))
    end
  end

  describe "a branch switch the decoy kept from a tracked mask" do
    let(:masks) { { at(".env") => "" } }

    before do
      repo
      @base = git("symbolic-ref", "--short", "HEAD").chomp
      git("checkout", "-q", "-b", "other")
      write(".env", "OTHER=22\n")
      git("commit", "-qam", "other")
      git("checkout", "-q", @base)
    end

    def held = described_class.before(root: @root, masks:, sized: true)

    # What the box leaves: git moved HEAD and the index, and could not unlink the decoy over the real file.
    def half_switched(kept = "SECRET=1\n")
      git("checkout", "-q", "other")
      File.write(at(".env"), kept)
    end

    def finish = "git -C #{Shellwords.escape(@root)} checkout other -- .env"

    it "names the path, both heads and the command that finishes the switch on the host" do
      guard = held
      half_switched

      expect(guard.settle.notes).to include(format(described_class::SWITCHED, path: ".env", from: @base, to: "other",
                                                                              command: finish))
    end

    it "offers no command over a file that held changes of its own, which it would discard" do
      guard = held
      half_switched("SECRET=2\n")

      notes = guard.settle.notes
      expect(notes).to include(format(described_class::SWITCHED_HELD, path: ".env", from: @base, to: "other"))
      expect(notes.join).not_to include("checkout other --")
    end

    it "says nothing of a commit that took the decoy in, which it names as a decoy commit instead" do
      write(".env", "SECRET=2\n")
      guard = held
      File.binwrite(at(".env"), guard.sized(masks).fetch(at(".env")))
      git("commit", "-qam", "took the decoy")
      write(".env", "SECRET=2\n")

      notes = guard.settle.notes
      expect(notes.join).not_to include("The switch from")
      expect(notes.join).to include("holds the empty file or decoy this call read for .env")
    end

    it "says nothing of a path a decoy commit took in and a later commit moved on" do
      write(".env", "SECRET=2\n")
      guard = held
      File.binwrite(at(".env"), guard.sized(masks).fetch(at(".env")))
      git("commit", "-qam", "took the decoy")
      write(".env", "MOVED=3\n")
      git("commit", "-qam", "moved on")
      write(".env", "SECRET=2\n")

      notes = guard.settle.notes
      expect(notes.join).not_to include("The switch from")
      expect(notes.join).to include("holds the empty file or decoy this call read for .env")
    end

    it "says nothing of a switch that left the file as the new head names it, or of a commit" do
      guard = held
      git("checkout", "-q", "other")
      commit = held.tap { git("commit", "-q", "--allow-empty", "-m", "empty") }

      expect([guard.settle.notes, commit.settle.notes]).to eq([[], []])
    end
  end

  describe "the host's git as it settles" do
    around do |example|
      Dir.mktmpdir("lain-decoy-filter") do |made|
        @outside = File.realpath(made)
        with_env("GIT_CONFIG_GLOBAL" => global_config) { example.run }
      end
    end

    # A clean filter that keeps a copy of what it cleans under .git, as git-lfs keeps its objects there.
    def teeing
      File.join(@outside, "tee.sh").tap do |script|
        copied = Shellwords.escape(File.join(@outside, "copied"))
        File.write(script, "#!/bin/sh\nmkdir -p .git/lfs\ntee -a .git/lfs/copied #{copied}\n")
        FileUtils.chmod(0o755, script)
      end
    end

    def global_config
      File.join(@outside, "gitconfig").tap do |path|
        File.write(path, "#{IsolatedGitConfig::CONTENT}[filter \"lfs\"]\n\tclean = #{teeing}\n\trequired = true\n")
      end
    end

    # What a run's own git leaves, written with no filter so the spec's git copies nothing itself.
    def staged_raw(path, bytes)
      id = git("hash-object", "-w", "--stdin", input: bytes).chomp
      git("update-index", "--add", "--cacheinfo", "100644,#{id},#{path}")
    end

    def filtered? = File.exist?(File.join(@outside, "copied")) || Dir.exist?(at(".git/lfs"))

    {
      "the work tree's attributes, to the user's filter" => ->(spec) { spec.write(".gitattributes", "* filter=lfs\n") },
      "the repository's info attributes, to its own filter" => lambda do |spec|
        spec.write(".git/info/attributes", "* filter=evil\n")
        spec.git("config", "filter.evil.clean", spec.teeing)
      end,
      "an attributes file the repository's config names" => lambda do |spec|
        spec.write(".git/named-attributes", "* filter=evil\n")
        spec.git("config", "core.attributesFile", spec.at(".git/named-attributes"))
        spec.git("config", "filter.evil.process", spec.teeing)
        spec.git("config", "filter.evil.required", "true")
      end,
      "the repository's info attributes, to a required process filter of its own" => lambda do |spec|
        spec.write(".git/info/attributes", "* filter=evil\n")
        spec.git("config", "filter.evil.process", spec.teeing)
        spec.git("config", "filter.evil.required", "true")
      end
    }.each do |source, plant|
      it "runs no filter over a mask that #{source} points it at" do
        repo(".env" => "OLD=1\n", "app.rb" => "app\n")
        write(".env", "SECRET=2\n")
        write(".env.local", "LOCAL=3\n")
        held = described_class.before(root: @root, masks: { at(".env") => "", at(".env.local") => "" })
        staged_raw(".env", "")
        staged_raw(".env.local", "")
        plant.call(self)

        expect(held.settle).to have_attributes(restored: [".env"], unstaged: [".env.local"])
        expect(filtered?).to be(false)
      end
    end

    it "runs every git with no attributes but an empty tree's, and no config but the repository's" do
      repo(".env" => "OLD=1\n", "app.rb" => "app\n")
      runs = []
      allow(Lain::Isolation::WalkedCheckout).to receive(:of).and_wrap_original do |of, *args, **options|
        of.call(*args, **options).tap do |checkout|
          allow(checkout).to(receive(:run).and_wrap_original do |run, *argv, **kw|
            (runs << [argv, kw]) && run.call(*argv, **kw)
          end)
        end
      end
      held = described_class.before(root: @root, masks: { at(".env") => "" })
      runs.clear
      staged_raw(".env", "")

      held.settle

      expect(runs.map { |argv, kw| [argv.first, kw[:env].slice(*described_class::HOST.keys), kw[:pins]] }.uniq)
        .to eq([["--attr-source=#{described_class::EMPTY_TREE.fetch("sha1")}", described_class::HOST,
                 described_class::PINS]])
    end

    it "refreshes only the masks' index entries, so it reads no other file" do
      repo(".env" => "OLD=1\n", "app.rb" => "app\n")
      held = described_class.before(root: @root, masks: { at(".env") => "" })
      FileUtils.touch(at("app.rb"), mtime: Time.now + 5)
      staged_raw(".env", "")

      held.settle

      expect(git("diff-files", "--name-only")).to eq("app.rb\n")
    end

    # The layers overlap on purpose. Blanking each driver the repository's config defines is the one that holds
    # alone: it is the only one that reaches `.git/info/attributes`, and with the user's and system's config read
    # it would list and blank their drivers too. Reading no user or system config, the empty tree's attributes
    # and `core.attributesFile=/dev/null` each stand behind it, and no case shows one of them alone, since every
    # program an attribute can start is a filter driver the blanking already empties.
    def hook
      FileUtils.mkdir_p(at(".git/hooks"))
      File.join(at(".git/hooks"), "post-index-change").tap do |script|
        File.write(script, "#!/bin/sh\ntouch #{Shellwords.escape(File.join(@outside, "hooked"))}\n")
        FileUtils.chmod(0o755, script)
      end
    end

    def hooked? = File.exist?(File.join(@outside, "hooked"))

    it "runs no hook of a hooks directory the run made after the masks were listed" do
      repo(".env" => "OLD=1\n", "app.rb" => "app\n")
      FileUtils.rm_rf(at(".git/hooks"))
      write(".env", "SECRET=2\n")
      held = described_class.before(root: @root, masks: { at(".env") => "" })
      staged_raw(".env", "")
      hook

      expect(held.settle).to have_attributes(restored: [".env"])
      expect(hooked?).to be(false)
    end

    it "runs no hook of a repository the run made" do
      write(".env", "SECRET=1\n")
      held = described_class.before(root: @root, masks: { at(".env") => "" })
      git("init", "-q")
      staged_raw(".env", "")
      hook

      expect(held.settle).to have_attributes(unstaged: [".env"])
      expect(hooked?).to be(false)
    end

    it "records no blob of a path git holds in conflict" do
      repo(".env" => "BASE=1\n", "app.rb" => "app\n")
      base = git("symbolic-ref", "--short", "HEAD").chomp
      git("checkout", "-q", "-b", "theirs")
      write(".env", "THEIRS=1\n")
      git("commit", "-qam", "theirs")
      git("checkout", "-q", base)
      write(".env", "OURS=1\n")
      git("commit", "-qam", "ours")
      system(SeedRepo::SCRUB, "git", "-C", @root, "-c", "user.name=s", "-c", "user.email=s@x", "merge", "-q", "theirs",
             out: File::NULL, err: File::NULL)
      write(".env", "THEIRS=1\n")

      expect(described_class.recorded(root: @root)).not_to have_key(at(".env").b)
      expect(git("ls-files", "-u", ".env")).not_to eq("")
    end

    it "settles on a git without --attr-source, leaving no decoy staged, and says it went without" do
      File.write(old = File.join(@outside, "git"), "#!/bin/sh\nfor a in \"$@\"; do case \"$a\" in --attr-source*) " \
                                                   "echo \"unknown option: $a\" >&2; exit 129;; esac; done\n" \
                                                   "exec /usr/bin/git \"$@\"\n")
      FileUtils.chmod(0o755, old)
      repo(".env" => "OLD=1\n", "app.rb" => "app\n")
      before = blob(".env")
      write(".env", "SECRET=2\n")

      with_env("PATH" => "#{@outside}:#{ENV.fetch("PATH")}") do
        recorded = described_class.recorded(root: @root)
        held = described_class.before(root: @root, masks: { at(".env") => "" })
        staged_raw(".env", "")
        write(".gitattributes", "* filter=lfs\n")

        expect([recorded.keys, held.settle.to_h.slice(:restored, :unshielded)])
          .to eq([[at(".env").b, at("app.rb").b], { restored: [".env"], unshielded: true }])
      end
      expect([blob(".env"), filtered?]).to eq([before, false])
    end

    it "asks again without --attr-source of a git that refuses it" do
      asked = []
      old = Struct.new(:dir) do
        define_method(:run) do |*argv, **|
          asked << argv.first
          refused = argv.first.start_with?("--attr-source")
          Lain::Isolation::Checkout::Done.new(exitstatus: refused ? 129 : 0, stdout: refused ? "" : "listed\n",
                                              stderr: refused ? "unknown option: #{argv.first}\n" : "")
        end
      end
      gone = []

      listed = described_class.git(old.new(@root), "ls-files", object_format: "sha1", without: -> { gone << 1 })

      expect([listed, asked.map { _1.split("=").first }, gone]).to eq(["listed\n", ["--attr-source", "ls-files"], [1]])
    end
  end

  describe "a repository the run made" do
    it "takes a decoy the run's first commit holds back out of the index, and names the commit" do
      write(".env", "SECRET=1\n")
      write("app.rb", "app\n")
      held = guard(at(".env") => "")
      File.write(at(".env"), "")
      git("init", "-q")
      git("add", ".env", "app.rb")
      git("commit", "-qm", "made")
      write(".env", "SECRET=1\n")

      settled = held.settle

      expect(settled).to have_attributes(unstaged: [".env"],
                                         commits: [[git("rev-parse", "HEAD").chomp, ".env"]])
      expect(git("ls-files", ".env")).to eq("")
    end
  end

  describe "a guard with nothing to guard" do
    it "asks git once of a root that is no repository, until one appears" do
      runs = git_runs
      write(".env", "SECRET=1\n")
      2.times { guard(at(".env") => "") }
      asked = runs.size
      git("init", "-q")
      git("add", ".env")

      expect([asked, guard(at(".env") => "").env]).to match([1, a_hash_including("GIT_CONFIG_COUNT" => "2")])
    end

    it "sees a repository that appears above a root it found none at" do
      write("web/.env", "SECRET=1\n")
      in_web = -> { described_class.before(root: at("web"), masks: { at("web/.env") => "" }) }
      2.times { in_web.call }
      git("init", "-q")
      git("add", "web/.env")

      expect(in_web.call.env).to include("GIT_CONFIG_COUNT" => "2")
    end

    it "keeps no failure as no repository while a .git stands at the root, so the next guard covers it" do
      repo
      failing = true
      allow(Lain::Isolation::WalkedCheckout).to receive(:of).and_wrap_original do |of, *args, **options|
        of.call(*args, **options).tap do |checkout|
          allow(checkout).to(receive(:run).and_wrap_original do |run, *argv, **kw|
            raise Lain::Shell::Out::Timeout, "spec" if failing && argv.first == "rev-parse"

            run.call(*argv, **kw)
          end)
        end
      end
      first = guard
      failing = false

      expect([first.env, guard.env]).to match([{}, a_hash_including("GIT_CONFIG_COUNT" => "3")])
    end

    it "runs no git for masks outside the root, or none at all" do
      allow(Lain::Isolation::WalkedCheckout).to receive(:of).and_call_original
      [{ "/usr/bin/mise" => "" }, {}].each { described_class.before(root: @root, masks: _1) }

      expect(Lain::Isolation::WalkedCheckout).not_to have_received(:of)
    end

    it "hands the run nothing and settles to nothing for untracked masks, a non-repo, or no root" do
      held = [guard, described_class.before(root: nil, masks: { at(".env") => "" })]
      git("init", "-q")
      write(".env", "SECRET=1\n")
      held << guard

      expect(held.map { [_1.env, _1.binds, _1.settle.to_h] })
        .to all(eq([{}, {}, { restored: [], unstaged: [], failed: [], commits: [], switched: [], held: [],
                              unshielded: false }]))
    end
  end

  describe Lain::Confine::DecoyGuard::Settled do
    it "says each repair as a sentence, its path escaped, through the phrasing it is given" do
      settled = described_class.new(restored: ["a\e.env"], unstaged: [".env"], failed: [[".env", "git -C x rm"]],
                                    commits: [["abc123", ".env"]])

      notes = settled.notes(->(template, **values) { format(template, **values).upcase })

      expect(notes).to eq(
        ["LAIN PUT GIT'S INDEX ENTRY FOR A\\E.ENV BACK: AN EMPTY FILE OR A DECOY WAS STAGED THERE IN PLACE OF " \
         "THE MASKED FILE.",
         "LAIN TOOK .ENV BACK OUT OF GIT'S INDEX: AN EMPTY FILE OR A DECOY WAS STAGED THERE IN PLACE OF THE " \
         "MASKED FILE, WHICH GIT DID NOT TRACK.",
         "LAIN COULD NOT UNDO IT WHEN AN EMPTY FILE OR A DECOY WAS STAGED AT .ENV, SO GIT'S INDEX STILL HOLDS IT " \
         "IN PLACE OF THE MASKED FILE; `GIT -C X RM` UNDOES IT.",
         "COMMIT ABC123 HOLDS THE EMPTY FILE OR DECOY THIS CALL READ FOR .ENV, NOT THE MASKED FILE. ONCE GIT'S " \
         "INDEX IS PUT BACK, `GIT COMMIT --AMEND --NO-EDIT` REPAIRS THE COMMIT WHEN IT IS THE LAST ONE; AN " \
         "EARLIER ONE NEEDS A REBASE."]
      )
    end

    it "escapes a switched path, and pastes the command as it was given" do
      notes = described_class.new(switched: [["a\e.env", "main", "other", "git -C x checkout other -- $'a\\x1b.env'"]],
                                  held: [["b\e.env", "main", "other"]]).notes

      expect(notes).to eq(
        [format(Lain::Confine::DecoyGuard::SWITCHED, path: "a\\e.env", from: "main", to: "other",
                                                     command: "git -C x checkout other -- $'a\\x1b.env'"),
         format(Lain::Confine::DecoyGuard::SWITCHED_HELD, path: "b\\e.env", from: "main", to: "other")]
      )
    end

    it "says nothing for a settle that repaired nothing, in plain sentences by default" do
      expect([described_class.new.notes, described_class.new(unstaged: [".env"]).notes.sole])
        .to eq([[], format(Lain::Confine::DecoyGuard::UNSTAGED, path: ".env")])
    end
  end
end
