# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::GitDir do
  subject(:git_dir) { described_class.new(stat: Lain::Shell::Executable::Stat.new) }

  around do |example|
    Dir.mktmpdir("git-dir") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  def shape(name, head: "ref: refs/heads/main\n", objects: true, refs: true)
    dir = File.join(root, name)
    FileUtils.mkdir_p(dir)
    FileUtils.mkdir_p(File.join(dir, "objects")) if objects
    FileUtils.mkdir_p(File.join(dir, "refs")) if refs
    File.write(File.join(dir, "HEAD"), head) if head
    dir
  end

  it "takes a directory with a HEAD, objects and refs for a git dir" do
    expect(git_dir.shaped?(shape("a"))).to be(true)
  end

  it "reads only the leading hex of a sha HEAD, as git does" do
    heads = ["#{"0" * 40}\n", "#{"0" * 40}a\n", "#{"0" * 40}g", "#{"0" * 64}\n"]

    expect(heads.each_with_index.map { |head, at| git_dir.shaped?(shape("h#{at}", head:)) }).to all(be(true))
  end

  it "refuses a HEAD git cannot read" do
    heads = ["garbage\n", "#{"0" * 39}\n", "ref: heads/main\n", ""]

    expect(heads.each_with_index.map { |head, at| git_dir.shaped?(shape("h#{at}", head:)) }).to all(be(false))
  end

  it "takes a HEAD that is a link to a ref, and refuses one that is not" do
    good = shape("good", head: nil)
    File.symlink("refs/heads/main", File.join(good, "HEAD"))
    bad = shape("bad", head: nil)
    File.symlink("elsewhere", File.join(bad, "HEAD"))

    expect([git_dir.shaped?(good), git_dir.shaped?(bad)]).to eq([true, false])
  end

  it "needs both the objects and the refs" do
    expect([git_dir.shaped?(shape("o", refs: false)),
            git_dir.shaped?(shape("r", objects: false))]).to eq([false, false])
  end

  it "looks for the objects and refs in the common dir a commondir names" do
    shape("common", head: nil)
    linked = shape("linked", objects: false, refs: false)
    File.write(File.join(linked, "commondir"), "../common\n")
    bare = shape("bare", objects: false, refs: false)
    File.write(File.join(bare, "commondir"), "../nothing\n")

    expect([git_dir.shaped?(linked), git_dir.shaped?(bare)]).to eq([true, false])
  end

  it "is false for a directory that does not exist" do
    expect(git_dir.shaped?(File.join(root, "missing"))).to be(false)
  end

  it "takes objects and refs the way git does, by access, so an executable file or a link to a directory passes" do
    dir = shape("files", objects: false, refs: false)
    File.write(File.join(dir, "objects"), "")
    File.chmod(0o755, File.join(dir, "objects"))
    FileUtils.mkdir_p(File.join(root, "real-refs"))
    File.symlink(File.join(root, "real-refs"), File.join(dir, "refs"))
    plain = shape("plain", objects: false)
    File.write(File.join(plain, "objects"), "")

    expect([git_dir.shaped?(dir), git_dir.shaped?(plain)]).to eq([true, false])
  end

  it "takes a .git directory whose commondir cannot be read, which git dies on rather than walks past" do
    dot = shape("c/.git", head: nil)
    FileUtils.mkdir_p(File.join(dot, "commondir"))
    ok = shape("ok/.git", head: nil)

    expect([git_dir.own_directory?(dot), git_dir.own_directory?(ok), git_dir.own_directory?(File.join(root, "none"))])
      .to eq([true, false, false])
  end

  it "takes a gitfile, a link to one or a link to a git dir as a pointer, and a link to anything else not" do
    FileUtils.mkdir_p(File.join(root, "g"))
    File.write(File.join(root, "g", ".git"), "gitdir: x\n")
    File.symlink(shape("target"), File.join(root, "good"))
    File.symlink(shape("plain", head: nil), File.join(root, "bad"))
    File.symlink(File.join(root, "g", ".git"), File.join(root, "gitfile-link"))

    answers = %w[g/.git good bad target gitfile-link].map { git_dir.pointer?(File.join(root, _1)) }

    expect(answers)
      .to eq([true, true, false, false, true])
  end

  it "reads HEAD as git does, at most 255 bytes, so a ref that begins past them is not one" do
    inside = shape("inside", head: "ref:#{" " * 246}refs/heads/main\n")
    past = shape("past", head: "ref:#{" " * 247}refs/heads/main\n")

    expect([git_dir.shaped?(inside), git_dir.shaped?(past)]).to eq([true, false])
  end

  it "takes `ref:refs/` with no space, and one separated by a tab" do
    expect([git_dir.shaped?(shape("nospace", head: "ref:refs/heads/main\n")),
            git_dir.shaped?(shape("tab", head: "ref:\trefs/heads/main\n"))]).to eq([true, true])
  end

  it "does not open a HEAD or a commondir that is no regular file, which would block on a FIFO" do
    fifo_head = shape("fh", head: nil)
    File.mkfifo(File.join(fifo_head, "HEAD"))
    fifo_common = shape("fc")
    File.mkfifo(File.join(fifo_common, "commondir"))
    dir_head = shape("dh", head: nil)
    FileUtils.mkdir_p(File.join(dir_head, "HEAD"))

    answers = Timeout.timeout(10) { [fifo_head, fifo_common, dir_head].map { git_dir.shaped?(_1) } }

    expect(answers).to eq([false, false, false])
  end
end
