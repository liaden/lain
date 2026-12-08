# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::RunLater do
  around do |example|
    Dir.mktmpdir("lain-run-later") do |dir|
      @root = File.realpath(dir)
      example.run
    end
  end

  def touch(*names)
    names.each do |name|
      FileUtils.mkdir_p(File.dirname(File.join(@root, name)))
      FileUtils.touch(File.join(@root, name))
    end
  end

  describe ".under" do
    def layout
      none = Lain::Sandbox::GitConfig::Configs.new(globals: [], origins: [], named: [], includes: [], hooks: nil)
      Lain::Sandbox::GitLayout.new(root: @root, configs: none)
    end

    it "names every source's files that exist under the root" do
      touch(".envrc", "mise.toml", ".pre-commit-config.yaml", ".githooks/x", ".github/workflows/ci.yml", "CLAUDE.md",
            ".cargo/config.toml", "lib/foo.rb")
      FileUtils.mkdir_p(File.join(@root, ".git/hooks"))
      touch(".git/config")

      expected = %w[.envrc mise.toml .pre-commit-config.yaml .githooks .github CLAUDE.md .cargo/config.toml
                    .git/hooks .git/config]

      expect(described_class.under(@root)).to match_array(expected.map { |name| File.join(@root, name) })
    end

    it "names a dangling link, which still runs something once it resolves" do
      File.symlink("/nowhere", File.join(@root, ".envrc"))
      expect(described_class.under(@root)).to eq([File.join(@root, ".envrc")])
    end

    it "names nothing for a bare root" do
      touch("lib/foo.rb")
      expect(described_class.under(@root)).to eq([])
    end

    it "yields no git paths for a .git pointer file when no git dirs are given" do
      File.write(File.join(@root, ".git"), "gitdir: /elsewhere\n")
      expect(described_class.under(@root)).to eq([])
    end

    it "names the existing hooks and config of a resolved git pair" do
      common = File.join(@root, "common")
      gitdir = File.join(common, "worktrees", "w")
      FileUtils.mkdir_p([File.join(common, "hooks"), gitdir])
      touch("common/config")
      File.write(File.join(gitdir, "commondir"), "../..\n")
      File.write(File.join(gitdir, "gitdir"), "#{File.join(@root, ".git")}\n")
      File.write(File.join(@root, ".git"), "gitdir: #{gitdir}\n")

      found = described_class.under(@root, git: layout)

      expect(found).to include(File.join(common, "hooks"), File.join(common, "config"), File.join(@root, ".git"),
                               File.join(gitdir, "commondir"))
    end

    it "names config.worktree and every git name that match? answers for, in a main checkout" do
      git = File.join(@root, ".git")
      FileUtils.mkdir_p([File.join(git, "hooks"), File.join(git, "modules/m/hooks"), File.join(git, "worktrees/w"),
                         File.join(git, "objects/info")])
      touch(".git/config", ".git/config.worktree", ".git/commondir", ".git/objects/info/alternates",
            ".git/objects/info/http-alternates", ".git/worktrees/w/gitdir")

      found = described_class.under(@root, git: layout)

      expect(found).to include(File.join(git, "config.worktree"), File.join(git, "modules"),
                               File.join(git, "worktrees"), File.join(git, "objects/info/alternates"))
      relative = found.map { |path| path.delete_prefix("#{@root}/") }
      expect(relative.map { |name| described_class.match?(name) }).to all(be(true))
    end
  end

  describe ".match?" do
    it "matches a path from each source" do
      expect(%w[.envrc mise.toml .github/workflows/ci.yml .githooks/x .husky/pre-commit .lain/config.rb
                CLAUDE.md .pre-commit-config.yaml .cargo/config.toml].map { described_class.match?(_1) })
        .to all(be(true))
    end

    it "matches what git reads below the checkout's git dir" do
      expect(%w[.git .git/modules/m/hooks/pre-commit .git/modules/m/config .git/config.worktree .git/commondir
                .git/worktrees/w/gitdir .git/objects/info/alternates].map { described_class.match?(_1) })
        .to all(be(true))
    end

    it "does not match git's ordinary state" do
      expect(%w[.git/HEAD .git/index .git/objects/ab/cdef .gitignore].map { described_class.match?(_1) })
        .to all(be(false))
    end

    it "does not match an ordinary file" do
      expect(described_class.match?("lib/foo.rb")).to be(false)
    end
  end

  describe "SEALED" do
    it "seals what rustup, cargo and mise read from the root on the next unconfined run, as .envrc is sealed" do
      expect(described_class::SEALED).to eq(
        %w[.envrc .pre-commit-config.yaml rust-toolchain.toml rust-toolchain .cargo/config.toml .cargo/config
           .tool-versions mise.toml .mise.toml mise.local.toml .mise.local.toml .mise/config.toml
           .config/mise.toml .config/mise/config.toml mise/config.toml]
      )
    end
  end
end
