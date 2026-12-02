# frozen_string_literal: true

RSpec.describe Lain::Sandbox::LockfileHosts do
  let(:root) { Dir.mktmpdir("lockfile-hosts") }
  let(:extra) { [] }
  let(:crates) { { "index.crates.io" => "Cargo.lock", "static.crates.io" => "Cargo.lock" } }

  after do
    FileUtils.remove_entry(root)
    extra.each { FileUtils.remove_entry(_1) }
  end

  def fixture(name) = File.read(File.expand_path("../../fixtures/lockfiles/#{name}", __dir__))

  def repo(key, &block)
    SeedRepo.derived([:lockfile_hosts, key], into: root) do |dir|
      yield dir
      SeedRepo.git(dir, "add", "-A")
      SeedRepo.git(dir, "commit", "-q", "-m", "lockfiles")
    end
  end

  def committed(files)
    repo(files) { |dir| files.each { |name, body| File.write(File.join(dir, name), body) } }
  end

  def sparse(url) = %(source = "sparse+#{url}"\n)

  def npm(url) = JSON.generate("packages" => { "node_modules/x" => { "resolved" => url } })

  describe ".under" do
    it "pre-grants the crates.io hosts, each naming Cargo.lock" do
      committed("Cargo.lock" => fixture("crates_io/Cargo.lock"))

      expect(described_class.under(root)).to eq(crates)
    end

    it "leaves out a host the config always asks about, however it is spelled, and keeps the rest" do
      committed("Cargo.lock" => fixture("crates_io/Cargo.lock"))

      expect(described_class.under(root, always_ask: %w[Static.Crates.io.])).to eq("index.crates.io" => "Cargo.lock")
      expect(described_class.under(root, always_ask: %w[other.example])).to eq(crates)
    end

    it "pre-grants them for the sparse index name too" do
      committed("Cargo.lock" => sparse("https://index.crates.io/"))

      expect(described_class.under(root)).to eq(crates)
    end

    it "does not pre-grant a git dependency's host" do
      committed("Cargo.lock" => fixture("cargo_git/Cargo.lock"))

      expect(described_class.under(root)).to eq({})
    end

    it "does not pre-grant a private registry, an address, a port, userinfo or a local name" do
      committed("Cargo.lock" => fixture("cargo_sparse/Cargo.lock"))

      expect(described_class.under(root)).to eq({})
    end

    it "grants the rubygems hosts for a GEM remote, and nothing for a git remote" do
      committed("Gemfile.lock" => fixture("rubygems/Gemfile.lock"))

      expect(described_class.under(root)).to eq("rubygems.org" => "Gemfile.lock",
                                                "index.rubygems.org" => "Gemfile.lock")
    end

    it "grants the npm host for a resolved registry URL, and nothing for a git or forge tarball" do
      committed("package-lock.json" => fixture("npm/package-lock.json"))

      expect(described_class.under(root)).to eq("registry.npmjs.org" => "package-lock.json")
    end

    it "grants yarn's registry host from a yarn.lock" do
      committed("yarn.lock" => %(left-pad@^1:\n  version "1"\n  resolved "https://registry.yarnpkg.com/left-pad/-/x.tgz"\n))

      expect(described_class.under(root)).to eq("registry.yarnpkg.com" => "yarn.lock")
    end

    it "grants the rubygems hosts for an index remote too" do
      committed("Gemfile.lock" => "GEM\n  remote: https://index.rubygems.org/\n  specs:\n")

      expect(described_class.under(root)).to eq("rubygems.org" => "Gemfile.lock",
                                                "index.rubygems.org" => "Gemfile.lock")
    end

    it "grants nothing for a registry URL that is not a resolved value" do
      committed("package-lock.json" => JSON.generate("homepage" => "https://registry.npmjs.org/", "a" => ["https://registry.npmjs.org/"]))

      expect(described_class.under(root)).to eq({})
    end

    it "names a host by the first lockfile in the fixed order that holds it" do
      committed("yarn.lock" => %(  resolved "https://registry.yarnpkg.com/a"\n),
                "package-lock.json" => npm("https://registry.yarnpkg.com/a"))

      expect(described_class.under(root)).to eq("registry.yarnpkg.com" => "package-lock.json")
    end

    it "grants nothing for a registry URL that follows a prefix, in any lockfile format" do
      committed("Cargo.lock" => sparse("junk https://index.crates.io/"),
                "Gemfile.lock" => "GEM\n  remote: ftp://x/https://rubygems.org/\n",
                "yarn.lock" => %(  resolved "junk https://registry.yarnpkg.com/a"\n),
                "package-lock.json" => npm("git+https://registry.npmjs.org/x"))

      expect(described_class.under(root)).to eq({})
    end

    it "grants crates.io for the git index URL in any case and with a trailing slash, and for no other path" do
      committed("Cargo.lock" => %(source = "registry+HTTPS://GitHub.com/Rust-Lang/crates.io-index/"\n))
      expect(described_class.under(root)).to eq(crates)

      FileUtils.remove_entry(root)
      committed("Cargo.lock" => %(source = "registry+https://github.com/rust-lang/crates.io-index/extra"\n))
      expect(described_class.under(root)).to eq({})
    end

    it "finds resolved in an object inside an array" do
      committed("package-lock.json" => %({"packages":[{"resolved":"https://registry.npmjs.org/x"}]}))

      expect(described_class.under(root)).to eq("registry.npmjs.org" => "package-lock.json")
    end

    it "counts a Gemfile.lock remote only in a GEM section" do
      committed("Gemfile.lock" => "GIT\n  remote: https://rubygems.org/\n  specs:\n\nPATH\n  remote: https://rubygems.org/\n")

      expect(described_class.under(root)).to eq({})
    end

    it "reads the GEM section after a GIT one" do
      committed("Gemfile.lock" => "GIT\n  remote: https://github.com/a/b.git\n\nGEM\n  remote: https://rubygems.org/\n")

      expect(described_class.under(root)).to eq("rubygems.org" => "Gemfile.lock",
                                                "index.rubygems.org" => "Gemfile.lock")
    end

    it "spawns git twice, each bounded, however many lockfiles there are" do
      committed("Cargo.lock" => sparse("https://index.crates.io/"), "yarn.lock" => %(  resolved "https://registry.yarnpkg.com/a"\n))
      checkout = Lain::Isolation::WalkedCheckout.of(root)
      runs = []
      allow(checkout).to(receive(:run).and_wrap_original do |original, *args, **opts|
        (runs << [args.first, opts[:timeout]]) && original.call(*args, **opts)
      end)

      expect(described_class.under(root, checkout:).keys).to include("index.crates.io", "registry.yarnpkg.com")
      expect(runs).to eq([["ls-tree", 10], ["cat-file", 10]])
    end

    it "stops reading at a batch header that is not the blob listed" do
      cargo = sparse("https://index.crates.io/")
      yarn = %(  resolved "https://registry.yarnpkg.com/a"\n)
      committed("Cargo.lock" => cargo, "yarn.lock" => yarn)
      checkout = Lain::Isolation::WalkedCheckout.of(root)
      reply = "junk\n#{"x" * (cargo.bytesize + 1)}0 blob #{yarn.bytesize}\n#{yarn}\n"
      allow(checkout).to receive(:run).and_wrap_original do |original, *args, **opts|
        args.first == "cat-file" ? Struct.new(:exitstatus, :stdout).new(0, reply) : original.call(*args, **opts)
      end

      expect(described_class.under(root, checkout:)).to eq({})
    end

    [0, 1].each do |failing|
      it "answers nothing when git's spawn number #{failing + 1} times out" do
        committed("Cargo.lock" => sparse("https://index.crates.io/"))
        checkout = Lain::Isolation::WalkedCheckout.of(root)
        calls = 0
        allow(checkout).to receive(:run).and_wrap_original do |original, *args, **opts|
          raise Lain::Shell::Out::Timeout, "slow" if (calls += 1) == failing + 1

          original.call(*args, **opts)
        end

        expect(described_class.under(root, checkout:)).to eq({})
      end
    end

    it "keeps the first lockfile to name a host" do
      committed("Cargo.lock" => sparse("https://index.crates.io/"), "package-lock.json" => npm("https://registry.npmjs.org/x"))

      expect(described_class.under(root)).to eq(crates.merge("registry.npmjs.org" => "package-lock.json"))
    end

    {
      "https://evil.example.org/x.tgz" => [],
      "https://registry.npmjs.org.evil.example/x.tgz" => [],
      "https://registry.npmjs.org:8443/x.tgz" => [],
      "https://user@registry.npmjs.org/x.tgz" => [],
      "https://user:pw@registry.npmjs.org/x.tgz" => [],
      "https://REGISTRY.NPMJS.ORG/x.tgz" => ["registry.npmjs.org"],
      "http://registry.npmjs.org/x.tgz" => [],
      "https://registry.npmjs.оrg/x.tgz" => [],
      "https://registry.npmjs.org./x.tgz" => [],
      "https://*.npmjs.org/x.tgz" => [],
      "https://registry.npmjs.org\u0000.evil.example/x.tgz" => [],
      "https://10.0.0.5/x.tgz" => []
    }.each do |url, granted|
      it "answers #{granted.inspect} for a resolved #{url.inspect}" do
        committed("package-lock.json" => npm(url))

        expect(described_class.under(root).keys).to eq(granted)
      end
    end

    it "answers for the same spellings in a Cargo.lock" do
      committed("Cargo.lock" => [sparse("https://index.crates.io:8443/"), sparse("https://index.crates.io./"),
                                 sparse("http://index.crates.io/"), sparse("https://u@index.crates.io/")].join)

      expect(described_class.under(root)).to eq({})
    end

    it "answers nothing for a package-lock that repeats a key, whichever copy a parser would keep" do
      committed("package-lock.json" => %({"packages":{"a":{"resolved":"https://registry.npmjs.org/a"},"a":{"resolved":"https://registry.npmjs.org/b"}}}))

      expect(described_class.under(root)).to eq({})
    end

    it "finds resolved where a lockfile v1 nests it and ignores it where it is no string or lies in a value" do
      body = JSON.generate("dependencies" => { "a" => { "dependencies" => { "b" => { "resolved" => 7 } } } },
                           "name" => "resolved https://evil.example.org/", "resolved" => ["https://evil.example.org/"],
                           "x" => { "resolved" => { "resolved" => "https://registry.npmjs.org/y" } })
      committed("package-lock.json" => body)

      expect(described_class.under(root)).to eq("registry.npmjs.org" => "package-lock.json")
    end

    it "reads HEAD, so a working-tree edit grants nothing" do
      committed("Cargo.lock" => fixture("crates_io/Cargo.lock"))
      File.write(File.join(root, "Cargo.lock"), "")
      File.write(File.join(root, "package-lock.json"), npm("https://registry.npmjs.org/x"))

      expect(described_class.under(root)).to eq(crates)
    end

    it "answers nothing for a lockfile that is a link" do
      repo(:link) { |dir| File.symlink(sparse("https://index.crates.io/"), File.join(dir, "Cargo.lock")) }

      expect(described_class.under(root)).to eq({})
    end

    it "answers nothing for a lockfile that is a gitlink" do
      committed("README" => "x")
      sha = SeedRepo.git(root, "rev-parse", "HEAD").stdout.strip
      SeedRepo.git(root, "update-index", "--add", "--cacheinfo", "160000,#{sha},Cargo.lock")
      SeedRepo.git(root, "commit", "-q", "-m", "gitlink")

      expect(described_class.under(root)).to eq({})
    end

    it "runs no filter, textconv, fsmonitor or include the repository's config or attributes name" do
      committed("Cargo.lock" => fixture("crates_io/Cargo.lock"))
      marker = File.join(root, "ran")
      included = File.join(root, "included.cfg")
      File.write(included, "[filter \"lf\"]\n\tsmudge = touch #{marker}\n\tprocess = touch #{marker}\n")
      File.write(File.join(root, ".gitattributes"), "Cargo.lock filter=lf diff=lf text\n")
      SeedRepo.git(root, "config", "diff.lf.textconv", "touch #{marker}; cat")
      SeedRepo.git(root, "config", "core.fsmonitor", "touch #{marker}; echo")
      SeedRepo.git(root, "config", "include.path", included)

      expect(described_class.under(root)).to eq(crates)
      expect(File.exist?(marker)).to be(false)
    end

    it "answers nothing for invalid UTF-8 in a host, and still reads a lockfile with some elsewhere" do
      committed("package-lock.json" => %({"packages":{"a":{"resolved":"https://registry.npmjs.org/\xFF"}}}).b)
      expect(described_class.under(root)).to eq("registry.npmjs.org" => "package-lock.json")

      FileUtils.remove_entry(root)
      committed("Cargo.lock" => sparse("https://index.crates.io\xFF/").b)
      expect(described_class.under(root)).to eq({})
    end

    it "answers nothing for a directory that is no repository" do
      expect(described_class.under(root)).to eq({})
    end

    it "answers nothing for a repository with no commit" do
      SeedRepo.git(root, "init", "-q")
      File.write(File.join(root, "Cargo.lock"), sparse("https://index.crates.io/"))
      SeedRepo.git(root, "add", "-A")

      expect(described_class.under(root)).to eq({})
    end

    it "answers nothing for a lockfile past the size bound" do
      committed("Cargo.lock" => "#{sparse("https://index.crates.io/")}#{"#" * 5_000_000}")

      expect(described_class.under(root)).to eq({})
    end

    it "answers nothing for a package-lock.json nested past the depth bound" do
      committed("package-lock.json" => %(#{'{"a":' * 200}{"resolved":"https://registry.npmjs.org/x"}#{"}" * 200}))

      expect(described_class.under(root)).to eq({})
    end

    describe "where the root sits" do
      it "reads the root's own lockfile in a larger repository, not the top's" do
        repo(:nested) do |dir|
          FileUtils.mkdir_p(File.join(dir, "sub"))
          File.write(File.join(dir, "Cargo.lock"), sparse("https://index.crates.io/"))
          File.write(File.join(dir, "sub", "package-lock.json"), npm("https://registry.npmjs.org/x"))
        end

        expect(described_class.under(File.join(root, "sub"))).to eq("registry.npmjs.org" => "package-lock.json")
      end

      it "reads a linked worktree at its own HEAD" do
        committed("Cargo.lock" => fixture("crates_io/Cargo.lock"))
        linked = "#{root}-linked"
        extra << linked
        SeedRepo.git(root, "worktree", "add", "-q", "--detach", linked)

        expect(described_class.under(linked)).to eq(crates)
      end

      it "reads a bare repository at its HEAD" do
        committed("Cargo.lock" => fixture("crates_io/Cargo.lock"))
        bare = "#{root}-bare"
        extra << bare
        SeedRepo.git(root, "clone", "-q", "--bare", ".", bare)

        expect(described_class.under(bare)).to eq(crates)
      end
    end
  end
end
