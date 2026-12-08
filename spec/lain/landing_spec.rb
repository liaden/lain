# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Landing do
  around do |example|
    Dir.mktmpdir("lain-landing") do |dir|
      @base = File.realpath(dir)
      @root = File.join(@base, "repo")
      FileUtils.mkdir_p(@root)
      example.run
    end
  end

  def based(*parts) = File.join(@base, *parts)

  describe "the file facts it asks" do
    let(:recorded) do
      Lain::FileFacts::Recorded.new(places: ["/p"], landings: { "/p/plain.txt" => "/home/u/.netrc" })
    end

    it "asks the live disk by default" do
      File.write(File.join(@root, ".netrc"), "machine x\n")
      File.symlink(".netrc", File.join(@root, "plain.txt"))

      expect(described_class.of("plain.txt", cwd: @root, facts: Lain::FileFacts::LIVE))
        .to eq(described_class.of("plain.txt", cwd: @root))
    end

    it "follows a dangling link through the injected facts' own reading of it" do
      facts = Object.new
      def facts.realpath(path) = path == "/p/gone" ? raise(Errno::ENOENT, path) : path
      def facts.symlink?(path) = path == "/p/gone"
      def facts.exist?(path) = path != "/p/gone"
      def facts.readlink(_path) = "/q/target"

      expect(described_class.eventual("/p/gone", cwd: "/p", facts:)).to eq(["/q/target"])
    end

    it "lands a path where the injected facts say, with nothing on disk" do
      expect(described_class.of("plain.txt", cwd: "/p", facts: recorded).first).to eq("/home/u/.netrc")
      expect(described_class.eventual("/p/plain.txt", cwd: "/p", facts: recorded).first).to eq("/home/u/.netrc")
      expect(described_class.redirect("plain.txt", cwd: "/p", facts: recorded)).to eq("/home/u/.netrc")
    end
  end

  it "answers the real path a link points at" do
    File.write(File.join(@root, ".netrc"), "machine x\n")
    File.symlink(".netrc", File.join(@root, "plain.txt"))

    expect(described_class.of("plain.txt", cwd: @root).first).to eq(File.join(@root, ".netrc"))
  end

  it "lands a missing path under the real path of its longest existing prefix" do
    FileUtils.mkdir_p(based("elsewhere"))
    File.symlink(based("elsewhere"), File.join(@root, "dir"))

    expect(described_class.of("dir/new.txt", cwd: @root).first).to eq(based("elsewhere", "new.txt"))
  end

  it "cleans only after resolving, so link/.. is the link target's parent" do
    FileUtils.mkdir_p(based("elsewhere", "deep"))
    File.symlink(based("elsewhere", "deep"), File.join(@root, "link"))

    expect(described_class.of("link/../x", cwd: @root).first).to eq(based("elsewhere", "x"))
  end

  it "refuses a dangling link by name" do
    File.symlink("missing", File.join(@root, "gone"))

    expect { described_class.of("gone", cwd: @root) }
      .to raise_error(described_class::Dangling, /gone/)
  end

  it "takes an absolute path as written" do
    expect(described_class.of(File.join(@root, "a.txt"), cwd: "/nowhere").first).to eq(File.join(@root, "a.txt"))
  end

  it "also spells the landing under the lexical home when home is a link" do
    FileUtils.mkdir_p(based("realhome", ".kube"))
    File.write(based("realhome", ".kube", "config"), "x")
    File.symlink(based("realhome"), based("home"))
    File.symlink(based("home", ".kube", "config"), File.join(@root, "k"))

    spellings = described_class.of("k", cwd: @root, home: based("home"))

    expect(spellings).to eq([based("realhome", ".kube", "config"), based("home", ".kube", "config")])
  end

  it "also spells the landing under the lexical root when the root is a link" do
    FileUtils.mkdir_p(based("realrepo"))
    File.write(based("realrepo", "a.txt"), "x")
    File.symlink(based("realrepo"), based("linkrepo"))

    spellings = described_class.of("a.txt", cwd: based("linkrepo"), root: based("linkrepo"))

    expect(spellings).to eq([based("realrepo", "a.txt"), based("linkrepo", "a.txt")])
  end

  # A dangling link is not a missing file: writing through it creates its
  # target, so where it WOULD land is judged, not the link's own name.
  describe ".eventual" do
    it "follows a dangling link to where its target would be created" do
      FileUtils.mkdir_p(based("keys"))
      File.symlink(based("keys", "id_new"), File.join(@root, "ak"))

      expect(described_class.eventual("ak", cwd: @root).first).to eq(based("keys", "id_new"))
    end

    it "follows a chain of dangling links, each target relative to its own link" do
      FileUtils.mkdir_p(based("keys"))
      File.symlink("../keys/id_new", based("repo", "hop"))
      File.symlink("hop", File.join(@root, "ak"))

      expect(described_class.eventual("ak", cwd: @root).first).to eq(based("keys", "id_new"))
    end

    # `..` after a link is the link target's parent to the kernel, so a
    # relative target is resolved through the filesystem, never cleaned first.
    it "resolves a dangling target's .. through the link it passes, not by string" do
      FileUtils.mkdir_p(based("home", ".ssh", "config.d"))
      File.symlink(based("home", ".ssh", "config.d"), File.join(@root, "sd"))
      File.symlink("sd/../id_kern", File.join(@root, "dk"))

      expect(described_class.eventual("dk", cwd: @root).first).to eq(based("home", ".ssh", "id_kern"))
    end

    it "follows a dangling link in the middle of the path, keeping the rest" do
      File.symlink(based("gone-dir"), File.join(@root, "dir"))

      expect(described_class.eventual("dir/a.txt", cwd: @root).first).to eq(based("gone-dir", "a.txt"))
    end

    it "answers as .of does for a path with no dangling link" do
      File.write(File.join(@root, "a"), "x")

      expect(described_class.eventual("a", cwd: @root)).to eq(described_class.of("a", cwd: @root))
    end
  end

  describe ".redirect" do
    it "names the landing of a link" do
      File.write(File.join(@root, ".env.local"), "x")
      File.symlink(".env.local", File.join(@root, "readme2.txt"))

      expect(described_class.redirect("readme2.txt", cwd: @root)).to eq(File.join(@root, ".env.local"))
    end

    it "answers nil where the path lands on itself, and where it cannot be resolved" do
      File.write(File.join(@root, "a"), "x")
      File.symlink("loop", File.join(@root, "loop"))

      expect([described_class.redirect("a", cwd: @root), described_class.redirect("loop", cwd: @root)])
        .to eq([nil, nil])
    end
  end

  it "adds no respelling when the lexical anchors are already real" do
    File.write(File.join(@root, "a"), "x")

    expect(described_class.of("a", cwd: @root, home: based("home"), root: @root))
      .to eq([File.join(@root, "a")])
  end

  describe ".under?" do
    let(:population) { %w[/ /a /a/ /a/b /a/b/ /ab /a/b/c /lib /library /library/x.rb] }

    def same_place?(left, right) = left.chomp("/") == right.chomp("/")

    it "puts every absolute path under the root directory" do
      expect(population.map { described_class.under?(_1, "/") }).to all(be(true))
    end

    it "answers a root spelled with a trailing slash as the same root without one" do
      expect(%w[/a/b /a/b/c /a /ab /lib].map { [described_class.under?(_1, "/a/"), described_class.under?(_1, "/a")] })
        .to all(satisfy { |with, without| with == without })
    end

    it "does not count a sibling sharing a prefix as under" do
      expect(described_class.under?("library/x.rb", "lib")).to be(false)
      expect(described_class.under?("/library/x.rb", "/lib")).to be(false)
    end

    it "is reflexive, antisymmetric and transitive over the population" do
      pairs = population.product(population)
      under = ->(low, high) { described_class.under?(low, high) }

      expect(population.map { under.call(_1, _1) }).to all(be(true))
      expect(pairs.select { |low, high| under.call(low, high) && under.call(high, low) })
        .to all(satisfy { |low, high| same_place?(low, high) })
      expect(population.product(population, population).select { |a, b, c| under.call(a, b) && under.call(b, c) })
        .to all(satisfy { |a, _b, c| under.call(a, c) })
    end
  end

  describe ".real" do
    it "names where a link leads, through every hop" do
      target = based("target").tap { File.write(_1, "x") }
      hop = based("hop").tap { File.symlink(target, _1) }
      link = based("link").tap { File.symlink(hop, _1) }

      expect(described_class.real(link)).to eq(target)
    end

    it "keeps a plain file's own path, and reads a path from anything that spells one" do
      plain = based("plain").tap { File.write(_1, "x") }

      expect([described_class.real(plain), described_class.real(Pathname.new(plain))]).to eq([plain, plain])
    end

    it "keeps the path as given when it leads nowhere" do
      dangling = based("gone").tap { File.symlink(based("nowhere"), _1) }

      expect([described_class.real(dangling), described_class.real(based("missing"))])
        .to eq([dangling, based("missing")])
    end

    it "keeps a relative path as given, since where it is relative to is not known here" do
      File.write(File.join(@root, "a.md"), "x")

      expect(Dir.chdir(@base) { described_class.real("repo/a.md") }).to eq("repo/a.md")
    end

    it "keeps the path as given when it holds a byte no path may" do
      expect(described_class.real("/a\0b")).to eq("/a\0b")
    end

    it "keeps the path as given when the disk refuses it" do
      allow(File).to receive(:realpath).and_raise(Errno::EACCES)

      expect(described_class.real("/locked/x")).to eq("/locked/x")
    end
  end

  describe ".lexical" do
    it "folds dot segments without touching the filesystem" do
      expect(described_class.lexical("/a/./b/../c//d/")).to eq("/a/c/d")
    end

    it "leaves a relative path relative and a leading tilde alone" do
      expect([described_class.lexical("x/../y"), described_class.lexical("~/a/../b")]).to eq(["y", "~/b"])
    end
  end
end
