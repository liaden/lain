# frozen_string_literal: true

require "json"
require "tmpdir"

RSpec.describe Lain::Sensitivity::HistoryLiterals::Pointers do
  let(:dir) { File.join(@base, "state", "history-pointers", "key") }
  let(:policy) { Struct.new(:digest).new("policy-digest-1") }
  let(:history) do
    Lain::Sensitivity::HistoryLiterals::Pointers::History.new(
      tips: ["a" * 40, "b" * 40], shallow: "absent", sensitive: { ".env" => ["c" * 40], "svc/.env" => ["d" * 40] }
    )
  end
  let(:disk) do
    Lain::Sensitivity::HistoryLiterals::Pointers::Disk.new(sensitive: [".env"], ordinary: %w[README notes.txt])
  end
  let(:kept) { Lain::Sensitivity::HistoryLiterals::Pointers::Kept.new(history:, disk:) }

  around do |example|
    Dir.mktmpdir("lain-history-pointers") { |made| (@base = File.realpath(made)) and example.run }
  end

  it "reads back what it wrote, from a new instance over the same file" do
    described_class.new(dir).write(policy, kept)

    expect(described_class.new(dir).read(policy)).to eq(kept)
  end

  it "keeps a section the scan could not answer as none" do
    described_class.new(dir).write(policy, kept.with(history: nil))

    expect(described_class.new(dir).read(policy)).to have_attributes(history: nil, disk:)
  end

  it "reads nothing kept from a file another policy digest wrote" do
    described_class.new(dir).write(policy, kept)

    expect(described_class.new(dir).read(Struct.new(:digest).new("policy-digest-2"))).to eq(described_class::Kept::NONE)
  end

  it "reads nothing kept from a file another lain source wrote" do
    described_class.new(dir, stamp: "older-lain").write(policy, kept)

    expect(described_class.new(dir, stamp: "newer-lain").read(policy)).to eq(described_class::Kept::NONE)
  end

  it "reads nothing kept when there is no file" do
    expect(described_class.new(dir).read(policy)).to eq(described_class::Kept::NONE)
  end

  it "reads nothing kept from a file that is not its JSON" do
    described_class.new(dir).write(policy, kept)
    File.write(Dir.glob(File.join(dir, "*")).sole, "{not json")

    expect(described_class.new(dir).read(policy)).to eq(described_class::Kept::NONE)
  end

  it "reads nothing kept from a file naming an object id that is not hex, since ids are fed to git's stdin" do
    described_class.new(dir).write(policy, kept)
    file = Dir.glob(File.join(dir, "*")).sole
    written = JSON.parse(File.read(file))
    File.write(file, JSON.generate(written.merge("history" => written["history"].merge("tips" => ["--all"]))))

    expect(described_class.new(dir).read(policy)).to eq(described_class::Kept::NONE)
  end

  it "writes the file owner-only, renamed into place with no temp file left beside it" do
    described_class.new(dir).write(policy, kept)

    expect(Dir.children(dir).map { File.stat(File.join(dir, _1)).mode & 0o777 }).to eq([0o600])
  end

  it "keeps a file for each policy digest, so a gateway and a chat on 1 root do not overwrite each other" do
    other = Struct.new(:digest).new("policy-digest-2")
    described_class.new(dir).write(policy, kept)
    described_class.new(dir).write(other, kept.with(disk: nil))

    expect([described_class.new(dir).read(policy), described_class.new(dir).read(other)])
      .to eq([kept, kept.with(disk: nil)])
  end

  it "names each file by 16 hex of the digest, without the digest's algorithm prefix" do
    described_class.new(dir).write(Struct.new(:digest).new("blake3:#{"0123456789abcdef" * 4}"), kept)

    expect(Dir.children(dir)).to eq(["pointers-0123456789abcdef.json"])
  end

  it "reads nothing kept from a file written under another digest that shares its name" do
    shared = "blake3:#{"a" * 16}"
    described_class.new(dir).write(Struct.new(:digest).new("#{shared}#{"b" * 48}"), kept)

    expect(described_class.new(dir).read(Struct.new(:digest).new("#{shared}#{"c" * 48}"))).to eq(described_class::Kept::NONE)
  end

  it "removes a scratch file a crashed write left more than a minute ago, and keeps a fresh one" do
    FileUtils.mkdir_p(dir)
    stale = File.join(dir, "pointers-0123456789abcdef.json.1-0123456789abcdef.partial")
    fresh = File.join(dir, "pointers-fedcba9876543210.json.2-fedcba9876543210.partial")
    [stale, fresh].each { File.write(_1, "partial") }
    File.utime(Time.now - 120, Time.now - 120, stale)

    described_class.new(dir).write(policy, kept)

    expect([File.exist?(stale), File.exist?(fresh)]).to eq([false, true])
  end

  it "keeps the directory owner-only whatever the umask" do
    old = File.umask(0o022)
    described_class.new(dir).write(policy, kept)

    expect(File.stat(dir).mode & 0o777).to eq(0o700)
  ensure
    File.umask(old)
  end

  it "narrows a file it replaces that was wider" do
    described_class.new(dir).write(policy, kept)
    file = Dir.glob(File.join(dir, "pointers-*.json")).sole
    File.chmod(0o644, file)

    described_class.new(dir).write(policy, kept)

    expect(File.stat(file).mode & 0o777).to eq(0o600)
  end

  it "keeps nothing and raises nothing when the directory cannot be written" do
    FileUtils.mkdir_p(dir)
    File.chmod(0o500, dir)

    expect(described_class.new(dir).write(policy, kept)).to eq(kept)
  ensure
    File.chmod(0o700, dir)
  end

  it "keeps only the newest few files, so a digest the taint moved does not leave a trail" do
    10.times { |i| described_class.new(dir).write(Struct.new(:digest).new("policy-digest-#{i}"), kept) }

    expect(Dir.children(dir).size).to eq(described_class::KEEP)
    expect(described_class.new(dir).read(Struct.new(:digest).new("policy-digest-9"))).to eq(kept)
  end

  it "keeps a history path git names in bytes that are not UTF-8 as a label, without raising" do
    named = kept.with(history: history.with(sensitive: { "caf\xE9/.env".b => ["e" * 40] }))

    described_class.new(dir).write(policy, named)

    expect(described_class.new(dir).read(policy).history.sensitive.values).to eq([["e" * 40]])
  end

  it "leaves out a name on disk that is not UTF-8, so the next launch classifies it again" do
    named = kept.with(disk: disk.with(sensitive: [".env", "caf\xE9.env".b]))

    described_class.new(dir).write(policy, named)

    expect(described_class.new(dir).read(policy).disk.sensitive).to eq([".env"])
  end

  it "answers names on disk as bytes, as git lists them" do
    described_class.new(dir).write(policy, kept)

    expect(described_class.new(dir).read(policy).disk.ordinary.map(&:encoding)).to all(eq(Encoding::BINARY))
  end

  it "writes nothing and raises nothing where the directory cannot be made" do
    File.write(File.join(@base, "state"), "a file where a directory goes")

    expect(described_class.new(dir).write(policy, kept)).to eq(kept)
  end

  it "lives in the project's history container" do
    paths = Lain::Paths.new(env: { "HOME" => @base, "XDG_STATE_HOME" => File.join(@base, "state") })
    root = File.join(@base, "repo")
    described_class.at(paths, root).write(policy, kept)

    container = paths.container("history-pointers", key: paths.project_hash(root))
    expect(Dir.glob(File.join(container, "pointers-*.json")).size).to eq(1)
  end

  it "leaves state_home/history to the prompt history file already there" do
    paths = Lain::Paths.new(env: { "HOME" => @base, "XDG_STATE_HOME" => File.join(@base, "state") })
    prompt_history = File.join(paths.state_home, "history")
    FileUtils.mkdir_p(paths.state_home)
    File.write(prompt_history, "earlier prompt\n")

    described_class.at(paths, File.join(@base, "repo")).write(policy, kept)

    expect(File.read(prompt_history)).to eq("earlier prompt\n")
    expect(Dir.glob(File.join(paths.state_home, "history-pointers", "*", "pointers-*.json")).size).to eq(1)
  end

  it "does not occupy state_home/history on a fresh home" do
    paths = Lain::Paths.new(env: { "HOME" => @base, "XDG_STATE_HOME" => File.join(@base, "state") })
    described_class.at(paths, File.join(@base, "repo")).write(policy, kept)

    expect(File.exist?(File.join(paths.state_home, "history"))).to be(false)
  end

  it "stamps the source the built-in classifier tables live in, so an upgrade that changes a rule rescans" do
    tables = Object.const_source_location("Lain::Sensitivity::Verdict::TABLE").first
    classify = Lain::Sensitivity::Policy.instance_method(:classify).source_location.first

    expect(described_class::SOURCES).to include(tables, classify)
  end

  it "stamps every lain file classify calls into, the lexical landing and the UTF-8 check among them" do
    landing = Lain::Landing.method(:lexical).source_location.first
    utf8 = Lain::Utf8.method(:bytes?).source_location.first

    expect(described_class::SOURCES).to include(landing, utf8)
  end

  it "stamps the Ruby that ran, whose File.fnmatch? and Pathname#cleanpath the classifier leans on" do
    expect(described_class.source_stamp(ruby: "4.0.10p1")).not_to eq(described_class.source_stamp(ruby: "4.0.11p1"))
  end

  describe described_class::None do
    it "reads nothing kept and writes nothing" do
      expect([described_class.read(policy), described_class.write(policy, kept)])
        .to eq([Lain::Sensitivity::HistoryLiterals::Pointers::Kept::NONE, kept])
    end
  end
end
