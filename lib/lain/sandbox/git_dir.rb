# frozen_string_literal: true

require "pathname"

module Lain
  module Sandbox
    # The git dir a checkout's `.git` leads to, shown to a call so git works there: whole and writable, so a commit
    # lands, with the names git later runs or reads as the human held read-only inside it. Only what
    # {RunLaterBinds} does not already bind is bound here: a git dir inside the checkout is bound there, so this
    # part adds its `info` alone, and a common dir outside the checkout, which that part never shows, is bound here.
    #
    # A lease reads upstream's objects through alternates, which are bound read-only from lain's own record of the
    # clone, never from the alternates file a call could have written.
    #
    # A name that is absent cannot be bound, and one a call made would be read later as the human, so the two a git
    # dir is read for without them, `config.worktree` and `hooks`, are made empty at start and bound like the rest.
    class GitDir
      include Part

      # Null object, so no caller asks whether a root has a git dir.
      class None
        include Part

        def initialize = freeze
      end

      DOT_GIT = ".git"
      WORKTREE_CONFIG = "config.worktree"
      HOOKS = "hooks"
      ALTERNATES = Confine::Profile::Seal::ALTERNATES.map { File.join("objects", "info", _1) }.freeze
      HELD = ["config", "info", WORKTREE_CONFIG, "modules", *ALTERNATES].freeze
      LINKED = "%<path>s is a link, so it cannot be held read-only; its git dir is held read-only whole"
      UNMADE = "%<path>s could not be made (%<error>s), so its git dir is held read-only whole"
      COMMITS_FAIL_UNMADE = "%<path>s could not be made, so the git dir is read-only here and commits will fail."
      COMMITS_FAIL = "%<path>s is a link, so the git dir is read-only here and commits will fail until it is a " \
                     "real file or directory; hooks must be a real directory."

      # @param root [String] the checkout, absolute
      # @param pointer [#target] reads a `.git` file, as {Isolation::GitPointer}
      # @param journal [#<<] where a file made at start is said
      # @param tell [#call] `(from:, text:)`, posts a note to the chat's live mailbox
      # @return [GitDir, None] {None} where `root` holds no `.git`, or one that leads nowhere git would follow
      def self.for(root:, pointer: Isolation::GitPointer, journal: Channel::Null.instance,
                   tell: ->(**) {})
        dot_git = File.join(root, DOT_GIT)
        common, admin = layout_of(dot_git, pointer)
        return None.new unless common

        new(root: File.realpath(root), common:, admin:,
            objects: Isolation::Clone::Guard.upstream_objects(root), journal:, tell:)
      rescue SystemCallError
        None.new
      end

      # A linked worktree's git dir names its common dir in `commondir`, and is believed only when the common dir
      # names it back as one of its worktrees, since a call can write either file.
      def self.layout_of(dot_git, pointer)
        return if File.symlink?(dot_git) || !File.exist?(dot_git)
        return [File.realpath(dot_git), nil] if File.directory?(dot_git)

        target = pointer.target(dot_git)
        return unless target

        gitdir = File.realpath(target)
        common = linked_common(gitdir, File.realpath(dot_git))
        common ? [common, gitdir] : [gitdir, nil]
      end

      def self.linked_common(gitdir, dot_git)
        file = File.join(gitdir, "commondir")
        return unless File.file?(file)

        common = File.realpath(File.expand_path(File.read(file).chomp, gitdir))
        back = File.join(common, "worktrees", File.basename(gitdir), "gitdir")
        common if File.file?(back) && named_back?(back, dot_git)
      rescue SystemCallError
        nil
      end

      # Relative to the file that holds it, as `git worktree add --relative-paths` writes it.
      def self.named_back?(back, dot_git)
        File.realpath(File.expand_path(File.read(back).chomp, File.dirname(back))) == dot_git
      end

      private_class_method :layout_of, :linked_common, :named_back?

      # @param root [String] the checkout, as it really is
      # @param common [String] the common git dir, as it really is
      # @param admin [String, nil] this worktree's own admin dir under `common`, nil when it has none
      # @param objects [Array<String>] the object stores a lease reads
      # @param journal [#<<]
      # @param tell [#call]
      def initialize(root:, common:, admin:, objects:, journal: Channel::Null.instance, tell: ->(**) {})
        @journal = journal
        @tell = tell
        @root = root
        @common = common
        @admin = admin
        @objects = objects
        @reported = []
        @seen = {}
        @unmade = []
        @lock = Mutex.new
        freeze
      end

      # `git sparse-checkout init` turns on the extension that makes git read `config.worktree`, so the files are
      # made whether or not it is on now. So is each name the config sends git to read or run inside this dir, since
      # a name that is absent cannot be bound and one a call made would be read later as the human.
      #
      # @return [void]
      def start
        return unless outside?

        found = layout
        [*[@common, @admin].compact.map { File.join(_1, WORKTREE_CONFIG) }, *found.includes].each { make_file(_1) }
        make_dir(found.hooks)
      end

      # The layout is worked out here once and kept for the call, so building its argv asks git nothing more. A name
      # that is a link cannot be held, since the link itself sits in a writable directory, so the git dir is held
      # whole when any is; that is said once when it first is, and again if it stops and starts anew.
      #
      # @param call [#call_id]
      # @return [void]
      def arm(call)
        return unless outside?

        found = layout
        @lock.synchronize { @seen[call.call_id] = found }
        linked = linked_names(found)
        fresh = @lock.synchronize { (linked - @reported).tap { @reported.replace(linked) } }
        fresh.each { degrade(_1) }
      end

      # @param call [#call_id]
      # @return [Array<String>] none
      def after(call, **)
        @lock.synchronize { @seen.delete(call.call_id) }
        []
      end

      # @param call [#checkout] `:ro` binds the git dir read-only, as {Home} binds the checkout
      # @return [Array<String>]
      def binds(call)
        return info_and_objects unless outside?

        found = @lock.synchronize { @seen[call.call_id] } || layout
        return [*sealed, *objects] if linked_names(found).any? || @lock.synchronize { @unmade.any? }

        [*whole(call), *parents(call), *held_in(found), *objects]
      end

      private

      Layout = Data.define(:hooks, :includes)
      private_constant :Layout

      def outside? = !inside?(@common)

      # What git is told to read or run, as {RunLaterBinds} asks it: one git process, whose answer is the config
      # files as they stand. {#arm} asks once per call, and the sandbox's check of where the command runs asks once
      # more before it, which cannot keep the answer: it asks outside any call too, and for calls that never arm.
      # Whatever lies outside the common dir is not this part's to hold.
      def layout
        read = Confine::Profiles.read(@root)
        Layout.new(hooks: within(read.hooks || File.join(@common, HOOKS)),
                   includes: Includes.new(root: @common).reach(read.named))
      rescue Confine::Profiles::Unreadable
        Layout.new(hooks: File.join(@common, HOOKS), includes: [])
      end

      def within(path)
        path if Landing.under?(path, @common)
      end

      def names(found)
        [File.join(@common, HOOKS), *HELD.map { File.join(@common, _1) }, *own.map { File.join(@admin, _1) },
         *found.hooks, *found.includes].uniq
      end

      def held_in(found) = [*names(found), *siblings, *hook_targets(found.hooks)].flat_map { held(_1) }

      def linked_names(found) = [*names(found), *siblings].select { File.symlink?(_1) }

      # A hook that links somewhere writable would otherwise be rewritten by a call and run by the human's commit.
      def hook_targets(hooks)
        return [] unless hooks && File.directory?(hooks)

        links = Dir.children(hooks).map { File.join(hooks, _1) }.select { File.symlink?(_1) }
        links.filter_map { real(_1) }.reject { Landing.under?(_1, hooks) || run_later?(_1) }
      end

      def real(path)
        File.realpath(path)
      rescue SystemCallError
        nil
      end

      def run_later?(path) = inside?(path) && RunLater.match?(path.delete_prefix("#{@root}/"))

      # A file made here is never one that was already there: a human's file made since the look is left alone. What
      # cannot be made leaves the git dir held whole, since a name that is absent cannot be bound.
      def make_file(path)
        attempt(path) do
          make_dirs(File.dirname(path))
          File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o644) { nil }
          @journal << Telemetry::GitDirPrepared.new(path:)
        end
      rescue Errno::EEXIST
        nil
      end

      def make_dir(path)
        return if path.nil? || File.exist?(path) || File.symlink?(path)

        attempt(path) { make_dirs(path) }
      end

      # Each missing directory down to the git dir, made and said, so the journal names what lain put there.
      def make_dirs(path)
        missing = Pathname(path).ascend.take_while { !File.exist?(_1) && Landing.under?(_1.to_s, @common) }
        missing.reverse_each do |dir|
          Dir.mkdir(dir)
          @journal << Telemetry::GitDirPrepared.new(path: dir.to_s)
        end
      end

      def attempt(path)
        yield
      rescue Errno::EEXIST
        raise
      rescue SystemCallError => e
        @lock.synchronize { @unmade << path }
        @journal << Telemetry::CapabilityDegraded.new(capability: :git_dir_unmade, requirer: self.class.name,
                                                      provider: format(UNMADE, path:, error: e.message))
        @tell.call(from: "git dir", text: format(COMMITS_FAIL_UNMADE, path:))
      end

      def degrade(path)
        @journal << Telemetry::CapabilityDegraded.new(capability: :git_dir_link, requirer: self.class.name,
                                                      provider: format(LINKED, path:))
        @tell.call(from: "git dir", text: format(COMMITS_FAIL, path:))
      end

      def info_and_objects = [*held(File.join(@common, "info")), *objects]

      # A lease can read every object in the chat's store, dangling and staged blobs included, because the chat's own
      # agent already has that store read-write through {Home}.
      def objects = @objects.reject { inside?(_1) }.flat_map { held(_1) }

      # A directory a held name sits in is bound over itself, which is what keeps it from being renamed away and
      # remade with a file of the call's own in the held one's place; writes inside still land.
      def parents(call)
        word = call.checkout == :ro ? "--ro-bind" : "--bind"
        dirs = [File.join(@common, "worktrees"), @admin, File.join(@common, "objects", "info")]
        dirs.compact.select { File.directory?(_1) }.flat_map { [word, _1, _1] }
      end

      def siblings = Dir.glob(File.join(@common, "worktrees", "*")).reject { _1 == @admin }

      def own = @admin ? ["commondir", "gitdir", WORKTREE_CONFIG] : []

      # Refs, objects and packed-refs stay writable: a commit needs them, and an ordinary checkout already leaves
      # every branch's refs writable to a call.
      def whole(call) = call.checkout == :ro ? sealed : ["--bind", @common, @common]

      def sealed = ["--ro-bind", @common, @common]

      def held(path) = File.exist?(path) ? ["--ro-bind", File.realpath(path), File.realpath(path)] : []

      def inside?(path) = Landing.under?(path, @root)
    end
  end
end
