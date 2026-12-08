# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Pinning do
  # A disk where everything is there and nothing is a link, so a fixture path needs no making.
  let(:facts) { disk }

  def disk(links: {}, missing: [])
    Class.new do
      define_method(:symlink?) { |path| links.key?(path) }
      define_method(:readlink) { |path| links.fetch(path) }
      define_method(:exist?) { |path| !missing.include?(path) }
    end.new
  end

  def judge(*words, on: facts) = described_class.of(["/usr/bin/bwrap", *words.flatten, "--", "true"], facts: on)

  def rw(path, source = path) = ["--bind", source, path]
  def ro(path, source = path) = ["--ro-bind", source, path]

  def loose(*, **) = judge(*, **).breaches.to_h { [_1.dest, _1.loose] }

  def buried(*) = judge(*).breaches.filter_map { [_1.dest, _1.buried_by] if _1.buried_by }

  root = %w[--ro-bind / /]

  describe "a destination beneath a writable bind" do
    it "is fine 1 level beneath, where it is a mountpoint of the writable directory's own" do
      expect(judge(root, rw("/p"), ro("/p/a"))).to be_ok
    end

    it "breaks the rule 2 levels beneath, naming the directory a command could rename" do
      expect(loose(root, rw("/p"), ro("/p/a/b"))).to eq("/p/a/b" => ["/p/a"])
    end

    it "names every directory between that is not a mountpoint" do
      expect(loose(root, rw("/p"), ro("/p/a/b/c/d"), rw("/p/x"), ro("/p/x/y/z")))
        .to eq("/p/a/b/c/d" => %w[/p/a/b/c /p/a/b /p/a], "/p/x/y/z" => ["/p/x/y"])
    end

    it "is fine once each directory between is mounted first, and not when 1 is missed" do
      expect(judge(root, rw("/p"), rw("/p/a"), rw("/p/a/b"), ro("/p/a/b/c"))).to be_ok
      expect(loose(root, rw("/p"), rw("/p/a"), ro("/p/a/b/c"))).to eq("/p/a/b/c" => ["/p/a/b"])
      expect(loose(root, rw("/p"), rw("/p/a/b"), ro("/p/a/b/c")).keys).to eq(%w[/p/a/b /p/a/b/c])
    end

    it "takes no directory whose name only begins like the writable one for 1 beneath it" do
      expect(judge(root, rw("/p"), ro("/p2/a/b"))).to be_ok
    end

    it "judges what is beneath a writable root" do
      expect(loose("--bind", "/", "/", ro("/a/b"))).to eq("/a/b" => ["/a"])
    end

    [["--bind", "/s"], ["--bind-try", "/s"], ["--ro-bind", "/s"], ["--ro-bind-try", "/s"], ["--dev-bind", "/s"],
     ["--dev-bind-try", "/s"], ["--tmpfs"], ["--dir"], ["--file", "9"], ["--bind-data", "9"], ["--ro-bind-data", "9"],
     ["--symlink", "/t"], ["--dev"], ["--proc"], ["--mqueue"], ["--overlay", "/u", "/w"], ["--tmp-overlay"],
     ["--ro-overlay"]].each do |before|
      it "judges where #{before.first} puts something" do
        expect(loose(root, rw("/p"), *before, "/p/a/b")).to eq("/p/a/b" => ["/p/a"])
      end
    end

    { "--perms" => ["0400"], "--size" => ["9"], "--setenv" => %w[A /p/a/b], "--chdir" => ["/p/a/b"],
      "--overlay-src" => ["/p/a/b"], "--chmod" => ["0400", "/p/a/b"], "--clearenv" => [] }.each do |flag, words|
      it "reads past #{flag}, which puts nothing anywhere" do
        expect(loose(root, rw("/p"), flag, *words, ro("/p/c/d"))).to eq("/p/c/d" => ["/p/c"])
      end
    end

    %w[--bind --bind-try --dev-bind --dev-bind-try].each do |flag|
      it "takes #{flag} for a writable directory" do
        expect(loose(root, flag, "/p", "/p", ro("/p/a/b"))).to eq("/p/a/b" => ["/p/a"])
      end
    end

    it "takes an overlay whose writes are kept for a writable directory, and no other overlay" do
      expect(judge(root, "--overlay", "/u", "/w", "/p", ro("/p/a/b"))).not_to be_ok
      expect(judge(root, "--tmp-overlay", "/p", ro("/p/a/b"))).to be_ok
      expect(judge(root, "--ro-overlay", "/p", ro("/p/a/b"))).to be_ok
    end
  end

  describe "a read-only bind beneath an overlay" do
    lowered = ["--overlay-src", "/p", "--overlay", "/u", "/w", "/p"]

    it "is fine where its source is in the overlay's lower, which the overlay's renames do not move" do
      expect(judge(root, lowered, ro("/p/a/b"))).to be_ok
    end

    it "still breaks the rule for a source outside the lower, and for a writable bind" do
      expect(loose(root, lowered, ro("/p/a/b", "/q/b"))).to eq("/p/a/b" => ["/p/a"])
      expect(loose(root, lowered, rw("/p/a/b"))).to eq("/p/a/b" => ["/p/a"])
    end
  end

  describe "what is between" do
    [["--dir"], ["--symlink", "/t"], ["--file", "9"]].each do |before|
      it "is not held by #{before.first}, which makes an entry a command can rename" do
        expect(loose(root, rw("/p"), *before, "/p/a", ro("/p/a/b"))).to eq("/p/a/b" => ["/p/a"])
      end
    end

    it "is held by a mount of any kind, read-only or the sandbox's own" do
      [ro("/p/a"), ["--ro-bind-try", "/p/a", "/p/a"], ["--tmpfs", "/p/a"],
       ["--ro-bind-data", "9", "/p/a"]].each do |pin|
        expect(judge(root, rw("/p"), *pin, ro("/p/a/b"))).to be_ok
      end
    end

    it "is safe deeper in a read-only bind, where nothing can be renamed" do
      expect(judge(root, rw("/p"), ro("/p/a"), ro("/p/a/b/c/d"))).to be_ok
    end

    it "is safe in a tmpfs, which no host directory is renamed in" do
      expect(judge(root, "--tmpfs", "/h", rw("/h/dev/app"))).to be_ok
      expect(judge(root, rw("/p"), "--tmpfs", "/p/a", ro("/p/a/b/c/d"))).to be_ok
    end

    it "is judged again in a writable directory bound inside a tmpfs" do
      expect(loose(root, "--tmpfs", "/h", rw("/h/a/b"), ro("/h/a/b/c/d"))).to eq("/h/a/b/c/d" => ["/h/a/b/c"])
    end

    it "is not held by a -try bind of what is not there, which bwrap leaves out" do
      gone = disk(missing: ["/p/a"])

      expect(loose(root, rw("/p"), "--bind-try", "/p/a", "/p/a", "--tmpfs", "/p/a/b", on: gone))
        .to eq("/p/a/b" => ["/p/a"])
      expect(loose(root, rw("/p"), "--bind-try", "/p/a", "/p/a", ro("/p/a/b", "/elsewhere"), on: gone))
        .to eq("/p/a/b" => ["/p/a"])
    end

    it "is neither made read-only nor covered by a -try bind of what is not there" do
      gone = disk(missing: ["/gone"])

      expect(loose(root, rw("/p"), "--ro-bind-try", "/gone", "/p/a", "--tmpfs", "/p/a/b/c", on: gone))
        .to eq("/p/a/b/c" => %w[/p/a/b /p/a])
      expect(judge(root, rw("/p"), rw("/p/a"), "--bind-try", "/gone", "/p", "--tmpfs", "/p/a/b", on: gone)).to be_ok
    end

    it "is held by a bind bwrap would stop at, since nothing then runs" do
      expect(judge(root, rw("/p"), rw("/p/a"), "--tmpfs", "/p/a/b", on: disk(missing: ["/p/a"]))).to be_ok
    end

    it "is held by one for a bind from inside it, since neither is there without the other" do
      gone = disk(missing: %w[/p/a /p/a/b])

      expect(judge(root, rw("/p"), *%w[/p/a /p/a/b].flat_map { ["--bind-try", _1, _1] }, on: gone)).to be_ok
    end

    it "still counts a missing -try bind as writable and as a destination, since it can appear" do
      gone = disk(missing: ["/p/a/b"])

      expect(loose(root, rw("/p"), "--bind-try", "/p/a/b", "/p/a/b", ro("/p/a/b/c/d"), on: gone))
        .to eq("/p/a/b" => ["/p/a"], "/p/a/b/c/d" => %w[/p/a/b/c /p/a])
    end

    it "is renamed in a missing -try bind no other writable directory holds" do
      gone = disk(missing: ["/q/x"])

      expect(loose(root, "--bind-try", "/q/x", "/q/x", "--tmpfs", "/q/x/a/b", on: gone)).to eq("/q/x/a/b" => ["/q/x/a"])
    end

    it "is renamed from another place the same directory is bound writable at" do
      expect(loose(root, rw("/elsewhere", "/p"), ro("/p/a/b"))).to eq("/p/a/b" => ["/p/a"])
      expect(loose(root, "--tmpfs", "/h", rw("/h/p", "/data"), ro("/h/q", "/data"), ro("/h/q/a/b")))
        .to eq("/h/q/a/b" => ["/h/q/a"])
    end

    it "is safe where another place shows it as its own top, which is a mountpoint" do
      expect(judge(root, rw("/elsewhere", "/p/a"), ro("/p/a/b"))).to be_ok
    end

    it "is safe from another place that shows something else there" do
      expect(judge(root, rw("/elsewhere", "/p"), "--tmpfs", "/elsewhere/a", ro("/p/a/b"))).to be_ok
    end
  end

  describe "the order of the words" do
    it "is the last mount's: a pin made after what it was to hold covers it" do
      expect(buried(root, rw("/p"), ro("/p/a"), rw("/p"))).to eq([["/p/a", "/p"]])
      expect(judge(root, rw("/p"), ro("/p/a/b"), rw("/p/a"))).not_to be_ok
    end

    it "is no breach for a read-only grant under a later writable bind, when it guarded nothing writable" do
      expect(judge(root, "--tmpfs", "/h", ro("/h/p/a/b"), rw("/h/p"))).to be_ok
    end

    it "says a mount that guarded a writable directory was covered by a wider one" do
      expect(buried(root, rw("/h/t/p"), ro("/h/t/p/.git"), rw("/h/t"))).to eq([["/h/t/p/.git", "/h/t"]])
    end

    it "says so where a writable bind replaces the guard itself, and not where a read-only one covers it" do
      expect(buried(root, rw("/p"), ro("/p/a"), rw("/p/a"))).to eq([["/p/a", "/p/a"]])
      expect(judge(root, rw("/p"), ro("/p/a"), ro("/p"))).to be_ok
    end

    it "is judged without a wider -try bind of what is not there" do
      gone = disk(missing: ["/gone"])

      expect(judge(root, rw("/p"), ro("/p/a"), "--bind-try", "/gone", "/p", on: gone)).to be_ok
    end

    it "guards nothing in a writable directory that a read-only one has covered" do
      expect(judge(root, rw("/p"), ro("/p"), "--tmpfs", "/p/a", rw("/p/a"))).to be_ok
    end

    it "covers nothing whose name only begins like the writable directory's" do
      expect(judge(root, rw("/p2"), ro("/p2/a"), ro("/p/z"), rw("/p"))).to be_ok
    end

    it "lets no pin outlive a bind over the directory it was in" do
      expect(loose(root, rw("/p"), rw("/p/a"), rw("/p"), ro("/p/a/b"))).to eq("/p/a/b" => ["/p/a"])
    end

    it "judges what is beneath a read-only bind over a writable one as read-only, and the reverse as writable" do
      expect(judge(root, rw("/p"), ro("/p"), ro("/p/a/b"))).to be_ok
      expect(judge(root, ro("/p"), rw("/p"), ro("/p/a/b"))).not_to be_ok
    end

    it "reads a later --remount-ro as the command will find it, for that 1 mount" do
      expect(judge(root, rw("/p"), ro("/p/a/b"), "--remount-ro", "/p")).to be_ok
      expect(judge(root, rw("/p"), rw("/q"), ro("/p/a/b"), "--remount-ro", "/q")).not_to be_ok
      expect(judge(root, rw("/p"), "--remount-ro", "/p", rw("/p"), ro("/p/a/b"))).not_to be_ok
      expect(judge(root, rw("/p"), rw("/p"), "--remount-ro", "/p", ro("/p/a/b"))).to be_ok
    end
  end

  describe "how a path is spelled" do
    it "reads dots, doubled separators and a trailing slash as spelling" do
      ["/p/./a/b", "/p//a/b/", "/p//a/b", "/p/a/b/.", "/p/a/c/../b", "/q/../p/a/b"].each do |spelled|
        expect(loose(root, rw("/p/"), ro(spelled))).to eq("/p/a/b" => ["/p/a"])
      end
    end

    it "judges where a link lands, as well as how it is spelled" do
      linked = disk(links: { "/l" => "/p/a" })

      expect(loose(root, rw("/p"), ro("/l/b"), on: linked)).to eq("/p/a/b" => ["/p/a"])
    end

    it "judges a link between as a directory a command can rename, wherever it lands" do
      linked = disk(links: { "/p/l" => "/p/a" })

      expect(loose(root, rw("/p"), rw("/p/a"), ro("/p/l/b"), on: linked)).to eq("/p/l/b" => ["/p/l"])
    end

    it "judges a writable directory spelled through a link where it lands" do
      linked = disk(links: { "/l" => "/p" })

      expect(loose(root, rw("/l"), ro("/p/a/b"), on: linked)).to eq("/p/a/b" => ["/p/a"])
    end

    it "keeps the part of a landing that is not made yet" do
      linked = disk(links: { "/l" => "/p/a" }, missing: ["/p/a/b"])

      expect(loose(root, rw("/p"), "--tmpfs", "/l/b", on: linked)).to eq("/p/a/b" => ["/p/a"])
    end

    it "climbs from where a link lands when `..` follows it" do
      linked = disk(links: { "/x/l" => "/p/a/c" })

      expect(loose(root, rw("/p"), ro("/x/l/../b"), on: linked)).to eq("/p/a/b" => ["/p/a"])
    end

    it "reads a relative destination from the root, as bwrap does" do
      linked = disk(links: { "/p/l" => "/p/a" })

      expect(loose(root, rw("/p"), "--tmpfs", "p/a/b")).to eq("/p/a/b" => ["/p/a"])
      expect(loose(root, rw("/p"), rw("/p/a"), "--tmpfs", "p/l/b", on: linked)).to eq("/p/l/b" => ["/p/l"])
    end

    it "reads bytes that are no text" do
      expect(judge(root, rw("/p\xFF"), ro("/p\xFF/a/é"))).not_to be_ok
    end
  end

  describe "the words it judges" do
    it "starts at bwrap, whatever runs before it, and stops at the command" do
      words = ["systemd-run", "--scope", "--bind", "/usr/bin/env", "-i", "/x/bwrap", *root, "--",
               "bwrap", "--bind", "/", "/", "--tmpfs", "/a/b"]

      expect(described_class.of(words, facts:)).to be_ok
    end

    it "stops at a command that follows no separator" do
      expect(described_class.of(["bwrap", *root, "true", "--bind", "/", "/", "--tmpfs", "/a/b"], facts:)).to be_ok
    end

    it "refuses an argv with no bwrap in it" do
      expect { described_class.of(%w[true], facts:) }.to raise_error(described_class::Unreadable, /no bwrap/)
    end

    [["--args", "9"], ["--bind-fd", "9", "/p"], ["--ro-bind-fd", "9", "/p"], ["--made-up", "/p"]].each do |words|
      it "refuses #{words.first}, which it cannot place" do
        expect { judge(root, *words) }.to raise_error(described_class::Unreadable, /#{words.first}/)
      end
    end

    it "says why it cannot place a word on 1 line" do
      expect { judge(root, "--made\nup", "/p") }
        .to raise_error(described_class::Unreadable) { |error| expect(error.message.lines.size).to eq(1) }
    end

    it "refuses a flag with too few words, and a source that is relative" do
      expect { described_class.of(%w[bwrap --ro-bind /], facts:) }
        .to raise_error(described_class::Unreadable, /--ro-bind/)
      expect { judge("--bind", "p", "/p") }.to raise_error(described_class::Unreadable, /--bind/)
    end
  end

  it "reads the disk it runs on unless it is handed another" do
    Dir.mktmpdir("pinning") do |dir|
      top = File.realpath(dir)
      FileUtils.mkdir_p(File.join(top, "a", "b"))
      File.symlink(File.join(top, "a"), File.join(top, "l"))
      words = ["bwrap", *root, *rw(top), "--tmpfs", File.join(top, "l", "b")]

      expect(described_class.of(words).breaches.flat_map(&:loose))
        .to contain_exactly(File.join(top, "l"), File.join(top, "a"))
    end
  end

  # The rule as it is said, with nothing kept from 1 mount to the next.
  describe "the rule, judged plainly" do
    plain = Struct.new(:dest, :kind, :source)

    def above(path) = path == "/" ? [] : Pathname(path).ascend.drop(1).map(&:to_s)

    def beneath?(path, base) = path != base && "#{path}/".start_with?(base == "/" ? "/" : "#{base}/")

    def moved(path, from, to) = Pathname(File.join(to, path.delete_prefix(from))).cleanpath.to_s

    def holder(live, path) = live.select { path == _1.dest || beneath?(path, _1.dest) }.max_by { _1.dest.size }

    def renamed?(live, dir)
      by = holder(live, dir)
      return false if by.nil? || by.source.nil? || live.any? { _1.dest == dir }

      host = moved(dir, by.dest, by.source)
      live.select { _1.kind == :writable && beneath?(host, _1.source) }
          .any? { holder(live, moved(host, _1.source, _1.dest)).equal?(_1) }
    end

    def within?(mount, other) = other.dest == mount.dest || beneath?(other.dest, mount.dest)

    def guarding(live)
      writes = live.select { _1.kind == :writable }
      (live - writes).select { |guard| writes.any? { within?(_1, guard) } }
    end

    def buried(live, mount)
      mount.kind == :writable ? guarding(live).select { within?(mount, _1) }.map { [_1.dest, mount.dest] } : []
    end

    def loosened(live, mounts) = mounts.map { |one| [one.dest, above(one.dest).select { renamed?(live, _1) }] }

    # `there` is every mount and entry nothing covers; `live` is the mounts of them.
    def ruled(mounts)
      live = []
      there = []
      found = mounts.flat_map do |mount|
        before = [*loosened(live, [mount]), *buried(live, mount)]
        [live, there].each { |all| all.reject! { within?(mount, _1) } } unless mount.kind == :entry
        there << mount
        live << mount unless mount.kind == :entry
        before + (mount.kind == :writable ? loosened(live, there) : [])
      end
      found.reject { |_, why| why.empty? }.to_set
    end

    let(:words) do
      { writable: ["--bind"], readonly: ["--ro-bind"], own: ["--ro-bind-data", "9"], entry: ["--dir"] }
    end

    def argv_of(mounts)
      mounts.flat_map do |mount|
        [*words.fetch(mount.kind), *mount.source, mount.dest]
      end
    end

    def judged(mounts)
      judge(*argv_of(mounts)).breaches.to_set { |breach| [breach.dest, breach.buried_by || breach.loose] }
    end

    it "is what every judgement answers, over a seeded thousand of argvs" do
      random = Random.new(29)
      path = -> { "/#{Array.new(random.rand(1..4)) { %w[a b c].sample(random:) }.join("/")}" }
      kinds = %i[writable readonly own entry]
      argvs = Array.new(1000) do
        mounts = Array.new(random.rand(2..7)) do
          kind = kinds.sample(random:)
          dest = path.call
          source = (random.rand(3).zero? ? path.call : dest) if %i[writable readonly].include?(kind)
          plain.new(dest, kind, source)
        end
        [plain.new("/", :readonly, "/"), *mounts]
      end
      differing = argvs.reject { |mounts| judged(mounts) == ruled(mounts) }

      expect(differing.first(1).map { [argv_of(_1), judged(_1).to_a, ruled(_1).to_a] }).to eq([])
    end
  end

  it "judges a mask above which an earlier read-only bind shows, where a writable one shows the same elsewhere" do
    expect(loose(root, ro("/a"), rw("/c/b/b/c", "/a"), "--ro-bind-data", "9", "/a/b/b")).to eq("/a/b/b" => ["/a/b"])
  end

  it "judges again what was mounted before a writable bind that shows what it is beneath" do
    expect(loose(root, "--tmpfs", "/p/a/b", rw("/w", "/p"))).to eq("/p/a/b" => ["/p/a"])
    expect(loose(root, "--dir", "/p/a/b", rw("/w", "/p"))).to eq("/p/a/b" => ["/p/a"])
    expect(judge(root, "--tmpfs", "/p/a/b", rw("/w", "/q"))).to be_ok
  end

  it "says a breach once, however many writable binds show it" do
    expect(judge(root, "--tmpfs", "/p/a/b", rw("/w", "/p"), rw("/x", "/p")).breaches.size).to eq(1)
    expect(judge(root, rw("/p"), "--tmpfs", "/p/a/b", rw("/w", "/p")).breaches.size).to eq(1)
  end

  it "judges again a mount that covered another, once a writable bind shows what it is beneath" do
    expect(loose(root, "--tmpfs", "/q/a/b/c", "--tmpfs", "/q/a/b", rw("/w", "/q"))).to eq("/q/a/b" => ["/q/a"])
  end

  it "judges a 2nd mount of a directory afresh, where a mount since hides what showed it elsewhere" do
    data = ->(path) { ["--ro-bind-data", "9", path] }

    expect(loose(root, rw("/x", "/p"), data.call("/p/a/k"), "--tmpfs", "/x/a", data.call("/p/a/l")))
      .to eq("/p/a/k" => ["/p/a"])
  end

  it "checks what was mounted before the first writable bind, and by what" do
    Dir.mktmpdir("pinning-before") do |dir|
      top = File.realpath(dir)
      a = File.join(top, "ro")
      FileUtils.mkdir_p([File.join(a, "real"), File.join(top, "c/b/b/c")])
      File.write(File.join(a, "real", "key"), "x")
      File.symlink("real", File.join(a, "b"))
      losing = [*ro(a), *rw(File.join(top, "c/b/b/c"), a), "--ro-bind-data", "9", File.join(a, "b", "key")]
      expect { described_class.check(["bwrap", *losing]) }.to raise_error(described_class::Moved, /b is a link/)

      FileUtils.mkdir_p(File.join(top, "real", "b"))
      File.symlink("real", File.join(top, "a"))
      words = ["bwrap", *root, "--tmpfs", File.join(top, "a", "b"), *rw("/w", top)]

      expect { described_class.check(words) }.to raise_error(described_class::Moved, /a is a link/)
    end
  end

  describe "a name that is not ASCII" do
    around { |example| Dir.mktmpdir("pinning-names") { |dir| (@top = File.realpath(dir)) && example.run } }

    def linked_to(target, within:, named:)
      root = File.join(@top.b, within.b)
      [File.join(root, target.b), File.join(root, "d")].each { FileUtils.mkdir_p(_1) }
      File.write(File.join(root, target.b, "key"), "x")
      File.symlink(File.join("..", target.b, "key"), File.join(root, "d", named.b))
      [root, File.join(root, "d", named.b)].map { |path| path.dup.force_encoding(Lain::FILESYSTEM) }
    end

    def rulings(root, mask)
      words = ["bwrap", "--ro-bind", "/", "/", "--bind", root, root, "--ro-bind-data", "9", mask]
      described_class.check(words, linked: ->(_dest) { true })
      described_class.of(words).breaches.map { _1.dest.b }
    end

    { "of the project and of what a masked link in it names" => %w[café él ê],
      "of what a masked link names in an ASCII project" => %w[project él key],
      "of a directory, that is not UTF-8 either" => ["odd\xFF", "\xFE",
                                                     "key"] }.each do |whose, (within, target, named)|
      it "is judged where it is the name #{whose}" do
        top, mask = linked_to(target, within:, named:)

        expect(rulings(top, mask)).to eq([mask.b, File.join(top.b, target.b, "key")])
      end
    end

    it "is compared as bytes, whatever each word was tagged" do
      name = "/p/caf\u00E9"
      words = ["--bind", name, name.b, "--tmpfs", "#{name}/a/b".b, "--tmpfs", "#{name}/c/d"]

      expect(judge(*words).breaches.map(&:dest)).to eq(["#{name}/a/b".b, "#{name}/c/d".b])
      expect(judge("--bind", name.b, name, "--tmpfs", "#{name}/c/d").breaches.map { _1.dest.encoding })
        .to eq([Encoding::BINARY])
    end
  end

  describe ".check" do
    around do |example|
      Dir.mktmpdir("pinning-check") do |dir|
        @top = File.realpath(dir)
        FileUtils.mkdir_p(at("a", "b"))
        File.write(at("a", "b", "key"), "x")
        example.run
      end
    end

    def at(*names) = File.join(@top, *names)

    def check(*words, **) = described_class.check(["bwrap", "--ro-bind", "/", "/", *rw(@top), *words.flatten], **)

    def mask(path) = ["--ro-bind-data", "9", path]

    def refused(*words) = raise_error(described_class::Moved, a_string_including(*words))

    it "answers nothing where every directory between is one and the destination is there" do
      expect(check(mask(at("a", "b", "key")), "--tmpfs", at("a", "b"))).to be_nil
    end

    it "refuses a directory between that is a link, naming both, escaped and on 1 line" do
      FileUtils.mv(at("a"), at("moved\n"))
      File.symlink(at("moved\n"), at("a"))

      expect { check(mask(at("a", "b", "key"))) }
        .to raise_error(described_class::Moved,
                        /\AREFUSED .* not a transient.* #{at("a")} is a link.*put back.*or remove the link/i) do |error|
          expect([error.message.lines.size, error.message.include?(at("a", "b", "key"))]).to eq([1, true])
        end
    end

    it "escapes what is on the way, so no name starts a line of its own" do
      odd = at("odd\nREFUSED")
      File.symlink("a", odd)

      expect { check(mask(File.join(odd, "b", "key"))) }
        .to raise_error(described_class::Moved) { |error| expect(error.message.lines.size).to eq(1) }
    end

    it "refuses 1 that is a file, or that is not there" do
      FileUtils.rm_r(at("a", "b"))
      expect { check(mask(at("a", "b", "key"))) }.to refused(at("a", "b"), "not there")
      File.write(at("a", "b"), "")
      expect { check(mask(at("a", "b", "key"))) }.to refused(at("a", "b"), "not a directory")
    end

    it "refuses a destination that is a link, or that is not there, which bwrap would make on the host" do
      File.delete(at("a", "b", "key"))
      expect { check(mask(at("a", "b", "key"))) }.to refused(at("a", "b", "key"), "not there")
      File.symlink("../other", at("a", "b", "key"))
      expect { check(mask(at("a", "b", "key"))) }.to refused(at("a", "b", "key"), "a link")
    end

    it "takes a destination that is a link where the caller says it may be, and no link on the way" do
      key = at("a", "b", "key")
      File.delete(key)
      File.write(at("a", "b", "other"), "x")
      File.symlink("other", key)
      expect(check(mask(key), linked: ->(dest) { dest == key })).to be_nil

      FileUtils.mv(at("a"), at("moved"))
      File.symlink("moved", at("a"))
      expect { check(mask(key), linked: ->(_dest) { true }) }.to refused(at("a"), "a link")
    end

    it "refuses a destination that is a link to something, unless the caller says it may be" do
      File.symlink("key", at("a", "b", "link"))

      expect { check(mask(at("a", "b", "link"))) }.to refused(at("a", "b", "link"), "is a link, so")
    end

    it "names the directory that is a link, where what is masked is not there either" do
      FileUtils.mv(at("a"), at("moved"))
      File.symlink("moved", at("a"))

      expect { check(mask(at("a", "b", "gone"))) }.to refused("#{at("a")} is a link, so")
    end

    it "checks what shows at another place, by the host's own root or a read-only bind made first" do
      words = ["bwrap", "--ro-bind", "/", "/", *ro("/q", @top), *rw("/data", @top)]
      expect { described_class.check([*words, *mask("/data/a/b/gone")]) }
        .to refused("#{at("a", "b", "gone")} is not there")
      FileUtils.mv(at("a"), at("moved"))
      File.symlink("moved", at("a"))

      [at("a", "b", "key"), "/q/a/b/key"].each do |dest|
        expect { described_class.check([*words, *mask(dest)]) }.to refused(dest, "#{at("a")} is a link")
      end
    end

    it "refuses a masked link to what is not there, at any depth, since bwrap would make that on the host" do
      FileUtils.mkdir_p(elsewhere = "#{@top}-elsewhere")
      ["gone", "gone/deeper", "#{elsewhere}/gone", "#{elsewhere}/gone/deeper"].each do |target|
        [at("key"), at("a", "b", "link")].each do |link|
          File.symlink(target, link)
          expect { check(mask(link), linked: ->(_dest) { true }) }.to refused("is a link to what is not there")
          File.delete(link)
        end
      end
    ensure
      FileUtils.rm_r(elsewhere)
    end

    it "takes a masked link at the top of a writable directory to a file that is there" do
      File.symlink("a/b/key", at("link"))

      expect(check(mask(at("link")))).to be_nil
    end

    it "takes a bind of what is not there, which bwrap leaves out or stops at, and no link on its way" do
      gone = at("a", "gone", "x")
      expect(%w[--bind-try --ro-bind].map { check(_1, gone, gone) }).to eq([nil, nil])
      expect { check("--bind-try", at("a"), gone) }.to refused(at("a", "gone"), "not there")
      File.symlink("b", at("a", "gone"))
      expect { check("--bind-try", gone, gone) }.to refused(at("a", "gone"), "a link")
    end

    it "checks what is between from the widest writable directory down, its pins too" do
      FileUtils.mv(at("a"), at("moved"))
      File.symlink("moved", at("a"))

      expect { check(rw(at("a")), mask(at("a", "b", "key"))) }.to refused(at("a", "b", "key"), at("a"), "a link")
    end

    it "checks nothing above the writable directory, which the human may reach by a link" do
      File.symlink(@top, link = "#{@top}-link")
      key = File.join(link, "a", "b", "key")

      expect(described_class.check(["bwrap", "--ro-bind", "/", "/", *rw(link), *mask(key)])).to be_nil
    ensure
      File.delete(link)
    end

    it "checks the host's directory where a writable one shows somewhere else" do
      FileUtils.mv(at("a"), at("moved"))
      File.symlink("moved", at("a"))
      words = ["bwrap", "--ro-bind", "/", "/", *rw("/data", @top), *mask("/data/a/b/key")]

      expect { described_class.check(words) }.to refused("/data/a/b/key", at("a"), "a link")
    end

    it "refuses a directory it cannot look in" do
      File.chmod(0o000, at("a"))

      expect { check(mask(at("a", "b", "key"))) }.to refused(at("a", "b"), "cannot be read")
    ensure
      File.chmod(0o755, at("a"))
    end

    def asked
      paths = []
      %i[lstat symlink? exist?].each do |question|
        allow(File).to(receive(question).and_wrap_original do |ask, path|
          ask.call(path).tap do
            paths << [question, path]
          end
        end)
      end
      yield
      paths
    end

    it "asks the disk nothing of an argv that binds nothing writable" do
      expect(asked { described_class.check(["bwrap", "--ro-bind", "/", "/", "--tmpfs", at("a", "b")]) }).to eq([])
    end

    it "looks at each directory once in a check, however many masks it holds" do
      keys = Array.new(40) { at("a", "b", "key#{_1}") }.each { File.write(_1, "x") }
      paths = asked { check(*keys.map { mask(_1) }) }

      expect(paths.map(&:last).tally).to include(at("a") => 1, at("a", "b") => 1, keys.first => 1, keys.last => 1)
    end

    it "reads the disk afresh at each check" do
      check(mask(at("a", "b", "key")))
      FileUtils.mv(at("a"), at("moved"))
      File.symlink("moved", at("a"))

      expect { check(mask(at("a", "b", "key"))) }.to refused("a link")
    end

    it "judges each mask by what was mounted before it, where 2 in 1 directory have a mount between" do
      pins = [*rw("/p/a"), *rw("/p/a/b")]

      expect(loose(root, rw("/p"), pins, mask("/p/a/b/k"), rw("/p"), mask("/p/a/b/l")))
        .to include("/p/a/b/l" => %w[/p/a/b /p/a])
      expect(loose(root, rw("/p"), ro("/q", "/data"), mask("/q/a/k"), rw("/e", "/data"), mask("/q/a/l")))
        .to eq("/q/a/k" => ["/q/a"], "/q/a/l" => ["/q/a"])
      gone = disk(missing: %w[/p/a /p/a/x])
      expect(loose(root, rw("/p"), "--bind-try", "/p/a", "/p/a", mask("/p/a/k"), "--bind-try", "/p/a/x", "/p/a/x",
                   on: gone))
        .to eq("/p/a/k" => ["/p/a"])
      expect(loose(root, rw("/p"), mask("/p/a/k"), "--tmpfs", "/p/a", mask("/p/a/l"))).to eq("/p/a/k" => ["/p/a"])
      expect(loose(root, rw("/p"), mask("/p/a/b/k"), "--tmpfs", "/p/a", mask("/p/a/b/l")))
        .to eq("/p/a/b/k" => %w[/p/a/b /p/a])
    end

    it "asks each thing of a path once" do
      key = at("a", "b", "key")
      paths = asked { check(mask(key), mask(at("a", "b"))) }

      expect(paths.map(&:last).tally.values).to all(eq(1))
      expect(paths.filter_map { |question, path| path if question == :lstat })
        .to include(at("a"), at("a", "b"), key)
    end

    it "asks for nothing of a guard that is covered" do
      expect(check(mask(at("gone")), rw(@top))).to be_nil
    end

    it "refuses no covered guard, which is the caller's to judge" do
      expect(check(mask(at("a")), rw(@top))).to be_nil
    end
  end

  describe ".make" do
    around { |example| Dir.mktmpdir("pinning-make") { |dir| (@top = File.realpath(dir)) && example.run } }

    def make(path) = described_class.make(path, beneath: @top)

    it "makes each directory that is not there, for its owner only" do
      make(path = File.join(@top, "a", "b"))

      expect([path, File.dirname(path)].map { File.stat(_1).mode & 0o777 }).to eq([0o700, 0o700])
    end

    it "reads a trailing slash and a name that is not ASCII as spelling" do
      described_class.make(path = File.join(@top, "é", "b/"), beneath: "#{@top}/")

      expect(File).to be_directory(path)
    end

    it "makes nothing through a link, and refuses by name" do
      Dir.mkdir(File.join(@top, "real"))
      File.symlink("real", File.join(@top, "a"))

      expect { make(File.join(@top, "a", "b")) }.to raise_error(described_class::Moved, /#{@top}.a is a link/)
      expect(Dir.children(File.join(@top, "real"))).to eq([])
    end
  end

  it "has one table of bwrap flags, which Hidden reads its mounts through" do
    source = File.read(File.expand_path("../../../lib/lain/sandbox/hidden.rb", __dir__))

    expect(source).not_to match(/"--(ro-)?bind|--tmpfs|--overlay/)
  end

  it "is deeply frozen, and says each breach in a line" do
    ruling = judge(root, rw("/p"), ro("/p/a/b"), rw("/q"), ro("/q/a"), rw("/q"))

    expect(Ractor.shareable?(ruling)).to be(true)
    expect(ruling.breaches.map(&:to_s)).to eq(["/p/a/b is beneath /p/a, which a command can rename",
                                               "/q/a is covered by the writable /q mounted after it"])
  end
end
