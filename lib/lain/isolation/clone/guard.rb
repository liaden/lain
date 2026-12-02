# frozen_string_literal: true

require "pathname"

module Lain
  module Isolation
    class Clone
      # What lain knows about a clone it cut, kept in a record beside the
      # clone where no sandboxed call can write, and how lain runs its own git
      # there, which is outside any sandbox.
      #
      # A call writes the clone's whole git dir, and git reads names there
      # that redirect it: an absent `commondir` naming a git dir the call made,
      # whose config runs a program as `core.fsmonitor` the next time lain
      # asks `git status`. So every git lain runs in a clone pins the git dir
      # and common dir by environment and turns fsmonitor off, and a clone
      # holding any such name is one lain runs no git in at all, kept for a
      # human. The pins do not stop git reading refs through a planted
      # `commondir` (measured, git 2.55), so the check runs before every git
      # call, not once.
      #
      # A record is trusted only where no profile can write: directly in a
      # lease root under lain's lease container, or in its `retained/`. One a
      # call planted beside a directory of its own project is not a record.
      module Guard
        TAMPERED = %w[commondir config.worktree worktrees modules].freeze

        NO_REPOSITORY = "no repository of its own"

        # What a clone holds, each not a link.
        PARTS = { [] => :directory?, [".git"] => :directory?, [".git", "HEAD"] => :file?,
                  [".git", "objects"] => :directory?, [".git", "refs"] => :directory? }.freeze
        private_constant :PARTS

        # Beside the clone, named for it: its mtime is when the clone was cut,
        # its first line the object store lain cut it to read, and its second
        # the hooks dir lain set it to run.
        RECORD = ".lease"

        # @param path [String] a clone
        # @return [String] its record
        def self.record(path) = File.join(File.dirname(path), ".#{File.basename(path)}#{RECORD}")

        # Every lease root is one project's worktrees container, so their parent holds them all.
        #
        # @param paths [Paths]
        # @return [String] the tree every lease root lives under
        def self.container(paths = Paths.new)
          File.dirname(ProjectDir.new(root: File::SEPARATOR, paths:).container("worktrees"))
        end

        # @param path [String]
        # @return [Boolean] whether lain cut a clone there
        # A link named like a record is never one: only its own dir is resolved, never the record itself. The two
        # overlap on purpose: past the lstat, resolving the dir and resolving the record land in one place.
        def self.cut?(path)
          record = record(path)
          File.lstat(record).file? && laid_out?(File.join(File.realpath(File.dirname(record)), File.basename(record)))
        rescue SystemCallError
          false
        end

        # A lease root's own record, or one in its aside dir: a key and a name, or a key, `retained/` and a name.
        def self.laid_out?(record)
          base = File.realpath(container)
          return false unless Landing.under?(record, base)

          parts = Pathname(record).relative_path_from(base).each_filename.to_a
          parts.size == 2 || (parts.size == 3 && parts[1] == Worktree::RETAINED)
        rescue SystemCallError, ::Lain::Error
          false
        end
        private_class_method :laid_out?

        # @param path [String]
        # @return [Array<String>] each redirecting name present in the clone's git dir
        def self.tampered(path)
          git = File.join(path, ".git")
          return [NO_REPOSITORY] if (File.exist?(git) || File.symlink?(git)) && !whole?(path)

          TAMPERED.select { |name| File.exist?(File.join(git, name)) || File.symlink?(File.join(git, name)) }
        end

        # Looked at without following a link: git would open whatever repository stands at its end.
        #
        # @param path [String] a clone
        # @return [Boolean] whether a git dir of its own stands there
        def self.whole?(path)
          PARTS.all? { |name, kind| File.lstat(File.join(path, *name)).public_send(kind) }
        rescue SystemCallError
          false
        end

        # @param path [String]
        # @return [String] why lain runs no git there, or "" when nothing stops it
        def self.refusal(path)
          found = cut?(path) ? tampered(path) : []
          found.empty? ? "" : Tampered.refusal(found, path)
        end

        # @param dir [String] any directory, a clone lain cut or one inside it included
        # @param shell_out_factory [#call]
        # @return [Checkout] in `dir`, pinned to the enclosing clone's own git dir, refusing when that clone was
        #   tampered with, and plain for anything outside a clone lain cut
        def self.checkout(dir, shell_out_factory:)
          clone = enclosing(dir)
          return Checkout.new(dir, shell_out_factory:) unless clone

          Guarded.new(dir, clone:, shell_out_factory:)
        end

        # A nested repository inside a clone is read as part of the clone, so its own config is never read; read as
        # written first, so a link a call made inside the clone cannot lead out of it.
        #
        # @param dir [String]
        # @return [String, nil] the nearest clone lain cut at or above `dir`
        def self.enclosing(dir)
          spellings = [File.expand_path(dir), Paths.resolved(dir)].uniq.select { inside_container?(_1) }
          spellings.filter_map { |spelled| Pathname(spelled).ascend.map(&:to_s).find { cut?(_1) } }.first
        end

        # @param path [String]
        # @return [Boolean] whether it is under lain's lease container, however that is spelled
        def self.inside_container?(path)
          base = container
          Landing.under?(path, base) || Landing.under?(path, File.realpath(base))
        rescue SystemCallError, ::Lain::Error
          false
        end

        # What a workspace profile seals in a clone lain cut, from the layout lain made rather than from git's
        # answer, which a plant in the git dir could steer.
        #
        # @param root [String]
        # @return [Array<String>, nil] common dir, git dir and hooks dir; nil for anything lain did not cut
        def self.git_dirs(root)
          return unless cut?(root)

          git = File.join(root, ".git")
          hooks = File.readlines(record(root), chomp: true)[1].to_s
          [git, git, hooks.empty? ? File.join(git, "hooks") : hooks]
        rescue SystemCallError
          nil
        end

        # The repository a clone lain cut was cut from, for its config and its
        # landings: the worktree around a `.git` object store, and for an
        # upstream whose git dir is kept apart, the git dir, which is what git
        # itself names as such a repository's main worktree.
        #
        # @param root [String] a project root
        # @return [String, nil] the upstream, or nil for anything lain did not cut or a record naming no store
        def self.upstream(root)
          objects = upstream_objects(root).first
          git = objects && File.dirname(objects)
          git && (File.basename(git) == ".git" ? File.dirname(git) : git)
        end

        # The repository a clone lain cut reads its objects from, as a checkout of that store's git dir alone.
        # A clone holds no refs, so a ref the clone's reader names is resolved there. Pinned by environment,
        # as `Guarded` pins the clone's own, and with fsmonitor off, since upstream's config is read too.
        #
        # @param root [String] a clone lain cut
        # @param shell_out_factory [#call]
        # @return [Checkout, nil] nil for anything lain did not cut or a record naming no store
        def self.upstream_checkout(root, shell_out_factory: Shell::Out.public_method(:new))
          objects = upstream_objects(root).first
          return unless objects

          git = File.dirname(objects)
          Checkout.new(git, shell_out_factory:, pins: Checkout::FSMONITOR_OFF,
                            env: { "GIT_DIR" => git, "GIT_COMMON_DIR" => git })
        end

        # @param root [String] a clone lain cut
        # @param paths [Paths] keys the lease root's pins, as {Registry} keys them
        # @return [String, nil] the commit lain cut the clone at, from the pin upstream holds for it
        def self.cut_commit(root, paths: Paths.new)
          answer = upstream_checkout(root)&.run("rev-parse", "--verify", "--quiet", Registry.pin_of(root, paths:))
          answer.stdout.strip if answer && Shell::Out.ok?(answer)
        end

        # Read from lain's record, never from the clone's alternates file,
        # which a call may have written.
        #
        # @param root [String] a project root
        # @return [Array<String>] the object store a clone lain cut there reads, or none
        def self.upstream_objects(root)
          return [] unless cut?(root)

          objects = File.readlines(record(root), chomp: true).first.to_s
          File.basename(objects) == "objects" && File.directory?(objects) ? [objects] : []
        rescue SystemCallError
          []
        end
      end
    end
  end
end
