# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Tools::GitShow, :seam do
  subject(:tool) { described_class.new }

  let(:repo) { @repo }
  let(:cwd) { repo }
  let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: {})) }
  let(:run_log) { "run 8 started\nrun 8 passed\n" }

  around do |example|
    Dir.mktmpdir("git-show") do |dir|
      @repo = File.realpath(dir)
      example.run
    end
  end

  before do
    git("init", "-q", "-b", "main")
    commit("README.md", "the main branch\n", "start")
    git("checkout", "-q", "-b", "spike/m0")
    commit(".spike-logs/run8.out", run_log, "keep run 8's log")
    5.times { |n| commit("notes.md", "note #{n}\n", "note #{n}") }
    git("checkout", "-q", "main")
  end

  # A hook exports GIT_DIR and GIT_INDEX_FILE into its children, so the fixture's git is scrubbed of them.
  def git(*args)
    system(SeedRepo::SCRUB, "git", "-C", repo, "-c", "user.name=spec",
           "-c", "user.email=spec@example.com", *args, exception: true, out: File::NULL, err: File::NULL)
  end

  def commit(path, content, message)
    FileUtils.mkdir_p(File.dirname(File.join(repo, path)))
    File.write(File.join(repo, path), content)
    git("add", "--", path)
    git("commit", "-q", "-m", message)
  end

  def show(input) = tool.call(input, Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: session))

  describe "a file on another ref" do
    it "returns the file's text from that ref, though the checkout does not hold it" do
      expect(File.exist?(File.join(repo, ".spike-logs/run8.out"))).to be(false)

      expect(show(ref: "spike/m0", path: ".spike-logs/run8.out")).to eq(Lain::Tool::Result.ok(run_log))
    end

    it "returns a window of it, labelled as partial, as read_file does" do
      result = show(ref: "spike/m0", path: ".spike-logs/run8.out", offset: 2, limit: 1)

      expect(result.text).to start_with("run 8 passed\n").and include("window only: lines 2-2")
    end

    it "refuses a blob over read_file's ceiling and names the window that reads it" do
      big = "#{"x" * 99}\n" * ((Lain::Tools::ReadFile::BOUND.limit / 100) + 10)
      commit("big.log", big, "big")

      result = show(ref: "main", path: "big.log")

      expect(result).to be_error
      expect(result.text).to include("offset and limit")
      expect(show(ref: "main", path: "big.log", limit: 3).text).to start_with("#{"x" * 99}\n" * 3)
    end

    it "answers a path the ref does not hold with an error" do
      expect(show(ref: "main", path: ".spike-logs/run8.out").text).to include("main does not hold .spike-logs/run8.out")
    end

    it "refuses a path naming a directory" do
      expect(show(ref: "spike/m0", path: ".spike-logs").text).to include("not a file")
    end

    it "reads a path relative to a subdirectory it is run from, as the boundary judged it" do
      commit("notes.md", "root notes\n", "root notes")
      commit("docs/notes.md", "docs notes\n", "docs notes")
      inside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: File.join(repo, "docs"), env: {}))

      result = tool.call({ ref: "main", path: "notes.md" }, Lain::Tool::Invocation.new(context: inside))

      expect(result).to eq(Lain::Tool::Result.ok("docs notes\n"))
    end

    # Git reads `<sha>:.//etc/passwd` as the repository's own etc/passwd, while the boundary judged /etc/passwd.
    it "refuses an absolute path rather than reading the repository's file of that name" do
      commit("etc/passwd", "the repository's own\n", "etc")

      result = show(ref: "main", path: "/etc/passwd")

      expect(result).to be_error
      expect(result.text).to include("relative to your working directory")
    end

    # One line per lookup on git's stdin, so a line break would ask git a second question.
    it "refuses a path holding a line break" do
      result = show(ref: "main", path: "nothing\nREADME.md")

      expect(result).to be_error
      expect(result.text).to include("line break")
    end

    # A loose object whose header inflates and whose body does not: the size check passes and the read fails.
    it "refuses a window when git fails partway through the blob" do
      commit("broken.txt", "line\n" * 2000, "broken")
      oid = SeedRepo.git(repo, "rev-parse", "main:broken.txt").stdout.strip
      object = File.join(repo, ".git/objects", oid[0, 2], oid[2..])
      File.chmod(0o644, object)
      File.truncate(object, File.size(object) / 2)

      result = show(ref: "main", path: "broken.txt", limit: 1_000_000)

      expect(result).to be_error
      expect(result.text).to include("git could not read main:broken.txt")
    end

    it "refuses a blob that is not UTF-8 text" do
      commit("bin.dat", "\xFF\xFE\x00binary".b, "binary")

      expect(show(ref: "main", path: "bin.dat").text).to include("not valid UTF-8")
    end
  end

  describe "a ref's log" do
    it "returns that many lines of oneline log" do
      lines = show(ref: "spike/m0", log: 5).text.lines

      expect(lines.size).to eq(5)
      expect(lines.first).to match(/\A\h{7,} note 4\n\z/)
    end

    it "refuses a log over the result ceiling and names a smaller one" do
      git("commit", "-q", "--allow-empty", "-m", "s" * (Lain::Tool::Bounds::CEILINGS.fetch("git_show") + 10))

      result = show(ref: "main", log: 1)

      expect(result).to be_error
      expect(result.text).to include("fewer commits")
    end

    it "refuses a count over 50" do
      expect do
        tool.call({ ref: "main", log: 51 })
      end.to raise_error(Lain::Tool::InvalidInput, /log must be less than or equal to 50/i)
    end

    it "refuses a path and a log together" do
      expect { tool.call({ ref: "main", path: "README.md", log: 2 }) }
        .to raise_error(Lain::Tool::InvalidInput, /path or log/)
    end
  end

  describe "the refs it accepts" do
    it "answers a ref the repository does not reach with an error" do
      expect(show(ref: "nowhere", log: 1).text).to include("nowhere is not a commit this repository reaches")
    end

    # A NUL ends an argv string, and git would read a different ref than the one named.
    it "refuses a ref or a path holding a NUL, naming why" do
      expect(show(ref: "main\0x", log: 1).text).to include("the ref holds a NUL")
      expect(show(ref: "main", path: "README\0.md").text).to include("the path holds a NUL")
    end

    # Peeled, so a blob or tree sha cannot stand in for the commit a path is looked up in.
    it "refuses a blob or a tree named as the ref" do
      blob = SeedRepo.git(repo, "rev-parse", "main:README.md").stdout.strip
      tree = SeedRepo.git(repo, "rev-parse", "main^{tree}").stdout.strip

      expect(show(ref: blob, log: 1).text).to include("#{blob} is not a commit this repository reaches")
      expect(show(ref: tree, path: "README.md").text).to include("#{tree} is not a commit this repository reaches")
    end

    it "answers outside a git checkout with an error" do
      Dir.mktmpdir do |plain|
        outside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: plain, env: {}))
        result = tool.call({ ref: "main", log: 1 }, Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: outside))

        expect(result.text).to include("not inside a git checkout")
      end
    end

    # An alternate store lends the checkout another repository's objects, so a ref could read them.
    it "refuses every ref while the object store borrows from an alternate" do
      Dir.mktmpdir do |other|
        system(SeedRepo::SCRUB, "git", "init", "-q", other, exception: true, out: File::NULL)
        File.write(File.join(repo, ".git/objects/info/alternates"), "#{other}/.git/objects\n")

        expect(show(ref: "main", log: 1).text).to include("alternate")
        expect(show(ref: "spike/m0", path: ".spike-logs/run8.out").text).to include("alternate")
      end
    end

    # Judged by where the store really is: each way below lends the checkout another repository's objects.
    describe "a store that is not the checkout's own" do
      let(:other) { File.join(File.dirname(repo), "#{File.basename(repo)}-other") }

      before do
        FileUtils.mkdir_p(other)
        system(SeedRepo::SCRUB, "git", "-C", other, "init", "-q", "-b", "main", exception: true, out: File::NULL)
        File.write(File.join(other, "secret-notes.txt"), "OTHER REPO SECRET\n")
        system(SeedRepo::SCRUB, "git", "-C", other, "add", ".", exception: true)
        system(SeedRepo::SCRUB, "git", "-C", other, "-c", "user.name=spec", "-c", "user.email=spec@example.com",
               "commit", "-q", "-m", "theirs", exception: true)
        system(SeedRepo::SCRUB, "git", "-C", other, "branch", "theirs", exception: true)
      end

      after { FileUtils.rm_rf(other) }

      def expect_borrowed(result)
        expect(result.text).not_to include("OTHER REPO SECRET")
        expect(result.text).to include("its own git dir")
      end

      it "refuses a commondir planted in the checkout's git dir" do
        File.write(File.join(repo, ".git/commondir"), "#{other}/.git\n")

        expect_borrowed(show(ref: "theirs", path: "secret-notes.txt"))
      end

      it "refuses an objects dir linked to another store" do
        sha = SeedRepo.git(other, "rev-parse", "theirs").stdout.strip
        objects = File.join(repo, ".git/objects")
        FileUtils.mv(objects, "#{objects}.mine")
        File.symlink(File.join(other, ".git/objects"), objects)
        File.write(File.join(repo, ".git/refs/heads/theirs"), "#{sha}\n")

        expect_borrowed(show(ref: "theirs", path: "secret-notes.txt"))
      end

      it "refuses a .git file naming another repository's git dir" do
        fake = File.join(repo, "fake")
        FileUtils.mkdir_p(fake)
        File.write(File.join(fake, ".git"), "gitdir: #{other}/.git\n")
        inside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: fake, env: {}))

        expect_borrowed(tool.call({ ref: "theirs", path: "secret-notes.txt" },
                                  Lain::Tool::Invocation.new(context: inside)))
      end

      it "refuses a .git that is a link to another repository's git dir" do
        linked = File.join(repo, "linked")
        FileUtils.mkdir_p(linked)
        File.symlink(File.join(other, ".git"), File.join(linked, ".git"))
        inside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: linked, env: {}))

        expect_borrowed(tool.call({ ref: "theirs", path: "secret-notes.txt" },
                                  Lain::Tool::Invocation.new(context: inside)))
      end

      # A submodule's git dir carries no commondir, so only where it sits says whose it is.
      it "refuses a .git file naming a submodule-shaped git dir outside any superproject's modules" do
        admin = File.join(File.dirname(repo), "#{File.basename(repo)}-sm", ".git", "modules", "m")
        FileUtils.mkdir_p(File.dirname(admin))
        system(SeedRepo::SCRUB, "git", "clone", "-q", "--bare", other, admin, exception: true, out: File::NULL,
                                                                              err: File::NULL)
        worktree = File.join(repo, "wt")
        FileUtils.mkdir_p(worktree)
        File.write(File.join(admin, "config"), "[core]\n\tbare = false\n\tworktree = #{worktree}\n", mode: "a")
        File.write(File.join(worktree, ".git"), "gitdir: #{admin}\n")
        inside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: worktree, env: {}))

        expect_borrowed(tool.call({ ref: "main", path: "secret-notes.txt" },
                                  Lain::Tool::Invocation.new(context: inside)))
      ensure
        FileUtils.rm_rf(File.dirname(admin, 3)) if admin
      end

      it "reads inside a real submodule of the checkout" do
        system(SeedRepo::SCRUB, "git", "-C", repo, "-c", "protocol.file.allow=always", "submodule", "add", "-q",
               other, "vendor/other", exception: true, out: File::NULL, err: File::NULL)
        inside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: File.join(repo, "vendor/other"), env: {}))

        result = tool.call({ ref: "HEAD", path: "secret-notes.txt" }, Lain::Tool::Invocation.new(context: inside))

        expect(result).to eq(Lain::Tool::Result.ok("OTHER REPO SECRET\n"))
      end

      # Each lends git another store's objects from inside the checkout's own objects dir.
      describe "a link under the checkout's own objects dir" do
        let(:theirs) { SeedRepo.git(other, "rev-parse", "theirs").stdout.strip }
        let(:objects) { File.join(repo, ".git/objects") }

        before { File.write(File.join(repo, ".git/refs/heads/theirs"), "#{theirs}\n") }

        def expect_linked(result)
          expect(result.text).not_to include("OTHER REPO SECRET")
          expect(result.text).to include("a link under its objects dir")
        end

        it "refuses a pack file of another repository linked into the pack dir" do
          SeedRepo.git(other, "gc", "-q")
          Dir[File.join(other, ".git/objects/pack/pack-*")].each do |pack|
            File.symlink(pack, File.join(objects, "pack", File.basename(pack)))
          end

          expect_linked(show(ref: "theirs", path: "secret-notes.txt"))
        end

        it "refuses a pack dir replaced by a link to another repository's" do
          SeedRepo.git(other, "gc", "-q")
          FileUtils.rm_rf(File.join(objects, "pack"))
          File.symlink(File.join(other, ".git/objects/pack"), File.join(objects, "pack"))

          expect_linked(show(ref: "theirs", path: "secret-notes.txt"))
        end

        it "refuses loose objects of another repository linked in one by one" do
          SeedRepo.git(other, "rev-list", "--objects", "--all").stdout.lines.map { _1.split.first }.each do |sha|
            FileUtils.mkdir_p(File.join(objects, sha[0, 2]))
            loose = File.join(objects, sha[0, 2], sha[2..])
            File.symlink(File.join(other, ".git/objects", sha[0, 2], sha[2..]), loose) unless File.exist?(loose)
          end

          expect_linked(show(ref: "theirs", path: "secret-notes.txt"))
        end

        it "refuses an info dir replaced by a link" do
          elsewhere = File.join(other, "info-elsewhere")
          FileUtils.mkdir_p(elsewhere)
          FileUtils.rm_rf(File.join(objects, "info"))
          File.symlink(elsewhere, File.join(objects, "info"))

          expect_linked(show(ref: "theirs", path: "secret-notes.txt"))
        end
      end

      # The objects dir is held open from the check on, so a path swapped afterwards is not what git reads.
      it "keeps reading the objects dir it vetted when the path is swapped for a link after the check" do
        repository = described_class::Repository.at(repo)
        sha = repository.commit("main")
        oid = SeedRepo.git(repo, "rev-parse", "#{sha}:README.md").stdout.strip
        objects = File.join(repo, ".git/objects")
        FileUtils.mv(objects, "#{objects}.vetted")
        File.symlink(File.join(other, ".git/objects"), objects)

        expect(repository.run("cat-file", "blob", "#{sha}:README.md")).to eq(["the main branch\n", true])
        expect(repository.stream("cat-file", "blob", oid, &:read)).to eq(["the main branch\n", true])
      ensure
        repository&.close
      end

      # A real linked worktree's .git names an admin dir under its main checkout, which names it back.
      it "reads from a linked worktree of the checkout" do
        linked = File.join(other, "linked")
        git("worktree", "add", "-q", linked, "spike/m0")
        inside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: linked, env: {}))

        result = tool.call({ ref: "spike/m0", path: ".spike-logs/run8.out" },
                           Lain::Tool::Invocation.new(context: inside))

        expect(result).to eq(Lain::Tool::Result.ok(run_log))
      end
    end

    it "refuses a path naming a submodule, whose objects are another repository's" do
      sub = File.join(repo, "vendor/sub")
      FileUtils.mkdir_p(sub)
      system(SeedRepo::SCRUB, "git", "-C", sub, "init", "-q", exception: true, out: File::NULL)
      system(SeedRepo::SCRUB, "git", "-C", sub, "-c", "user.name=spec",
             "-c", "user.email=spec@example.com", "commit", "-q", "--allow-empty", "-m", "s", exception: true)
      git("add", "vendor/sub")
      git("commit", "-q", "-m", "gitlink")

      expect(show(ref: "main", path: "vendor/sub").text).to include("not a file")
      expect(show(ref: "main", path: "vendor/sub/anything")).to be_error
    end
  end

  # The same name judged the same way: git_show's path is a path in a ref, and the boundary reads it by name.
  describe "secrets and protected paths, as read_file meets them" do
    let(:home) { File.realpath(Dir.mktmpdir("git-show-home")) }
    let(:policy) { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: repo)) }
    let(:api_key) { "sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE" }

    after { FileUtils.rm_rf(home) }

    def call(name, input) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input:)

    def through(stack, effect, with:)
      stack.call({ effect:, context: session }) do |inner|
        invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: inner.fetch(:context))
        inner.merge(result: with.call(inner.fetch(:effect).input, invocation))
      end.fetch(:result)
    end

    it "refuses a denied path and gates a sensitive one exactly as read_file does for the same name" do
      %w[.netrc .ssh/id_rsa .env .lain/config.rb README.md].each do |path|
        shown = call("git_show", { "ref" => "main", "path" => path })
        read = call("read_file", { "path" => path })

        expect(policy.denial(shown, cwd: repo)&.verdict).to eq(policy.denial(read, cwd: repo)&.verdict), path
        expect(policy.gates?(shown, cwd: repo)).to eq(policy.gates?(read, cwd: repo)), path
      end
      expect(policy.denial(call("git_show", { "ref" => "main", "path" => ".netrc" }), cwd: repo)).not_to be_nil
    end

    it "is refused at the sensitivity layer before git runs" do
      stack = Lain::Middleware::Stack.new([Lain::Middleware::Sensitivity.new(sensitivity: policy)])

      result = through(stack, call("git_show", { "ref" => "main", "path" => ".netrc" }), with: tool)

      expect(result).to be_error
      expect(result.text).to include(".netrc")
    end

    # A ref's blob is its own key, so reconciling it cannot drop what a human released in the working tree.
    it "leaves a human's release of the working tree's file standing after a read of an older version" do
      commit("settings.txt", "API_KEY=#{api_key}\n", "old settings")
      path = File.join(repo, "settings.txt")
      File.write(path, "API_KEY=sk-ant-api03-ZZ1vK2mR7xT4wL8nB3jH6yD1sA5fG9qW\n")
      ledger = Lain::Sensitivity::Ledger.new
      working = Lain::Sensitivity::Regions.detect(File.read(path), checksums: false)
      ledger.release(path, working, authority: :human)
      redact = Lain::Middleware::RedactSecretReads.new(identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []),
                                                       ledger:, queue: Lain::Middleware::RedactSecretReads::Unqueued)

      older = call("git_show", { "ref" => "main", "path" => "settings.txt" })
      shown = through(Lain::Middleware::Stack.new([redact]), older, with: tool)

      expect(shown.text).not_to include(api_key)
      expect(ledger.released?(path, working.first.digest)).to be(true)
    end

    # A file may be named anything but a NUL, so a real `settings.txt@{main}` is a near miss of the ref's key.
    it "does not hand a release of a file named like a ref's blob to that blob" do
      commit("settings.txt", "API_KEY=#{api_key}\n", "settings")
      near = File.join(repo, "settings.txt@{main}")
      File.write(near, "API_KEY=#{api_key}\n")
      ledger = Lain::Sensitivity::Ledger.new
      ledger.release(near, Lain::Sensitivity::Regions.detect(File.read(near), checksums: false), authority: :human)
      redact = Lain::Middleware::RedactSecretReads.new(identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []),
                                                       ledger:, queue: Lain::Middleware::RedactSecretReads::Unqueued)

      shown = through(Lain::Middleware::Stack.new([redact]),
                      call("git_show", { "ref" => "main", "path" => "settings.txt" }), with: tool)

      expect(shown.text).not_to include(api_key)
    end

    it "masks a secret region in the blob exactly as read_file masks the same bytes" do
      secret = "API_KEY=#{api_key}\nDEBUG=true\n"
      commit("settings.txt", secret, "settings")
      git("rm", "-q", "settings.txt")
      git("commit", "-q", "-m", "drop settings")
      File.write(File.join(repo, "copy.txt"), secret)
      redact = Lain::Middleware::RedactSecretReads.new(identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []),
                                                       ledger: Lain::Sensitivity::Ledger.new,
                                                       queue: Lain::Middleware::RedactSecretReads::Unqueued)
      stack = Lain::Middleware::Stack.new([redact])

      shown = through(stack, call("git_show", { "ref" => "main~1", "path" => "settings.txt" }), with: tool)
      read = through(stack, call("read_file", { "path" => "copy.txt" }), with: Lain::Tools::ReadFile.new)

      expect(shown.text).not_to include(api_key)
      expect(shown).to eq(read)
    end
  end

  # Run inside a clone lain cut, the shape every child's checkout takes under the worktree isolation: the
  # clone borrows its objects from upstream and holds no refs, so the ref is resolved in upstream itself.
  describe "inside a clone lease lain cut" do
    let(:lease_root) { File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(repo)) }
    let(:lease) { File.join(lease_root, "a") }
    let(:cwd) { lease }

    before do
      commit("docs/guide.md", "the guide\n", "guide")
      FileUtils.mkdir_p(lease_root)
      registry = Lain::Isolation::Clone::Registry.new(repo_root: repo, root: lease_root,
                                                      shell_out_factory: Lain::Shell::Out.public_method(:new))
      tip = SeedRepo.git(repo, "rev-parse", "main").stdout.strip
      cut = registry.add(lease, tip, reason: "spec")
      raise "the lease was not cut: #{cut.inspect}" unless Lain::Shell::Out.ok?(cut)
    end

    after { FileUtils.rm_rf(lease_root) }

    it "reads a file on a ref the clone does not carry, from the repository lain cut it from" do
      expect(File.read(File.join(lease, ".git/objects/info/alternates"))).to include(repo)

      expect(show(ref: "spike/m0", path: ".spike-logs/run8.out")).to eq(Lain::Tool::Result.ok(run_log))
    end

    it "reads that ref's log" do
      expect(show(ref: "spike/m0", log: 2).text.lines.map { _1.split(" ", 2).last })
        .to eq(["note 4\n", "note 3\n"])
    end

    it "reads a path relative to a subdirectory of the clone" do
      inside = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: File.join(lease, "docs"), env: {}))

      result = tool.call({ ref: "main", path: "guide.md" }, Lain::Tool::Invocation.new(context: inside))

      expect(result).to eq(Lain::Tool::Result.ok("the guide\n"))
    end

    it "refuses a path that climbs out of the repository" do
      expect(show(ref: "main", path: "../outside.txt").text).to include("outside the repository")
    end

    # HEAD names the clone's own commit, which upstream's HEAD is not, so it is resolved in the clone.
    describe "after the reviewer commits in the clone" do
      let(:cut_at) { SeedRepo.git(repo, "rev-parse", "main").stdout.strip }

      before do
        File.write(File.join(lease, "docs/guide.md"), "the clone's edit\n")
        SeedRepo.git(lease, "-c", "user.name=spec", "-c", "user.email=spec@example.com", "commit", "-q", "-am", "edit")
      end

      it "reads HEAD~1 as the commit the clone was cut at" do
        expect(show(ref: "HEAD~1", path: "docs/guide.md")).to eq(Lain::Tool::Result.ok("the guide\n"))
      end

      it "refuses HEAD, which upstream does not hold, naming the commit the clone was cut at" do
        result = show(ref: "HEAD", path: "docs/guide.md")

        expect(result).to be_error
        expect(result.text).to include("not in the repository it was cut from").and include(cut_at)
      end
    end

    # Only names the clone answers for itself; a branch that merely starts like one is upstream's.
    it "reads branches named HEADLINE and @foo from upstream" do
      git("branch", "HEADLINE", "spike/m0")
      git("branch", "@foo", "spike/m0")

      expect([show(ref: "HEADLINE", log: 1), show(ref: "@foo", log: 1)].map { _1.text.split(" ", 2).last })
        .to eq(["note 4\n", "note 4\n"])
    end

    it "refuses a commondir planted in upstream's git dir" do
      File.write(File.join(repo, ".git/commondir"), "#{repo}/.git\n")

      expect(show(ref: "main", log: 1).text).to include("its own git dir")
    end

    it "refuses every ref while upstream itself borrows from an alternate" do
      Dir.mktmpdir do |other|
        system(SeedRepo::SCRUB, "git", "init", "-q", other, exception: true, out: File::NULL)
        File.write(File.join(repo, ".git/objects/info/alternates"), "#{other}/.git/objects\n")

        expect(show(ref: "main", log: 1).text).to include("alternate")
      end
    end
  end

  # A dir that cannot be opened is a different fault from one that is not the checkout's own, and says so.
  it "refuses an objects dir it cannot hold open, saying so" do
    objects = File.join(repo, ".git/objects")
    File.chmod(0o000, objects)

    expect { described_class::Objects.pinned(File.realpath(objects)) }
      .to raise_error(described_class::Refusal, /could not hold the objects dir open/)
  ensure
    File.chmod(0o755, objects)
  end

  # Only what is open inside this example's own repository: the process's other descriptors come and go with the
  # collector and other threads.
  def open_in_repo
    Dir.children("/proc/self/fd").filter_map { |number| descriptor_target(number) }.select { _1.start_with?(repo) }
  end

  def descriptor_target(number)
    File.readlink("/proc/self/fd/#{number}")
  rescue SystemCallError
    nil
  end

  # Every call lets go of the objects dir it held, refused or not.
  it "leaves no descriptor open after a call that read and one that was refused" do
    show(ref: "spike/m0", path: ".spike-logs/run8.out")
    show(ref: "main", path: "nothing-here.txt")

    expect(open_in_repo).to eq([])
  end

  # An alternates file written while the call runs is caught after the last git, through the dir that was held.
  it "refuses a read whose objects dir gained an alternates file while git ran" do
    alternates = File.join(repo, ".git/objects/info/alternates")
    allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **opts|
      if args.flatten.include?("--batch-check=%(objectname) %(objecttype) %(objectsize)")
        File.write(alternates,
                   "#{repo}/.git/objects\n")
      end
      original.call(*args, **opts)
    end

    result = show(ref: "spike/m0", path: ".spike-logs/run8.out")

    expect(result).to be_error
    expect(result.text).to include("alternate")
  end

  # The vetting names the dir by path, so a link swapped in before the open is caught when the open lands elsewhere.
  it "refuses to pin an objects dir that is a link by the time it is opened" do
    objects = File.join(repo, ".git/objects")
    vetted = File.realpath(objects)
    FileUtils.mv(objects, "#{objects}.moved")
    File.symlink("#{objects}.moved", objects)

    expect { described_class::Objects.pinned(vetted) }.to raise_error(described_class::Refusal, /moved/)
  end

  # The window's git is bounded as every other git lain runs: a child that outlives it is killed, not waited on.
  it "refuses a stream whose git outlives its bound" do
    repository = described_class::Repository.at(repo, timeout: 0.2)

    expect { repository.stream("-c", "alias.stall=!sleep 30", "stall", &:read) }
      .to raise_error(described_class::Refusal, /longer than 0.2 seconds/)
  end

  # In a partial clone a read meeting a missing object fetches it, through a program the repository's config names.
  it "spawns every git, the streamed window's included, refusing a lazy fetch" do
    spawns = []
    allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **opts|
      env, *argv = args.first.is_a?(Hash) ? args : [{}, *args]
      spawns << [env, argv, opts]
      original.call(*args, **opts)
    end

    show(ref: "spike/m0", log: 1)
    show(ref: "spike/m0", path: ".spike-logs/run8.out", limit: 1)

    streamed = spawns.select { |_, argv, _| argv.include?("blob") }
    expect(streamed.size).to eq(1)
    expect(streamed.first.first).to include("GIT_NO_LAZY_FETCH" => "1")
    expect(spawns.map(&:first)).to all(include("GIT_NO_LAZY_FETCH" => "1"))
  end

  it "is read-only, ungated and not run concurrently" do
    expect([tool.side_effects?, tool.requires_approval?, tool.parallel_safe?]).to eq([false, false, false])
  end
end
