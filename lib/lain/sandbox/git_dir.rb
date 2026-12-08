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
    # dir is read for without them, its own config and its hooks, are made empty at start and bound like the rest.
    #
    # A git dir that names a common dir lain does not believe is held read-only whole: git would follow it to a
    # config lain never read.
    class GitDir
      include Part

      # Null object, so no caller asks whether a root has a git dir.
      class None
        include Part

        def initialize = freeze
      end

      HOOKS = GitLayout.tagged(:hooks).freeze
      HELD = GitLayout.tagged(:config, :info, :modules, :objects).freeze
      OWN = GitLayout.tagged(:own).freeze
      # The common dir is the main worktree's own git dir, so its own config is made there too.
      OWN_CONFIG = (OWN & GitLayout.tagged(:config)).freeze
      INFO = GitLayout.tagged(:info).freeze
      WORKTREES = GitLayout.tagged(:worktrees).freeze
      OBJECT_INFO = GitLayout.tagged(:objects).map { File.dirname(_1) }.uniq.freeze
      LINKED = "%<path>s is a link, so it cannot be held read-only; its git dir is held read-only whole"
      UNMADE = "%<path>s could not be made (%<error>s), so its git dir is held read-only whole"
      COMMITS_FAIL_UNMADE = "%<path>s could not be made, so the git dir is read-only here and commits will fail."
      DOUBTED = "%<path>s names a common dir that does not name it back, so it is held read-only whole"
      COMMITS_FAIL_DOUBTED = "%<path>s names a common dir lain does not believe, so the git dir is read-only here " \
                             "and commits will fail."
      COMMITS_FAIL = "%<path>s is a link, so the git dir is read-only here and commits will fail until it is a " \
                     "real file or directory; hooks must be a real directory."

      # @param root [String] the checkout, absolute
      # @param layout [GitLayout::Reader] the call's layout, shared with the run-later binds
      # @param journal [#<<] where a file made at start is said
      # @param tell [#call] `(from:, text:)`, posts a note to the chat's live mailbox
      # @return [GitDir, None] {None} where `root` holds no `.git`, or one that leads nowhere git would follow
      def self.for(root:, layout: GitLayout::Reader.new(root:), journal: Channel::Null.instance, tell: ->(**) {})
        found = GitLayout.new(root:)
        return None.new unless found.gitdir

        new(root: File.realpath(root), common: File.realpath(found.common), admin: found.vouched_common && found.gitdir,
            doubted: found.doubted?, layout:, objects: Isolation::Clone::Guard.upstream_objects(root), journal:, tell:)
      rescue SystemCallError
        None.new
      end

      # @param root [String] the checkout, as it really is
      # @param common [String] the common git dir, as it really is
      # @param admin [String, nil] this worktree's own admin dir under `common`, nil when it has none
      # @param doubted [Boolean] whether the git dir names a common dir lain does not believe
      # @param layout [GitLayout::Reader]
      # @param objects [Array<String>] the object stores a lease reads
      # @param journal [#<<]
      # @param tell [#call]
      def initialize(root:, common:, admin:, objects:, layout: GitLayout::Reader.new(root:), doubted: false,
                     journal: Channel::Null.instance, tell: ->(**) {})
        @journal = journal
        @tell = tell
        @root = root
        @common = common
        @admin = admin
        @doubted = doubted
        @layout = layout
        @objects = objects
        @reported = []
        @seen = {}
        @armed = {}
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
        return unless outside? && !@doubted

        found = derived(@layout.read)
        [*[@common, @admin].compact.product(OWN_CONFIG).map { File.join(*_1) }, *found.includes].each { make_file(_1) }
        make_dir(found.hooks)
      end

      # The layout is not read here: the run-later binds read it under their audit lock, after this arm, and this part
      # binds from that read, so a config changed while the call waited for the lock is the one held.
      #
      # @param call [#call_id]
      # @return [void]
      def arm(call)
        return doubt if @doubted

        @lock.synchronize { @armed[call.call_id] = true }
        nil
      end

      # @param call [#call_id]
      # @return [Array<String>] none
      def after(call, **)
        @lock.synchronize { [@seen, @armed].each { _1.delete(call.call_id) } }
        []
      end

      # @param call [#checkout] `:ro` binds the git dir read-only, as {Home} binds the checkout
      # @return [Array<String>]
      def binds(call)
        return info_and_objects unless outside?

        return [*sealed, *objects] if @doubted

        found = @lock.synchronize { @seen[call.call_id] } || armed(call) || derived(@layout.located)
        return [*sealed, *objects] if linked_names(found).any? || @lock.synchronize { @unmade.any? }

        [*whole(call), *parents(call), *held_in(found), *objects]
      end

      private

      Layout = Data.define(:hooks, :includes)
      private_constant :Layout

      def outside? = !inside?(@common)

      # The read the call armed with, kept for its argv so building it asks git nothing more. Until the run-later binds
      # keep theirs under the audit lock, a look reads for itself and keeps nothing, since a read taken before that
      # lock may predate a config change the call waited out. A name that is a link cannot be held, since the link
      # itself sits in a writable directory, so the git dir is held whole when any is; that is said once when it first
      # is, and again if it stops and starts anew.
      def armed(call)
        return unless @lock.synchronize { @armed[call.call_id] }

        kept = @layout.kept(call)
        return derived(@layout.read) unless kept

        found = derived(kept)
        @lock.synchronize { @seen[call.call_id] = found }
        linked = linked_names(found)
        fresh = @lock.synchronize { (linked - @reported).tap { @reported.replace(linked) } }
        fresh.each { degrade(_1) }
        found
      end

      # What git is told to read or run, from the layout read for the call. Whatever lies outside the common dir is
      # not this part's to hold.
      def derived(read)
        Layout.new(hooks: within(read.hooks), includes: Includes.new(root: @common).reach(read.includes))
      rescue GitConfig::Unreadable
        Layout.new(hooks: File.join(@common, *HOOKS), includes: [])
      end

      def within(path)
        path if path && Landing.under?(path, @common)
      end

      def names(found)
        [*[*HOOKS, *HELD].map { File.join(@common, _1) }, *own.map { File.join(@admin, _1) },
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

      # Said once for the unit, as a link is: the git dir stays doubted until the unit is built again.
      def doubt
        first = @lock.synchronize { @reported.empty? && @reported.push(@common) }
        return unless first

        @journal << Telemetry::CapabilityDegraded.new(capability: :git_dir_doubted, requirer: self.class.name,
                                                      provider: format(DOUBTED, path: @common))
        @tell.call(from: "git dir", text: format(COMMITS_FAIL_DOUBTED, path: @common))
      end

      def degrade(path)
        @journal << Telemetry::CapabilityDegraded.new(capability: :git_dir_link, requirer: self.class.name,
                                                      provider: format(LINKED, path:))
        @tell.call(from: "git dir", text: format(COMMITS_FAIL, path:))
      end

      def info_and_objects = [*INFO.flat_map { held(File.join(@common, _1)) }, *objects]

      # A lease can read every object in the chat's store, dangling and staged blobs included, because the chat's own
      # agent already has that store read-write through {Home}.
      def objects = @objects.reject { inside?(_1) }.flat_map { held(_1) }

      # A directory a held name sits in is bound over itself, which is what keeps it from being renamed away and
      # remade with a file of the call's own in the held one's place; writes inside still land.
      def parents(call)
        word = call.checkout == :ro ? "--ro-bind" : "--bind"
        dirs = [*WORKTREES.map { File.join(@common, _1) }, @admin, *OBJECT_INFO.map { File.join(@common, _1) }]
        dirs.compact.select { File.directory?(_1) }.flat_map { [word, _1, _1] }
      end

      def siblings = Dir.glob(WORKTREES.map { File.join(@common, _1, "*") }).reject { _1 == @admin }

      def own = @admin ? OWN : []

      # Refs, objects and packed-refs stay writable: a commit needs them, and an ordinary checkout already leaves
      # every branch's refs writable to a call.
      def whole(call) = call.checkout == :ro ? sealed : ["--bind", @common, @common]

      def sealed = ["--ro-bind", @common, @common]

      def held(path) = File.exist?(path) ? ["--ro-bind", File.realpath(path), File.realpath(path)] : []

      def inside?(path) = Landing.under?(path, @root)
    end
  end
end
