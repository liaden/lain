# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::ResolvedPath do
  around do |example|
    Dir.mktmpdir("resolved-path") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  it "names where a link leads, through every hop" do
    target = File.join(@dir, "target").tap { File.write(_1, "x") }
    hop = File.join(@dir, "hop").tap { File.symlink(target, _1) }
    link = File.join(@dir, "link").tap { File.symlink(hop, _1) }

    expect(described_class.of(link)).to eq(target)
  end

  it "keeps a plain file's own path" do
    plain = File.join(@dir, "plain").tap { File.write(_1, "x") }

    expect(described_class.of(plain)).to eq(plain)
  end

  it "keeps the path as given when it leads nowhere" do
    dangling = File.join(@dir, "gone").tap { File.symlink(File.join(@dir, "nowhere"), _1) }

    expect([described_class.of(dangling), described_class.of(File.join(@dir, "missing"))])
      .to eq([dangling, File.join(@dir, "missing")])
  end

  it "keeps a relative path as given, since where it is relative to is not known here" do
    FileUtils.mkdir_p(File.join(@dir, "epics"))
    File.write(File.join(@dir, "epics", "a.md"), "x")

    expect(Dir.chdir(@dir) { described_class.of("epics/a.md") }).to eq("epics/a.md")
  end

  it "keeps the path as given when it holds a byte no path may" do
    expect(described_class.of("/a\0b")).to eq("/a\0b")
  end

  it "keeps the path as given when the disk refuses it" do
    allow(File).to receive(:realpath).and_raise(Errno::EACCES)

    expect(described_class.of("/locked/x")).to eq("/locked/x")
  end
end
