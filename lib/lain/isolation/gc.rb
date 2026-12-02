# frozen_string_literal: true

require "tmpdir"

module Lain
  module Isolation
    # Reaps what lain's workers leave behind once their work is safe
    # elsewhere: checkouts under lain's own worktree root, anchors under
    # `refs/lain/worker/`, and working branches lain created and marked under
    # {WorkingBranch::OWNED}. Nothing else is ever enumerated, and {Repo}
    # refuses to delete any other ref, so the scope is a refusal rather than a
    # convention. Nothing is ever pushed.
    #
    # SAFE ELSEWHERE MEANS A LOCAL BRANCH REACHES IT. Reached from the trunk,
    # the work landed; reached from any other branch, it folded into that
    # branch. A checkout or anchor nothing reaches is the only place its work
    # lives, so it is kept. An anchor only an issue branch reaches is kept
    # too: `lain epic land` admits only an anchored commit, so the anchor stays
    # until the epic branch or the trunk holds the work.
    #
    # A CHECKOUT STILL WHERE IT WAS CUT HAS NOT LANDED. Cut at the trunk's
    # tip, its HEAD is reached from the trunk the moment it exists, which says
    # nothing of whether anyone is done with it. While young it is kept; once
    # expired it goes, holding nothing a branch does not. A lease whose process
    # has exited does say: nobody is using that checkout, so it goes at once. A
    # subprocess that outlived it may still be in there, but any file it left
    # untracked keeps the tree, so what goes is only what a branch holds.
    #
    # A LIVE LEASE IS NEVER TOUCHED. Liveness is read off the checkout's own
    # `LeaseLock`, never off a journal, which a run may not have kept. A lock
    # lain cannot parse, or one taken on another host, is kept too.
    #
    # EXPIRY NEVER LOSES WORK. A checkout past `retain_days` goes only after its
    # committed HEAD and, when the tree is dirty, a snapshot of its whole
    # working state are both on anchors; the record says `kept` and names them.
    # A young dirty tree is always kept.
    #
    # IGNORED FILES ARE NOT KEPT, by design: a snapshot takes what `git add
    # --all` takes, and ignored files are the ones a project declared
    # regenerable. The keep report says so wherever a snapshot was taken. A
    # tree holding a NESTED REPOSITORY cannot be snapshotted at all, since
    # that repository's objects live in its own `.git`: it is kept on disk and
    # reported, never removed.
    #
    # NOTHING IS UNLOCKED BLINDLY. Between the look and the act another
    # process may have taken the path, so every removal first CLAIMS the lock
    # it judged ({Worktree::Registry#claim}); a lock that changed is left as
    # it now is, and the checkout kept.
    #
    # AN ANCHOR NO BRANCH REACHES IS KEPT INDEFINITELY, the reaper's own expiry
    # anchors and snapshots included. A deliberate limit rather than an
    # oversight: an anchor costs one ref, a lost worker commit cannot be got
    # back, so nothing here ages an anchor out.
    #
    # IDEMPOTENT: every verdict is recomputed from git and the filesystem, and
    # every ref write is a compare-and-swap, so a second run over the same
    # state reaps nothing.
    class Gc
      DAY = 86_400

      # An expired checkout's work could not be put on an anchor, so the
      # checkout stays.
      class Unanchored < Error; end

      # @param repo_root [String] any checkout of the repository
      # @param root [String] lain's worktree root for that repository; nothing
      #   outside it is touched
      # @param retain_days [Integer] how long an unmerged or dirty checkout is kept
      # @param journal [#<<] where each {Telemetry::WorktreeReap} lands
      # @param process_table [LeaseLock::ProcessTable] judges lease locks
      # @param clock [#call] answers now
      # @param trunk [String] the branch whose reach means landed
      # @param shell_out_factory [#call] builds the subprocess runner
      def initialize(repo_root:, root:, retain_days:, journal: Channel::Null.instance,
                     process_table: LeaseLock::ProcessTable.new, clock: -> { Time.now },
                     trunk: WorkingBranch::TRUNK, shell_out_factory: Shell::Out.public_method(:new))
        repo_root = File.expand_path(repo_root)
        clones = Clone::Registry.new(repo_root:, root: File.expand_path(root), shell_out_factory:)
        registry = Registries.new(Worktree::Registry.new(repo_root:, shell_out_factory:), clones)
        repo = Repo.new(WalkedCheckout.of(repo_root, shell_out_factory:), trunk:)
        # In this order: expiring a checkout writes anchors, which the anchor
        # pass then reports on in the same run, and removing a clone drops its pin.
        @passes = [Checkouts.new(registry:, repo:, root:, table: process_table, clock:, retain_days:),
                   Anchors.new(repo:), Branches.new(repo:, registry:), Pins.new(repo:, clones:)]
        @journal = journal
      end

      # @return [Array<Telemetry::WorktreeReap>] every reap and keep, in the
      #   order they were decided, each also journaled
      def call = @passes.flat_map(&:call).each { |record| @journal << record }.freeze

      # The two records the reaper writes.
      module Records
        def self.kept(subject, name, reason, anchors = [])
          Telemetry::WorktreeReap.new(action: :kept, subject:, name:, reason:, anchors:)
        end

        def self.reaped(subject, name, reason)
          Telemetry::WorktreeReap.new(action: :reaped, subject:, name:, reason:)
        end

        # git's stderr on one line: a reason is one line of a report.
        def self.flat(text) = text.to_s.lines.map(&:strip).reject(&:empty?).join("; ")
      end

      # The repository, questioned and changed only within the reaper's scope.
      class Repo
        WORKER = Worktree::Handback::Naming::REF_NAMESPACE
        # A spike's whole tip is kept on its branch by design, so reaching it there is not a fold.
        SPIKES = "#{WorkingBranch::SPIKE}/".freeze

        def initialize(git, trunk:)
          @git = git
          @trunk = trunk
        end

        attr_reader :trunk

        # @return [Array<Array(String, String)>] each ref under `prefix` and its commit
        def refs(prefix)
          @git.out("for-each-ref", "--format=%(refname) %(objectname)", "#{prefix}/").split("\n").map(&:split)
        end

        # @return [String, nil] the commit `ref` names, or nil for none
        def tip(ref) = @git.target(ref)

        # A shared clone's commit is in its own store until fetched here.
        # @raise [Unanchored] when the commit cannot be fetched
        def fold(source, commit) = @git.fold_in!(source, commit, error: Unanchored)

        # Against the branch by its full name: a tag of the trunk's name would
        # otherwise win git's disambiguation.
        def merged?(commit) = @git.ancestor?(commit, "refs/heads/#{trunk}")

        # @return [String] "landed on <trunk>", "folded into <branches>", or ""
        #   when no local branch reaches `commit`
        def landing(commit) = verdict(reaching(commit))

        # @return [Array<String>] every local branch whose tip reaches
        #   `commit`, without `refs/heads/`
        # @raise [Checkout::Failed] when git cannot answer for a commit it does hold
        def reaching(commit)
          return [] unless held?(commit)

          @git.out("for-each-ref", "--format=%(refname)", "--contains", commit, "refs/heads/")
              .split("\n").map { |ref| ref.delete_prefix("refs/heads/") }
        end

        # A shared clone's commit is in its own store until fetched, so nothing
        # here reaches it; `--contains` exits 129 for that and for much else.
        def held?(commit) = Shell::Out.ok?(@git.run("cat-file", "-e", "#{commit}^{commit}"))

        # @param names [Array<String>] branches reaching one commit
        # @return [String] what {#landing} says of a commit those branches reach
        def verdict(names)
          return "landed on #{trunk}" if names.include?(trunk)

          spikes, others = names.partition { _1.start_with?(SPIKES) }
          return "folded into #{others.join(", ")}" unless others.empty?

          spikes.empty? ? "" : "kept whole on #{spikes.join(", ")}, apart from the spike's landing"
        end

        # Compare-and-swapped against `held`, so a ref that moved while the
        # reaper looked is left where it now is.
        # A command, not a query: the boolean is only so a caller can tell a
        # lost swap from a delete, which PredicateMethod misreads as a name.
        # @return [Boolean] whether the ref was deleted
        def delete(ref, held) # rubocop:disable Naming/PredicateMethod
          scoped!(ref)
          Shell::Out.ok?(@git.run("update-ref", "-d", ref, held))
        end

        # Created against "must not exist"; a ref already on `commit` is the
        # same anchor written by an earlier run.
        # @raise [Unanchored] when `ref` does not end up holding `commit`
        def anchor(ref, commit, reason:)
          scoped!(ref)
          return if Shell::Out.ok?(@git.update_ref(ref, commit, "", reason:)) || @git.target(ref) == commit

          raise Unanchored, "#{ref} could not be written"
        end

        private

        def scoped!(ref)
          return if ref.start_with?("refs/lain/") || owned?(ref)

          # A delete aimed at a ref outside what lain created. Raised, never
          # rescued: reaching it is a defect in the reaper, not a state to report.
          raise Error, "lain's reaper deletes only refs under refs/lain/ and branches lain marked, not #{ref}"
        end

        def owned?(ref)
          name = ref.delete_prefix("refs/heads/")
          ref.start_with?("refs/heads/") && name != trunk && !tip("#{WorkingBranch::OWNED}/#{name}").nil?
        end
      end

      # A commit of a checkout's whole working state, tracked and untracked,
      # built through a temporary index: neither the checkout's own index nor
      # the repository's shared stash stack is touched.
      class Snapshot
        # lain made the commit, so lain is its author; a user's identity may
        # also simply be unset where the reaper runs.
        IDENTITY = { "GIT_AUTHOR_NAME" => "lain", "GIT_AUTHOR_EMAIL" => "lain@localhost",
                     "GIT_COMMITTER_NAME" => "lain", "GIT_COMMITTER_EMAIL" => "lain@localhost" }.freeze

        MESSAGE = "lain gc: the uncommitted state of an expired worker checkout"

        STAGED = "lain gc: the staged state of an expired worker checkout"

        # @param dir [String] the checkout
        # @param git [Checkout] how lain runs git there
        def initialize(dir, git:)
          @dir = dir
          @git = git
        end

        # The working state's first parent is HEAD and its second is the
        # checkout's own index, committed as it stands, so content staged and
        # then changed again in the working copy survives too.
        # @return [String] the snapshot commit
        # @raise [Unanchored] when any step fails, or the tree holds a nested repository
        def commit
          staged = staged_commit
          Dir.mktmpdir("lain-gc-index") do |tmp|
            env = IDENTITY.merge("GIT_INDEX_FILE" => File.join(tmp, "index"))
            step(env, "read-tree", "HEAD")
            refuse_nested(env)
            step(env, "add", "--all")
            refuse_nested(env)
            step(env, "commit-tree", step(env, "write-tree"), "-p", "HEAD", "-p", staged, "-m", MESSAGE)
          end
        end

        private

        def staged_commit
          step(IDENTITY, "commit-tree", step(IDENTITY, "write-tree"), "-p", "HEAD", "-m", STAGED)
        end

        # Asked before the add as well as after: `add` runs `git status` inside
        # every populated submodule, under a config the worker wrote. What a
        # nested repository holds is in a `.git` this repository cannot reach,
        # and a submodule's git dir goes with the checkout.
        def refuse_nested(env)
          gitlinks = SealedGit.gitlinks(step(env, "ls-files", "--stage", "-z"))
          nested = gitlinks.select { SealedGit.populated?(@dir, _1) }.map { Utf8.legible(_1) }
          return if nested.empty?

          raise Unanchored, "it holds a nested repository at #{nested.join(", ")}, whose work lives in its own " \
                            ".git and cannot be snapshotted"
        end

        def step(env, *args)
          @git.run!(*args, error: Unanchored, env:) do |shell|
            "git #{args.first} failed in #{@dir}: #{Records.flat(shell.stderr)}"
          end.stdout.strip
        end
      end

      # One checkout's clock: when it stops being young.
      Age = Data.define(:deadline, :now) do
        def expired? = now > deadline

        def to_s = deadline.utc.iso8601
      end

      # Every registered checkout under the root, judged and, where its work is
      # safe or anchored, removed.
      class Checkouts
        ANCHORED = "lain gc: anchored an expired checkout's work"

        CHANGED = "its lock changed while gc ran"

        GONE = "its checkout is gone, so its registration was dropped"

        UNANCHORED = "the commit it stood on cannot be read, so nothing could be anchored"

        IGNORED = "; ignored files are not kept"

        def initialize(registry:, repo:, root:, table:, clock:, retain_days:)
          @registry = registry
          @repo = repo
          @roots = Project::Resolver.spellings(File.expand_path(root), File)
          @table = table
          @clock = clock
          @retain_days = retain_days
        end

        def call
          entries = @registry.entries
          entries.select { |entry| inside?(entry.path) }.map { |entry| judge(entry) } + unlisted(entries)
        rescue Worktree::Registry::Unlisted => e
          [Records.kept(:worktree, @roots.first, "worktree listing failed: #{Records.flat(e.message)}")]
        end

        private

        # A tree whose admin dir is gone, or names another tree, is one git does not list, so nothing else would
        # tell a human it is there.
        def unlisted(entries)
          listed = entries.flat_map { |entry| Project::Resolver.spellings(entry.path, File) }
          Worktree::Registration.under(@roots.first)
                                .reject { |tree| listed.intersect?(Project::Resolver.spellings(tree.path, File)) }
                                .select { |tree| File.exist?(tree.path) && !tree.refusal.empty? }
                                .map { |tree| Records.kept(:worktree, tree.path, unanchorable(tree)) }
        end

        def unanchorable(tree)
          tree.recorded_head.empty? ? "#{UNANCHORED}; #{tree.refusal}" : tree.refusal
        end

        def inside?(path)
          Project::Resolver.spellings(path, File).any? do |spelling|
            # The root is a container, not a lease.
            @roots.any? { |root| spelling != root && Landing.under?(spelling, root) }
          end
        end

        def judge(entry)
          settled(entry)
        rescue Checkout::Failed => e
          Records.kept(:worktree, entry.path, "git failed while it was judged: #{Records.flat(e.message)}")
        end

        def settled(entry)
          reason = holding(entry)
          return Records.kept(:worktree, entry.path, reason) unless reason.empty?
          return vanished(entry) unless File.directory?(entry.path)

          settle(entry, age(entry))
        end

        # An interrupted claim first: it leaves a tree reading as unlocked
        # whatever held it before.
        # @return [String] why something else holds the checkout, or "" when nothing does
        def holding(entry)
          interrupted = @registry.interrupted(entry.path)
          return interrupted unless interrupted.empty?

          entry.lock.held?(@table) ? entry.lock.why(@table) : ""
        end

        def age(entry)
          Age.new(deadline: entry.lock.aged_from(@registry.cut_at(entry.path, @clock)) + (@retain_days * DAY),
                  now: @clock.call)
        end

        def settle(entry, age)
          dirty = @registry.uncommitted?(entry.path)
          landing = @repo.landing(entry.head)
          return expire(entry, dirty:, landing:) if age.expired? && (dirty || landing.empty?)
          return Records.kept(:worktree, entry.path, "uncommitted changes; retained until #{age}") if dirty
          return Records.kept(:worktree, entry.path, "unmerged commits; retained until #{age}") if landing.empty?
          return reap(entry, landing) if moved?(entry)
          return reap(entry, "#{entry.lock.why(@table)}; clean, and a branch reaches its HEAD") if abandoned?(entry)

          unmoved(entry, age)
        end

        def abandoned?(entry) = entry.lock.abandoned?(@table)

        # The branch pass's "nothing has landed on it since lain created or last
        # moved it", for a checkout: `worktree add` opens the checkout's HEAD reflog at
        # the commit it cut, and every move of HEAD since appends to it. Only
        # an entry naming another commit proves a move; a reflog that is gone
        # or unreadable proves nothing, and what gc cannot judge it keeps,
        # which `retain_days` still bounds.
        def moved?(entry)
          shell = @registry.checkout(entry.path).run("reflog", "show", "--format=%H", "HEAD")
          Shell::Out.ok?(shell) && shell.stdout.split("\n").any? { |commit| commit != entry.head }
        end

        def unmoved(entry, age)
          return reap(entry, "expired after #{@retain_days} days with nothing landed since it was cut") if age.expired?

          Records.kept(:worktree, entry.path, "nothing has landed since it was cut; retained until #{age}")
        end

        def expire(entry, dirty:, landing:)
          anchors = unreached(entry, dirty:, landing:).map { |kind, commit| anchor(entry.path, kind, commit) }
          refusal = remove(entry)
          Records.kept(:worktree, entry.path, refusal.empty? ? expired(anchors, dirty) : refusal, anchors)
        rescue Unanchored => e
          Records.kept(:worktree, entry.path, "expired, but left on disk: #{e.message}")
        end

        # @return [Hash{String=>String}] each kind of work only this checkout
        #   holds, and the commit that holds it
        def unreached(entry, dirty:, landing:)
          { "head" => (entry.head if landing.empty?), "snapshot" => (snapshot(entry.path) if dirty) }.compact
        end

        def snapshot(path) = Snapshot.new(path, git: @registry.checkout(path)).commit

        # Named for the checkout, the kind of work and the commit, so a rerun
        # over the same checkout names the same ref rather than a second one.
        def anchor(path, kind, commit)
          @repo.fold(path, commit)

          Worktree::Handback::Naming.new("gc #{File.basename(path)} #{kind} #{commit}").ref
                                    .tap { |ref| @repo.anchor(ref, commit, reason: ANCHORED) }
        end

        def expired(anchors, dirty)
          "expired after #{@retain_days} days; its work is kept on #{anchors.join(", ")}#{IGNORED if dirty}"
        end

        def reap(entry, reason)
          refusal = remove(entry)
          refusal.empty? ? Records.reaped(:worktree, entry.path, reason) : Records.kept(:worktree, entry.path, refusal)
        end

        # Only ever reached for a checkout {#call} found under the root; the
        # guard makes a regression there a refusal rather than a deletion. The
        # lock is claimed against what was judged, never simply unlocked.
        # @return [String] "" once the checkout is gone, or why it was kept
        def remove(entry)
          path = entry.path
          raise Error, "lain's reaper removes only checkouts under its own root, not #{path}" unless inside?(path)
          return CHANGED unless @registry.claim(entry)

          shell = @registry.remove(path)
          Shell::Out.ok?(shell) ? "" : "git would not remove it: #{Records.flat(shell.stderr)}"
        end

        # git still records the HEAD of a checkout whose directory is gone, and
        # that record may be all that holds a crashed worker's commit: it is
        # anchored before the registration goes.
        def vanished(entry)
          anchors = held_only_here(entry)
          refusal = remove(entry)
          refusal.empty? ? gone(entry.path, anchors) : Records.kept(:worktree, entry.path, refusal, anchors)
        rescue Unanchored => e
          Records.kept(:worktree, entry.path, "its checkout is gone, but its commit is not anchored: #{e.message}")
        end

        # A lock left with no clone records no HEAD, so there is nothing to anchor.
        def held_only_here(entry)
          head = entry.head
          head.empty? || !@repo.landing(head).empty? ? [] : [anchor(entry.path, "head", head)]
        end

        def gone(path, anchors)
          return Records.reaped(:worktree, path, GONE) if anchors.empty?

          Records.kept(:worktree, path, "#{GONE}; its commit is kept on #{anchors.join(", ")}", anchors)
        end
      end

      # Every worker anchor, deleted once a branch other than an issue branch
      # reaches its commit.
      class Anchors
        # How a kept anchor's reason starts when nothing but the anchor holds
        # its commit, so a report can tell those apart.
        UNREACHED = "no branch reaches"

        def initialize(repo:)
          @repo = repo
        end

        def call = @repo.refs(Repo::WORKER).map { |ref, commit| judge(ref, commit) }

        private

        def judge(ref, commit)
          reaching = @repo.reaching(commit)
          landing = @repo.verdict(reaching.reject { |name| name.start_with?("#{WorkingBranch::ISSUE}/") })
          reason = hold(ref, commit, reaching, landing)
          return Records.kept(:anchor, ref, reason) unless reason.empty?
          return Records.reaped(:anchor, ref, landing) if @repo.delete(ref, commit)

          Records.kept(:anchor, ref, "it moved while gc ran")
        rescue Checkout::Failed => e
          Records.kept(:anchor, ref, "git failed while it was judged: #{Records.flat(e.message)}")
        end

        # @return [String] why the anchor stays, or "" when it may go
        def hold(ref, commit, reaching, landing)
          return "#{UNREACHED} #{commit[0, 12]}" if reaching.empty?

          # A branch a delete lain left unfinished reaches the commit without
          # the work landing: the anchor is the tip's keeper.
          unfinished = WorkingBranch.unfinished_at(ref, commit, repo: @repo)
          return "#{unfinished} still stands at it, a delete lain left unfinished" unless unfinished.empty?

          landing.empty? ? "only #{reaching.join(", ")} reaches it, and an issue branch is not a landing" : ""
        end
      end

      # Every branch lain marked as its own, deleted with its marker once
      # something landed on it and it merged into the trunk.
      class Branches
        def initialize(repo:, registry:)
          @repo = repo
          @registry = registry
        end

        # A branch judged mergeable waits for a fresh listing before it goes:
        # a checkout may have taken it since the first one.
        def call
          entries = @registry.entries
          judged = @repo.refs(WorkingBranch::OWNED).map { |marker, marked| judge(marker, marked, entries) }
          return judged unless judged.any?(Reapable)

          fresh = @registry.entries
          judged.map { |verdict| verdict.is_a?(Reapable) ? settle(verdict, fresh) : verdict }
        rescue Worktree::Registry::Unlisted => e
          @repo.refs(WorkingBranch::OWNED).map { |marker, _| unlisted(marker, e) }
        end

        private

        Reapable = Data.define(:branch, :tip, :marker, :marked)

        # Nothing is deleted on a guess about who has a branch checked out.
        def unlisted(marker, error)
          branch = "refs/heads/#{marker.delete_prefix("#{WorkingBranch::OWNED}/")}"
          Records.kept(:branch, branch, "worktree listing failed: #{Records.flat(error.message)}")
        end

        def judge(marker, marked, entries)
          branch = "refs/heads/#{marker.delete_prefix("#{WorkingBranch::OWNED}/")}"
          tip = @repo.tip(branch)
          return orphaned(marker, marked) if tip.nil?

          reason = hold(branch, tip, marked, entries)
          reason.empty? ? Reapable.new(branch:, tip:, marker:, marked:) : Records.kept(:branch, branch, reason)
        end

        def settle(verdict, entries)
          holders = entries.select { |entry| entry.branch == verdict.branch }.map(&:path)
          return reap(verdict.branch, verdict.tip, verdict.marker, verdict.marked) if holders.empty?

          Records.kept(:branch, verdict.branch, "checked out at #{holders.join(", ")}")
        end

        # The marker holds the SHA the branch was created at, which is the
        # trunk's tip at that moment: a branch still there has had nothing land
        # on it, and "merged" would be true of it trivially.
        # @return [String] why the branch stays, or "" when it may go
        def hold(branch, tip, marked, entries)
          return "it is #{@repo.trunk}, which is never reaped" if branch == "refs/heads/#{@repo.trunk}"
          return "nothing has landed on it since lain created or last moved it" if tip == marked
          return "not merged into #{@repo.trunk}" unless @repo.merged?(tip)

          in_use(branch, entries)
        end

        # A rebase in progress detaches its checkout, so the porcelain names no
        # branch for it, yet finishing the rebase rewrites the branch by name.
        def in_use(branch, entries)
          holders = entries.select { |entry| entry.branch == branch }.map(&:path)
          return "checked out at #{holders.join(", ")}" unless holders.empty?

          rebasers = entries.select { |entry| @registry.rebasing(entry.path) == branch }.map(&:path)
          rebasers.empty? ? "" : "being rebased at #{rebasers.join(", ")}"
        end

        # The branch first, while its marker still licenses the delete.
        def reap(branch, tip, marker, marked)
          return Records.kept(:branch, branch, "it moved while gc ran") unless @repo.delete(branch, tip)

          @repo.delete(marker, marked)
          Records.reaped(:branch, branch, "merged into #{@repo.trunk}")
        end

        def orphaned(marker, marked)
          return Records.reaped(:branch, marker, "its branch no longer exists") if @repo.delete(marker, marked)

          Records.kept(:branch, marker, "it moved while gc ran")
        end
      end

      # Every base pin of this root's clone leases, deleted once its clone is
      # gone: nothing reads that history through it any more. Another root's
      # pins are that root's reaper's.
      class Pins
        GONE = "its clone is gone, so nothing reads the base it pinned"

        def initialize(repo:, clones:)
          @repo = repo
          @clones = clones
        end

        def call = @clones.stale_pins.map { judge(*_1) }

        private

        def judge(ref, held)
          return Records.reaped(:anchor, ref, GONE) if @repo.delete(ref, held)

          Records.kept(:anchor, ref, "it moved while gc ran")
        end
      end
    end
  end
end
