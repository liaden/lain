# frozen_string_literal: true

require "find"
require "pathname"

module Lain
  module Confine
    # The files or directories a sandbox hides from a command, kept current for a session whose
    # tree changes under it. Listing is one `git ls-files` per ask, or where git
    # does not answer, the project's own entries with a walk beneath each; classifying
    # is the slow part, so only a name that is new, or whose file changed
    # identity since it was classified, is classified. A swap keeps the name,
    # so the listing alone cannot see a plain file become a link to a secret.
    # A listed plain name is identified again only once its directory moves,
    # and a walk beneath a name only once a directory it read moves; a link
    # is identified every ask. So a filesystem that can change a directory and
    # leave its mtime and ctime unchanged, as NFS and overlayfs may, is not covered.
    #
    # Not covered: anything in or under a `.venv`, `venv`, `__pycache__`, `.tox`,
    # `.mypy_cache` or `.pytest_cache` directory, the directory itself included:
    # at any depth where git lists, but only at the top level where the walk
    # stands in, so a deeper one is walked and masked. Nor files below the top level of a tmp, vendor, target or
    # node_modules directory at any depth, whether reached by name or through
    # a link, and a nested repo there included. Their own top-level files are
    # listed. Nor what lies beneath a link out of the root. A 2,000-level tree
    # costs about 1 s a refresh, since each lstat resolves the whole path:
    # accepted, as no real project nests so deep.
    #
    # Each related directory the policy names is listed the same way under its
    # own root, and is read only while its last listing answered. One git says
    # is not a repository is walked instead, within the walk bound. A walk that
    # runs past it, or any error while a related tree is listed, refuses the
    # directory for the session with its reason, since a part-listed tree would
    # be read with secrets unmasked. Below a related
    # root, each directory the prune skips is masked whole instead, whether
    # git's listing or a walk skipped it, so the gap above stays the project's alone.
    class MaskList
      # Large and ignored by design; `/*/**` prunes below the directory's top level only.
      PRUNED = %w[tmp vendor target node_modules].freeze
      # Tooling directories that hold no project secret and run to tens of thousands of files.
      PRUNED_WHOLE = %w[.venv venv __pycache__ .tox .mypy_cache .pytest_cache].freeze
      EXCLUDES = (PRUNED.map { ":(exclude,glob)**/#{_1}/*/**" } +
                  PRUNED_WHOLE.flat_map { [":(exclude,glob)**/#{_1}/**", ":(exclude,glob)**/#{_1}"] }).freeze
      PRUNES = PRUNED.map { ":(glob)**/#{_1}/*/**" }.freeze
      TIMEOUT = 10
      PRUNED_REASON = :pruned
      # A remote URL there can carry a token, and the listing never reads inside `.git`.
      GIT_CONFIG_REASON = :git_config
      # Where under its home cargo clones a git dependency, as `<name>-<hash>/<rev>`.
      CARGO_CHECKOUTS = "git/checkouts"
      # A glob rather than a walk, since no read root is listed. The spill and epic homes hold only what lain
      # writes, so no checkout config is looked for there.
      READ_ROOT_GIT_CONFIGS = File.join("*", "*", ".git", "config")
      # What {Related#refused} and the journal say of a refused related directory.
      CAPABILITY = :related_directory
      NOT_LENDABLE = "it is neither a file nor a directory"
      UNANSWERED = "its listing did not answer"
      # Follows a link, so a name is stamped by the directory it lives in, whatever its parent's spelling.
      DIRECTORY_STAT = File.method(:stat)
      private_constant :DIRECTORY_STAT

      Related = Data.define(:roots, :masks, :reads, :execs, :refused)

      # A related tree's walk ran past its bound.
      class Overrun < StandardError; end
      private_constant :Overrun

      # Names a walk classifies between asks of its deadline.
      CLASSIFY_SLICE = 512

      # When a bounded walk must end, on the list's own clock.
      class Deadline
        # @param seconds [Numeric]
        # @param clock [#call] returns the current time in seconds
        # @return [Deadline]
        def self.after(seconds, clock) = new(clock.call + seconds, clock)

        # @param at [Numeric] the time past which {#pass!} raises
        # @param clock [#call]
        def initialize(at, clock)
          @at = at
          @clock = clock
          freeze
        end

        # @return [void]
        # @raise [Overrun] once the clock reads past the deadline
        def pass!
          raise Overrun if @clock.call > @at
        end

        # The deadline of a walk with no bound, which never passes.
        module None
          # @return [void]
          def self.pass! = nil
        end
      end
      private_constant :Deadline

      # A project's names as git lists them, for every reader of a project's files, over a tree a sandboxed call
      # wrote. No `--exclude-standard`: the secrets a mask exists for are usually the ignored ones.
      module Listing
        # @param root [String] absolute
        # @param shell_out [#call] `(*argv, **opts) -> Shell::Out`
        # @return [Array<String>, nil] binary names relative to the root; nil when git did not answer
        def self.of(root, shell_out) = names(listed(root, shell_out))

        # @param root [String] absolute
        # @param shell_out [#call]
        # @return [Shell::Out, Isolation::Checkout::Done, nil] the listing's run, its stderr included; nil when
        #   git could not be run or timed out
        def self.listed(root, shell_out)
          git(root, shell_out, "ls-files", "-z", "-co", "--", ".", *EXCLUDES)
        rescue Shell::Out::Timeout, SystemCallError
          nil
        end

        # @param shell [Shell::Out, Isolation::Checkout::Done, nil] see {.listed}
        # @return [Array<String>, nil] as {.of}
        def self.names(shell) = shell && Shell::Out.ok?(shell) ? shell.stdout.b.split("\0").uniq : nil

        # No fsmonitor a checkout's config names runs, and a clone lain cut is read only through its own git dir.
        #
        # @return [Shell::Out, Isolation::Checkout::Done]
        def self.git(root, shell_out, *argv)
          Isolation::Checkout.of(root, shell_out_factory: shell_out)
                             .run(*own_work_tree(root), *argv, timeout: TIMEOUT, pins: Isolation::Checkout::FSMONITOR_OFF)
        end

        # A call can set `core.worktree` or `core.bare` in its repository's config, which git reads while it finds
        # the repository, so a `-c` pin comes too late and only `--work-tree` holds the listing to the tree. The
        # top is the nearest `.git` above the root, found without asking git, since asking reads the same config;
        # `--git-dir` holds git to it, so a `.git` git would skip, such as an empty one, fails the listing into the
        # walk instead of letting git find a farther repository whose index then names the root's own paths. A
        # clone lain cut already pins its own.
        #
        # @return [Array<String>]
        def self.own_work_tree(root)
          return [] if Isolation::Clone::Guard.enclosing(root)

          top = repository_top(root)
          top ? ["--git-dir=#{File.join(top, Beneath::GIT_DIR)}", "--work-tree=#{top}"] : []
        end

        # Real, as git judges the directory it runs in, so a root reached through a link finds the same top.
        def self.repository_top(root)
          Pathname(File.realpath(root)).ascend.find { _1.join(Beneath::GIT_DIR).exist? }&.to_s
        rescue SystemCallError
          nil
        end
        private_class_method :own_work_tree, :repository_top
      end

      # What a call may read beyond the project, answered as 1 value so no
      # refresh can fall between a root and its masks. `reads` are the
      # session's read roots: no listing stands behind them, because a call
      # reaches the reader only once its words' bytes were checked. `execs`
      # are the build output the session's bounds run, and `refused` each
      # related directory left unread, with the reason.
      class Related
        def initialize(roots:, masks:, reads: [].freeze, execs: ExecRules::NONE, refused: {}.freeze) = super

        NONE = new(roots: [].freeze, masks: [].freeze)
      end

      # @param root [String] absolute project root; names are listed and masked under it
      # @param policy [#call] returns the session's one {Sensitivity::Policy}; called on
      #   first use, because the toolset holding this list is built before the policy
      # @param shell_out [#call] `(*argv, **opts) -> Shell::Out`
      # @param stat [#call] `(path) -> File::Stat`, how a directory read for names is stamped
      # @param taint [#call] returns the session's {Sensitivity::Taint}, read on each ask, as the policy is
      # @param walk_bound [Numeric] seconds a related directory's walk, its classifying included, may take
      # @param clock [#call] returns the current time in seconds, which the walk bound is read on
      # @param journal [#<<] receives a `Telemetry::CapabilityDegraded` once for each related directory refused
      def initialize(root:, policy:, shell_out: Shell::Out.method(:new), stat: DIRECTORY_STAT,
                     taint: -> { Sensitivity::Taint::NONE }, walk_bound: TIMEOUT, clock: RunClock::MONOTONIC,
                     journal: Channel::Null.instance)
        @journal = journal
        @journaled = Set.new
        @journaling = Mutex.new
        @policy = policy
        @taint = taint
        @shell_out = shell_out
        @stat = stat
        @walk_bound = walk_bound
        @clock = clock
        @project = Tree.new(root, shell_out, stat:, walks_unlisted: true)
        @priming = nil
        @related = {}
        @lent = {}
        @listing_lent = Mutex.new
        @lending = Sensitivity::Bounds::Lending.new(journal:)
      end

      # @return [Sensitivity::Bounds::Lending] the session's rule on what an agent's bounds may lend, journaling
      #   into this list's journal
      attr_reader :lending

      # Starts the first classification off the caller's thread, so a slow one
      # does not land on the first command. {#masks} joins it. Call it only once
      # the policy can be built: a failure there comes back from {#masks}.
      #
      # @return [self]
      def prime
        @priming ||= Thread.new { refresh }.tap { _1.report_on_exception = false }
        self
      end

      # A tainted file keeps its name and inode, so no stamp moves for it, and it is joined on every ask.
      #
      # @return [Array<Sensitivity::Policy::Mask>] the project's: resolved paths that exist now, in listing
      #   order, then each tainted file not among them
      def masks
        join_priming
        refresh
        tainted(@project.current)
      end

      # As the last {#masks} left it, without listing again.
      #
      # @return [Related] each related directory whose last listing answered, as the policy names it, and its
      #   masks, beside each read root that exists now with the git checkout configs inside it, the exec rules of
      #   the policy's bounds, and each directory a walk refused
      def related
        join_priming
        listed = @related.values.select(&:listed?)
        policy = @policy.call
        reads = policy.read_roots.select { File.directory?(_1) }.freeze
        checkouts = reads.select { _1.end_with?("#{File::SEPARATOR}#{CARGO_CHECKOUTS}") }
        masks = [*listed.flat_map(&:current), *checkouts.flat_map { checkout_configs(_1) }].uniq(&:path).freeze
        Related.new(roots: listed.map(&:root).freeze, masks:, reads:, execs: policy.bounds.execs, refused:)
      end

      # Listed apart from {#related}, so a path one agent was lent is bound for its calls alone. A directory is
      # listed and refused as a related directory is, on every call. Its tree is kept by directory, so a name
      # already judged is not classified again, and a walk's refusal holds for the session. A file is bound alone
      # and never masked, since a mask would bind a decoy in its place. Each path has passed {#lending} first.
      #
      # @param paths [Array<String>] absolute; each a file or directory an agent's bounds lend it
      # @return [Related] each path bound, a directory's masks, and each left unread, with why
      def lent(paths)
        join_priming
        policy = @policy.call
        @listing_lent.synchronize do
          dirs, others = paths.partition { File.directory?(_1) }
          files, unlendable = others.partition { File.file?(_1) }
          trees = dirs.map { |dir| @lent[dir] ||= related_tree(dir) }
          trees.each { _1.refresh(-> { policy }) }
          lent_listing(trees, files, refusals: unlendable.to_h { [_1, NOT_LENDABLE] })
        end
      end

      # The session's own policy on one path, which a grant outside the project asks before it reads one.
      #
      # @param path [String] absolute
      # @return [Sensitivity::Verdict]
      def classify(path) = @policy.call.classify(path)

      # @param path [String] a resolved path from {#masks} or {#related}
      # @return [Array<String>] the listed names that landed on it; a related directory's joined to its root
      def landed_on(path)
        related = @related.values.flat_map { |tree| tree.landed_on(path).map { File.join(tree.root, _1) } }
        [*@project.landed_on(path), *related]
      end

      private

      # A failed project listing unlists every related directory, since none was listed this time.
      def refresh
        policy = @project.refresh(@policy)
        policy ? relate(policy) : @related.each_value(&:unlist)
      end

      # A directory the policy would hide is never read whole, whatever its listing masks.
      def relate(policy)
        dirs = policy.related_directories.select { File.directory?(_1) && policy.classify(_1).ordinary? }
        @related = dirs.to_h { |dir| [dir, @related.fetch(dir) { related_tree(dir) }] }
        @related.each_value { _1.refresh(-> { policy }) }
        journal_refusals
      end

      def lent_listing(trees, files, refusals:)
        listed = trees.select(&:listed?)
        refused = trees.reject(&:listed?).to_h { [_1.root, _1.refusal || UNANSWERED] }.merge(refusals).freeze
        journal_refusals(refused)
        Related.new(roots: [*listed.map(&:root), *files].freeze, masks: listed.flat_map(&:current).uniq(&:path).freeze,
                    refused:)
      end

      # Locked, since the priming thread and a lent listing journal beside the caller's own refresh.
      def journal_refusals(refusals = refused)
        @journaling.synchronize do
          refusals.except(*@journaled).each do |dir, reason|
            @journaled << dir
            @journal << Telemetry::CapabilityDegraded.new(capability: CAPABILITY, requirer: self.class.name,
                                                          provider: "#{dir}: #{reason}")
          end
        end
      end

      # A checkout's config is local, and its remote URL can carry a credential.
      def checkout_configs(checkouts)
        Dir.glob(READ_ROOT_GIT_CONFIGS, base: checkouts)
           .filter_map { config_within(File.join(checkouts, _1), checkouts) }
      end

      def config_within(path, read_root)
        real = File.realpath(path)
        return unless File.file?(real) && Landing.under?(real, File.realpath(read_root))

        Sensitivity::Policy::Mask.new(path: real.freeze, reason: GIT_CONFIG_REASON)
      rescue SystemCallError
        nil
      end

      def refused = @related.values.select(&:refusal).to_h { [_1.root, _1.refusal] }.freeze

      def related_tree(dir)
        Tree.new(dir, @shell_out, stat: @stat, whole_pruned: true, walk_bound: @walk_bound, clock: @clock)
      end

      # By bytes, since a held name that is not valid UTF-8 may be tagged apart from the listing's spelling of it.
      def tainted(listed)
        paths = @taint.call.paths
        return listed if paths.empty?

        masked = listed.to_set { _1.path.b }
        added = paths.reject { masked.include?(_1.b) }.select { File.exist?(_1) }
        [*listed, *added.map { Sensitivity::Policy::Mask.new(path: _1, reason: Sensitivity::Taint::REASON) }].freeze
      end

      def join_priming
        priming = @priming
        @priming = nil
        priming&.value
      end

      # Every name a listing held, as it was when judged, the masks those names landed on, the
      # directories they were read in, and each walk beneath a listed name.
      State = Data.define(:identities, :masks, :stamps, :leaves)
      private_constant :State

      # A directory as an ask found it. A new name, a removed one or a swap
      # moves it. ctime too, since a command can set mtime back and not ctime.
      Stamp = Data.define(:mtime, :ctime, :ino, :dev) do
        def self.of(path, stat)
          found = stat.call(path)
          from_stat(found) if found.directory?
        rescue SystemCallError
          nil
        end

        # Of any kind, and missing is a state too: a repository with nothing added has no index, and adding
        # one moves it.
        def self.entry(path, stat)
          from_stat(stat.call(path))
        rescue Errno::ENOENT
          new(nil, nil, nil, nil)
        rescue SystemCallError
          nil
        end

        def self.from_stat(found) = new(found.mtime.dup.freeze, found.ctime.dup.freeze, found.ino, found.dev)

        def changed_at = [mtime, ctime].compact.max
      end
      private_constant :Stamp

      # The directories one ask read names in. A stamp within a tick of the ask
      # cannot tell a change later in the same tick, the racy window of git's
      # index, so it vouches for nothing until a later ask stamps it clear.
      class Stamps
        # A whole-second filesystem stamps no nanoseconds; a kernel without
        # fine-grained timestamps stamps by clock tick, at most 10 ms.
        COARSE_TICK = 2.0
        FINE_TICK = 0.01

        # @param paths [Enumerable<String>] absolute
        # @param stat [#call] `(path) -> File::Stat`
        # @return [Stamps]
        def self.take(paths, stat)
          asked_at = Time.now
          new(asked_at, paths.to_h { [_1, Stamp.of(_1, stat)] })
        end

        # @param asked_at [Time] taken before any directory is stamped
        # @param by_path [Hash{String => Stamp, nil}]
        # @param entries [Hash{String => Stamp, nil}] each stamped by {Stamp.entry}
        def initialize(asked_at, by_path, entries = {})
          @asked_at = asked_at.dup.freeze
          @by_path = by_path.freeze
          @entries = entries.freeze
          freeze
        end

        # @param path [String]
        # @param now [Stamps] the current ask's
        # @return [Boolean] whether the directory is as this ask found it, and this ask could tell
        def settled?(path, now) = vouches?(@by_path[path], now.stamp(path))

        # @param stat [#call] stamps each directory and entry again
        # @return [Boolean] whether every directory, and every entry such as the index, is as this ask found it,
        #   and this ask could tell
        def all_settled?(stat)
          @entries.all? { |path, stamp| vouches?(stamp, Stamp.entry(path, stat)) } &&
            @by_path.all? { |path, stamp| vouches?(stamp, Stamp.of(path, stat)) }
        end

        # @param path [String]
        # @return [Stamp, nil]
        def stamp(path) = @by_path[path]

        private

        def vouches?(stamp, now) = !stamp.nil? && stamp == now && !racy?(stamp)

        def racy?(stamp)
          changed_at = stamp.changed_at
          !changed_at.nil? && @asked_at - changed_at < (changed_at.nsec.zero? ? COARSE_TICK : FINE_TICK)
        end
      end
      private_constant :Stamps

      # A link's target is part of it: replacing a link often reuses its inode.
      Identity = Data.define(:dev, :ino, :link, :target, :dir) do
        def self.of(path)
          stat = File.lstat(path)
          new(stat.dev, stat.ino, stat.symlink?, stat.symlink? ? target(path) : nil, stat.directory?)
        rescue SystemCallError
          nil
        end

        def self.target(path)
          File.realpath(path)
        rescue SystemCallError
          :dangling
        end
      end
      private_constant :Identity

      # Only a link or a name sharing the path's basename can resolve to it,
      # so few names pay a realpath.
      class Landings
        def initialize(names, identities, root)
          @links = names.select { identities[_1]&.link }
          @by_basename = names.group_by { File.basename(_1) }
          @root = root
        end

        # @param landing [String] a resolved path
        # @return [Array<String>] the names that resolve to it
        def of(landing)
          (@links | @by_basename.fetch(File.basename(landing), [])).select { lands?(_1, landing) }
        end

        private

        def lands?(name, landing)
          File.realpath(name, @root).b == landing.b
        rescue SystemCallError
          false
        end
      end
      private_constant :Landings

      # git lists a nested repo, a submodule and a link to a directory each as 1
      # leaf, so the names beneath one are read off the disk, under the leaf's
      # own spelling, since that is the name a command reads them by.
      #
      # A link is a way down only where the policy marks its spelling and its
      # landing's real path apart, since only then can a name through the link
      # judge unlike the same file by its real name, which the listing or a
      # walk already reaches. A mark only the spelling has is a rule reading
      # the link's route. The 2nd way is an exemption only the landing's real
      # path carries, which a name through the link escapes, so it judges by
      # the rule the exemption lifts. A landing is walked once per mark it
      # gains, which bounds the walks and ends every loop.
      class Beneath
        GIT_DIR = ".git"
        SEPARATOR = File::SEPARATOR
        # Its own mark, so a listed directory is walked once by its real name.
        LISTED = :listed

        Walk = Data.define(:spelling, :real)

        # A walk is reused only while every directory it read is settled, every
        # link it met resolves the same, and each walk it ceded is still taken.
        Leaf = Data.define(:identity, :found, :links, :walks, :ceded, :pruned, :configs, :stamps)

        # What one listed name's walk gathers, frozen into a {Leaf} once it ends.
        class Gathering
          # @param identity [Identity] the listed name's
          # @param stat [#call]
          def initialize(identity, stat)
            @identity = identity
            @stat = stat
            @asked_at = Time.now
            @found = {}
            @links = {}
            @walks = []
            @ceded = []
            @pruned = []
            @configs = []
            @stamps = {}
          end

          # @return [void]
          def found(name, identity)
            @found[name] = identity
          end

          # @param keys [Array<Array>] landing and mark pairs this walk took
          # @param ceded [Array<Array>] the pairs an earlier walk had taken
          # @return [void]
          def took(keys, ceded)
            @walks.concat(keys)
            @ceded.concat(ceded)
          end

          # @param dir [String] a directory the walk reads, stamped before its entries are
          # @return [void]
          def reading(dir)
            @stamps[dir] = Stamp.of(dir, @stat)
          end

          # @return [String] the spelling, once a link at it is noted by its real path
          def noting_link(spelled, path, identity)
            @links[spelled] = path if identity&.link
            spelled
          end

          # @return [void]
          def prune(real)
            @pruned << real
          end

          # @param git_dir [String] a `.git` directory the walk does not enter
          # @return [void]
          def git_dir(git_dir)
            @configs << File.join(git_dir, "config")
          end

          # @return [Leaf] deeply frozen
          def leaf
            Ractor.make_shareable(Leaf.new(identity: @identity, found: @found, links: @links, walks: @walks,
                                           ceded: @ceded, pruned: @pruned, configs: @configs,
                                           stamps: Stamps.new(@asked_at, @stamps)))
          end
        end
        private_constant :Gathering

        # @param root [String] the project root
        # @param policy [#marks] see {Sensitivity#marks}
        # @param leaves [Hash{String => Leaf}] the last ask's, by listed name
        # @param stat [#call] how a directory the walk reads is stamped
        # @param deadline [Deadline, Deadline::None] asked once per file the walk visits
        def initialize(root, policy, leaves, stat, deadline: Deadline::None)
          @root = root
          @policy = policy
          @stat = stat
          @deadline = deadline
          @before = leaves
          @leaves = {}
          @walked = Set.new
          @pruned = []
          @configs = []
        end

        # @return [Array<String>] each directory the walk did not enter for lying below a pruned one, by real path
        attr_reader :pruned

        # @return [Array<String>] the `config` beside each `.git` directory the walk did not enter, as found
        attr_reader :configs

        # @return [Hash{String => Leaf}] each listed name walked or reused, for the next ask
        attr_reader :leaves

        # @param identities [Hash{String => Identity, nil}] by listed name
        # @return [Hash{String => Identity, nil}] each name, followed by every file beneath it when it is a directory
        def with(identities)
          identities.each_with_object({}) do |(name, identity), all|
            all[name] = identity
            all.merge!(beneath(name, identity)) if identity&.dir || identity&.link
          end
        end

        private

        def beneath(name, identity)
          leaf = reused(name, identity) || walked(name, identity)
          @leaves[name] = leaf if leaf
          leaf ? leaf.found : {}
        end

        def reused(name, identity)
          leaf = @before[name]
          return unless leaf && leaf.identity == identity && current?(leaf)

          @walked.merge(leaf.walks)
          @pruned.concat(leaf.pruned)
          @configs.concat(leaf.configs)
          leaf
        end

        # Links are re-resolved, as a listed one is, since a chain moves no directory this walk read.
        def current?(leaf)
          leaf.walks.none? { @walked.include?(_1) } && (leaf.ceded - leaf.walks).all? { @walked.include?(_1) } &&
            leaf.stamps.all_settled?(@stat) && leaf.links.all? { |name, real| Identity.of(real) == leaf.found[name] }
        end

        def walked(name, identity)
          gathering = Gathering.new(identity, @stat)
          first = start(name.chomp(SEPARATOR), identity, gathering)
          return unless first

          walk(first, gathering)
          gathering.leaf
        end

        def real_root = @real_root ||= File.realpath(@root).b

        # A worklist rather than recursion, so no depth of tree runs out of stack.
        def walk(first, gathering)
          pending = [first]
          until pending.empty?
            each_file(pending.pop, gathering) do |name, identity|
              gathering.found(name, identity)
              pending.concat([start(name, identity, gathering)].compact)
            end
          end
        end

        def start(spelling, identity, gathering)
          real = landing(spelling, identity)
          return nil unless real && walkable?(spelling, real)

          gained = identity.link ? gained(spelling, relative(real)) : [LISTED]
          fresh = gained.select { @walked.add?([real, _1]) }
          gathering.took(fresh.map { [real, _1] }, (gained - fresh).map { [real, _1] })
          fresh.empty? ? nil : Walk.new(spelling:, real:)
        rescue SystemCallError, EncodingError
          nil
        end

        # An unreadable side is gained wherever it is, so 2 never cancel.
        def gained(spelling, real)
          spelled = ask(:marks, spelling)
          own = ask(:marks, real)
          (spelled - own) | (ask(:lifts, real) - ask(:lifts, spelling)) | ((spelled | own) & Sensitivity::UNREADABLE_MARKS)
        end

        def ask(question, name) = @policy.public_send(question, File.join(@root, name))

        def landing(spelling, identity)
          if identity&.dir
            File.realpath(spelling, @root).b
          elsif identity&.link && identity.target.is_a?(String) && File.directory?(identity.target)
            identity.target.b
          end
        end

        def walkable?(spelling, real) = inside_root?(real) && !pruned?(spelling) && !pruned?(relative(real))

        def inside_root?(real) = Landing.under?(real, real_root)

        def relative(real) = real.delete_prefix(real_root).delete_prefix(SEPARATOR)

        # Find reads with lstat, so a link beneath is a name here and {#start}
        # decides whether it is a way down. Its paths keep the bytes of `top`.
        def each_file(walking, gathering, &)
          top = walking.real
          gathering.reading(top)
          Find.find(top) do |path|
            @deadline.pass!
            rest = path.byteslice(top.bytesize..)
            visit(walking, path, rest, gathering, &) unless rest.empty?
          end
        end

        # A `.git` that is a link is a name like any other, which judge reads by.
        def visit(walking, path, rest, gathering)
          identity = Identity.of(path)
          spelled = "#{walking.spelling}#{rest}"
          return yield(gathering.noting_link(spelled, path, identity), identity) unless identity&.dir

          return git_dir(path, gathering) if File.basename(rest) == GIT_DIR
          return gathering.reading(path) unless pruned?(spelled) || pruned?(relative(path.b))

          prune(path.b, gathering)
        end

        def git_dir(path, gathering)
          @configs << File.join(path, "config")
          gathering.git_dir(path)
          Find.prune
        end

        def prune(real, gathering)
          @pruned << real
          gathering.prune(real)
          Find.prune
        end

        def pruned?(name) = name.b.split(SEPARATOR)[0...-1].any? { PRUNED.include?(_1) }
      end
      private_constant :Beneath

      # A listing kept while nothing that could change it moved. With no `--exclude-standard`, no ignore file
      # bears on it: only a name added, removed or renamed, which moves its directory, or a rewritten index.
      # Every directory is stamped, not only those holding a listed name, since an empty one made by 1 call
      # can receive a `.env` from the next. Beneath a directory the last listing named as 1 leaf, a nested
      # repo or a submodule, only the leaf itself is: {Beneath} walks and stamps the rest. A repo can become
      # 1 or stop being 1 with no stamp here moving, so a listing is kept only while each directory the walk
      # stopped at or found a `.git` in is a leaf of it; the root's own repo is stamped where git judges it.
      class Kept
        # Never listed, so nothing beneath them is stamped.
        UNLISTED = [".", "..", Beneath::GIT_DIR, *PRUNED_WHOLE].freeze
        # What git reads to judge the root a repository and its work tree; each moves when a call breaks, mends
        # or reconfigures it in place.
        OWN_GIT = %w[HEAD config objects refs].freeze
        OWN_GIT_HEAD = "HEAD"
        GITFILE = /\Agitdir: (.+)$/

        # Kept apart from the stamps because only the listing that follows can say whether each is a leaf.
        Taken = Data.define(:stamps, :repos)

        # Each directory is stamped before its entries are read, so one made after its parent was read moves the
        # parent; taken before git lists, so a move while it lists shows at the next ask.
        #
        # @param root [String] absolute, as bytes
        # @param index [String] the index git's tracked half is read from
        # @param stat [#call]
        # @param leaves [Set<String>] the last listing's names
        # @return [Taken]
        def self.take(root, index, stat, leaves)
          asked_at = Time.now
          entries = own_git(root, index, stat)
          dirs = {}
          repos = []
          pending = [root]
          until pending.empty?
            dir = pending.pop
            dirs[dir] = Stamp.of(dir, stat)
            pending.concat(entered(dir, root, leaves, repos))
          end
          Taken.new(Stamps.new(asked_at, dirs, entries), repos.freeze)
        end

        # @return [Array<String>] the directories to stamp beneath `dir`; `dir` joins `repos` where it is a leaf
        #   or holds a `.git`
        def self.entered(dir, root, leaves, repos)
          name = dir.byteslice((root.bytesize + 1)..).to_s
          leaf = leaf?(name, leaves)
          subdirs, git = leaf ? [[], false] : below(dir, root)
          repos << name if leaf || (git && dir != root)
          subdirs
        end

        # @return [Hash{String => Stamp, nil}] the index and the root's own repository, stamped
        def self.own_git(root, index, stat)
          git = File.join(root, Beneath::GIT_DIR)
          [index, git, *own_git_paths(root, git)].to_h { [_1, Stamp.entry(_1, stat)] }
        end

        # A `.git` file names the real git dir, as a linked worktree's does, and its HEAD is what git judges.
        def self.own_git_paths(root, git)
          return OWN_GIT.map { File.join(git, _1) } if File.directory?(git)

          gitdir = gitfile_target(root, git)
          gitdir ? [File.join(gitdir, OWN_GIT_HEAD)] : []
        end

        def self.gitfile_target(root, git)
          File.binread(git)[GITFILE, 1]&.then { File.expand_path(_1.strip, root) }
        rescue SystemCallError
          nil
        end

        # git lists an untracked nested repo with a trailing separator, and a submodule without one.
        def self.leaf?(name, leaves) = leaves.include?(name) || leaves.include?("#{name}#{File::SEPARATOR}")

        # Below a pruned directory's top level nothing is listed, and git lists no link's contents. A `.git` file
        # names its repository elsewhere, so a `.git` of any kind counts.
        #
        # @return [Array(Array<String>, Boolean)] the directories beneath to stamp, and whether a `.git` is there
        def self.below(dir, root)
          pruned = dir != root && PRUNED.include?(File.basename(dir))
          found = Dir.glob(pruned ? [Beneath::GIT_DIR] : ["*/", Beneath::GIT_DIR], File::FNM_DOTMATCH, base: dir)
          subdirs = found.filter_map do |entry|
            name = entry.b.chomp(File::SEPARATOR)
            path = File.join(dir, name)
            path if entry.end_with?(File::SEPARATOR) && !UNLISTED.include?(name) && !File.symlink?(path)
          end
          [subdirs, found.include?(Beneath::GIT_DIR)]
        end

        # @return [Array<String>]
        attr_reader :names

        # @param names [Array<String>] as {Listing.names} answered
        # @param taken [Taken] before the listing ran
        def initialize(names, taken)
          @names = names
          @taken = taken
          freeze
        end

        # @param stat [#call]
        # @return [Boolean] whether no directory and not the index moved, and the last ask could tell
        def unmoved?(stat) = @taken.stamps.all_settled?(stat)

        # @param leaves [Set<String>] this listing's names
        # @return [Boolean] whether each directory the walk stopped at or found a `.git` in is a leaf of this listing
        def still_leaves?(leaves) = @taken.repos.all? { Kept.leaf?(_1, leaves) }
      end
      private_constant :Kept

      # One root's listing and the masks judged from it. A failed listing keeps
      # the last masks, since an empty set would unmask everything, and says
      # it was not listed, which is what keeps a related directory unread.
      # The project's own tree walks instead, as its root is read whatever its
      # listing says, so a project git cannot list is masked rather than bared.
      class Tree
        # @param root [String] absolute
        # @param shell_out [#call]
        # @param stat [#call] how a directory read for names is stamped
        # @param whole_pruned [Boolean] whether each directory the prune skips is masked whole
        # @param walks_unlisted [Boolean] whether the root's entries stand in for a listing git did not answer
        # @param walk_bound [Numeric, nil] for a related tree, seconds a walk may take where git says it is no
        #   repository; nil walks only where `walks_unlisted` says, unbounded
        # @param clock [#call] what the walk bound is read on
        def initialize(root, shell_out, stat:, whole_pruned: false, walks_unlisted: false, walk_bound: nil,
                       clock: RunClock::MONOTONIC)
          # Bytes, as git lists a name and Linux holds one, so a name and the root always join.
          @root = root.b
          @shell_out = shell_out
          @stat = stat
          @whole_pruned = whole_pruned
          @walks_unlisted = walks_unlisted
          @walk_bound = walk_bound
          @clock = clock
          @walk_listed = false
          @state = blank_state
          @pruned = []
          @beneath_pruned = []
          @links = {}
          @read = nil
          @current = nil
          @listed = false
        end

        # @return [String]
        def root = outward(@root)

        # @return [Boolean] whether the last listing answered
        def listed? = @listed

        # @return [String, nil] why this tree is refused for the session; nil when it is not
        attr_reader :refusal

        # @return [void]
        def unlist
          @listed = false
        end

        # The policy is read only once the listing answered, and before the
        # walk, which asks it which directory names a rule matches. An ask
        # reuses the last masks while the policy and the directory stamps are
        # unchanged, since a name cannot be added or swapped without moving one.
        #
        # A related tree that raises part way is refused rather than left listed with masks it never finished.
        #
        # @param policy [#call]
        # @return [Sensitivity::Policy, nil] the policy read, or nil when the listing failed or was refused
        def refresh(policy)
          @refusal ? nil : relisted(policy)
        rescue Overrun
          refuse("its walk took longer than #{@walk_bound}s")
        rescue Async::TimeoutError
          raise
        rescue StandardError => e
          raise unless @walk_bound

          # The class alone: a message can quote a name that is not UTF-8, and this reason reaches the journal.
          refuse("its #{@walk_listed ? "walk" : "listing"} failed: #{e.class}")
        end

        # @return [Array<Sensitivity::Policy::Mask>] resolved paths that exist now, in listing order
        def current
          @current ||= built
        end

        # @param path [String]
        # @return [Array<String>] the listed names that landed on it
        def landed_on(path) = @state.masks.filter_map { |name, mask| outward(name) if mask.path.b == path.b }

        private

        # Listed only once every mask is settled, so a raise part way leaves it unlisted.
        def relisted(policy)
          @listed = false
          listed = listing
          pruned = whole_masks
          return if listed.nil? || pruned.nil?

          read = policy.call
          unchanged = reusable?(read, listed)
          advance(listed, read) unless unchanged
          settle_pruned(@whole_pruned ? [*pruned, *@beneath_pruned] : [], !unchanged)
          @listed = true
          read
        end

        # Held as bytes, handed out in the filesystem's encoding, which is what
        # every caller compares a path in.
        def outward(bytes) = bytes.dup.force_encoding(FILESYSTEM).freeze

        def blank_state = State.new(identities: {}, masks: {}, stamps: Stamps.new(Time.at(0), {}), leaves: {})

        def built
          [*@state.masks.values, *@pruned].uniq(&:path).select { File.exist?(_1.path) }
                                          .map { _1.with(path: outward(_1.path)) }.freeze
        end

        # Another policy judges every name afresh, so what was classified under the last is dropped.
        def advance(listed, read)
          @state = blank_state unless read.equal?(@read)
          deadline = bounded_deadline
          beneath = Beneath.new(@root, read, @state.leaves, @stat, deadline:)
          restated = restated(listed, read, beneath, deadline)
          deadline.pass!
          @state = restated
          @names = listed
          @beneath_pruned = @whole_pruned ? [*beneath.pruned.filter_map { pruned_mask(_1) }, *configs(beneath)] : []
          @links = @state.identities.select { |_, identity| identity&.link }
          @read = read
        end

        def settle_pruned(pruned, moved)
          @current = nil if moved || pruned != @pruned
          @pruned = pruned
        end

        # A link is looked at again, since a chain can move without any directory this tree read. A changed
        # listing is never reused: an empty one stamps no directory, so no stamp would move for a name it gains.
        def reusable?(read, listed)
          read.equal?(@read) && listed == @names && @state.stamps.all_settled?(@stat) &&
            @state.leaves.each_value.all? { settled?(_1) } &&
            @links.all? { |name, identity| Identity.of(File.join(@root, name)) == identity }
        end

        def settled?(leaf)
          leaf.stamps.all_settled?(@stat) && leaf.links.all? { |name, real| Identity.of(real) == leaf.found[name] }
        end

        def restated(listed, policy, beneath, deadline)
          parents = listed.to_h { [_1, File.dirname(_1)] }
          stamps = stamped(parents.values.uniq)
          identities = beneath.with(identified(parents, stamps))
          State.new(identities: identities.freeze, masks: remasked(policy, identities, deadline), stamps:,
                    leaves: beneath.leaves.freeze)
        end

        def remasked(policy, identities, deadline)
          changed = identities.keys.reject { @state.identities.key?(_1) && @state.identities[_1] == identities[_1] }
          kept = @state.masks.slice(*identities.keys).except(*changed)
          kept.merge(judged(policy, changed, identities, deadline)).freeze
        end

        def stamped(dirs) = Stamps.take(dirs.map { File.join(@root, _1) }, @stat)

        def identified(parents, stamps)
          settled = parents.values.uniq.select { @state.stamps.settled?(File.join(@root, _1), stamps) }.to_set
          parents.to_h { |name, dir| [name, (vouched(name) if settled.include?(dir)) || identity(name)] }
        end

        def identity(name) = Identity.of(File.join(@root, name))

        # A link is re-resolved every ask, since a chain can be retargeted
        # outside the root without moving any directory this tree reads.
        def vouched(name)
          known = @state.identities[name]
          known unless known.nil? || known.link
        end

        # Sliced only where a deadline bounds the walk, since each classify call resolves its directories afresh.
        def judged(policy, names, identities, deadline)
          return {} if names.empty?

          landings = Landings.new(names, identities, @root)
          slices = bounded? ? names.each_slice(CLASSIFY_SLICE) : [names]
          slices.each_with_object({}) do |slice, by_name|
            deadline.pass!
            policy.mask_paths(slice, cwd: @root).each { |mask| landings.of(mask.path).each { by_name[_1] = mask } }
          end
        end

        def listing = @kept&.unmoved?(@stat) ? @kept.names : listed_afresh

        # A related tree walks only where git answered that it is no repository: a timed-out listing stays unlisted.
        def listed_afresh
          @below_prunes = nil
          index = index_path
          taken = Kept.take(@root, index, @stat, @leaves || Set.new) if index
          shell = Listing.listed(@root, @shell_out)
          names = Listing.names(shell)
          keep(names, taken)
          @walk_listed = names.nil? && (@walks_unlisted || (!@walk_bound.nil? && !shell.nil?))
          names || (entries if @walk_listed)
        end

        # A walk that stopped at a leaf this listing no longer names entered too little, and one that entered a
        # repo this listing does not name as 1 leaf cannot see it become one, so the next ask lists either way.
        def keep(names, taken)
          @leaves = (names || []).to_set
          kept = Kept.new(names, taken) if names && taken
          @kept = (kept if kept&.still_leaves?(@leaves))
        end

        # Asked again once the root moved, as a `.git` made, removed or replaced there moves it.
        def index_path
          @index = asked_index unless @index_asked&.all_settled?(@stat)
          @index
        end

        def asked_index
          @index_asked = Stamps.take([@root], @stat)
          shell = git("rev-parse", "--git-path", "index")
          File.expand_path(shell.stdout.b.chomp, @root) if Shell::Out.ok?(shell)
        rescue Shell::Out::Timeout, SystemCallError
          nil
        end

        def bounded? = @walk_listed && !@walk_bound.nil?

        def bounded_deadline = bounded? ? Deadline.after(@walk_bound, @clock) : Deadline::None

        # Masked whole because no listing names what is inside: git's pruned dirs, or the top-level tooling
        # dirs a walk skips, and the root's own `.git/config`, which git never lists and whose remote URL can
        # carry a token. Nil when git did not answer for its pruned dirs, so the tree stays unlisted.
        def whole_masks
          return [] unless @whole_pruned

          pruned = @walk_listed ? top_tooling : pruned_dirs
          pruned && [*pruned, *config_mask(File.join(@root, Beneath::GIT_DIR, "config"))]
        end

        def top_tooling = PRUNED_WHOLE.filter_map { pruned_mask(File.join(@root, _1)) }

        def configs(beneath) = beneath.configs.filter_map { config_mask(_1) }

        def config_mask(path)
          real = File.realpath(path).b
          return unless File.file?(real) && Landing.under?(real, File.realpath(@root).b)

          Sensitivity::Policy::Mask.new(path: real.freeze, reason: GIT_CONFIG_REASON)
        rescue SystemCallError
          nil
        end

        # Kept for the session: a walk retried on every ask would cost each call the bound.
        def refuse(reason)
          @listed = false
          @refusal = reason.freeze
          nil
        end

        # {Beneath} walks each directory among them, as it walks a nested repo git lists as 1 leaf.
        def entries
          Dir.children(@root).reject { _1 == Beneath::GIT_DIR || PRUNED_WHOLE.include?(_1) }.sort.map(&:b)
        rescue SystemCallError
          nil
        end

        # git lists what lies below a pruned directory's top as the directories
        # it would walk, each masked whole at the level below the prune.
        def pruned_dirs
          @below_prunes ||= listed_below_prunes
          @below_prunes&.filter_map { pruned_mask(File.join(@root, _1)) }
        end

        # Kept with the listing, since a directory made below a prune moves the prune's own stamp.
        def listed_below_prunes
          shell = git("ls-files", "-z", "-co", "--directory", "--", *PRUNES)
          shell.stdout.b.split("\0").filter_map { below_prune(_1) }.uniq if Shell::Out.ok?(shell)
        rescue Shell::Out::Timeout, SystemCallError
          nil
        end

        def below_prune(name)
          segments = name.chomp(File::SEPARATOR).split(File::SEPARATOR)
          index = segments[0...-1].index { PRUNED.include?(_1) }
          segments[0..(index + 1)].join(File::SEPARATOR) if index
        end

        # Only a directory still inside the root, by its real path, which bwrap needs.
        def pruned_mask(path)
          real = File.realpath(path).b
          return unless File.directory?(real) && Landing.under?(real, File.realpath(@root).b)

          Sensitivity::Policy::Mask.new(path: real.freeze, reason: PRUNED_REASON)
        rescue SystemCallError
          nil
        end

        def git(*) = Listing.git(@root, @shell_out, *)
      end
      private_constant :Tree
    end
  end
end
