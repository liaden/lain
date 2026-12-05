# frozen_string_literal: true

require "fileutils"

module Lain
  module Isolation
    class Clone
      # The shared clones under one lease root, answering what
      # {Worktree::Registry} answers, so {Worktree::Release},
      # {Worktree::Leftover}, {Gc} and the backend drive either one.
      #
      # Upstream keeps no list of its clones, so the list is the root's
      # directories whose `.git` is a directory, and every lock left beside a
      # clone that is gone. A lock and the {Guard} record are files BESIDE the
      # clone: inside it, a sandboxed call could rewrite its own lease's. While
      # a clone exists upstream holds its base under {PINS}, keyed by this root,
      # since the clone reads that history through alternates and an upstream
      # prune would otherwise take it.
      class Registry
        include Registered

        LABEL = "clone lease"
        PINS = "refs/lain/lease"
        PINNED = "lain: pinned a clone lease's base"
        LOCKED = ".locked"
        IDENTITY = %w[user.name user.email].freeze

        UNREADABLE = "a HEAD git cannot read"

        Done = Checkout::Done

        # @param repo_root [String] upstream: any checkout of the repository
        # @param root [String] the lease root the clones live under
        # @param shell_out_factory [#call] builds the subprocess runner
        # @param paths [Paths] keys this root's pins
        def initialize(repo_root:, root:, shell_out_factory:, paths: Paths.new)
          @repo_root = repo_root
          @root = root
          @shell_out_factory = shell_out_factory
          @git = WalkedCheckout.of(repo_root, shell_out_factory:)
          @paths = paths
          @pins = "#{PINS}/#{paths.project_hash(root)}"
        end

        # A clone kept aside sits in its lease root's `retained/`, and its pin is still keyed by that root.
        #
        # @param path [String] a clone lain cut, kept aside or not
        # @param paths [Paths]
        # @return [String] the ref upstream holds the clone's cut commit under
        def self.pin_of(path, paths: Paths.new)
          dir = File.dirname(path)
          root = File.basename(dir) == Worktree::RETAINED ? File.dirname(dir) : dir
          "#{PINS}/#{paths.project_hash(root)}/#{File.basename(path)}"
        end

        # @return [String] upstream, the repository every lease is cut from
        attr_reader :repo_root

        # @return [String] what a refusal names these checkouts by
        def label = LABEL

        # @return [Array<Worktree::Registry::Entry>]
        def entries = (clones | orphans).sort.map { entry_at(_1) }

        # Locked before the clone exists, so no moment has it unlocked. Only
        # what this call made is removed on a failure: a foreign directory at
        # `path` makes the clone itself refuse.
        def add(path, commit, reason:)
          held = lock(path, reason)
          return held unless Shell::Out.ok?(held)

          made = cloned_at(path)
          return forgotten(path, made) unless Shell::Out.ok?(made)

          cut_into(path, commit)
        end

        # Anything raised before the clone exists takes back only the lock and record, never a directory that was there.
        def cloned_at(path)
          FileUtils.rm_f(Worktree::Registration.record(path))
          Baseline.forget(path)
          made = recorded(path)
          Shell::Out.ok?(made) ? cloned(path) : made
        rescue StandardError => e
          Done.refused("#{path} could not be cloned: #{e.message}")
        end

        def cut_into(path, commit)
          failed = cut(path, commit).find { !Shell::Out.ok?(_1) }
          return discarded(path, failed) if failed

          Baseline.take(path, at(path))
          Done.ok
        rescue StandardError => e
          discarded(path, Done.refused("#{path} could not be cut: #{e.message}"))
        end

        # Refused when already locked, as `git worktree lock` refuses.
        def lock(path, reason)
          File.open(lock_file(path), File::WRONLY | File::CREAT | File::EXCL, 0o600) { _1.write("#{reason}\n") }
          Done.ok
        rescue SystemCallError => e
          Done.refused("#{path} could not be locked: #{e.message}")
        end

        def unlock(path)
          File.delete(lock_file(path))
          Done.ok
        rescue SystemCallError => e
          Done.refused("#{path} was not locked: #{e.message}")
        end

        def move(from, to)
          return Done.refused("#{to} already exists") if File.exist?(to)

          File.rename(from, to)
          Baseline.move(from, to)
          [lock_file(from), Guard.record(from)].zip([lock_file(to), Guard.record(to)])
                                               .select { File.exist?(_1.first) }.each { File.rename(*_1) }
          repin(from, to)
        rescue SystemCallError => e
          Done.refused("#{from} could not be moved to #{to}: #{e.message}")
        end

        # Refused while locked, which is what makes a lock that appears after
        # a {#claim} stop the removal, and for a clone kept for a human.
        def remove(path)
          return Done.refused("#{path} is locked") if File.exist?(lock_file(path))
          return Done.refused(Tampered.refusal(found(path), path)) if tampered?(path)

          kept = refs_kept(path)
          return kept unless Shell::Out.ok?(kept)

          FileUtils.rm_rf(path)
          FileUtils.rm_f(Guard.record(path))
          Baseline.forget(path)
          unpin(path)
          Done.ok
        end

        def prune
          stale_pins.each { |ref, held| @git.run("update-ref", "-d", ref, held) }
          Done.ok
        end

        # @return [Array<Array(String, String)>] each of this root's pins whose clone is gone, and its commit
        def stale_pins
          @git.out("for-each-ref", "--format=%(refname) %(objectname)", "#{@pins}/").split("\n")
              .map(&:split).reject { |ref, _| dirs.any? { File.directory?(File.join(_1, File.basename(ref))) } }
        end

        # Its own clones, judged whatever tree its root sits in.
        def tampered?(path)
          present?(path) && File.file?(Guard.record(path)) && found(path).any?
        end

        # @param path [String] a clone
        # @param clock [#call] answers now
        # @return [Time] when it was cut, from lain's record; now when that cannot be read, which errs
        #   towards keeping
        def cut_at(path, clock)
          File.mtime(Guard.record(path))
        rescue SystemCallError
          clock.call
        end

        protected

        def lock_file(path) = File.join(File.dirname(path), ".#{File.basename(path)}#{LOCKED}")

        def at(path) = Guarded.new(path, clone: path, shell_out_factory: @shell_out_factory)

        private

        def refs_kept(path)
          RefAnchors.new(repo_root: @repo_root, shell_out_factory: @shell_out_factory).keep(path)
          Done.ok
        rescue Worktree::Anchorage::Unwritten => e
          Done.refused("#{path} holds refs that could not be anchored: #{e.message}")
        end

        def dirs = [@root, File.join(@root, Worktree::RETAINED)]

        # A directory lain did not cut has no record, a worktree whose pointer a child replaced with a repository
        # included: neither is lain's to open or remove.
        def clones
          dirs.flat_map { Dir.glob(File.join(_1, ".*#{Guard::RECORD}")) }
              .map { File.join(File.dirname(_1), File.basename(_1, Guard::RECORD).delete_prefix(".")) }
              .select { present?(_1) && File.file?(Guard.record(_1)) }
        end

        def orphans
          dirs.flat_map { Dir.glob(File.join(_1, ".*#{LOCKED}")) }
              .map { File.join(File.dirname(_1), File.basename(_1, LOCKED).delete_prefix(".")) }
              .reject { File.exist?(_1) }
        end

        # A clone that is gone or was tampered with gets no git run in it, and one whose HEAD git cannot read is
        # kept for a human rather than stopping the listing of the others.
        def entry_at(path)
          return entry(path, [], "", "") unless present?(path)

          found = found(path)
          head, branch = found.empty? ? tip(path) : ["", ""]
          entry(path, head.nil? ? [UNREADABLE] : found, head.to_s, branch)
        end

        def present?(path) = File.exist?(path) || File.symlink?(path)

        def found(path) = Guard.whole?(path) ? Guard.tampered(path) : [Guard::NO_REPOSITORY]

        def entry(path, found, head, branch)
          seal = read_lock(path)
          lock = found.empty? ? LeaseLock.parse(seal) : Tampered.new(found:, path:)
          Worktree::Registry::Entry.new(path: -path, head: -head, branch: -branch, lock:, seal: -seal.to_s)
        end

        def tip(path)
          tree = at(path)
          shell = tree.run("rev-parse", "--verify", "--quiet", "HEAD")
          return [nil, ""] unless [0, 1].include?(shell.exitstatus)

          [shell.stdout.strip, tree.symbolic_head]
        end

        def read_lock(path)
          File.read(lock_file(path)).chomp
        rescue SystemCallError
          nil
        end

        def recorded(path)
          dirs = @git.run("rev-parse", "--path-format=absolute", "--git-common-dir", "--git-path", "hooks")
          return dirs unless Shell::Out.ok?(dirs)

          common, hooks = dirs.stdout.lines(chomp: true)
          File.write(Guard.record(path), "#{File.join(common, "objects")}\n#{hooks}\n")
          Done.ok
        end

        # The clone runs upstream's hooks, resolved as git resolves them for
        # upstream; its config is sealed in the sandbox, so a call cannot undo it.
        # A linked worktree reads upstream's own config and a clone does not, so the identity a commit needs is
        # carried over from upstream's repository config.
        def cloned(path)
          hooks = File.readlines(Guard.record(path), chomp: true)[1]
          configs = [*carried, "core.hooksPath=#{hooks}"].flat_map { |pair| ["--config", pair] }
          clerk(path).run("clone", "--quiet", "--shared", "--no-checkout", "--no-tags", "--single-branch", *configs,
                          "--", @repo_root, path)
        end

        # The clone runs outside the pinned project: a pinned git dir would become the clone's own.
        def clerk(path) = Checkout.of(File.dirname(path), shell_out_factory: @shell_out_factory)

        def carried
          IDENTITY.filter_map do |key|
            value = @git.run("config", "--local", "--get", key)
            "#{key}=#{value.stdout.chomp}" if Shell::Out.ok?(value)
          end
        end

        # Lazily, so the first failure stops the rest. The clone's own refs go:
        # a stale remote ref is what an upstream prune breaks, and a branch
        # would be one a retry could check out.
        def cut(path, commit)
          tree = at(path)
          [-> { tree.run("checkout", "--quiet", "--detach", commit, pins: hooked(path)) },
           -> { tree.run("update-ref", "--no-deref", "--stdin", input: refs_deleted(tree)) },
           -> { @git.update_ref(pin(path), commit, reason: PINNED) }].lazy.map(&:call)
        end

        # The clone is still only what lain cut, so upstream's post-checkout hook runs as it does for a worktree.
        def hooked(path) = ["core.hooksPath=#{File.readlines(Guard.record(path), chomp: true)[1]}"]

        def refs_deleted(tree) = tree.out("for-each-ref", "--format=delete %(refname)")

        def discarded(path, failed)
          FileUtils.rm_rf(path)
          forgotten(path, failed)
        end

        def forgotten(path, failed)
          FileUtils.rm_f(Guard.record(path))
          unlock(path)
          failed
        end

        def pin(path) = self.class.pin_of(path, paths: @paths)

        def repin(from, to)
          held = @git.target(pin(from))
          return Done.ok if held.nil?

          moved = @git.update_ref(pin(to), held, reason: PINNED)
          return moved unless Shell::Out.ok?(moved)

          unpin(from)
          Done.ok
        end

        def unpin(path) = @git.run("update-ref", "-d", pin(path))
      end
    end
  end
end
