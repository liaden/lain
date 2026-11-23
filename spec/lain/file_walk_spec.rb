# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "open3"

RSpec.describe Lain::FileWalk, :seam do
  subject(:walk) { described_class.new(root:) }

  let(:root) { @root }
  let(:failing_consumer) { proc { |_path| raise Errno::EPIPE } }

  around do |example|
    Dir.mktmpdir("lain-file-walk") { |made| @root = File.realpath(made) and example.run }
  end

  def write(relative, body = "x\n")
    File.join(root, relative).tap do |path|
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, body)
    end
  end

  def git(*argv, chdir: root)
    _out, err, status = Open3.capture3(SeedRepo::SCRUB, "git", *argv, chdir:)
    raise err unless status.success?
  end

  def init_repo(relative = ".")
    dir = File.join(root, relative)
    FileUtils.mkdir_p(dir)
    git("init", "-q", chdir: dir)
    dir
  end

  def relatives = walk.map { _1.delete_prefix("#{root}/") }

  it "lists tracked and untracked files of a repository, not ignored ones" do
    init_repo
    write(".gitignore", "target/\n")
    write("tracked.rb")
    git("add", "tracked.rb")
    write("untracked.rb")
    3.times { write("target/out#{_1}.o") }

    expect(relatives).to contain_exactly(".gitignore", "tracked.rb", "untracked.rb")
  end

  it "runs no fsmonitor a nested repository's config names, which a sandboxed call could have written" do
    init_repo
    marker = File.join(File.dirname(root), "#{File.basename(root)}-fsmonitor")
    nested = init_repo("sub")
    File.write(File.join(nested, ".git", "config"), "[core]\n\tfsmonitor = \"touch #{marker}; false\"\n", mode: "a")
    write("sub/file.rb")

    walk.to_a

    expect(File.exist?(marker)).to be(false)
  ensure
    FileUtils.rm_f(marker) if marker
  end

  # The plant's config ignores the worker's file, so a listing that read it would lose that work.
  it "lists a clone lain cut, and any directory inside it, never through a planted commondir" do
    upstream = init_repo("upstream")
    git("-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "i", chdir: upstream)
    leases = File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(upstream))
    FileUtils.mkdir_p(leases)
    Lain::Isolation::Clone::Registry.new(repo_root: upstream, root: leases,
                                         shell_out_factory: Lain::Shell::Out.public_method(:new))
                                    .add(clone = File.join(leases, "a"), "HEAD", reason: "held")
    evil = File.join(clone, "evil")
    FileUtils.mkdir_p(evil)
    FileUtils.cp_r([File.join(clone, ".git", "objects"), File.join(clone, ".git", "refs")], evil)
    File.write(File.join(evil, "ignore-all"), "work.rb\n")
    File.write(File.join(evil, "config"),
               "[core]\n\trepositoryformatversion = 0\n\texcludesFile = #{evil}/ignore-all\n")
    File.write(File.join(clone, ".git", "commondir"), "../evil\n")
    FileUtils.mkdir_p(File.join(clone, "lib"))
    File.write(work = File.join(clone, "lib", "work.rb"), "x\n")
    File.write(File.join(clone, "lib", "other.rb"), "x\n")

    listed = [clone, File.join(clone, "lib")].map { described_class.new(root: _1).to_a }

    expect(listed).to all(include(work))
  ensure
    FileUtils.rm_rf(leases) if leases
  end

  describe "a repository whose own config names another work tree" do
    let(:elsewhere) { "#{root}-elsewhere" }

    before do
      FileUtils.mkdir_p(elsewhere)
      File.write(File.join(elsewhere, "other.rb"), "x\n")
      init_repo
      write(".gitignore", "target/\n")
      write("pkg/inner.rb")
      write("target/out.o")
    end

    after { FileUtils.rm_rf(elsewhere) }

    it "lists the project's own files when core.worktree points elsewhere" do
      git("config", "core.worktree", elsewhere)

      expect(relatives).to contain_exactly(".gitignore", "pkg/inner.rb")
    end

    it "lists the project's own files, ignored ones left out, when core.bare is true" do
      git("config", "core.bare", "true")

      expect(relatives).to contain_exactly(".gitignore", "pkg/inner.rb")
    end

    it "lists a root below its repository's top as for the top's own tree" do
      git("config", "core.worktree", elsewhere)

      expect(described_class.new(root: File.join(root, "pkg")).map { File.basename(_1) }).to eq(["inner.rb"])
    end

    it "matches an include glob from the top, whichever work tree the config names" do
      write("pkg/ignored/note.md")
      write(".gitignore", "target/\nignored/\n")
      git("config", "core.worktree", elsewhere)
      below = described_class.new(root: File.join(root, "pkg"), include: ["pkg/ignored/*.md"])

      expect(below.map { _1.delete_prefix("#{root}/") }).to include("pkg/ignored/note.md")
    end
  end

  describe "re-included ignored paths" do
    subject(:walk) { described_class.new(root:, include: ["notes/**/*.md"]) }

    before do
      init_repo
      write(".gitignore", "notes/\ntarget/\n")
      write("notes/a.md")
      write("notes/deep/b.md")
      write("notes/c.txt")
      write("target/x.md")
      write("src.rb")
    end

    it "lists the ignored files an include glob names, beside the normal listing" do
      expect(relatives).to contain_exactly(".gitignore", "notes/a.md", "notes/deep/b.md", "src.rb")
    end

    it "matches the glob from the repository top when the walk starts in a subdirectory" do
      inside = described_class.new(root: File.join(root, "notes"), include: ["notes/**/*.md"])

      expect(inside.map { _1.delete_prefix("#{root}/") }).to contain_exactly("notes/a.md", "notes/deep/b.md")
    end

    it "lists a file once when it is both tracked and matched" do
      git("add", "-f", "notes/a.md")

      expect(relatives.count("notes/a.md")).to eq(1)
    end

    it "counts re-included files against the entry limit, in sorted order" do
      limited = described_class.new(root:, include: ["notes/**/*.md"], entries: 2)

      expect([limited.map { _1.delete_prefix("#{root}/") }, limited.listed]).to eq([[".gitignore", "notes/a.md"], 3])
    end
  end

  it "honors the ignores of a repository held by a plain parent" do
    write("notes.txt")
    init_repo("app")
    write("app/.gitignore", "target/\n")
    write("app/main.rb")
    50.times { write("app/target/f#{_1}.o") }

    expect(relatives).to contain_exactly("notes.txt", "app/.gitignore", "app/main.rb")
  end

  it "honors a nested repository inside a repository" do
    init_repo
    init_repo("inner")
    write("inner/.gitignore", "build/\n")
    write("inner/lib.rb")
    write("inner/build/junk.o")

    expect(relatives).to include("inner/lib.rb").and(satisfy { |paths| paths.none? { _1.include?("build/") } })
  end

  it "walks a directory outside any repository whole" do
    write("a.txt")
    write("sub/b.txt")

    expect(relatives).to eq(%w[a.txt sub/b.txt])
  end

  it "skips a .git directory it descends by hand" do
    write("a.txt")
    write("sub/.git/config")

    expect(relatives).to eq(["a.txt"])
  end

  it "skips a .git file, as a submodule or worktree pointer, it meets by hand" do
    write("a.txt")
    write("sub/.git", "gitdir: /elsewhere\n")

    expect(relatives).to eq(["a.txt"])
  end

  it "lists a repository holding a name that is not valid UTF-8" do
    init_repo
    write("ok.txt")
    File.binwrite(File.join(root.b, "bad\xE9.txt".b), "x\n")

    expect(walk.map { File.basename(_1).b }).to contain_exactly("ok.txt".b, "bad\xE9.txt".b)
  end

  it "yields absolute paths" do
    write("a.txt")

    expect(walk.to_a).to eq([File.join(root, "a.txt")])
  end

  it "lists a repository's files relative to a subdirectory it starts in" do
    init_repo
    write("pkg/one.rb")
    write("top.rb")

    expect(described_class.new(root: File.join(root, "pkg")).map { File.basename(_1) }).to eq(["one.rb"])
  end

  it "does not yield a tracked file deleted from the working tree" do
    init_repo
    write("gone.rb")
    write("kept.rb")
    git("add", ".")
    File.delete(File.join(root, "gone.rb"))

    expect(relatives).to eq(["kept.rb"])
  end

  it "reads only as many directories as the entries taken need" do
    40.times { |i| write(format("d%02d/f.txt", i)) }
    opened = 0
    allow(Dir).to receive(:each_child).and_wrap_original do |original, *args, &block|
      opened += 1
      original.call(*args, &block)
    end

    walk.first(5)

    expect(opened).to be < 40
  end

  it "walks by hand when git has no answer for a repository whose tree is all ignored" do
    init_repo
    write(".gitignore", "*\n")
    write("a.txt")

    expect(relatives).to eq(%w[.gitignore a.txt])
  end

  it "lets an error raised by the consumer's block propagate" do
    write("a.txt")

    expect { walk.each(&failing_consumer) }.to raise_error(Errno::EPIPE)
  end

  it "lets a consumer's error propagate from a git listing too" do
    init_repo
    write("a.txt")

    expect { walk.each(&failing_consumer) }.to raise_error(Errno::EPIPE)
  end

  describe "symbolic links" do
    before do
      write("real.txt")
      File.symlink("real.txt", File.join(root, "alias.txt"))
      File.symlink(".", File.join(root, "loop"))
    end

    it "leaves links out by default, and does not follow a directory link back into the tree" do
      expect(relatives).to eq(["real.txt"])
    end

    it "yields links when asked, still without descending a directory link" do
      linked = described_class.new(root:, links: true).map { _1.delete_prefix("#{root}/") }

      expect(linked).to eq(%w[alias.txt loop real.txt])
    end

    it "leaves a link out of a git listing by default" do
      init_repo

      expect(relatives).to eq(["real.txt"])
    end
  end

  describe "#skipped_links" do
    before do
      write("real.txt")
      File.symlink("real.txt", File.join(root, "alias.txt"))
      File.symlink(".", File.join(root, "loop"))
    end

    it "counts the links a hand walk left out" do
      walk.to_a

      expect(walk.skipped_links).to eq(2)
    end

    it "counts the links a git listing left out" do
      init_repo
      walk.to_a

      expect(walk.skipped_links).to eq(2)
    end

    it "counts none when links are yielded" do
      linked = described_class.new(root:, links: true)
      linked.to_a

      expect(linked.skipped_links).to eq(0)
    end

    it "restarts the count on each pass" do
      2.times { walk.to_a }

      expect(walk.skipped_links).to eq(2)
    end
  end

  it "drops a submodule gitlink, which git lists but is a directory" do
    init_repo
    write("kept.rb")
    FileUtils.mkdir_p(File.join(root, "sub"))
    git("update-index", "--add", "--cacheinfo", "160000,#{"a" * 40},sub")

    expect(relatives).to eq(["kept.rb"])
  end

  it "orders a git listing as the hand walk does, tracked and untracked alike" do
    init_repo
    write("z.rb")
    git("add", "z.rb")
    %w[b.rb a/z.rb a.rb].each { write(_1) }

    expect(relatives).to eq(%w[a/z.rb a.rb b.rb z.rb])
  end

  it "orders the hand walk the same way" do
    %w[z.rb b.rb a/z.rb a.rb].each { write(_1) }

    expect(relatives).to eq(%w[a/z.rb a.rb b.rb z.rb])
  end

  describe "#relative_tree" do
    it "tags files and directories as UTF-8 under a root spelled as BINARY bytes" do
      write("sub/one.rb")

      files, directories = described_class.new(root: root.b).relative_tree

      expect([*files, *directories].map(&:encoding).uniq).to eq([Encoding::UTF_8])
      expect(files + directories).to contain_exactly("sub/one.rb", "sub")
    end

    it "returns the listed files and the directories holding them, relative to the root" do
      write("src/sub/a.rb")
      write("top.rb")
      FileUtils.mkdir_p(File.join(root, "empty"))

      files, directories = walk.relative_tree

      expect(files).to contain_exactly("src/sub/a.rb", "top.rb")
      expect(directories).to contain_exactly("src", "src/sub")
    end

    it "tags every path as UTF-8 text, a name that is not valid text included" do
      File.binwrite(File.join(root, "bad\xFF.rb".b), "")

      files, = described_class.new(root: root.b).relative_tree

      expect(files.map(&:encoding)).to eq([Encoding::UTF_8])
      expect(files.first.b).to eq("bad\xFF.rb".b)
    end
  end

  describe "#relative_tree under a root of /" do
    it "ends at its entry bound and names every path relative to /" do
      files, directories = Timeout.timeout(5) { described_class.new(root: "/", entries: 3000).relative_tree }

      expect(files.size).to be <= 3000
      expect(files + directories).to all(satisfy { !_1.start_with?("/") })
      expect(directories.size).to be <= files.flat_map { |f| f.split("/").size - 1 }.sum
    end
  end

  describe "an entry limit" do
    it "stops listing at the limit and counts the entry that did not fit" do
      30.times { write("f#{format("%02d", _1)}.txt") }
      limited = described_class.new(root:, entries: 10)

      expect(limited.to_a.size).to eq(10)
      expect(limited.listed).to eq(11)
    end

    it "counts a directory descended as an entry" do
      6.times { write("d#{_1}/a.txt") }
      limited = described_class.new(root:, entries: 6)

      expect(limited.to_a.size).to be < 6
      expect(limited.listed).to eq(7)
    end

    it "is not exceeded by a walk of exactly the limit" do
      3.times { write("f#{_1}.txt") }
      limited = described_class.new(root:, entries: 3)

      expect(limited.to_a.size).to eq(3)
      expect(limited.listed).to eq(3)
    end

    it "does not count the ignored files of a repository held by a plain parent" do
      init_repo("proj")
      write("proj/.gitignore", "target/\n")
      500.times { write("proj/target/out#{_1}.o") }
      3.times { write("proj/src/s#{_1}.rb") }
      limited = described_class.new(root:, entries: 100)

      expect(limited.select { _1.include?("/src/") }.size).to eq(3)
      expect(limited.listed).to be <= 100
    end

    it "applies to relative_tree as well" do
      30.times { write("f#{_1}.txt") }
      limited = described_class.new(root:, entries: 5)

      expect(limited.relative_tree.first.size).to eq(5)
      expect(limited.listed).to eq(6)
    end
  end
end
