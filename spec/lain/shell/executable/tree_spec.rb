# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::Tree do
  around do |example|
    Dir.mktmpdir("tree-root") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  let(:tree) { described_class.new(stat: Lain::Shell::Executable::Stat.new) }

  def make(*names) = names.each { FileUtils.mkdir_p(File.join(root, _1)) }

  def visited
    seen = []
    tree.each([root]) do |directory, children|
      seen << (directory == root ? "." : directory.delete_prefix("#{root}/"))
      children
    end
    seen
  end

  describe "#list" do
    it "names the entries of a directory in order, none for one it cannot read" do
      make("b", "a")

      expect(tree.list(root)).to eq([File.join(root, "a"), File.join(root, "b")])
      expect(tree.list(File.join(root, "missing"))).to eq([])
    end

    it "raises Exceeded once the entries it has listed pass the limit, and not before" do
      make("a", "b", "c")
      small = described_class.new(stat: Lain::Shell::Executable::Stat.new, limit: 3)

      expect(small.list(root).size).to eq(3)
      expect { small.list(root) }.to raise_error(described_class::Exceeded, /more than 3 entries/)
    end
  end

  describe "#each" do
    it "enters each directory the block names, once, and nothing else" do
      make("a/b", "c")

      seen = []
      tree.each([root]) do |directory, children|
        seen << File.basename(directory)
        children.reject { _1.end_with?("/c") }
      end

      expect(seen).to eq([File.basename(root), "a", "b"])
    end

    it "does not enter what pytest skips by default, a virtualenv, or a dot directory, and enters the rest" do
      make("tests/unit", ".git/x", ".hidden/x", "node_modules/x", "venv/x", "build/x", "dist/x", "pkg.egg/x",
           "{arch}/x", "CVS/x", "_darcs/x", "env/lib", "tmp/x", "log/x", "target/x", "__pycache__/x")
      File.write(File.join(root, "env/pyvenv.cfg"), "home = /usr\n")

      expect(visited).to contain_exactly(".", "tests", "tests/unit", "tmp", "tmp/x", "log", "log/x", "target",
                                         "target/x", "__pycache__", "__pycache__/x")
    end

    it "does not enter a dot directory for rspec, whose glob does not match one, and enters the rest" do
      make("models/x", ".hidden/x", "tmp/x", "build/x", "node_modules/x", "venv/x", "env/lib", "pkg.egg/x")
      File.write(File.join(root, "env/pyvenv.cfg"), "home = /usr\n")
      seen = []
      rspec = described_class.new(stat: Lain::Shell::Executable::Stat.new, skips: described_class::Skips::RSPEC)
      rspec.each([root]) do |dir, kids|
        seen << dir.delete_prefix(root).delete_prefix("/")
        kids
      end

      expect(seen).to contain_exactly("", "models", "models/x", "tmp", "tmp/x", "build", "build/x", "node_modules",
                                      "node_modules/x", "venv", "venv/x", "env", "env/lib", "pkg.egg", "pkg.egg/x")
    end

    it "agrees with Dir.glob, which rspec's default pattern reads, that a dot directory holds nothing it finds" do
      make(".hidden", "real")
      File.write(File.join(root, ".hidden/a_spec.rb"), "1\n")
      File.write(File.join(root, "real/b_spec.rb"), "1\n")
      found = Dir.glob("**{,/*/**}/*_spec.rb", base: root)

      expect(found.uniq).to eq(["real/b_spec.rb"])
    end

    it "walks a directory once, however many of the roots name it, as a path or by its realpath" do
      make("a/b")
      File.symlink(File.join(root, "a"), File.join(root, "link"))
      small = described_class.new(stat: Lain::Shell::Executable::Stat.new, limit: 3)

      seen = []
      small.each([root, File.join(root, "a"), File.join(root, "link"), File.join(root, "a/b")]) do |dir, kids|
        seen << dir
        kids.reject { _1.end_with?("/link") }
      end

      expect(seen).to eq([root, File.join(root, "a"), File.join(root, "a/b")])
    end

    it "does not enter a link to a directory, nor read a name that vanished" do
      make("real")
      File.symlink(File.join(root, "real"), File.join(root, "link"))
      File.symlink(File.join(root, "gone"), File.join(root, "dangling"))

      expect(visited).to contain_exactly(".", "real")
    end
  end
end
