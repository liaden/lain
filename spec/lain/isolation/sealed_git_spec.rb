# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# Keys set with no value, which git lists with no line for one.
SEALED_GIT_VALUELESS_KEYS = ["[core]\n\tautocrlf\n", "[core]\n\teol\n", "[filter \"q\"]\n\trequired\n"].freeze

RSpec.describe Lain::Isolation::SealedGit, :seam do
  around do |example|
    Dir.mktmpdir("lain-sealed") do |dir|
      @base = File.realpath(dir)
      @repo = File.join(@base, "repo").tap { FileUtils.mkdir_p(_1) }
      FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", @repo)
      git(@repo, "branch", "-M", "main")
      @root = Lain::CLI::IsolationBackend.worktree_root(@repo, paths: Lain::Paths.new)
      example.run
    ensure
      FileUtils.rm_rf(@root) if @root
    end
  end

  let(:marker) { File.join(@base, "marker") }
  let(:spawned) { [] }
  let(:recording) do
    lambda do |*argv, **options|
      spawned << [argv, options.fetch(:environment)]
      Lain::Shell::Out.new(*argv, **options)
    end
  end
  let(:identity) { Lain::Isolation::GitIdentity.new(name: "a", email: "a@b") }
  let(:counted) { %w[hash-object config] }
  let(:signers) { %w[gpg.program gpg.openpgp.program gpg.ssh.program gpg.x509.program] }
  let(:verifying) { [%w[log -1], %w[show -s], %w[log -1 --format=%G?], %w[reflog show -1 HEAD]] }
  let(:drawing) do
    [%w[status], %w[diff], %w[diff HEAD], %w[diff-index -p HEAD], %w[diff-files -p], %w[log -p -1], %w[show HEAD],
     %w[diff-tree -p --root HEAD], %w[blame README], %w[grep x], %w[reflog show -p], %w[rev-list -1 HEAD],
     %w[-c a.b=c log -p -1], %w[write-tree], %w[add -u], %w[stash create], %w[format-patch --stdout --root HEAD],
     %w[archive --format=x HEAD], %w[archive HEAD], %w[grep --textconv x], %w[diff --textconv],
     %w[diff --ext-diff], %w[cat-file --textconv HEAD:README], %w[cat-file --filters HEAD:README],
     %w[log -p --textconv], %w[show --ext-diff], %w[blame --textconv README], %w[grep --text x],
     %w[cat-file --text HEAD:README], %w[cat-file --filt HEAD:README], %w[difftool -y]]
  end
  let(:sources) { %w[HEAD 4b825dc642cb6eb9a060e54bf8d69288fbee4904] }

  def git(dir, *) = SeedRepo.git(dir, "-c", "user.name=a", "-c", "user.email=a@b", *)

  def base = Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo)

  def backend(kind = Lain::Isolation::Worktree) = kind.new(repo_root: @repo, root: @root, base:)

  def lease(kind = Lain::Isolation::Worktree) = backend(kind).acquire("worker-1")

  def checkout(path) = Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: recording)

  def commit(message = "c")
    git(@repo, "add", "--all")
    git(@repo, "commit", "-q", "-m", message)
  end

  def script(name, body)
    File.join(@base, name).tap do |file|
      File.write(file, "#!/bin/sh\n#{body}\n")
      File.chmod(0o755, file)
    end
  end

  def program(name = "program.sh") = script(name, "echo #{name} >> '#{marker}'\ncat 2>/dev/null")

  def ran = File.exist?(marker) ? File.readlines(marker, chomp: true).uniq : []

  def smudging
    { "filter.lf.clean" => script("clean.sh", "sed 's/^REAL/PTR/'"),
      "filter.lf.smudge" => script("smudge.sh", "sed 's/^PTR/REAL/'") }
  end

  def configure(dir, settings) = settings.each { |key, value| git(dir, "config", key, value) }

  kinds = [Lain::Isolation::Worktree, Lain::Isolation::Clone]

  kinds.each do |kind|
    describe "in a #{kind.name.split("::").last.downcase} lease" do
      it "rebases through the project's smudge filter when a worker syncs" do
        File.write(File.join(@repo, ".gitattributes"), "*.bin filter=lf\n")
        commit
        configure(@repo, smudging.merge("user.name" => "a", "user.email" => "a@b"))
        held = lease(kind)
        path = held.origin.path
        configure(path, smudging)
        File.write(File.join(path, "w"), "w\n")
        git(path, "add", "w")
        git(path, "commit", "-q", "-m", "w")
        File.write(File.join(@repo, "a.bin"), "REAL 1\n")
        commit("bin")

        synced = Lain::Isolation::SelfSync.new(base:).unasked(held, worker_id: "worker-1")

        expect([synced.outcome, File.read(File.join(path, "a.bin"))]).to eq([:synced, "REAL 1\n"])
      end

      it "keeps the flags and the seal for a command behind global options" do
        path = lease(kind).origin.path
        checkout(path).run("-c", "a.b=c", "--no-pager", "diff", "HEAD")
        argv, env = spawned.last

        expect([argv[argv.index("diff")..], env["GIT_ATTR_SOURCE"]])
          .to eq([%w[diff --ignore-submodules=all --no-ext-diff --no-textconv HEAD],
                  "4b825dc642cb6eb9a060e54bf8d69288fbee4904"])
      end

      conversions = {
        "line endings" => ["*.txt text eol=crlf\n", "l\r\n", "more\r\n", {}],
        "autocrlf" => ["", "l\r\n", "more\r\n", { "core.autocrlf" => "true" }],
        "ident" => ["*.txt ident\n", "$Id$\n", "$Id: 1 $ more\n", {}],
        "UTF-16LE" => ["*.txt working-tree-encoding=UTF-16LE\n", "x\n".encode("UTF-16LE").b,
                       "more\n".encode("UTF-16LE").b, {}],
        "UTF-16LE with line endings" => ["*.txt text eol=crlf working-tree-encoding=UTF-16LE\n",
                                         "x\r\n".encode("UTF-16LE").b, "more\r\n".encode("UTF-16LE").b, {}],
        "a filter driver" => ["*.txt filter=lf\n", "REAL\n", "REAL more\n", :driver]
      }

      conversions.each do |what, (attributes, body, edited, settings)|
        describe "over a file #{what} converts" do
          # A driver is configured for the user, as `git lfs install` does, so a clone has it too.
          before do
            @shared = File.join(@base, "gitconfig")
            FileUtils.cp(@global = ENV.fetch("GIT_CONFIG_GLOBAL"), @shared)
            ENV["GIT_CONFIG_GLOBAL"] = @shared
            chosen = settings == :driver ? smudging : settings
            chosen.each { |key, value| git(@repo, "config", "--file", @shared, key, value) }
            git(@repo, "config", "--file", @shared, "core.fileMode", "true")
            configure(@repo, "user.name" => "a", "user.email" => "a@b")
            File.write(File.join(@repo, ".gitattributes"), attributes)
            File.binwrite(File.join(@repo, "read.txt"), body)
            commit
            @cut = backend(kind)
            @lease = @cut.acquire("worker-1")
            @path = @lease.origin.path
            @file = File.join(@path, "read.txt")
          end

          after { ENV["GIT_CONFIG_GLOBAL"] = @global }

          # Newer than the index, so git compares content rather than trusting the stat.
          def restat(file = @file) = FileUtils.touch(file, mtime: Time.now + 60)

          def kept_at_release?
            @lease.release
            @cut.retained?(@path)
          end

          it("releases a clean lease") { expect([kept_at_release?, File.exist?(@path)]).to eq([false, false]) }

          it "releases a lease its own sync rebased" do
            # A landing reads no user config, so what converts must be the repository's own to survive its rebase.
            [@repo, @path].each { configure(_1, settings == :driver ? smudging : settings) }
            File.write(File.join(@path, "w"), "w\n")
            git(@path, "add", "w")
            git(@path, "commit", "-q", "-m", "w")
            File.binwrite(File.join(@repo, "new.txt"), body)
            commit("new")
            # A rebase that outlasts the clock's tick leaves its files older than the index, so git trusts their stat.
            allow(Lain::Isolation::Baseline).to receive(:retake).and_wrap_original do |original, *args, **options|
              index = git(@path, "rev-parse", "--path-format=absolute", "--git-path", "index").stdout.strip
              File.utime(Time.now + 60, Time.now + 60, index)
              original.call(*args, **options)
            end
            outcome = Lain::Isolation::SelfSync.new(base:).unasked(@lease, worker_id: "worker-1").outcome

            expect([outcome, kept_at_release?]).to eq([:synced, false])
          end

          unless settings == :driver
            it "releases a lease whose worker committed an edit to it" do
              File.binwrite(@file, edited)
              git(@path, "commit", "-q", "-am", "edit")
              restat

              expect(kept_at_release?).to be(false)
            end

            it "releases a clean lease whose file was touched" do
              restat

              expect(kept_at_release?).to be(false)
            end
          end

          it "keeps a lease whose file was edited" do
            File.binwrite(@file, edited)
            restat

            expect([kept_at_release?, File.binread(@file)]).to eq([true, edited.b])
          end

          it "keeps a lease whose file became executable" do
            File.chmod(0o755, @file)

            expect(kept_at_release?).to be(true)
          end

          it "keeps a lease whose worker staged an edit and put the working copy back" do
            raw = File.binread(@file)
            File.binwrite(@file, edited)
            git(@path, "add", "read.txt")
            File.binwrite(@file, raw)

            expect(kept_at_release?).to be(true)
          end

          it "is not dirty to the sync or the checks when clean" do
            checks = Lain::Isolation::WorkerChecks::Tree.new(
              @path, base:, box: Lain::Isolation::HostBox::EnvOnly,
                     shell_out_factory: Lain::Shell::Out.public_method(:new)
            )

            expect([Lain::Isolation::SelfSync.new(base:).unasked(@lease, worker_id: "worker-1").outcome,
                    checks.dirty?]).to eq([:current, false])
          end
        end
      end

      describe "what a child that chooses the attributes can hide" do
        # @return [Boolean] whether a lease whose worker committed `attributes` over a file that reads `blob` in
        #   HEAD, then left `written` there, was kept
        def kept?(kind, attributes, blob, written)
          File.binwrite(File.join(@repo, "f"), blob)
          git(@repo, "config", "core.autocrlf", "false")
          commit
          cut = backend(kind)
          held = cut.acquire("worker-1")
          path = held.origin.path
          File.write(File.join(path, ".gitattributes"), attributes)
          git(path, "add", ".gitattributes")
          git(path, "commit", "-q", "-m", "attributes")
          File.binwrite(File.join(path, "f"), written)
          FileUtils.touch(File.join(path, "f"), mtime: Time.now + 60)
          held.release
          cut.retained?(path)
        end

        {
          "line endings" => ["f text\n", "a\nb\n", "a\r\nb\r\n"],
          "some line endings" => ["f text\n", "a\nb\n", "a\r\nb\n"],
          "the text inside $Id$" => ["f ident\n", "$Id$ a\n", "$Id: anything at all $ a\n"],
          "both" => ["f text ident\n", "$Id$\na\n", "$Id: x $\r\na\r\n"],
          "nothing of a strict UTF-16, which reads back as the same text" =>
            ["f working-tree-encoding=UTF-16BE\n", "a\n", "a\n".encode("UTF-16BE").b]
        }.each do |what, (attributes, blob, written)|
          it("is #{what}") { expect(kept?(kind, attributes, blob, written)).to be(false) }
        end

        {
          "a changed word" => ["f text ident\n", "a\n", "b\n"],
          "a space at a line's end" => ["f text\n", "a\n", "a \r\n"],
          "a lone carriage return" => ["f text\n", "a\n", "a\r\r\n"],
          "a missing last newline" => ["f text\n", "a\n", "a"],
          "line endings no attribute converts" => ["f -text\n", "a\n", "a\r\n"],
          "$Id$ text no attribute collapses" => ["f -ident\n", "$Id$\n", "$Id: x $\n"],
          "$Id$ text over 2 lines" => ["f ident\n", "$Id$\n", "$Id: x\ny $\n"],
          "a byte order mark" => ["f working-tree-encoding=UTF-16\n", "a\n", "﻿a\n".encode("UTF-16LE").b],
          "the byte order" => ["f working-tree-encoding=UTF-16\n", "a\n", "﻿a\n".encode("UTF-16BE").b],
          "an encoding with 2 spellings of a letter" => ["f working-tree-encoding=UTF-7\n", "a\n", "+AGE-\n"],
          "bytes an encoding cannot read" => ["f working-tree-encoding=UTF-16LE\n", "a\n", "\x00\xD8a".b]
        }.each do |what, (attributes, blob, written)|
          it("is not #{what}") { expect(kept?(kind, attributes, blob, written)).to be(true) }
        end

        it "is nothing of a path a driver filters, line endings included" do
          git(@repo, "config", "filter.lf.clean", "cat")
          File.write(File.join(@base, "gitconfig"), File.read(global = ENV.fetch("GIT_CONFIG_GLOBAL")))
          ENV["GIT_CONFIG_GLOBAL"] = File.join(@base, "gitconfig")
          git(@repo, "config", "--file", File.join(@base, "gitconfig"), "filter.lf.clean", "cat")

          expect(kept?(kind, "f text filter=lf\n", "a\n", "a\r\n")).to be(true)
        ensure
          ENV["GIT_CONFIG_GLOBAL"] = global
        end

        it "is nothing under core.safecrlf that it is not without it" do
          git(@repo, "config", "core.safecrlf", "true")

          expect(kept?(kind, "f text\n", "a\nb\n", "a\r\nc\n")).to be(true)
        end
      end

      it "settles every such path with 1 command, and starts none where no path differs" do
        File.write(File.join(@repo, ".gitattributes"), "*.txt eol=crlf\n")
        File.binwrite(File.join(@repo, "a.txt"), "x\r\n")
        File.binwrite(File.join(@repo, "b.txt"), "x\r\n")
        commit
        path = lease(kind).origin.path
        tree = checkout(path)
        hashes = lambda do
          spawned.clear
          Lain::Isolation::Changes.any?(path, tree.run(*Lain::Isolation::Changes::STATUS).stdout, tree)
          counted.map { |word| spawned.count { _1.first.include?(word) } }
        end
        Dir.glob(File.join(path, "*.txt")).each { FileUtils.touch(_1, mtime: Time.now + 60) }
        differing = hashes.call
        git(path, "update-index", "--refresh")
        FileUtils.touch(Dir.glob(File.join(path, "{*.txt,README,.gitattributes}"), File::FNM_DOTMATCH),
                        mtime: Time.utc(2020))
        git(path, "update-index", "--refresh")

        expect([differing, hashes.call]).to eq([[1, 1], [0, 1]])
      end

      it "settles a path whose name git would quote" do
        File.write(File.join(@repo, ".gitattributes"), "* text eol=crlf\n")
        odd = "a \"q\" \\ \t café\nline".b
        File.binwrite(File.join(@repo.b, odd), "x\r\n")
        commit
        cut = backend(kind)
        held = cut.acquire("worker-1")
        FileUtils.touch(File.join(held.origin.path.b, odd), mtime: Time.now + 60)
        held.release

        expect(cut.retained?(held.origin.path)).to be(false)
      end

      it "settles a path below a directory, under that directory's attributes" do
        FileUtils.mkdir_p(File.join(@repo, "d"))
        File.write(File.join(@repo, "d", ".gitattributes"), "f eol=crlf\n")
        File.binwrite(File.join(@repo, "d", "f"), "x\r\n")
        commit
        cut = backend(kind)
        held = cut.acquire("worker-1")
        FileUtils.touch(File.join(held.origin.path, "d", "f"), mtime: Time.now + 60)
        held.release

        expect(cut.retained?(held.origin.path)).to be(false)
      end

      it "runs no driver as it settles, though one is configured after lain listed them" do
        File.write(File.join(@repo, ".gitattributes"), "f text filter=late\n")
        File.write(File.join(@repo, "f"), "x\n")
        commit
        path = lease(kind).origin.path
        late = program("late")
        racing = lambda do |*argv, **options|
          configure(path, "filter.late.clean" => late, "filter.late.process" => late) if argv.include?("hash-object")
          spawned << [argv, options.fetch(:environment)]
          Lain::Shell::Out.new(*argv, **options)
        end
        File.binwrite(File.join(path, "f"), "x\r\n")
        FileUtils.touch(File.join(path, "f"), mtime: Time.now + 60)
        tree = Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: racing)
        Lain::Isolation::Changes.any?(path, tree.run(*Lain::Isolation::Changes::STATUS).stdout, tree)

        expect([spawned.any? { _1.first.include?("hash-object") }, ran]).to eq([true, []])
      end

      describe "its record of what a filter driver wrote" do
        before do
          File.write(File.join(@base, "gitconfig"), File.read(@global = ENV.fetch("GIT_CONFIG_GLOBAL")))
          ENV["GIT_CONFIG_GLOBAL"] = @shared = File.join(@base, "gitconfig")
          smudging.each { |key, value| git(@repo, "config", "--file", @shared, key, value) }
          File.write(File.join(@repo, ".gitattributes"), "*.bin filter=lf\n*.txt eol=crlf\n")
          File.write(File.join(@repo, "a.bin"), "REAL\n")
          File.binwrite(File.join(@repo, "b.txt"), "x\r\n")
          configure(@repo, "user.name" => "a", "user.email" => "a@b")
          commit
        end

        after { ENV["GIT_CONFIG_GLOBAL"] = @global }

        def records = Dir.children(@root).grep(/\.baseline\z/)

        it "names those paths alone, and goes with the lease" do
          held = lease(kind)
          body = File.binread(File.join(@root, records.first))
          held.release

          expect([body.include?("a.bin"), body.include?("b.txt"), records]).to eq([true, false, []])
        end

        it "is not taken where no driver is configured" do
          ENV["GIT_CONFIG_GLOBAL"] = @global
          lease(kind)

          expect(records).to eq([])
        end

        it "is not taken where no path is filtered" do
          File.write(File.join(@repo, ".gitattributes"), "*.txt eol=crlf\n")
          git(@repo, "commit", "-q", "-am", "unfiltered")
          lease(kind)

          expect(records).to eq([])
        end

        it "accounts for no path whose blob at HEAD moved since" do
          cut = backend(kind)
          held = cut.acquire("worker-1")
          file = File.join(held.origin.path, "a.bin")
          raw = File.binread(file)
          File.write(file, "REAL other\n")
          git(held.origin.path, "commit", "-q", "-am", "other")
          File.binwrite(file, raw)
          FileUtils.touch(file, mtime: Time.now + 60)
          held.release

          expect(cut.retained?(held.origin.path)).to be(true)
        end

        it "is not taken, and keeps the lease, over more paths than it holds" do
          stub_const("Lain::Isolation::Baseline::LIMIT", 0)
          cut = backend(kind)
          held = cut.acquire("worker-1")
          held.release

          expect([records, cut.retained?(held.origin.path)]).to eq([[], true])
        end

        it "is carried along when a lease is moved aside" do
          path = lease(kind).origin.path
          registry = backend(kind).instance_variable_get(:@registry)
          registry.unlock(path)
          aside = File.join(@root, "retained", "w-1").tap { FileUtils.mkdir_p(File.dirname(_1)) }
          registry.move(path, aside)

          expect(registry.uncommitted?(aside)).to be(false)
        end

        # A lease whose worker committed, and a branch that brought new.bin since, which lain's rebase then wrote.
        def rebasing(kind)
          configure(@repo, smudging)
          cut = backend(kind)
          held = cut.acquire("worker-1")
          path = held.origin.path
          configure(path, smudging)
          File.write(File.join(path, "w"), "w\n")
          git(path, "add", "w")
          git(path, "commit", "-q", "-m", "w")
          File.write(File.join(@repo, "new.bin"), "REAL new\n")
          commit("new")
          [cut, held, path]
        end

        # Runs `after` once the rebase itself has run, before anything lain reads after it.
        def after_rebase(after)
          lambda do |*argv, **options|
            Lain::Shell::Out.new(*argv, **options).tap do |shell|
              real = shell.method(:run_command)
              shell.define_singleton_method(:run_command) do
                real.call.tap { after.call if argv.include?("rebase") && argv.exclude?("--abort") }
              end
            end
          end
        end

        # Older than the entries the rebase wrote, so git compares content for them rather than trusting the stat.
        def racy(path)
          index = git(path, "rev-parse", "--path-format=absolute", "--git-path", "index").stdout.strip
          File.utime(Time.utc(2020), Time.utc(2020), index)
        end

        it "is taken again after lain's own rebase, for a path the rebase brought" do
          _, held, path = rebasing(kind)
          sync = Lain::Isolation::SelfSync.new(base:, shell_out_factory: after_rebase(-> { racy(path) }))
          outcome = sync.unasked(held, worker_id: "worker-1").outcome

          expect([outcome, File.binread(File.join(@root, records.first)).include?("new.bin")]).to eq([:synced, true])
        end

        it "takes in every filtered path the rebase wrote, and releases the lease after 2 syncs" do
          cut, held, path = rebasing(kind)
          File.write(File.join(@repo, "second.bin"), "REAL second\n")
          File.write(File.join(@repo, "third.bin"), "REAL third\n")
          commit("more")
          sync = Lain::Isolation::SelfSync.new(base:, shell_out_factory: after_rebase(-> { racy(path) }))
          first = sync.unasked(held, worker_id: "worker-1").outcome
          taken = File.binread(File.join(@root, records.first)).scan(/(?:new|second|third)\.bin/).sort
          File.write(File.join(@repo, "fourth.bin"), "REAL fourth\n")
          commit("fourth")
          second = sync.unasked(held, worker_id: "worker-1").outcome
          held.release

          expect([first, taken, second, cut.retained?(path), File.exist?(path)])
            .to eq([:synced, %w[new.bin second.bin third.bin], :synced, false, false])
        end

        it "does not take in an edit made after lain's rebase wrote a path, before it was read again" do
          cut, held, path = rebasing(kind)
          edited = File.join(path, "new.bin")
          editing = after_rebase(lambda do
            File.write(edited, "REAL PRECIOUS\n")
            racy(path)
          end)
          Lain::Isolation::SelfSync.new(base:, shell_out_factory: editing).unasked(held, worker_id: "worker-1")
          held.release

          expect([cut.retained?(path), File.read(edited)]).to eq([true, "REAL PRECIOUS\n"])
        end

        it "does not take in, on that rebase, an edit to a path the rebase left alone" do
          configure(@repo, smudging)
          cut = backend(kind)
          held = cut.acquire("worker-1")
          path = held.origin.path
          configure(path, smudging)
          File.write(File.join(path, "w"), "w\n")
          git(path, "add", "w")
          git(path, "commit", "-q", "-m", "w")
          File.write(File.join(@repo, "new.txt"), "new\r\n")
          commit("new")
          edited = File.join(path, "a.bin")
          racing = lambda do |*argv, **options|
            Lain::Shell::Out.new(*argv, **options).tap do |shell|
              real = shell.method(:run_command)
              shell.define_singleton_method(:run_command) do
                real.call.tap do
                  File.write(edited, "REAL edited\n") if argv.include?("rebase") && argv.exclude?("--abort")
                  FileUtils.touch(edited, mtime: Time.now + 60) if argv.include?("rebase")
                end
              end
            end
          end
          Lain::Isolation::SelfSync.new(base:, shell_out_factory: racing).unasked(held, worker_id: "worker-1")
          held.release

          expect([cut.retained?(path), File.read(edited)]).to eq([true, "REAL edited\n"])
        end

        it "reads nothing from a record it cannot parse" do
          cut = backend(kind)
          held = cut.acquire("worker-1")
          File.write(File.join(@root, records.first), "garbage")
          held.release

          expect(cut.retained?(held.origin.path)).to be(true)
        end

        it "reads nothing through a link" do
          cut = backend(kind)
          held = cut.acquire("worker-1")
          record = File.join(@root, records.first)
          FileUtils.mv(record, File.join(@base, "moved"))
          File.symlink(File.join(@base, "moved"), record)
          held.release

          expect(cut.retained?(held.origin.path)).to be(true)
        end

        it "is taken with no optional lock, leaving the worker's index as git wrote it" do
          seen = []
          factory = lambda do |*argv, **options|
            seen << [argv, options.fetch(:environment)]
            Lain::Shell::Out.new(*argv, **options)
          end
          kind.new(repo_root: @repo, root: @root, base:, shell_out_factory: factory).acquire("worker-1")

          expect(seen.find { _1.first.include?("status") }.last).to include("GIT_OPTIONAL_LOCKS" => "0")
        end
      end

      SEALED_GIT_VALUELESS_KEYS.each do |valueless|
        it "cuts, reads and releases a lease whose config holds #{valueless.split.last}, a key with no value" do
          File.write(File.join(@repo, ".gitattributes"), "* eol=crlf\n")
          commit
          # The user's own config, which a clone reads as a worktree does.
          File.write(File.join(@base, "gitconfig"), File.read(global = ENV.fetch("GIT_CONFIG_GLOBAL")) + valueless)
          ENV["GIT_CONFIG_GLOBAL"] = File.join(@base, "gitconfig")
          cut = backend(kind)
          held = cut.acquire("worker-1")
          FileUtils.touch(File.join(held.origin.path, "README"), mtime: Time.now + 60)
          held.release

          expect([cut.retained?(held.origin.path), File.exist?(held.origin.path)]).to eq([false, false])
        ensure
          ENV["GIT_CONFIG_GLOBAL"] = global
        end
      end

      it "leaves no registration or lock when its record of the cut raises" do
        allow(Lain::Isolation::Changes).to receive(:entries).and_raise(ArgumentError, "unreadable")
        File.write(File.join(@base, "gitconfig"), File.read(global = ENV.fetch("GIT_CONFIG_GLOBAL")))
        ENV["GIT_CONFIG_GLOBAL"] = File.join(@base, "gitconfig")
        smudging.each { |key, value| git(@repo, "config", "--file", File.join(@base, "gitconfig"), key, value) }
        held = backend(kind).acquire("worker-1")
        held.release(discard: true)

        expect([File.exist?(held.origin.path), Dir.children(@root).reject { _1 == "retained" }]).to eq([false, []])
      ensure
        ENV["GIT_CONFIG_GLOBAL"] = global
      end

      it "leaves no registration or lock when cutting raises" do
        allow(Lain::Isolation::Baseline).to receive(:take).and_raise(ArgumentError, "anything")
        cut = backend(kind)

        expect { cut.acquire("worker-1") }.to raise_error(Lain::Isolation::Worktree::Refused, /anything/)
        expect([Dir.children(@root), git(@repo, "worktree", "list", "--porcelain").stdout.scan("worktree ").size])
          .to eq([[], 1])
      end

      it "drops a record an earlier lease left at its path" do
        path = lease(kind).origin.path
        registry = backend(kind).instance_variable_get(:@registry)
        registry.unlock(path)
        registry.remove(path)
        record = Lain::Isolation::Baseline.record(path)
        File.write(record, "stale")
        registry.add(path, base.tip, reason: "r")

        expect([File.directory?(path), File.exist?(record)]).to eq([true, false])
      end

      it "takes no attribute source from a caller but the empty tree" do
        tree = checkout(lease(kind).origin.path)
        taken = sources.map do |source|
          tree.run("rev-parse", "HEAD", env: { "GIT_ATTR_SOURCE" => source })
          spawned.last.last["GIT_ATTR_SOURCE"]
        end

        expect(taken).to eq([nil, "4b825dc642cb6eb9a060e54bf8d69288fbee4904"])
      end

      it "runs no signature program the config names" do
        path = lease(kind).origin.path
        programs = signers.to_h { [_1, program(_1)] }
        [@repo, path].each { configure(_1, programs.merge("log.showSignature" => "true")) }
        formats = { "PGP SIGNATURE" => "openpgp", "SSH SIGNATURE" => "ssh", "SIGNED MESSAGE" => "x509" }
        formats.each_key { |armor| sign(path, armor) }
        FileUtils.rm_f(marker)
        formats.each_key do |armor|
          sign(path, armor)
          verifying.each { checkout(path).run(*_1) }
        end

        expect(ran).to eq([])
      end

      def sign(path, armor)
        tree = git(path, "rev-parse", "HEAD^{tree}").stdout.strip
        body = File.join(@base, "signed")
        File.write(body, "tree #{tree}\nauthor a <a@b> 1 +0000\ncommitter a <a@b> 1 +0000\n" \
                         "gpgsig -----BEGIN #{armor}-----\n \n aGk=\n -----END #{armor}-----\n\nm\n")
        made = git(path, "hash-object", "-t", "commit", "-w", body).stdout.strip
        git(path, "update-ref", "--no-deref", "HEAD", made)
      end

      it "runs no driver or textconv for a command that draws file content" do
        path = lease(kind).origin.path
        FileUtils.mkdir_p(File.join(path, ".git", "info")) if File.directory?(File.join(path, ".git"))
        common = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip
        FileUtils.mkdir_p(File.join(common, "info"))
        File.write(File.join(common, "info", "attributes"), "* filter=p diff=p\n")
        configure(path, "filter.p.clean" => program("clean"), "filter.p.smudge" => program("smudge"),
                        "filter.p.process" => program("process"), "diff.p.textconv" => program("textconv"),
                        "diff.p.command" => program("command"), "diff.external" => program("external"),
                        "tar.x.command" => program("tar"))
        File.write(File.join(path, "README"), "SEED\n")
        FileUtils.rm_f(marker)
        drawing.each do |argv|
          checkout(path).run(*argv, timeout: 20)
        end

        expect(ran).to eq([])
      end

      refused = [%w[archive HEAD], %w[difftool -y], %w[mergetool], %w[submodule status], %w[grep --textconv x],
                 %w[cat-file --textconv HEAD:README], %w[cat-file --filters HEAD:README], %w[diff --ext-diff]]

      refused.each do |argv|
        it "refuses git #{argv.join(" ")}, which would run a program the seal cannot name" do
          path = lease(kind).origin.path
          shell = checkout(path).run(*argv)

          expect([shell.exitstatus, shell.stderr, spawned.map { _1.first & argv.first(1) }.flatten])
            .to match([1, /runs programs the repository names/, []])
        end
      end

      it "does not take a pathspec for an option" do
        path = lease(kind).origin.path

        expect(checkout(path).run("diff", "--", "--textconv").exitstatus).to eq(0)
      end

      it "lets no caller's env unseal a filter or move the repository" do
        path = lease(kind).origin.path
        configure(path, "filter.p.clean" => program)
        common = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip
        FileUtils.mkdir_p(File.join(common, "info"))
        File.write(File.join(common, "info", "attributes"), "* filter=p\n")
        File.write(File.join(path, "README"), "SEED\n")
        FileUtils.rm_f(marker)
        unsealing = { "GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "filter.p.clean",
                      "GIT_CONFIG_VALUE_0" => program, "GIT_CONFIG_PARAMETERS" => "'filter.p.clean'='#{program}'",
                      "GIT_ATTR_SOURCE" => "", "GIT_EXTERNAL_DIFF" => program, "GIT_SSH" => program,
                      "GIT_SSH_COMMAND" => program, "GIT_NO_REPLACE_OBJECTS" => nil, "GIT_DIR" => @base,
                      "GIT_COMMON_DIR" => @base, "GIT_WORK_TREE" => @base }
        shown = checkout(path).run("status", "--porcelain", env: unsealing)
        env = spawned.last.last

        expect([shown.stdout, ran]).to eq([" M README\n", []])
        expect(env).to include("GIT_CONFIG_PARAMETERS" => nil, "GIT_EXTERNAL_DIFF" => nil, "GIT_SSH" => nil,
                               "GIT_SSH_COMMAND" => "false", "GIT_NO_REPLACE_OBJECTS" => "1")
      end

      it "keeps the config a caller passes by environment beside its own blanks" do
        path = lease(kind).origin.path
        configure(path, "filter.p.clean" => program)
        passed = { "GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "core.excludesFile",
                   "GIT_CONFIG_VALUE_0" => File.join(@base, "ignore") }
        File.write(File.join(@base, "ignore"), "new\n")
        File.write(File.join(path, "new"), "x\n")

        expect(checkout(path).run("status", "--porcelain", env: passed).stdout).to eq("")
      end

      it "refuses a config count it cannot read" do
        path = lease(kind).origin.path
        shell = checkout(path).run("status", env: { "GIT_CONFIG_COUNT" => "1x" })

        expect(shell.exitstatus).to eq(1)
      end

      it "pins off each program a repository can name" do
        checkout(lease(kind).origin.path).run("rev-parse", "HEAD")
        argv, env = spawned.last
        pins = argv.each_cons(2).filter_map { |flag, pin| pin if flag == "-c" }

        expect(pins).to include("core.fsmonitor=false", "core.untrackedCache=false", "core.attributesFile=/dev/null",
                                "submodule.recurse=false", "status.submoduleSummary=false", "core.sshCommand=false",
                                "core.hooksPath=/dev/null", "gpg.program=false", "gpg.openpgp.program=false",
                                "gpg.ssh.program=false", "gpg.x509.program=false", "gpg.ssh.defaultKeyCommand=false",
                                "log.showSignature=false")
        expect(env).to include("GIT_SSH_COMMAND" => "false")
      end

      flags = { "status" => %w[--ignore-submodules=all], "diff-files" => %w[--ignore-submodules=all --no-ext-diff
                                                                            --no-textconv],
                "diff-index" => %w[--ignore-submodules=all --no-ext-diff --no-textconv],
                "diff" => %w[--ignore-submodules=all --no-ext-diff --no-textconv],
                "log" => %w[--no-ext-diff --no-textconv], "show" => %w[--no-ext-diff --no-textconv],
                "diff-tree" => %w[--no-ext-diff --no-textconv], "blame" => %w[--no-textconv],
                "grep" => %w[--no-textconv] }

      flags.each do |command, expected|
        it "spells #{expected.join(" ")} for git #{command}" do
          checkout(lease(kind).origin.path).run(command)
          argv = spawned.map(&:first).find { _1.include?(command) }

          expect(argv[(argv.index(command) + 1)..]).to eq(expected)
        end
      end

      it "spells the diff flags after reflog's own subcommand" do
        checkout(lease(kind).origin.path).run("reflog", "show", "--format=%H", "HEAD")

        expect(spawned.last.first.last(5)).to eq(%w[show --no-ext-diff --no-textconv --format=%H HEAD])
      end

      it "answers for the command, and does not run it, when git cannot list the filters" do
        path = lease(kind).origin.path
        failing = lambda do |*argv, **options|
          spawned << [argv, options]
          argv = ["false"] if argv.include?("--get-regexp")
          Lain::Shell::Out.new(*argv, **options).tap do |shell|
            shell.define_singleton_method(:exitstatus) { 128 } if argv == ["false"]
          end
        end
        tree = Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: failing)
        shell = tree.run("status")

        expect([shell.exitstatus, spawned.any? { _1.first.include?("status") }]).to eq([128, false])
        expect { tree.raw }.to raise_error(Lain::Isolation::Checkout::Failed)
      end

      it "blanks every filter key the config sets, its required flag included" do
        path = lease(kind).origin.path
        configure(path, "filter.p.clean" => "c", "filter.p.smudge" => "s", "filter.p.process" => "p",
                        "filter.p.required" => "true")
        checkout(path).run("status")
        env = spawned.last.last
        count = env["GIT_CONFIG_COUNT"].to_i
        blanks = count.times.to_h { [env["GIT_CONFIG_KEY_#{_1}"], env["GIT_CONFIG_VALUE_#{_1}"]] }

        expect(blanks).to include("filter.p.clean" => "", "filter.p.smudge" => "", "filter.p.process" => "",
                                  "filter.p.required" => "false")
      end

      it "blanks a filter whose name is not UTF-8" do
        path = lease(kind).origin.path
        common = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip
        File.open(File.join(common, "config"), "ab") { _1.write("[filter \"\xFF\"]\n\tclean = #{program}\n".b) }

        expect(checkout(path).run("status").exitstatus).to eq(0)
        expect(spawned.last.last.values.compact.map(&:b)).to include("filter.\xFF.clean".b)
      end
    end
  end

  it "reads no attribute in a repository of SHA-256 objects" do
    FileUtils.rm_rf(@repo)
    FileUtils.mkdir_p(@repo)
    git(@repo, "init", "-q", "-b", "main", "--object-format=sha256")
    File.write(File.join(@repo, ".gitattributes"), "README eol=crlf\n")
    File.write(File.join(@repo, "README"), "x\n")
    commit
    cut = backend
    held = cut.acquire("worker-1")
    checkout(held.origin.path).run("status")
    held.release

    expect([spawned.last.last["GIT_ATTR_SOURCE"].size, cut.retained?(held.origin.path)]).to eq([64, false])
  end

  it "adds 1 command to a cut where no driver is configured" do
    counted = []
    factory = ->(*argv, **options) { counted << argv and Lain::Shell::Out.new(*argv, **options) }
    registry = Lain::Isolation::Worktree::Registry.new(repo_root: @repo, shell_out_factory: factory)
    FileUtils.mkdir_p(@root)
    registry.add(File.join(@root, "counted"), "HEAD", reason: "r")

    expect(counted.map { |argv| argv & %w[rev-parse worktree config status check-attr hash-object] })
      .to eq([["rev-parse"], ["worktree"], ["config"]])
  end

  it "adds 2 commands to a cut where a driver is configured and filtered nothing, 3 where it filtered a path" do
    File.write(File.join(@base, "gitconfig"), File.read(global = ENV.fetch("GIT_CONFIG_GLOBAL")))
    ENV["GIT_CONFIG_GLOBAL"] = File.join(@base, "gitconfig")
    smudging.each { |key, value| git(@repo, "config", "--file", File.join(@base, "gitconfig"), key, value) }
    FileUtils.mkdir_p(@root)
    counts = ["", "*.bin filter=lf\n"].each_with_index.map do |attributes, index|
      File.write(File.join(@repo, ".gitattributes"), attributes)
      File.write(File.join(@repo, "a.bin"), "REAL\n")
      git(@repo, "add", "--renormalize", "--all")
      commit("c#{index}")
      counted = []
      factory = ->(*argv, **options) { counted << argv and Lain::Shell::Out.new(*argv, **options) }
      Lain::Isolation::Worktree::Registry.new(repo_root: @repo, shell_out_factory: factory)
                                         .add(File.join(@root, "c#{index}"), "HEAD", reason: "r")
      counted.map { |argv| argv & %w[rev-parse worktree config status check-attr] }.flatten
    end

    expect(counts).to eq([%w[rev-parse worktree config status], %w[rev-parse worktree config status check-attr]])
  ensure
    ENV["GIT_CONFIG_GLOBAL"] = global
  end

  it "takes no record again over a rebase whose commits were then found lost and put back" do
    held = lease
    lost = described_class
    allow(Lain::Isolation::Baseline).to receive(:retake)
    sync = Lain::Isolation::SelfSync.new(base:)
    File.write(File.join(held.origin.path, "w"), "w\n")
    git(held.origin.path, "add", "w")
    git(held.origin.path, "commit", "-q", "-m", "w")
    File.write(File.join(@repo, "u"), "u\n")
    commit("u")
    allow(Lain::Isolation::SelfSync::Tree).to receive(:new).and_wrap_original do |made, *args, **options|
      made.call(*args, **options).tap { |tree| allow(tree).to receive(:lost?).and_return(true) }
    end
    outcome = sync.unasked(held, worker_id: "worker-1").outcome

    expect([lost, outcome]).to match([anything, :lost])
    expect(Lain::Isolation::Baseline).not_to have_received(:retake)
  end

  it "leaves no lock, record or directory when a clone raises before it exists" do
    FileUtils.mkdir_p(@root)
    allow(Lain::Isolation::Baseline).to receive(:forget).and_raise(ArgumentError, "before")

    expect { backend(Lain::Isolation::Clone).acquire("worker-1") }
      .to raise_error(Lain::Isolation::Worktree::Refused, /before/)
    expect(Dir.children(@root)).to eq([])
  end

  it "does not let a grafts file a child wrote make its commit look reached" do
    cut = backend
    held = cut.acquire("worker-1")
    path = held.origin.path
    main = git(path, "rev-parse", "HEAD").stdout.strip
    File.write(File.join(path, "README"), "precious\n")
    git(path, "commit", "-q", "-am", "work")
    work = git(path, "rev-parse", "HEAD").stdout.strip
    common = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip
    FileUtils.mkdir_p(File.join(common, "info"))
    File.write(File.join(common, "info", "grafts"), "#{main} #{work}\n")
    held.release
    FileUtils.rm_f(File.join(common, "info", "grafts"))

    expect(git(@repo, "for-each-ref", "--contains", work, "--format=%(refname)").stdout).to include("refs/lain/worker/")
  end

  describe "a rebase after a worker resolved its own" do
    let(:held) { lease }
    let(:path) { held.origin.path }
    let(:worker) do
      Struct.new(:answer) do
        def askable? = true
        def ask(_text) = Struct.new(:text).new(answer.call.to_s)
      end
    end

    before do
      configure(@repo, "user.name" => "a", "user.email" => "a@b")
      edit(path, "worker\n")
      edit(@repo, "main\n")
      allow(Lain::Isolation::Baseline).to receive(:retake)
    end

    def edit(dir, body)
      File.write(File.join(dir, "README"), body)
      git(dir, "commit", "-q", "-am", "edit")
    end

    # @yield run while the worker answers, after it stands on the tip
    def synced
      answer = lambda do
        git(path, "reset", "-q", "--hard", base.tip)
        edit(path, "both\n")
        @resolved = git(path, "rev-parse", "HEAD").stdout.strip
        yield
      end
      Lain::Isolation::SelfSync.new(base:).call(held, worker: worker.new(answer), worker_id: "worker-1")
    end

    it "takes no record again where the worker's own rebase was the last" do
      synced { nil }

      expect(Lain::Isolation::Baseline).not_to have_received(:retake)
    end

    it "takes it again from where the worker left off, when the branch moved and lain rebased once more" do
      synced do
        File.write(File.join(@repo, "later"), "later\n")
        commit("later")
      end

      expect(Lain::Isolation::Baseline).to have_received(:retake).with(path, anything, from: @resolved)
    end
  end

  it "says of a checkout it does not seal that no driver is configured and no change is a conversion" do
    plain = Lain::Isolation::WalkedCheckout.of(@repo)

    expect([plain.drivers?, plain.driven(["a"]), plain.converted?([])]).to eq([false, [], false])
  end

  it "lists the filters again for the command after the one it read them for" do
    tree = checkout(lease.origin.path)
    tree.drivers?
    spawned.clear
    2.times { tree.run("status") }

    expect(spawned.map { |argv, _| argv & %w[config status] }.flatten).to eq(%w[status config status])
  end

  it "reads no driver from a listing git failed to make" do
    path = lease.origin.path
    failing = lambda do |*_argv, **|
      instance_double(Lain::Shell::Out, run_command: nil, exitstatus: 128, stdout: "filter.x.clean\ny\0", stderr: "")
    end

    expect(Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: failing).drivers?).to be(false)
  end

  it "hashes no link, and opens no FIFO" do
    File.symlink(File.join(@repo, "README"), File.join(@repo, "link"))
    File.mkfifo(File.join(@repo, "fifo"))

    expect(%w[link fifo absent].map { Lain::Isolation::Changes.seen(@repo, _1, 40) }).to eq([nil, nil, nil])
  end

  describe ".pins" do
    it "turns off the programs a repository's config can name, hooks included" do
      expect(described_class.pins).to include("core.fsmonitor=false", "core.hooksPath=/dev/null",
                                              "core.attributesFile=/dev/null")
    end
  end

  describe "Checkout.sealed" do
    it "runs no filter in a tree that is no lease" do
      File.write(File.join(@repo, ".gitattributes"), "* filter=mark\n")
      git(@repo, "config", "filter.mark.clean", "touch #{marker}; cat")
      File.write(File.join(@repo, "README"), "edited\n")

      Lain::Isolation::Checkout.sealed(@repo).run("diff", "--stat")

      expect(File.exist?(marker)).to be(false)
    end
  end

  describe ".populated?" do
    {
      "a link to nowhere" => [->(path) { File.symlink("nowhere", path) }, true],
      "an empty directory" => [->(path) { Dir.mkdir(path) }, false],
      "nothing" => [->(_path) {}, false],
      "a file" => [->(path) { File.write(path, "") }, true],
      "a link to an empty directory" => [->(path) { File.symlink(Dir.mkdir("#{path}d") && "#{path}d", path) }, true]
    }.each do |what, (make, expected)|
      it "answers #{expected} for #{what}" do
        make.call(File.join(@base, "sub"))

        expect(described_class.populated?(@base, "sub")).to be(expected)
      end
    end
  end

  it "does not start git status inside a populated submodule to snapshot its parent" do
    sub = File.join(@base, "sub").tap { FileUtils.mkdir_p(_1) }
    git(sub, "init", "-q")
    File.write(File.join(sub, "inner"), "inner\n")
    git(sub, "add", "inner")
    git(sub, "commit", "-q", "-m", "a")
    git(@repo, "update-index", "--add", "--cacheinfo", "160000,#{git(sub, "rev-parse", "HEAD").stdout.strip},sub")
    git(@repo, "commit", "-q", "-m", "gitlink")
    path = lease.origin.path
    FileUtils.rm_rf(File.join(path, "sub"))
    FileUtils.cp_r(sub, File.join(path, "sub"))
    configure(File.join(path, "sub"), "filter.p.clean" => program)
    FileUtils.mkdir_p(File.join(path, "sub", ".git", "info"))
    File.write(File.join(path, "sub", ".git", "info", "attributes"), "* filter=p\n")
    File.write(File.join(path, "sub", "inner"), "INNER\n")
    snapshot = Lain::Isolation::Gc::Snapshot.new(path, git: checkout(path))

    expect { snapshot.commit }.to raise_error(Lain::Isolation::Gc::Unanchored, /nested repository at sub/)
    expect([spawned.any? { _1.first.include?("add") }, ran]).to eq([false, []])
  end

  it "puts a stopped worker's raw bytes back over an attribute that would convert them" do
    cut = backend
    held = cut.acquire("worker-1")
    path = held.origin.path
    File.write(File.join(path, ".gitattributes"), "*.txt ident\n")
    File.write(File.join(path, "note.txt"), "$Id$\n")
    tree = checkout(path)
    snapshot = Lain::Isolation::Gc::Snapshot.new(path, git: tree).commit
    git(@repo, "update-ref", "refs/lain/stopped/#{snapshot}", snapshot)
    held.release(discard: true)
    restored = Lain::Isolation::Leases.new(backend: cut).restoring(snapshot)
    read = restored.hold("dev", journal: Lain::Channel.new) { |env, *| File.read(File.join(env.cwd, "note.txt")) }

    expect(read.value).to eq("$Id$\n")
  end

  it "runs upstream's post-checkout hook as a clone is cut" do
    hooks = File.join(@base, "hooks").tap { FileUtils.mkdir_p(_1) }
    FileUtils.cp(program, File.join(hooks, "post-checkout"))
    git(@repo, "config", "core.hooksPath", hooks)
    FileUtils.rm_f(marker)
    lease(Lain::Isolation::Clone)

    expect(ran).to eq(["program.sh"])
  end

  it "runs upstream's hooks for a landing in a clone" do
    hooks = File.join(@base, "hooks").tap { FileUtils.mkdir_p(_1) }
    FileUtils.cp(program, File.join(hooks, "pre-commit"))
    git(@repo, "config", "core.hooksPath", hooks)
    path = lease(Lain::Isolation::Clone).origin.path
    FileUtils.rm_f(marker)
    Lain::Isolation::WalkedCheckout.landing(path, identity:).run("commit", "--allow-empty", "-m", "x")

    expect(ran).to eq(["program.sh"])
  end

  it "lands through no hook when git cannot say where the hooks are" do
    path = lease.origin.path
    failing = lambda do |*argv, **options|
      spawned << [argv, options]
      argv = ["false"] if argv.include?("core.hooksPath")
      Lain::Shell::Out.new(*argv, **options)
    end
    Lain::Isolation::WalkedCheckout.landing(path, identity:, shell_out_factory: failing).run("rev-parse", "HEAD")

    expect(spawned.last.first).to include("core.hooksPath=/dev/null")
  end

  it "reads each lease through the registry that listed it" do
    worktree = lease.origin.path
    outside = File.join(@base, "leases")
    clone = Lain::Isolation::Clone.new(repo_root: @repo, root: outside, base:).acquire("worker-2").origin.path
    factory = Lain::Shell::Out.public_method(:new)
    registries = Lain::Isolation::Registries.new(
      Lain::Isolation::Worktree::Registry.new(repo_root: @repo, shell_out_factory: factory),
      Lain::Isolation::Clone::Registry.new(repo_root: @repo, root: outside, shell_out_factory: factory)
    )
    registries.entries

    expect([worktree, clone].map { registries.checkout(_1).class })
      .to eq([Lain::Isolation::Worktree::Leased, Lain::Isolation::Clone::Guarded])
  end
end
