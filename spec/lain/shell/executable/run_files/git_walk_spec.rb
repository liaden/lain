# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::GitWalk do
  around do |example|
    Dir.mktmpdir("git-walk") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  def walk(*roots)
    stat = Lain::Shell::Executable::Stat.new
    described_class.new(roots:, stat:, git_dir: Lain::Shell::Executable::RunFiles::GitDir.new(stat:),
                        own_git_dirs: Lain::Shell::Executable::RunFiles::OwnGitDirs.new(roots:, stat:))
  end

  def lay_out(dir)
    FileUtils.mkdir_p([File.join(dir, "objects"), File.join(dir, "refs")])
    File.write(File.join(dir, "HEAD"), "ref: refs/heads/main\n")
    dir
  end

  it "stops at the .git directory of the nearest level, with that level as the work tree top" do
    dot = lay_out(File.join(root, "repo", ".git"))
    FileUtils.mkdir_p(File.join(root, "repo", "a", "b"))

    expect(walk(root).directories(File.join(root, "repo", "a", "b"), {})).to eq([dot, dot, File.join(root, "repo")])
  end

  it "is :none above every repository" do
    expect(walk(root).directories(root, {})).to eq(:none)
  end

  it "walks past an invalid .git directory to a bare git dir that holds it" do
    bare = lay_out(File.join(root, "b"))
    FileUtils.mkdir_p(File.join(bare, ".git"))

    expect(walk(root).directories(bare, {})).to eq([bare, bare, bare])
  end

  it "starts from the physical directory, not through a link" do
    dot = lay_out(File.join(root, "n", ".git"))
    FileUtils.mkdir_p(File.join(root, "n", "deep"))
    File.symlink(File.join(root, "n", "deep"), File.join(root, "ln"))

    expect(walk(root).directories(File.join(root, "ln"), {}).first).to eq(dot)
  end

  it "names the gitfile a pointer was read through, as the fourth member" do
    git_dir = lay_out(File.join(root, "g"))
    FileUtils.mkdir_p(File.join(root, "wt"))
    File.write(File.join(root, "wt", ".git"), "gitdir: #{git_dir}\n")

    found = walk(root).directories(File.join(root, "wt"), {})

    expect(found.last).to eq(File.join(root, "wt", ".git"))
    expect(found.last).to be_a(Lain::Shell::Executable::RunFiles::Pointer)
  end

  it "reads a pointer to a git dir outside the roots as OUTSIDE" do
    outside = lay_out(File.join(File.dirname(root), "git-walk-outside-#{Process.pid}"))
    FileUtils.mkdir_p(File.join(root, "wt"))
    File.write(File.join(root, "wt", ".git"), "gitdir: #{outside}\n")

    expect(walk(root).directories(File.join(root, "wt"), {})[1]).to eq(Lain::Shell::Executable::RunFiles::OUTSIDE)
  ensure
    FileUtils.rm_rf(outside)
  end

  it "reads the git dir --git-dir named, relative to where git started" do
    dot = lay_out(File.join(root, "x", ".git"))

    expect(walk(root).directories(root, { "git-dir" => "x/.git" })).to eq([dot, dot, root])
  end

  it "is nil when a pointer cannot be read" do
    FileUtils.mkdir_p(File.join(root, "wt"))
    File.write(File.join(root, "wt", ".git"), "gitdir: #{File.join(root, "missing")}\n")

    expect(walk(root).directories(File.join(root, "wt"), {})).to be_nil
  end
end
