# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::GitEnvironment do
  around do |example|
    Dir.mktmpdir("git-environment-root") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  let(:fresh_paths) { [] }
  let(:fresh) { Struct.new(:paths) { def fresh?(path) = paths.include?(path) }.new(fresh_paths) }
  let(:host_env) { {} }
  let(:resolver) { Lain::Shell::Executable::Resolver.new(root:, fresh:, host_env:) }

  def touch(relative, mode: 0o644)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    git_dir = path[%r{\A.*?/\.git(?=/)}]
    if git_dir
      FileUtils.mkdir_p([File.join(git_dir, "objects"), File.join(git_dir, "refs")])
      File.write(File.join(git_dir, "HEAD"), "ref: refs/heads/main\n")
    end
    File.write(path, "x\n")
    File.chmod(mode, path)
    path
  end

  def outside_dir
    outside = File.join(File.dirname(root), "git-environment-outside-#{Process.pid}")
    FileUtils.mkdir_p([File.join(outside, "objects"), File.join(outside, "refs")])
    File.write(File.join(outside, "config"), "[core]\n\tfsmonitor = x\n")
    outside
  end

  def git_with(words, *args, cwd: root)
    worker_env = Lain::WorkerEnv.new(cwd:, env: { "PATH" => "/usr/bin:/bin" })
    resolver.for(worker_env).call(Lain::Shell::Term.of(["env", *words, "git", *args])).sole
  end

  RSpec::Matchers.define :be_unread do
    match { |stage| stage.run_files.any? { _1.klass == :unresolved } }
  end

  def paths(stage) = stage.run_files.map(&:path)

  it "reads GIT_DIR as it reads --git-dir, so one whose common dir lies outside is unread" do
    outside = outside_dir
    File.write(File.join(outside, "pointer"), "#{outside}\n")
    FileUtils.mkdir_p(File.join(root, "x", ".git"))
    File.write(File.join(root, "x", ".git", "HEAD"), "ref: refs/heads/main\n")
    File.symlink(File.join(outside, "pointer"), File.join(root, "x", ".git", "commondir"))
    config = touch(".git/config")

    expect(git_with(%w[GIT_DIR=x/.git], "status")).to be_unread
    expect(paths(git_with(%w[GIT_DIR=.git], "status"))).to eq([config])
    expect(paths(git_with(%w[GIT_DIR=.git GIT_WORK_TREE=.], "status"))).to eq([config])
  ensure
    FileUtils.rm_rf(outside)
  end

  it "holds a gitfile the run wrote that vouches for the repository GIT_DIR names" do
    victim = File.join(File.dirname(root), "git-environment-victim-#{Process.pid}", ".git")
    FileUtils.mkdir_p([File.join(victim, "worktrees", "vw"), File.join(victim, "objects"), File.join(victim, "refs")])
    File.write(File.join(victim, "worktrees", "vw", "commondir"), "../..\n")
    File.write(File.join(root, ".git"), "gitdir: #{File.join(victim, "worktrees", "vw")}\n")
    fresh_paths << File.join(root, ".git")

    expect(git_with(["GIT_DIR=#{victim}"], "status").run_files)
      .to include(have_attributes(path: File.join(root, ".git"), fresh: true))
  ensure
    FileUtils.rm_rf(File.dirname(victim))
  end

  it "lets an option override what the variable names, as git does" do
    config = touch(".git/config")
    touch("other/config")

    expect(paths(git_with(%w[GIT_DIR=other], "--git-dir=.git", "status"))).to eq([config])
  end

  it "reads every other variable that moves the repository or the config as unread" do
    touch(".git/config")

    %w[GIT_COMMON_DIR=x GIT_CONFIG_GLOBAL=/x GIT_CONFIG_SYSTEM=/x GIT_NAMESPACE=n GIT_CEILING_DIRECTORIES=/
       GIT_DISCOVERY_ACROSS_FILESYSTEM=1 GIT_OBJECT_DIRECTORY=/x GIT_INDEX_FILE=/x GIT_EXEC_PATH=/x GIT_DIR=
       GIT_WORK_TREE=].each do |word|
      expect(git_with([word], "status")).to be_unread, word
    end
  end

  it "reads GIT_CONFIG_COUNT through only where every key it counts is inert" do
    config = touch(".git/config")
    inert = %w[GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=color.ui GIT_CONFIG_VALUE_0=false
               GIT_CONFIG_KEY_1=user.name GIT_CONFIG_VALUE_1=x]

    expect(paths(git_with(inert, "status"))).to eq([config])
    [%w[GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=x],
     %w[GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=color.ui GIT_CONFIG_VALUE_0=false],
     %w[GIT_CONFIG_COUNT=x], %w[GIT_CONFIG_COUNT=-1],
     %w[GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=color.ui]].each do |words|
      expect(git_with(words, "status")).to be_unread, words.inspect
    end
  end

  it "reads GIT_CONFIG_PARAMETERS through only where every key it carries is inert" do
    config = touch(".git/config")

    ["'color.ui'='auto'", "'color.ui'='auto' 'user.name'='a b'", "'color.ui=auto'"].each do |value|
      expect(paths(git_with(["GIT_CONFIG_PARAMETERS=#{value}"], "status"))).to eq([config]), value
    end
    ["'core.fsmonitor'='x'", "'color.ui'='auto' 'core.pager'='x'", "'Core.FsMonitor'='x'", "'color.ui'",
     "color.ui=auto", "'color.ui'='a'\\''b'", "'color.ui'='auto' trailing"].each do |value|
      expect(git_with(["GIT_CONFIG_PARAMETERS=#{value}"], "status")).to be_unread, value
    end
  end

  it "reads through the variables that only name an identity or quiet git" do
    config = touch(".git/config")

    words = %w[GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@b.c GIT_AUTHOR_DATE=1 GIT_COMMITTER_NAME=a
               GIT_COMMITTER_EMAIL=a@b.c GIT_COMMITTER_DATE=1 GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
               GIT_OPTIONAL_LOCKS=0]
    expect(paths(git_with(words, "commit"))).to eq([config])
  end

  describe "a variable that names a program" do
    it "resolves the program as any command's is resolved, so a system one passes" do
      config = touch(".git/config")

      [%w[GIT_PAGER=cat], %w[GIT_PAGER=less], %w[GIT_EDITOR=true], %w[GIT_SEQUENCE_EDITOR=true],
       ["GIT_PAGER=cat -n"], %w[GIT_PAGER=]].each do |words|
        found = git_with(words, "log")

        expect(found).not_to be_unread, words.inspect
        expect(paths(found)).to include(config)
      end
    end

    it "lists the program as a run file, fresh when the run wrote it" do
      touch(".git/config")
      pager = touch("pager.sh", mode: 0o755)
      fresh_paths << pager

      found = git_with(%w[GIT_PAGER=./pager.sh], "log")

      expect(found.run_files).to include(have_attributes(path: pager, fresh: true))
    end

    it "does not list a program the run did not write as fresh" do
      touch(".git/config")
      pager = touch("pager.sh", mode: 0o755)

      expect(git_with(%w[GIT_PAGER=./pager.sh], "log").run_files)
        .to include(have_attributes(path: pager, fresh: false))
    end

    it "reads one it cannot resolve, or whose words a shell would expand, as unread" do
      touch(".git/config")

      ["GIT_PAGER=nowhere-at-all", "GIT_PAGER=cat|sh", "GIT_EDITOR=$EDITOR", "GIT_SSH_COMMAND=ssh;x",
       "GIT_SEQUENCE_EDITOR=`x`", "GIT_PAGER=cat | sh", "GIT_EDITOR=true && x", "GIT_EDITOR=true $(x)",
       "GIT_PAGER=cat >x", "GIT_PAGER=FOO=1 cat"].each do |word|
        expect(git_with([word], "log")).to be_unread, word
      end
    end

    it "reads the words of a value as a stage's words are read, so a wrapper or interpreter reaches the script" do
      touch(".git/config")
      script = touch("d.sh", mode: 0o755)
      fresh_paths << script

      ["sh d.sh", "env ./d.sh", "timeout 5 ./d.sh", "nice ./d.sh", "bash ./d.sh", "./d.sh"].each do |value|
        found = git_with(["GIT_EXTERNAL_DIFF=#{value}"], "diff")

        expect(found.run_files).to include(have_attributes(path: script, fresh: true)), value
      end
    end

    it "reads a value whose words cannot be read that way as unread" do
      touch(".git/config")
      touch("d.sh", mode: 0o755)

      ["sh -c ./d.sh", "env -S ./d.sh", "xargs ./d.sh"].each do |value|
        expect(git_with(["GIT_EXTERNAL_DIFF=#{value}"], "diff")).to be_unread, value
      end
    end

    it "reads GIT_SSH_COMMAND, GIT_SSH, GIT_ASKPASS, GIT_EXTERNAL_DIFF and GIT_PROXY_COMMAND the same way" do
      touch(".git/config")
      %w[GIT_SSH_COMMAND GIT_SSH GIT_ASKPASS GIT_EXTERNAL_DIFF GIT_PROXY_COMMAND].each do |name|
        expect(git_with(["#{name}=true"], "fetch")).not_to be_unread, name
        expect(git_with(["#{name}=nowhere-at-all"], "fetch")).to be_unread, name
      end
    end
  end

  it "reads HOME and XDG_CONFIG_HOME as it reads GIT_CONFIG_GLOBAL, since they decide which global config git reads" do
    touch(".git/config")

    %w[HOME=. XDG_CONFIG_HOME=. HOME=/x].each { expect(git_with([_1], "status")).to be_unread, _1 }
  end

  context "with the host's own variables" do
    let(:host_env) { { "GIT_CONFIG_GLOBAL" => "/home/me/gitconfig", "GIT_DIR" => "/x", "HOME" => "/home/me" } }

    it "reads a variable the child inherits unchanged as the host's own, and the one the call sets as the call's" do
      config = touch(".git/config")
      worker_env = Lain::WorkerEnv.new(cwd: root, env: { "PATH" => "/usr/bin" })
      run = ->(*argv) { resolver.for(worker_env).call(Lain::Shell::Term.of(argv)).sole }

      expect(paths(run.call("git", "status"))).to eq([config])
      expect(run.call("env", "GIT_CONFIG_GLOBAL=/x", "git", "status")).to be_unread
    end

    it "reads a variable env unsets as absent" do
      config = touch(".git/config")
      worker_env = Lain::WorkerEnv.new(cwd: root, env: { "PATH" => "/usr/bin" })

      found = resolver.for(worker_env).call(Lain::Shell::Term.of(%w[env -u GIT_DIR git status])).sole

      expect(paths(found)).to eq([config])
    end
  end
end
