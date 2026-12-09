# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::OwnGitDirs do
  around do |example|
    Dir.mktmpdir("own-git-dirs") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  def own(*roots) = described_class.new(roots:, stat: Lain::Shell::Executable::Stat.new)

  it "covers what lies under the .git directory at or above a root" do
    FileUtils.mkdir_p([File.join(root, "repo", ".git", "modules", "m"), File.join(root, "repo", "sub")])

    dirs = own(File.join(root, "repo", "sub"))

    expect([dirs.cover?(File.join(root, "repo", ".git", "modules", "m")), dirs.cover?(File.join(root, "other"))])
      .to eq([true, false])
  end

  it "does not believe a .git directory that holds a commondir" do
    FileUtils.mkdir_p(File.join(root, "repo", ".git"))
    File.write(File.join(root, "repo", ".git", "commondir"), "../elsewhere\n")

    expect(own(File.join(root, "repo")).cover?(File.join(root, "repo", ".git"))).to be(false)
  end

  it "never believes a bare gitfile, which would vouch for the git dir it names" do
    FileUtils.mkdir_p([File.join(root, "git-dir"), File.join(root, "repo")])
    File.write(File.join(root, "repo", ".git"), "gitdir: #{File.join(root, "git-dir")}\n")

    expect(own(File.join(root, "repo")).cover?(File.join(root, "git-dir", "modules", "m"))).to be(false)
  end

  it "believes a worktree git dir laid out under a .git directory, and that directory" do
    common = File.join(root, "main", ".git")
    admin = File.join(common, "worktrees", "wt")
    FileUtils.mkdir_p([admin, File.join(root, "wt")])
    File.write(File.join(admin, "commondir"), "../..\n")
    File.write(File.join(root, "wt", ".git"), "gitdir: #{admin}\n")

    dirs = own(File.join(root, "wt"))

    expect([dirs.cover?(File.join(admin, "modules", "m")), dirs.cover?(File.join(common, "modules", "m"))])
      .to eq([true, true])
  end

  it "does not believe a worktree git dir that is not laid out under a .git directory" do
    common = File.join(root, "planted.git")
    admin = File.join(common, "worktrees", "wt")
    FileUtils.mkdir_p([admin, File.join(root, "wt")])
    File.write(File.join(admin, "commondir"), "../..\n")
    File.write(File.join(root, "wt", ".git"), "gitdir: #{admin}\n")

    expect(own(File.join(root, "wt")).cover?(File.join(common, "modules", "m"))).to be(false)
  end

  it "does not believe a git dir that is not laid out under the worktrees of a .git directory" do
    common = File.join(root, "main", ".git")
    admin = File.join(common, "elsewhere", "wt")
    FileUtils.mkdir_p([admin, File.join(root, "wt")])
    File.write(File.join(admin, "commondir"), "../..\n")
    File.write(File.join(root, "wt", ".git"), "gitdir: #{admin}\n")

    expect(own(File.join(root, "wt")).cover?(File.join(admin, "modules", "m"))).to be(false)
  end

  it "names the gitfile it believes a worktree git dir through, and none for a .git directory" do
    common = File.join(root, "main", ".git")
    admin = File.join(common, "worktrees", "wt")
    FileUtils.mkdir_p([admin, File.join(root, "wt"), File.join(root, "repo", ".git")])
    File.write(File.join(admin, "commondir"), "../..\n")
    File.write(File.join(root, "wt", ".git"), "gitdir: #{admin}\n")

    through_gitfile = own(File.join(root, "wt")).gitfiles(File.join(common, "modules", "m"))
    through_directory = own(File.join(root, "repo")).gitfiles(File.join(root, "repo", ".git", "modules", "m"))

    expect([through_gitfile, through_directory]).to eq([[File.join(root, "wt", ".git")], []])
  end

  it "never believes a .git that is a link, since the link names the git dir it would vouch for" do
    victim = File.join(root, "victim", ".git")
    FileUtils.mkdir_p([victim, File.join(root, "app")])
    File.symlink(victim, File.join(root, "app", ".git"))

    expect(own(File.join(root, "app")).cover?(File.join(victim, "modules", "m"))).to be(false)
  end

  it "never believes a link to a gitfile that names a laid-out worktree" do
    common = File.join(root, "main", ".git")
    admin = File.join(common, "worktrees", "wt")
    FileUtils.mkdir_p([admin, File.join(root, "wt")])
    File.write(File.join(admin, "commondir"), "../..\n")
    File.write(File.join(root, "real-gitfile"), "gitdir: #{admin}\n")
    File.symlink(File.join(root, "real-gitfile"), File.join(root, "wt", ".git"))

    expect(own(File.join(root, "wt")).cover?(File.join(common, "modules", "m"))).to be(false)
  end
end
