# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Argv do
  let(:call) { Data.define(:checkout).new(checkout: :rw) }
  let(:term) { %w[/bin/sh -c true] }

  def part(**hooks)
    Class.new do
      include Lain::Sandbox::Part

      hooks.each { |hook, answer| define_method(hook) { |_call| answer } }
    end.new
  end

  def argv(parts, **) = described_class.for(parts, call, term:, home: "/home/user", fence: "/opt/lain-fence", **)

  def bwrap_words(words) = words.drop_while { _1 != "/usr/bin/bwrap" }.take_while { _1 != "--" }

  describe "the base" do
    it "unshares every namespace, blocks nested user namespaces and starts from an empty env" do
      expect(bwrap_words(argv([]))).to include("--unshare-user", "--disable-userns", "--unshare-net", "--unshare-pid",
                                               "--unshare-ipc", "--unshare-uts", "--die-with-parent", "--clearenv")
    end

    it "mounts the root read-only and a tmpfs over every root a home's contents live under, the home included" do
      words = bwrap_words(argv([]))

      expect([words.each_cons(3).include?(%w[--ro-bind / /]),
              words.each_cons(2).select { _1.first == "--tmpfs" }.map(&:last)])
        .to eq([true, %w[/home /run /tmp /mnt /root /home/user]])
    end

    it "reads the real /etc/passwd, mounting nothing over /etc" do
      expect(bwrap_words(argv([])).select { _1.start_with?("/etc") }).to eq([])
    end

    it "is bwrap, then the term, when no part adds anything" do
      expect(argv([part]).drop_while { _1 != "--" }).to eq(["--", *term])
    end
  end

  it "empties the environment bwrap is started with, after any part's prefix, so /proc/1 holds none of lain's" do
    words = argv([part(prefix: %w[systemd-run --scope])])

    expect(words.take(5)).to eq(%w[systemd-run --scope /usr/bin/env -i /usr/bin/bwrap])
  end

  it "starts the command in the directory it is given, after every bind, and names none otherwise" do
    words = argv([Lain::Sandbox::Home.new(root: "/home/user/app")], chdir: "/home/user/app/lib")

    expect(words.each_cons(2)).to include(["--chdir", "/home/user/app/lib"])
    expect(words.index("--chdir")).to be > words.index("--bind")
    expect(argv([])).not_to include("--chdir")
  end

  it "mounts a tmpfs where a linked home lands, and none on the link, which bwrap cannot mount over" do
    Dir.mktmpdir("argv-home", "/var/tmp") do |dir|
      real = FileUtils.mkdir_p(File.join(File.realpath(dir), "real")).first
      link = File.join(File.realpath(dir), "link").tap { File.symlink(real, _1) }
      words = described_class.for([], call, term:, home: link, fence: "/opt/lain-fence")

      expect(words.each_cons(2).select { _1.first == "--tmpfs" }.map(&:last))
        .to eq([*described_class::TMPFS_ROOTS, real])
    end
  end

  it "empties each directory it is given after the roots, once, and before any part's bind" do
    words = argv([Lain::Sandbox::Home.new(root: "/data/me/app")], masks: %w[/data/me /run])

    expect(words.each_cons(2).select { _1.first == "--tmpfs" }.map(&:last))
      .to eq([*described_class.roots("/home/user"), "/data/me"])
    expect(words.index("/data/me")).to be < words.index("--bind")
  end

  it "keeps nested user namespaces for the profile that asks for them, and nothing else changes" do
    expect(argv([], nested_userns: true)).to eq(argv([]) - ["--disable-userns"])
  end

  it "mounts a tmpfs on a linked home inside a tmpfs root too, where the link itself is gone" do
    Dir.mktmpdir("argv-home", "/tmp") do |dir|
      link = File.join(File.realpath(dir), "link").tap { File.symlink("/var/tmp", _1) }

      expect(described_class.roots(link)).to eq([*described_class::TMPFS_ROOTS, link, "/var/tmp"])
    end
  end

  it "takes a home whose name only begins like a tmpfs root's for 1 outside them" do
    stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [File.join("/tmp", "hom")])
    Dir.mktmpdir("home", "/tmp") do |dir|
      link = File.join(dir, "link").tap { File.symlink("/var/tmp", _1) }

      expect(described_class.roots(link)).to eq(["/tmp/hom", "/var/tmp"])
    end
  end

  it "folds each part's words in order: prefixes, bwrap and its binds and env, then lain-fence and its flags" do
    parts = [part(prefix: %w[systemd-run --scope], binds: %w[--ro-bind /a /a], env: { "A" => "1" },
                  fence_args: %w[--read-dir /a]),
             part(prefix: %w[--quiet], binds: %w[--bind /b /b], fence_args: %w[--write-dir /b])]

    expect(argv(parts)).to eq(["systemd-run", "--scope", "--quiet", "/usr/bin/env", "-i", "/usr/bin/bwrap",
                               *bwrap_words(argv([]))[1..],
                               "--ro-bind", "/a", "/a", "--bind", "/b", "/b", "--setenv", "A", "1", "--",
                               "/opt/lain-fence", "--read-dir", "/a", "--write-dir", "/b", "--", *term])
  end

  it "lets a later part's env value win over an earlier one's" do
    words = argv([part(env: { "A" => "early", "B" => "kept" }), part(env: { "A" => "late" })])

    expect(words.each_cons(3).select { _1.first == "--setenv" }).to eq([%w[--setenv A late], %w[--setenv B kept]])
  end

  it "mounts every tmpfs before any part's bind, so a checkout under /mnt is bound over the /mnt tmpfs" do
    words = bwrap_words(argv([Lain::Sandbox::Home.new(root: "/mnt/nvme/app")]))

    expect(words.rindex("/mnt")).to be < words.index("/mnt/nvme/app")
  end

  it "hides the home before any part's bind, so a part folded before Home can bind under it" do
    words = bwrap_words(argv([part(binds: %w[--ro-bind /home/user/.cargo/bin /home/user/.cargo/bin]),
                              Lain::Sandbox::Home.new(root: "/home/user/dev/app")]))

    expect(words.rindex("/home/user")).to be < words.index("/home/user/.cargo/bin")
  end

  describe Lain::Sandbox::Home do
    subject(:home) { described_class.new(root: "/home/user/dev/app") }

    it "binds the checkout back at its real path, read-write" do
      expect(home.binds(call)).to eq(%w[--bind /home/user/dev/app /home/user/dev/app])
    end

    it "binds the checkout read-only when the call's checkout is :ro" do
      expect(home.binds(call.with(checkout: :ro)))
        .to eq(%w[--ro-bind /home/user/dev/app /home/user/dev/app])
    end

    it "adds nothing but binds" do
      expect([home.env(call), home.prefix(call), home.fence_args(call), home.after(call, journal: nil)])
        .to eq([{}, [], [], []])
    end
  end
end
