# frozen_string_literal: true

require "fileutils"

module Lain
  module Isolation
    class Worktree
      # git's own list of a repository's worktrees, and the handful of ways
      # lain changes it. A change answers the shell rather than raising, so
      # each caller decides which failure is loud; a listing that fails raises,
      # because an empty list would read as "nothing is checked out".
      class Registry
        include Registered

        # One registered worktree, with its lock read as a `LeaseLock`.
        # `branch` is the full ref a checkout has out, "" when detached.
        # `seal` is the lock's reason exactly as git reported it -- what a
        # {#claim} compares, byte for byte, before anything is unlocked.
        Entry = Data.define(:path, :head, :branch, :lock, :seal)

        class Unlisted < Checkout::Failed; end

        # What a refusal names these checkouts by.
        LABEL = "git worktree"

        # @param repo_root [String] any checkout of the repository
        # @param shell_out_factory [#call] builds the subprocess runner
        def initialize(repo_root:, shell_out_factory:)
          @repo_root = repo_root
          @shell_out_factory = shell_out_factory
          @git = WalkedCheckout.of(repo_root, shell_out_factory:)
          @repo_lock = RepoLock.for(repo_root)
        end

        # @return [String] the repository every command below runs against
        attr_reader :repo_root

        # @return [String] what a refusal names these checkouts by
        def label = LABEL

        # `-z`, because a path and a lock reason are free text, and the plain
        # porcelain quotes any holding a newline. Records end in an extra NUL.
        # @return [Array<Entry>]
        # @raise [Unlisted]
        def entries
          @git.out("worktree", "list", "--porcelain", "-z", error: Unlisted).split("\0\0")
              .map { |record| entry(record.split("\0")) }
        end

        def add(path, commit, reason:)
          @repo_lock.synchronize do
            # Read first: over a clone, the add makes a `worktrees` the clone's guard refuses from then on.
            Registration.recordable!(path, common_dir)
            made = @git.run("worktree", "add", "--lock", "--reason", reason, "--detach", path, commit)
            Shell::Out.ok?(made) ? registered(path, made) : made
          end
        rescue Unlisted, Registration::Unrecordable => e
          Checkout::Done.refused(e.message)
        end

        # git refuses to lock a tree that is already locked, so a caller
        # changing a reason unlocks first.
        def lock(path, reason) = @git.run("worktree", "lock", "--reason", reason, path)

        # Nonzero when the tree was not locked, which every caller treats as
        # nothing to do.
        def unlock(path) = @git.run("worktree", "unlock", path)

        # Recorded before it moves, so no moment leaves the moved tree without its record.
        def move(from, to)
          @repo_lock.synchronize do
            record_at(to, Registration.at(from)&.admin.to_s)
            moved = @git.run("worktree", "move", from, to)
            Baseline.move(from, to) if Shell::Out.ok?(moved)
            forget(Shell::Out.ok?(moved) ? from : to)
            moved
          end
        end

        # Refuses a locked tree, which is what makes a lock that appears after
        # a {#claim} stop the removal. It also drops the registration of an
        # unlocked checkout whose directory is already gone, and only that one.
        def remove(path)
          @repo_lock.synchronize do
            @git.run("worktree", "remove", "--force", path).tap { forget(path) unless present?(path) }
          end
        end

        def prune = @repo_lock.synchronize { @git.run("worktree", "prune") }

        # @param path [String] a checkout
        # @return [Boolean] whether a tree lain cut there no longer matches its registration
        def tampered?(path) = !mismatch(path).empty?

        # @param path [String] a tampered checkout
        # @return [String] the commit its admin dir's HEAD names, or ""
        def recorded_head(path)
          held = Registration.at(path)&.recorded_head.to_s
          held.start_with?("refs/") ? @git.target(held).to_s : held
        rescue Checkout::Failed
          ""
        end

        # Read from the registered admin dir when the tree is tampered, since a rebase no one can see would leave
        # its branch looking free to delete.
        def rebasing(path) = tampered?(path) ? rebase_in(Registration.at(path).admin) : super

        # @param path [String] a registered checkout
        # @param clock [#call] answers now
        # @return [Time] when it was cut: `worktree add` writes its `.git` file and nothing rewrites it in
        #   place. One that cannot be read counts as cut now, which errs towards keeping.
        def cut_at(path, clock)
          File.mtime(File.join(path, ".git"))
        rescue SystemCallError
          clock.call
        end

        protected

        # @param path [String] a registered checkout
        # @return [String] the file holding its lock, or "" when git keeps none for it
        def lock_file(path)
          admin = Registration.at(path)&.admin || admin(path)
          admin.empty? ? "" : File.join(admin, "locked")
        end

        def at(path) = WalkedCheckout.of(path, shell_out_factory: @shell_out_factory)

        private

        def entry(lines)
          field = fields(lines)
          locked = field["locked"]
          Entry.new(path: -field.fetch("worktree"), head: -field["HEAD"].to_s, branch: -field["branch"].to_s,
                    lock: lock_of(field.fetch("worktree"), locked), seal: -locked.to_s)
        end

        def lock_of(path, locked)
          found = mismatch(path)
          found.empty? ? LeaseLock.parse(locked) : Tampered.new(found:, path:)
        end

        # A tree that is gone holds nothing a child could have changed.
        def mismatch(path)
          present?(path) ? Registration.at(path)&.mismatch.to_s : ""
        end

        def present?(path) = File.exist?(path) || File.symlink?(path)

        # Anything that stops the record takes the tree away with it, so no registration or lock outlives a refusal.
        def registered(path, made)
          admin = admin(path)
          raise Errno::ENOENT, "no admin directory names #{path}" if admin.empty?

          forget(path)
          FileUtils.rm_f(Clone::Guard.record(path))
          record_at(path, admin)
          Baseline.take(path, at(path)) if Registration.laid_out?(path)
          made
        rescue StandardError => e
          @git.run("worktree", "remove", "--force", "--force", path)
          forget(path)
          Checkout::Done.refused("#{path} could not be registered: #{e.message}")
        end

        # Only where a record is believed; anywhere else it would be a file nothing reads.
        def record_at(path, admin)
          Registration.write(path, common: common_dir, admin:) if Registration.laid_out?(path) && !admin.empty?
        end

        def forget(path)
          FileUtils.rm_f(Registration.record(path))
          Baseline.forget(path)
        end

        # A key with no value (`detached`, a bare `locked`) reads as "".
        def fields(lines) = lines.to_h { |line| line.split(" ", 2).then { |key, value| [key, value.to_s] } }

        # Found through the checkout's own `.git` pointer while the checkout
        # exists, and by scanning the admin directories once it is gone; either
        # way the admin's `gitdir` must name the checkout back. Under
        # `worktree.useRelativePaths` both files hold a path relative to
        # themselves, and either side may be spelled through a symlink, so each
        # is resolved before they are compared.
        # @return [String] the directory, or "" when git keeps none for `path`
        def admin(path)
          pointer = File.join(path, ".git")
          pointed = pointed(pointer)
          return pointed if names?(pointed, pointer)

          scanned(pointer)
        end

        def pointed(pointer)
          GitPointer.target(pointer).to_s
        end

        def scanned(pointer)
          return "" if common_dir.empty?

          Dir.glob(File.join(common_dir, "worktrees", "*")).find { |admin| names?(admin, pointer) }.to_s
        end

        def names?(admin, pointer)
          gitdir = File.join(admin, "gitdir")
          return false if admin.empty? || !File.file?(gitdir)

          spellings(File.expand_path(File.read(gitdir).chomp, admin)).intersect?(spellings(pointer))
        end

        def spellings(path) = Project::Resolver.spellings(path, File)

        def common_dir
          @common_dir ||= -@git.out("rev-parse", "--path-format=absolute", "--git-common-dir", error: Unlisted).strip
        end
      end
    end
  end
end
