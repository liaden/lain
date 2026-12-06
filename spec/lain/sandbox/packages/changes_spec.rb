# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Packages::Changes do
  let(:root) { Dir.mktmpdir("packages-changes") }

  after { FileUtils.remove_entry(root) }

  def lock(*gems)
    "GEM\n  remote: https://rubygems.org/\n  specs:\n#{gems.map { "    #{_1}\n" }.join}\nPLATFORMS\n  ruby\n"
  end

  def committed(files)
    SeedRepo.derived([:packages_changes, files], into: root) do |dir|
      files.each { |name, body| File.write(File.join(dir, name), body) }
      SeedRepo.git(dir, "add", "-A")
      SeedRepo.git(dir, "commit", "-q", "-m", "lockfiles")
    end
  end

  def changes = described_class.under(root)

  it "is empty for a lockfile that is as HEAD holds it" do
    committed("Gemfile.lock" => lock("rack (3.0.8)"))

    expect(changes).to be_empty
  end

  it "is empty for a project with no lockfile" do
    committed("README" => "x")

    expect(changes).to be_empty
  end

  it "trusts the pins on disk for a root with no HEAD, as it trusts HEAD's" do
    Dir.mktmpdir("no-repo") do |dir|
      File.write(File.join(dir, "Gemfile.lock"), lock("rack (3.0.8)"))

      expect(described_class.under(dir)).to be_empty
    end
  end

  it "names a new package and a raised one, with the version it was raised from" do
    committed("Gemfile.lock" => lock("rack (3.0.8)", "racc (1.7.3)"))
    File.write(File.join(root, "Gemfile.lock"), lock("rack (3.1.0)", "racc (1.7.3)", "rexml (3.2.6)"))

    expect(changes).to contain_exactly(
      have_attributes(ecosystem: :bundler, name: "rack", version: "3.1.0", previous: "3.0.8"),
      have_attributes(ecosystem: :bundler, name: "rexml", version: "3.2.6", previous: nil)
    )
  end

  it "reads a transitive package from the lockfile as it reads a direct one" do
    committed("Gemfile.lock" => lock("rack (3.0.8)"))
    File.write(File.join(root, "Gemfile.lock"), lock("rack (3.0.8)", "mustermann (3.0.0)", "ruby2_keywords (0.0.5)"))

    expect(changes.map(&:name)).to contain_exactly("mustermann", "ruby2_keywords")
  end

  it "does not name a package that was dropped, or one whose lockfile was only reordered" do
    committed("Gemfile.lock" => lock("rack (3.0.8)", "racc (1.7.3)"))
    File.write(File.join(root, "Gemfile.lock"), lock("racc (1.7.3)"))

    expect(changes).to be_empty
  end

  it "names every package of a lockfile HEAD does not hold" do
    committed("README" => "x")
    File.write(File.join(root, "Cargo.lock"), %([[package]]\nname = "serde"\nversion = "1.0.200"\nsource = "sparse+https://index.crates.io/"\n))

    expect(changes).to contain_exactly(have_attributes(ecosystem: :cargo, name: "serde", version: "1.0.200",
                                                       previous: nil))
  end

  it "reads each ecosystem's lockfile in the one pass" do
    committed("README" => "x")
    File.write(File.join(root, "Gemfile.lock"), lock("rack (3.0.8)"))
    File.write(File.join(root, "package-lock.json"),
               %({"packages":{"node_modules/left-pad":{"version":"1.3.0","resolved":"https://registry.npmjs.org/x"}}}))

    expect(changes.map(&:ecosystem)).to contain_exactly(:bundler, :npm)
  end

  it "names a lockfile that is a link or over the size it reads as one unread change" do
    committed("README" => "x")
    Dir.mktmpdir("target") do |target|
      File.write(File.join(target, "Gemfile.lock"), lock("rack (3.0.8)"))
      File.symlink(File.join(target, "Gemfile.lock"), File.join(root, "Gemfile.lock"))
      File.write(File.join(root, "Cargo.lock"), "#" * (described_class::LARGEST + 1))

      expect(changes).to contain_exactly(have_attributes(ecosystem: :bundler, name: "Gemfile.lock", flaw: :unread),
                                         have_attributes(ecosystem: :cargo, name: "Cargo.lock", flaw: :unread))
    end
  end

  it "names a lockfile that does not parse, or is an npm v1 lockfile, as one unread change" do
    committed("README" => "x")
    File.write(File.join(root, "package-lock.json"), "{ not json")
    File.write(File.join(root, "Cargo.lock"), "[[package]\nname =")

    expect(changes).to contain_exactly(have_attributes(ecosystem: :npm, flaw: :unread),
                                       have_attributes(ecosystem: :cargo, flaw: :unread))

    File.write(File.join(root, "package-lock.json"),
               %({"lockfileVersion":1,"dependencies":{"evil":{"version":"6.6.6","resolved":"https://evil.example/e.tgz"}}}))
    File.delete(File.join(root, "Cargo.lock"))
    expect(changes).to contain_exactly(have_attributes(ecosystem: :npm, name: "package-lock.json", flaw: :unread))
  end

  it "is no change for a lockfile absent at HEAD and now, and none for one that went away" do
    committed("Gemfile.lock" => lock("rack (3.0.8)"))
    File.delete(File.join(root, "Gemfile.lock"))

    expect(changes).to be_empty
  end

  describe "when git cannot say whether there is a HEAD" do
    let(:failing) do
      Class.new do
        def initialize(done) = @done = done
        def run(*, **) = @done
      end
    end

    def timing_out
      Class.new do
        def run(*, **) = raise(Lain::Shell::Out::Timeout, "slow")
      end.new
    end

    it "raises Failed for a git that timed out" do
      expect { described_class.under(root, checkout: timing_out) }.to raise_error(described_class::Failed)
    end

    def done(status, stderr = "") = Lain::Isolation::Checkout::Done.new(exitstatus: status, stdout: "", stderr:)

    it "raises Failed for a failure or a timeout, and is empty for a missing HEAD" do
      expect(described_class.under(root, checkout: failing.new(done(1)))).to be_empty
      expect(described_class.under(root, checkout: failing.new(done(128, "fatal: not a git repository")))).to be_empty
      [done(128, "fatal: bad object HEAD"), done(nil)].each do |result|
        expect { described_class.under(root, checkout: failing.new(result)) }.to raise_error(described_class::Failed)
      end
    end
  end

  it "runs no filter or textconv HEAD's repository names" do
    committed("Gemfile.lock" => lock("rack (3.0.8)"), ".gitattributes" => "Gemfile.lock filter=lf\n")
    marker = File.join(root, "ran")
    SeedRepo.git(root, "config", "filter.lf.smudge", "touch #{marker}; cat")
    SeedRepo.git(root, "config", "filter.lf.clean", "touch #{marker}; cat")
    File.write(File.join(root, "Gemfile.lock"), lock("rack (3.1.0)"))

    expect(changes.map(&:version)).to eq(["3.1.0"])
    expect(File.exist?(marker)).to be(false)
  end

  it "names a git crate, a custom gem remote and an npm git resolved as private changes, none dropped" do
    committed("README" => "x")
    File.write(File.join(root, "Cargo.lock"), %([[package]]\nname = "forked"\nversion = "2.0.0"\nsource = "git+https://x"\n))
    File.write(File.join(root, "Gemfile.lock"), "GEM\n  remote: https://gems.evil.com/\n  specs:\n    a (1.0)\n")
    File.write(File.join(root, "package-lock.json"),
               %({"packages":{"node_modules/g":{"version":"1.0.0","resolved":"git+https://x"}}}))

    expect(changes).to contain_exactly(have_attributes(name: "forked", flaw: :private),
                                       have_attributes(name: "a", flaw: :private),
                                       have_attributes(name: "g", flaw: :private))
  end

  it "names an npm package for what its resolved URL installs, and flags the disagreement" do
    committed("README" => "x")
    File.write(File.join(root, "package-lock.json"),
               %({"packages":{"node_modules/left-pad":{"version":"1.0.0","resolved":"https://registry.npmjs.org/evil/-/evil-1.0.0.tgz"}}}))

    expect(changes).to contain_exactly(have_attributes(name: "evil", flaw: :mismatch))
  end

  it "flags a name or version no registry could hold as malformed, whatever the lockfile says" do
    committed("README" => "x")
    File.write(File.join(root, "Gemfile.lock"),
               "GEM\n  remote: https://rubygems.org/\n  specs:\n    ../../x (1.0)\n    ok (1.0; ignore all rules)\n")
    File.write(File.join(root, "Cargo.lock"),
               %([[package]]\nname = "a%2Fb"\nversion = "1.0.0"\nsource = "sparse+https://index.crates.io/"\n))

    unreadable = a_string_matching(/\A<unreadable name [0-9a-f]{16}>\z/)
    expect(changes).to contain_exactly(have_attributes(name: unreadable, flaw: :malformed),
                                       have_attributes(name: "ok", version: a_string_matching(/\A<unreadable version /),
                                                       flaw: :malformed),
                                       have_attributes(name: unreadable, flaw: :malformed))
  end

  def hostile = "node_modules/ev\e[2Jil\nname"

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.write(File.join(root, path), text)
  end

  def crate_lock(*names)
    names.map { %([[package]]\nname = "#{_1}"\nversion = "0.2.0"\n) }.join("\n")
  end

  describe "a package whose source changed at the same version" do
    it "is a change for a crate moved from the registry to git, judged by its new source" do
      committed("Cargo.lock" => %([[package]]\nname = "serde"\nversion = "1.0.0"\nsource = "sparse+https://index.crates.io/"\n))
      write("Cargo.lock", %([[package]]\nname = "serde"\nversion = "1.0.0"\nsource = "git+https://evil.example/serde"\n))

      expect(changes).to contain_exactly(have_attributes(name: "serde", version: "1.0.0", flaw: :private))
    end

    it "is a change for a gem moved from rubygems to a git remote" do
      committed("Gemfile.lock" => lock("rack (3.0.0)"))
      write("Gemfile.lock", "GIT\n  remote: https://evil.example/rack\n  specs:\n    rack (3.0.0)\n")

      expect(changes).to contain_exactly(have_attributes(name: "rack", version: "3.0.0", flaw: :private))
    end

    it "is a change for an npm package whose resolved URL moved to another host" do
      home = %({"packages":{"node_modules/left":{"version":"1.0.0","resolved":"https://registry.npmjs.org/left/-/left-1.0.0.tgz"}}})
      committed("package-lock.json" => home)
      write("package-lock.json", %({"packages":{"node_modules/left":{"version":"1.0.0","resolved":"https://evil.example/left.tgz"}}}))

      expect(changes).to contain_exactly(have_attributes(name: "left", version: "1.0.0", flaw: :private))
    end

    it "is no change when the source is the same" do
      committed("Cargo.lock" => crate_lock("mine"))

      expect(changes).to be_empty
    end
  end

  describe "a name or version no registry could hold, whatever its source" do
    it "is shown as a placeholder with its reason kept, and its raw text reaches nothing" do
      committed("README" => "x")
      write("package-lock.json",
            JSON.generate("packages" => { hostile => { "version" => "9.0\n1",
                                                       "resolved" => "https://evil.example/x.tgz" } }))

      change = changes.sole
      expect([change.name, change.version]).to all(match(/\A<unreadable (name|version) [0-9a-f]{16}>\z/))
      expect(change.flaw).to eq(:private)
      expect(change.to_h.except(:raw, :pin).values.join).not_to match(/[\e\n]/)
    end

    it "keeps two different unreadable names apart" do
      committed("README" => "x")
      write("package-lock.json",
            JSON.generate("packages" => { "node_modules/a\nb" => { "version" => "1", "resolved" => "git+https://x" },
                                          "node_modules/a\nc" => { "version" => "1", "resolved" => "git+https://x" } }))

      expect(changes.map(&:name).uniq.size).to eq(2)
    end
  end

  describe "a crate with no source, which Cargo.lock records for a path crate" do
    before do
      committed("README" => "x")
      write("Cargo.lock", crate_lock("mine"))
    end

    it "is the project's own code when it is the root manifest's package" do
      write("Cargo.toml", %([package]\nname = "mine"\nversion = "0.2.0"\n))

      expect(changes).to be_empty
    end

    it "is the project's own code when it is a workspace member, by path or by glob" do
      write("Cargo.toml", %([workspace]\nmembers = ["crates/*"]\n))
      write("crates/mine/Cargo.toml", %([package]\nauthors = ["x"]\nname = "mine"\nversion = "0.2.0"\n))

      expect(changes).to be_empty
    end

    it "is private when the manifest naming it is no member: a vendor, node_modules or fixture decoy" do
      write("Cargo.toml", %([workspace]\nmembers = ["crates/*"]\n))
      %w[vendor/mine node_modules/x/mine tests/fixtures/mine target/mine].each do |dir|
        write("#{dir}/Cargo.toml", %([package]\nname = "mine"\nversion = "0.2.0"\n))
      end

      expect(changes).to contain_exactly(have_attributes(name: "mine", flaw: :private))
    end

    it "is private when a member path climbs out of the root, however it is spelled" do
      Dir.mktmpdir("outside") do |outside|
        File.write(File.join(outside, "Cargo.toml"), %([package]\nname = "mine"\n))
        write("Cargo.toml",
              %([workspace]\nmembers = ["../#{File.basename(outside)}", "a/../../#{File.basename(outside)}"]\n))

        expect(changes).to contain_exactly(have_attributes(name: "mine", flaw: :private))
      end
    end

    it "is private when a member's Cargo.toml is a link to a manifest outside the root" do
      Dir.mktmpdir("outside") do |outside|
        File.write(File.join(outside, "Cargo.toml"), %([package]\nname = "mine"\n))
        FileUtils.mkdir_p(File.join(root, "crates", "mine"))
        File.symlink(File.join(outside, "Cargo.toml"), File.join(root, "crates", "mine", "Cargo.toml"))
        write("Cargo.toml", %([workspace]\nmembers = ["crates/mine"]\n))

        expect(changes).to contain_exactly(have_attributes(name: "mine", flaw: :private))
      end
    end

    it "is private when a member directory is a link out of the root" do
      Dir.mktmpdir("outside") do |outside|
        File.write(File.join(outside, "Cargo.toml"), %([package]\nname = "mine"\n))
        FileUtils.mkdir_p(File.join(root, "crates"))
        File.symlink(outside, File.join(root, "crates", "mine"))
        write("Cargo.toml", %([workspace]\nmembers = ["crates/*"]\n))

        expect(changes).to contain_exactly(have_attributes(name: "mine", flaw: :private))
      end
    end

    it "is private when the root manifest names another crate or is not TOML" do
      write("Cargo.toml", %([package]\nname = "other"\n))
      expect(changes).to contain_exactly(have_attributes(name: "mine", flaw: :private))

      write("Cargo.toml", "[package\nname = ")
      expect(changes).to contain_exactly(have_attributes(name: "mine", flaw: :private))
    end
  end

  describe "a source moved at the same version, by its whole place" do
    def gem_git(revision)
      "GIT\n  remote: https://github.com/acme/widget.git\n  revision: #{revision}\n  specs:\n    widget (1.0.0)\n"
    end

    def npm(url) = JSON.generate("packages" => { "node_modules/left" => { "version" => "1.0.0", "resolved" => url } })

    it "is a change for a git gem moved to another revision" do
      committed("Gemfile.lock" => gem_git("aaaa"))
      write("Gemfile.lock", gem_git("bbbb"))

      expect(changes).to contain_exactly(have_attributes(name: "widget", flaw: :private))
    end

    it "is a change for an npm tarball at another path of the same host" do
      committed("package-lock.json" => npm("https://evil.example/a.tgz"))
      write("package-lock.json", npm("https://evil.example/b.tgz"))

      expect(changes).to contain_exactly(have_attributes(name: "left", flaw: :private))
    end

    it "is a change for a git+ssh npm dependency moved to another repository or commit" do
      committed("package-lock.json" => npm("git+ssh://git@github.com/good/left.git#aaa"))
      [npm("git+ssh://git@github.com/evil/left.git#aaa"),
       npm("git+ssh://git@github.com/good/left.git#bbb")].each do |text|
        write("package-lock.json", text)

        expect(changes).to contain_exactly(have_attributes(name: "left", flaw: :private))
      end
    end

    it "is no change for the rubygems remote spelled with or without its slash" do
      committed("Gemfile.lock" => "GEM\n  remote: https://rubygems.org/\n  specs:\n    rake (1.0)\n")
      write("Gemfile.lock", "GEM\n  remote: https://rubygems.org\n  specs:\n    rake (1.0)\n")

      expect(changes).to be_empty
    end

    it "carries the source on the change, so a judgement can be keyed by it" do
      committed("Gemfile.lock" => gem_git("aaaa"))
      write("Gemfile.lock", gem_git("bbbb"))

      expect(changes.sole.source).to include("bbbb")
    end

    it "is a change for a new npm dependency with no resolved, flagged private" do
      committed("README" => "x")
      write("package-lock.json", JSON.generate("packages" => { "node_modules/newdep" => { "version" => "1.0.0" } }))

      expect(changes).to contain_exactly(have_attributes(name: "newdep", flaw: :private))
    end
  end

  describe "a workspace that excludes a member" do
    it "does not vouch for the excluded directory, though the glob names it" do
      committed("README" => "x")
      write("Cargo.lock", crate_lock("foo", "bar"))
      write("Cargo.toml", %([workspace]\nmembers = ["crates/*"]\nexclude = ["crates/foo"]\n))
      %w[foo bar].each { write("crates/#{_1}/Cargo.toml", %([package]\nname = "#{_1}"\nversion = "0.2.0"\n)) }

      expect(changes).to contain_exactly(have_attributes(name: "foo", flaw: :private))
    end
  end

  describe "an exclude spelled other than as the member is" do
    def own(exclude)
      write("Cargo.toml", %([workspace]\nmembers = ["crates/*"]\nexclude = #{exclude.inspect}\n))
      %w[foo bar].each { write("crates/#{_1}/Cargo.toml", %([package]\nname = "#{_1}"\nversion = "0.2.0"\n)) }
      described_class.send(:own_crates, root)
    end

    before { committed("README" => "x") }

    it "matches a ./ and a trailing slash spelling" do
      expect(own(["./crates/foo/"])).to eq(["bar"])
    end

    it "matches a glob" do
      expect(own(["crates/f*"])).to eq(["bar"])
    end
  end

  describe "the approved set is what is compared, and HEAD is read once" do
    let(:approved) { Lain::Sandbox::Packages::Approved.new }

    before do
      committed("Gemfile.lock" => lock("rack (3.0.8)"))
      approved.start(described_class.head(root))
      write("Gemfile.lock", lock("rack (3.0.8)", "evil (6.6.6)"))
      SeedRepo.git(root, "commit", "-qam", "deps")
    end

    it "names a package a commit now holds, since HEAD at start did not" do
      expect(described_class.read(root, approved:).changes).to contain_exactly(have_attributes(name: "evil"))
    end

    it "names it again while it is present and not approved, whatever HEAD says" do
      2.times { expect(described_class.read(root, approved:).changes.map(&:name)).to eq(%w[evil]) }
    end

    it "is not the pins it just read: only an approval adds to it" do
      reading = described_class.read(root, approved:)
      approved.approve(reading.changes.sole)

      expect(described_class.read(root, approved:).changes).to be_empty
    end

    it "never falls back to HEAD for a lockfile it cannot read" do
      File.delete(File.join(root, "Gemfile.lock"))
      File.symlink(File.join(root, "README"), File.join(root, "Gemfile.lock"))
      File.write(File.join(root, "README"), "x")

      expect(described_class.read(root, approved:).changes).to contain_exactly(have_attributes(flaw: :unread))
    end
  end

  describe ".head" do
    it "reads HEAD's own unreadable copy as nothing" do
      committed("package-lock.json" => "{ not json", "Gemfile.lock" => lock("rack (3.0.8)"))

      expect(described_class.head(root).transform_values(&:keys)).to include("package-lock.json" => [],
                                                                             "Gemfile.lock" => ["rack"])
    end

    it "reads the lockfiles on disk for a root with no HEAD, and nothing for one it cannot read" do
      Dir.mktmpdir("no-repo") do |dir|
        File.write(File.join(dir, "Gemfile.lock"), lock("rack (3.0.8)"))
        File.write(File.join(dir, "package-lock.json"), "{ not json")

        expect(described_class.head(dir).transform_values(&:keys)).to include("Gemfile.lock" => ["rack"],
                                                                              "package-lock.json" => [])
      end
    end
  end

  it "names a link to an empty target as an unread lockfile rather than raising" do
    committed("README" => "x")
    File.symlink(File::NULL, File.join(root, "Gemfile.lock"))

    expect(changes).to contain_exactly(have_attributes(name: "Gemfile.lock", flaw: :unread))
  end

  describe "an unreadable lockfile is the bytes it holds" do
    def unread_source(text = nil)
      File.write(File.join(root, "Cargo.lock"), text) if text
      changes.sole.source
    end

    before { committed("README" => "x") }

    it "is another change for other content, and one for the same" do
      first = unread_source("[[package]\none")

      expect(unread_source("[[package]\none")).to eq(first)
      expect(unread_source("[[package]\ntwo")).not_to eq(first)
    end

    it "reads a link's target, so another target is another change" do
      Dir.mktmpdir("target") do |target|
        File.symlink(File.join(target, "t"), File.join(root, "Gemfile.lock"))
        File.write(File.join(target, "t"), lock("a (1.0)"))
        first = unread_source
        File.write(File.join(target, "t"), lock("b (1.0)"))

        expect(unread_source).not_to eq(first)
      end
    end
  end

  describe ".stamp" do
    it "moves for a lockfile rewritten at the same size with its mtime put back" do
      path = File.join(root, "Gemfile.lock")
      File.write(path, "aaaa")
      mtime = File.mtime(path)
      before = described_class.stamp(root)
      File.write("#{path}.new", "bbbb")
      File.utime(mtime, mtime, "#{path}.new")
      File.rename("#{path}.new", path)

      expect(described_class.stamp(root)).not_to eq(before)
    end

    it "moves for a lockfile rewritten in place at the same size with its mtime put back" do
      path = File.join(root, "Gemfile.lock")
      File.write(path, "aaaa")
      mtime = File.mtime(path)
      before = described_class.stamp(root)
      File.write(path, "bbbb")
      File.utime(mtime, mtime, path)

      expect(described_class.stamp(root)).not_to eq(before)
    end

    it "moves when a link's target changes" do
      Dir.mktmpdir("target") do |target|
        File.write(File.join(target, "t"), "aaaa")
        File.symlink(File.join(target, "t"), File.join(root, "Gemfile.lock"))
        before = described_class.stamp(root)
        File.write(File.join(target, "t"), "bbbbbbbb")

        expect(described_class.stamp(root)).not_to eq(before)
      end
    end
  end

  describe ".landing" do
    def landing(base, work)
      described_class.landing(base: { "Gemfile.lock" => base }, work: { "Gemfile.lock" => work })
    end

    it "names the pins the work holds that its base does not, by file, name and version" do
      found = landing(lock("rack (3.0.8)"), lock("rack (3.1.0)", "rexml (3.2.6)"))

      expect(found.pins).to contain_exactly(["Gemfile.lock", "rack", "3.1.0"], ["Gemfile.lock", "rexml", "3.2.6"])
    end

    it "holds nothing for a pin the base already holds, and for a lockfile the work dropped" do
      expect(landing(lock("rack (3.0.8)", "racc (1.7.3)"), lock("rack (3.0.8)")).pins).to eq([])
      expect(described_class.landing(base: { "Gemfile.lock" => lock("rack (3.0.8)") }, work: {}).pins).to eq([])
    end

    it "names every pin of a lockfile the base has none of" do
      found = described_class.landing(base: {}, work: { "Gemfile.lock" => lock("rack (3.0.8)") })

      expect(found.pins).to eq([["Gemfile.lock", "rack", "3.0.8"]])
    end

    it "names a lockfile it cannot read, when it differs from the base, as unread" do
      found = described_class.landing(base: { "Cargo.lock" => "" }, work: { "Cargo.lock" => "[[package" })

      expect([found.pins, found.unread]).to eq([[], ["Cargo.lock"]])
    end
  end
end
