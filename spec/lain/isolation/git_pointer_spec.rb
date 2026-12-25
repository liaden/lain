# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Isolation::GitPointer do
  around do |example|
    Dir.mktmpdir("lain-git-pointer") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  def marker(content)
    File.join(@dir, ".git").tap { |path| File.binwrite(path, content) }
  end

  describe ".read" do
    it "strips a trailing CRLF" do
      expect(described_class.read(marker("gitdir: ../main/.git/worktrees/w\r\n"))).to eq("../main/.git/worktrees/w")
    end

    it "strips a trailing LF" do
      expect(described_class.read(marker("gitdir: ../x\n"))).to eq("../x")
    end

    it "accepts a file with no trailing newline" do
      expect(described_class.read(marker("gitdir: ../x"))).to eq("../x")
    end

    it "keeps a path that has spaces inside it" do
      expect(described_class.read(marker("gitdir: ../a b/x\n"))).to eq("../a b/x")
    end

    it "is nil for a missing file" do
      expect(described_class.read(File.join(@dir, "absent"))).to be_nil
    end

    it "is nil for a directory" do
      FileUtils.mkdir_p(File.join(@dir, ".git"))

      expect(described_class.read(File.join(@dir, ".git"))).to be_nil
    end

    it "keeps the extra space as part of the path, as git does (git then finds no such directory)" do
      expect(described_class.read(marker("gitdir:  P\n"))).to eq(" P")
    end

    it "is nil, not an error, for a file that is not UTF-8" do
      expect(described_class.read(marker("gitdir: \xFF\xFE\n".b))).to be_nil
    end

    it "is nil when the path is empty" do
      expect(described_class.read(marker("gitdir: \n"))).to be_nil
    end

    where(:content) { [["gitdir:P\n"], ["gitdir:\tP\n"], ["﻿gitdir: P\n"], ["GITDIR: P\n"]] }
    with_them do
      it "is nil for that content, which git refuses" do
        expect(described_class.read(marker(content))).to be_nil
      end
    end
  end

  describe ".target" do
    it "expands a relative path against the marker's directory, not the process cwd" do
      path = marker("gitdir: ../x")

      expect(Dir.chdir(Dir.tmpdir) { described_class.target(path) }).to eq(File.expand_path("../x", @dir))
    end

    it "keeps an absolute path" do
      expect(described_class.target(marker("gitdir: /abs/admin\r\n"))).to eq("/abs/admin")
    end

    it "is nil when the file is no pointer" do
      expect(described_class.target(marker("gitdir:P\n"))).to be_nil
    end
  end

  describe ".linked_admin" do
    def root = File.join(@dir, "r")

    it "takes the admin dir a CRLF .git file names, as git does" do
      FileUtils.mkdir_p([root, admin = File.join(@dir, "main", ".git", "worktrees", "w")])
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(admin, "gitdir"), "#{File.join(root, ".git")}\n")
      File.binwrite(File.join(root, ".git"), "gitdir: #{admin}\r\n")

      expect(described_class.linked_admin(root)).to eq(File.realpath(admin))
    end

    it "refuses a CRLF .git file whose git dir does not name the checkout back" do
      FileUtils.mkdir_p([root, admin = File.join(@dir, "main", ".git", "worktrees", "w")])
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(admin, "gitdir"), "#{File.join(@dir, "else", ".git")}\n")
      File.binwrite(File.join(root, ".git"), "gitdir: #{admin}\r\n")

      expect(described_class.linked_admin(root)).to be_nil
    end
  end

  describe ".common_of" do
    let(:common) { File.join(@dir, "main", ".git") }
    let(:admin) { File.join(common, "worktrees", "w") }

    before do
      FileUtils.mkdir_p(admin)
      File.write(File.join(admin, "commondir"), "../..\n")
    end

    it "takes a common dir whose own commondir names itself, which is no redirect" do
      File.write(File.join(common, "commondir"), ".\n")

      expect(described_class.common_of(admin)).to eq(common)
    end

    it "keeps a trailing space in a commondir, since git trims only the line ending, so it names no dir" do
      File.write(File.join(admin, "commondir"), "../.. \n")

      expect(described_class.common_of(admin)).to be_nil
    end

    it "takes a CRLF commondir, which git trims" do
      File.binwrite(File.join(admin, "commondir"), "../..\r\n")

      expect(described_class.common_of(admin)).to eq(common)
    end

    it "keeps a trailing space in a common dir's own commondir" do
      File.write(File.join(common, "commondir"), ". \n")

      expect(described_class.common_of(admin)).to be_nil
    end

    it "refuses a common dir whose own commondir names another" do
      FileUtils.mkdir_p(File.join(@dir, "other"))
      File.write(File.join(common, "commondir"), "#{File.join(@dir, "other")}\n")

      expect(described_class.common_of(admin)).to be_nil
    end

    it "refuses a git dir whose own commondir names itself, since a git dir under worktrees names its common" do
      File.write(File.join(admin, "commondir"), ".\n")

      expect(described_class.common_of(admin)).to be_nil
    end
  end
end
