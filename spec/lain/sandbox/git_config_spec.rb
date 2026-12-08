# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::GitConfig do
  around do |example|
    Dir.mktmpdir("lain-git-config") do |dir|
      @checkout = File.join(File.realpath(dir), "app")
      example.run
    end
  end

  let(:checkout) do
    @checkout.tap do |path|
      FileUtils.mkdir_p(path)
      SeedRepo.git(path, "init", "-q")
    end
  end

  def git(*args) = SeedRepo.git(checkout, *args)

  describe ".read", :seam do
    it "names both files of an include chain and the hooks dir" do
      File.write(File.join(checkout, "a.cfg"), "[include]\n\tpath = b.cfg\n")
      File.write(File.join(checkout, "b.cfg"), "[core]\n")
      git("config", "include.path", "../a.cfg")
      git("config", "core.hooksPath", "tools/hooks")

      read = described_class.read(checkout)

      expect(read.named).to include(File.join(checkout, "a.cfg"), File.join(checkout, "b.cfg"))
      expect(read.hooks).to eq(File.join(checkout, "tools", "hooks"))
    end

    it "raises Unreadable once git outlives the deadline on a fifo named as an include" do
      stub_const("#{described_class}::DEADLINE", 1)
      File.mkfifo(File.join(checkout, "x.cfg"))
      git("config", "include.path", "../x.cfg")

      expect { described_class.read(checkout) }
        .to raise_error(described_class::Unreadable, /within 1 seconds/)
    end

    it "reads no config and starts no git in a clone lain cut whose git dir was tampered with" do
      allow(Lain::Isolation::Clone::Guard).to receive(:refusal).with(checkout).and_return("its git dir was changed")
      allow(Lain::Shell::Out).to receive(:new).and_call_original

      read = described_class.read(checkout)

      expect([read.origins, read.named, read.hooks]).to eq([[], [], nil])
      expect(Lain::Shell::Out).not_to have_received(:new)
    end

    it "keeps no include a line names relative to git's own prefix, in a file or in the repository's config" do
      FileUtils.mkdir_p(File.join(checkout, "tools"))
      File.write(File.join(checkout, "tools", "a.cfg"), "[include]\n\tpath = %(prefix)/x\n")
      git("config", "--add", "include.path", "%(prefix)/etc/x")

      expect([described_class.named_by(File.join(checkout, "tools", "a.cfg")),
              described_class.read(checkout).named.grep(/prefix/)]).to eq([[], []])
    end
  end

  describe ".git_names" do
    it "names the git paths that steer a later run, for a resolved common dir and git dir" do
      names = described_class.git_names("/r", "/c", "/c/worktrees/w")

      expect(names).to include("/c/hooks", "/c/config", "/c/modules", "/c/worktrees/w/config.worktree",
                               "/c/objects/info/alternates")
      expect(names).not_to include(nil)
    end
  end
end
