# frozen_string_literal: true

require "tmpdir"

module Lain
  module Forge
    # One approved issue's commit, landed onto its epic's working branch in
    # this repository, and nowhere else: nothing is pushed per issue. The epic
    # reaches the remote once, as one branch and one pull request, through
    # `Forge::Landing`.
    #
    # EVERY CHECK BEFORE ANY MERGE, in this order: the issue is in flight; its
    # plan is approved as it stands now; its implementation gate approved this
    # exact commit; the tests the commit changes sit where the project's
    # layout says; and every path it changes is one the issue allows or the
    # approving answer admitted. The plan is asked again here because an implementation
    # parked before its plan was edited can still be approved from the queue.
    #
    # THE LAYOUT IS READ AT THE WORKER'S COMMIT. The commit's tree is checked
    # out into a scratch directory and the guard runs there, so a class and
    # its test landing together pass, and a test whose class no source in the
    # commit defines is refused: by landing time the class has to exist.
    #
    # RESUMABLE WITHOUT AN INTENT. A merge onto a local branch can be observed
    # afterwards -- the branch holds the commit or it does not -- so a crash
    # between the merge and the transition resumes by asking git.
    class LocalLanding
      IN_FLIGHT = "in_flight"

      # {Telemetry::Handback}'s journal type: the record a landing writes as it merges.
      LANDED = "handback"

      STAGE = "implementation"
      private_constant :STAGE

      class NotInFlight < Error
        include RefusedBeforeActing
      end

      class MisplacedTests < Error
        include RefusedBeforeActing
      end

      class AlreadyOnBranch < Error
        include RefusedBeforeActing
      end

      class OutsideScope < Error
        include RefusedBeforeActing
      end

      # An issue whose commit passed every check, as the worker the queue lands.
      Admission = Data.define(:issue_id, :worker)

      # What one issue's landing came to: the worker's commit, the queue's
      # report, and whether the issue moved to done.
      Landed = Data.define(:issue_id, :sha, :report, :done)

      Result = Data.define(:landed, :verification) do
        def initialize(landed:, verification:) = super(landed: landed.dup.freeze, verification:)
      end

      # @param epic_slug [String] the epic the issue belongs to
      # @param repo_root [String] the parent checkout standing on `base`
      # @param base [Isolation::WorkingBranch] `epic/<slug>`
      # @param signoff [Epic::Signoff] the gate decisions, folded; each issue's
      #   implementation is read off its own partition's `Epic::GateView`
      # @param plan [#call] `call(issue_id)`, raising unless the issue's plan
      #   is approved as it stands now
      # @param scope [#call] `call(issue_id)`, the paths the issue allows, or nil
      #   when it names none, which checks nothing
      # @param progress [#call] answers the epic's {Epic::Progress}, read fresh
      # @param scribe [#issue_moved] {Epic::Scribe}
      # @param queue [#call] {Isolation::LandingQueue}, the only thing that merges
      # @param layout [TestLayout] the project's `tests` layout; {TestLayout::None}
      #   when it declares none, which checks nothing
      # @param landings [#call] answers the journal records landings of this
      #   epic wrote; a commit already on the branch counts as this issue's
      #   landing only when one of them is this issue's merge
      # @param shell_out_factory [#call] builds the subprocess runner
      def initialize(epic_slug:, repo_root:, base:, signoff:, plan:, scope:, progress:, scribe:, queue:,
                     layout: TestLayout::None, landings: -> { [] }, shell_out_factory: Shell::Out.public_method(:new))
        @epic_slug = epic_slug
        @base = base
        @signoff = signoff
        @plan = plan
        @scope = scope
        @progress = progress
        @scribe = scribe
        @queue = queue
        @landings = Landings.new(landings, epic_slug:)
        @commits, @placement, @red = inspecting(File.expand_path(repo_root), layout, base, shell_out_factory)
      end

      # @return [Result]
      def call(issue_id, sha:, ref:, resync: Isolation::LandingQueue::Resync)
        land([admit(issue_id, sha:, ref:)], resync:)
      end

      # @param issue_id [String] the issue whose work this is
      # @param sha [String] the full object name of the worker's commit
      # @param ref [String] the ref the commit is anchored under
      # @return [Admission]
      # @raise [NotInFlight, Epic::Gate::NotApproved, MisplacedTests, OutsideScope, AlreadyOnBranch] before
      #   anything merges
      def admit(issue_id, sha:, ref:)
        ready!(issue_id)
        approved!(issue_id, sha)
        admitted(issue_id, sha, ref)
      end

      # {#admit} for the commit a handback anchored, found by asking the gate
      # which anchored commit it approved for this issue.
      # @return [Admission]
      def anchored(issue_id)
        ready!(issue_id)
        admitted(issue_id, *approved_commit(issue_id, @commits.anchored))
      end

      # @param admissions [Admission, Array<Admission>] in landing order
      # @param resync [#call] as {Isolation::LandingQueue#call} takes it; a
      #   re-synced commit lands only if it would itself be admitted
      # @return [Result]
      def land(admissions, resync: Isolation::LandingQueue::Resync)
        admitted = Array(admissions)
        result = @queue.call(admitted.map(&:worker), resync: Gated.new(resync, self, admitted))
        Result.new(landed: admitted.zip(result.landed).map { |admission, entry| settled(admission, entry.report) },
                   verification: result.verification)
      end

      # Finish a landing whose merge happened, and was journaled, and whose
      # transition did not. Nothing merges here.
      # @return [Result]
      # @raise [Error] when the branch does not hold the commit, or
      #   holds it with no landing of this issue journaled
      def resume(issue_id)
        ready!(issue_id)
        sha, ref = approved_commit(issue_id, @commits.all)
        raise Error, never_merged(issue_id, sha) unless @commits.landed?(sha)
        raise Error, "#{unjournaled(issue_id, sha)} -- there is no landing to resume" unless
          @landings.merged?(issue_id)

        report = Isolation::WorkerHandoff::Report.new(kind: :nothing_to_do, ref:, detail: "#{@base.name} holds #{sha}")
        Result.new(landed: [settled_at(issue_id, sha, report)],
                   verification: Isolation::LandingQueue::Verification.new(outcome: :skipped, tip: @base.tip,
                                                                           detail: "a resume merges nothing"))
      end

      # Whether `sha` would pass the gate and the layout for `issue_id`: what a
      # re-synced commit has to answer before it may land in the original's place.
      def admissible?(issue_id, sha)
        approved?(issue_id, sha) && @placement.refusals(sha).empty? && outside(issue_id, sha).empty?
      end

      private

      def inspecting(root, layout, base, shell_out_factory)
        git = Isolation::WalkedCheckout.of(root, shell_out_factory:)
        [Commits.new(git:, base:), Placement.new(repo_root: root, layout:, base:, shell_out_factory:),
         Epic::RedCommit.new(git:, base: base.ref)]
      end

      def ready!(issue_id)
        status = @progress.call.status(issue_id)
        raise NotInFlight, not_in_flight(issue_id, status) unless status == IN_FLIGHT

        @plan.call(issue_id)
      end

      # A gate that approved the red step's commit approved no implementation.
      def approved?(issue_id, sha) = gate_approved?(issue_id, sha) && !@red.only?(sha)

      def gate_approved?(issue_id, sha) = view(issue_id).landable_digest == address(issue_id, sha)

      # A commit never changes under its address, so the approved one is the artifact as it stands now.
      def view(issue_id)
        partition = Epic::SignoffQueue::Partition.new(epic_slug: @epic_slug, stage: STAGE, issue_id:)
        @signoff.view(partition, current: @signoff.standing(partition)&.digest)
      end

      def address(issue_id, sha) = Epic::Submission.implementation_address(slug: @epic_slug, issue_id:, sha:)

      def approved!(issue_id, sha)
        raise Epic::Gate::NotApproved, "#{sha} #{failing_tests(issue_id)}" if @red.only?(sha)
        return if gate_approved?(issue_id, sha)
        raise Epic::Gate::NotApproved, waiting(issue_id, [sha]) if parked?(issue_id, sha)

        raise Epic::Gate::NotApproved, "issue #{issue_id}'s implementation gate has not approved #{sha}, so " \
                                       "nothing landed -- #{approve(issue_id, sha)}"
      end

      def placed!(issue_id, sha)
        refused = @placement.refusals(sha)
        raise MisplacedTests, misplaced(issue_id, sha, refused) unless refused.empty?
      end

      def scoped!(issue_id, sha)
        stray = outside(issue_id, sha)
        raise OutsideScope, outside_scope(issue_id, sha, stray) unless stray.empty?
      end

      # The admitted prefixes are the approving answer's, and only an approval of this commit reaches here.
      def outside(issue_id, sha)
        admitted = Epic::GateDecision.admitted_in(view(issue_id).standing.verdict)
        @placement.outside_scope(sha, allowed: @scope.call(issue_id), admitted:)
      end

      # One commit per issue: the issue's standing approves at most one, so
      # several anchors of that commit are the only way approved holds more than one.
      def approved_commit(issue_id, candidates)
        approved = candidates.select { |sha, _| approved?(issue_id, sha) }.group_by(&:first)
        raise Epic::Gate::NotApproved, missing_approval(issue_id, candidates) if approved.empty?

        sha, found = approved.first
        [sha, found.filter_map(&:last).first]
      end

      def admitted(issue_id, sha, ref)
        placed!(issue_id, sha)
        scoped!(issue_id, sha)
        raise AlreadyOnBranch, "#{unjournaled(issue_id, sha)}, so nothing lands for issue #{issue_id}" if
          @commits.landed?(sha) && !@landings.merged?(issue_id)

        Admission.new(issue_id:, worker: @landings.worker(issue_id, ref:, sha:))
      end

      def settled(admission, report) = settled_at(admission.issue_id, admission.worker.sha, report)

      def settled_at(issue_id, sha, report)
        done = landed?(issue_id, report) && in_flight?(issue_id)
        @scribe.issue_moved(issue_id, from: IN_FLIGHT, to: Epic::DONE) if done
        Landed.new(issue_id:, sha:, report:, done:)
      end

      # Already on the branch is not landed: it counts only when this issue's
      # own merge is journaled, which is the crash between a merge and its
      # transition.
      def landed?(issue_id, report)
        report.moved? || (report.kind == :nothing_to_do && @landings.merged?(issue_id))
      end

      def unjournaled(issue_id, sha)
        "issue #{issue_id}'s approved commit #{sha} is already on #{@base.name}, and no landing of issue " \
          "#{issue_id} is journaled"
      end

      # Read again rather than remembered, so a second landing of the same
      # issue writes no second transition.
      def in_flight?(issue_id) = @progress.call.status(issue_id) == IN_FLIGHT

      def approve(issue_id, sha)
        "approve it with `#{Lain::Epic::Remedy.submit("implementation", @epic_slug, issue: issue_id, digest: sha)}`"
      end

      def not_in_flight(issue_id, status)
        "issue #{issue_id} is #{status}, not #{IN_FLIGHT}: only an issue whose plan was approved and whose work " \
          "has not landed yet can land"
      end

      def missing_approval(issue_id, candidates)
        current = current_shas(issue_id, candidates)
        parked = current.select { |sha| parked?(issue_id, sha) }
        return waiting(issue_id, parked) unless parked.empty?

        held = current.select { |sha| held?(issue_id, sha) }
        return holding(issue_id, held) unless held.empty?

        shas = current.reject { |sha| denied?(issue_id, sha) }
        return unanchored(issue_id) if shas.empty?

        implementations = shas.reject { |sha| @red.only?(sha) }
        implementations.empty? ? failing_tests_only(issue_id) : unapproved(issue_id, implementations)
      end

      # Only the newest attempt's commits, and none a gate denied: an older
      # attempt was superseded by the re-run. A spike's split supersedes the
      # tip it was cut from, which no gate may approve.
      def current_shas(issue_id, candidates)
        kinds = { false => Attempts.new(epic_slug: @epic_slug, issue_id:),
                  true => Attempts.new(epic_slug: @epic_slug, issue_id:, lead: Epic::SpikeSplit::PREFIX) }
        anchors = candidates.filter_map { |sha, ref| attempt_anchor(kinds, sha, ref) }
        newest = anchors.filter_map { _1[1] }.max
        current = anchors.select { |_, attempt| newest.nil? || attempt == newest }
        split = current.select(&:last)
        (split.empty? ? current : split).map(&:first).uniq
      end

      # @return [Array(String, Integer, Boolean), nil] the commit, its attempt, and whether it is a split
      def attempt_anchor(kinds, sha, ref)
        split, attempts = kinds.find { |_, each| each.match?(ref) }
        [sha, attempts.attempt(ref), split] if attempts
      end

      # A denial is not an invitation to approve the same commit again.
      def denied?(issue_id, sha) = view(issue_id).denied?(address(issue_id, sha))

      def parked?(issue_id, sha) = view(issue_id).drafts.include?(address(issue_id, sha))

      def held?(issue_id, sha) = view(issue_id).held.include?(address(issue_id, sha))

      def waiting(issue_id, shas)
        "issue #{issue_id}'s implementation gate parked #{shas.join(", ")}: the commit waits for sign-off, so " \
          "nothing landed -- answer it from `lain epic queue #{@epic_slug}`"
      end

      def holding(issue_id, shas)
        "issue #{issue_id}'s implementation gate held #{shas.join(", ")}: the human asked it to wait, so nothing " \
          "landed -- once the human is ready, #{shas.map { |sha| approve(issue_id, sha) }.join("; or ")}"
      end

      def failing_tests(issue_id) = "holds only issue #{issue_id}'s failing tests; re-run the issue -- nothing landed"

      def failing_tests_only(issue_id)
        "only the failing-test commit is anchored for issue #{issue_id}; re-run the issue through the epic driver " \
          "to anchor its implementation -- nothing landed"
      end

      def unanchored(issue_id)
        "no worker commit is anchored for issue #{issue_id} of epic #{@epic_slug}, so nothing landed -- re-run the " \
          "issue through the epic driver, which anchors the work it hands back"
      end

      def unapproved(issue_id, shas)
        "no anchored commit carries an approved implementation gate for issue #{issue_id}, so nothing landed -- " \
          "#{shas.map { |sha| approve(issue_id, sha) }.join("; or ")}"
      end

      def never_merged(issue_id, sha)
        "#{@base.name} does not hold issue #{issue_id}'s approved commit #{sha}, so there is no merge to resume -- " \
          "land it with `#{Lain::Epic::Remedy.land(issue_id, @epic_slug)}`"
      end

      def misplaced(issue_id, sha, refused)
        ["issue #{issue_id}'s commit #{sha} puts tests where the project's `tests` layout refuses them, so " \
         "nothing landed:", *refused.map { |verdict| "  #{verdict.path}: #{verdict.reason}#{placed_at(verdict)}" }]
          .join("\n")
      end

      def outside_scope(issue_id, sha, stray)
        advice = Epic::GateDecision.admit_advice(stray)
        ["issue #{issue_id}'s commit #{sha} makes changes outside the issue's allowed paths, so nothing landed:",
         *stray.map { |path| "  #{path}" },
         stray.all?(Epic::GateDecision::UNNAMEABLE) ? advice : "approve it again or take them out: #{advice}"]
          .join("\n")
      end

      def placed_at(verdict) = verdict.expected ? " -- it belongs at #{verdict.expected}" : ""
    end

    class LocalLanding
      # This epic's journaled landings, read fresh: a commit already on the
      # branch is this issue's landing only when its own merge is among them.
      class Landings
        def initialize(records, epic_slug:)
          @records = records
          @epic_slug = epic_slug
        end

        # The queue's and the journal's name for an issue's worker, one per
        # issue of one epic.
        def worker_id(issue_id) = "#{@epic_slug}/#{issue_id}"

        def worker(issue_id, ref:, sha:) = Isolation::LandingQueue::Worker.new(id: worker_id(issue_id), ref:, sha:)

        def merged?(issue_id)
          Journal.records(@records.call, type: LANDED)
                 .any? { |record| record["worker_key"] == worker_id(issue_id) && record["outcome"].to_s == "merged" }
        end
      end

      # A re-sync's commit, handed to the queue only when it would itself be
      # admitted: nothing reaches the working branch before its gate.
      class Gated
        def initialize(resync, landing, admitted)
          @resync = resync
          @landing = landing
          @issues = admitted.to_h { |admission| [admission.worker.id, admission.issue_id] }
        end

        def call(worker, tip:)
          commit = @resync.call(worker, tip:)
          commit if commit && @landing.admissible?(@issues.fetch(worker.id), commit)
        end
      end

      # The commits a landing may be about: those a handback anchored, and
      # those the working branch already carries beyond the trunk.
      class Commits
        def initialize(git:, base:)
          @git = git
          @base = base
        end

        # @return [Array<Array(String, String)>] `[sha, ref]` per anchor
        def anchored
          listed = @git.out("for-each-ref", "--format=%(objectname) %(refname)",
                            "#{Isolation::Worktree::Handback::Naming::REF_NAMESPACE}/")
          listed.lines.map { |line| line.split(" ", 2).map(&:strip) }
        end

        # Anchors can be reaped once their work is on the branch, so a resume
        # also looks at what the branch itself carries.
        def all = anchored + carried

        def landed?(sha) = @git.ancestor?(sha, @base.ref)

        private

        def carried
          shell = @git.run("rev-list", @base.ref, "--not", "refs/heads/#{Isolation::WorkingBranch::TRUNK}")
          Shell::Out.ok?(shell) ? shell.stdout.split.map { |sha| [sha, nil] } : []
        end
      end

      # Which of one issue's anchors a ref is, and its attempt. The driver names
      # each anchor `<lead>issue.<slug>.<id>.<attempt>` through Naming, and a
      # spike's split leads with its own word. Asking Naming for a sample ref
      # gets its slugging of an odd id for free; the attempt is digits right
      # before the fingerprint, so an id that only starts with this one, such as
      # `m0.1` against `m0`, cannot match.
      class Attempts
        NAMING = Isolation::Worktree::Handback::Naming

        # @param epic_slug [String]
        # @param issue_id [String]
        # @param lead [String] what the anchors' worker ids start with before `issue.`
        def initialize(epic_slug:, issue_id:, lead: "")
          @stem = name(NAMING.new("#{lead}issue.#{epic_slug}.#{issue_id}.1").ref).sub(/-\h+\z/, "")
          @pattern = /\A#{Regexp.escape(@stem.delete_suffix("1"))}(\d+)-\h+\z/
        end

        # A name cut at the slug limit has lost its attempt, so only its cut stem can be compared.
        # @param ref [String] a ref under the handback namespace
        # @return [Boolean] whether it is one of this issue's anchors
        def match?(ref) = cut? ? name(ref).start_with?(@stem) : name(ref).match?(@pattern)

        # @param ref [String] one of this issue's anchors
        # @return [Integer, nil] its attempt; nil when its name was cut, so it stays offered whatever the others'
        #   attempts are
        def attempt(ref) = cut? ? nil : name(ref)[@pattern, 1]&.to_i

        private

        def cut? = @stem.length >= NAMING::SLUG_LIMIT

        def name(ref) = ref.to_s.delete_prefix("#{NAMING::REF_NAMESPACE}/")
      end

      # The layout guard over the tests a commit changes, run over that
      # commit's own tree.
      class Placement
        def initialize(repo_root:, layout:, base:, shell_out_factory:)
          @layout = layout
          @base = base
          @git = Isolation::WalkedCheckout.of(repo_root, shell_out_factory:)
        end

        # @param sha [String] the commit
        # @return [Array<String>] git's diffstat of the commit's changes, one line each
        def diffstat(sha) = git!({}, *diff(sha, "--stat=100")).stdout.lines(chomp: true)

        # @param sha [String] the commit
        # @param allowed [Array<String>, nil] the issue's allowed paths; nil checks nothing
        # @param admitted [Array<String>] prefixes the approving answer let in
        # @return [Array<String>] each changed path, deletions included, that no allowed or admitted prefix covers
        def outside_scope(sha, allowed:, admitted:)
          return [] if allowed.nil?

          prefixes = (allowed + admitted).map { segments(_1) }.reject(&:empty?)
          changed(sha).reject { |path| prefixes.any? { |prefix| segments(path).first(prefix.size) == prefix } }
        end

        # Every refusing verdict counts, `:no_source` included.
        # @return [Array<TestLayout::Guard::Verdict>]
        def refusals(sha)
          return [] unless @layout.in_force?

          tests = changed(sha, "--diff-filter=d").select { |path| @layout.mapping.test_file?(path) }
          tests.empty? ? [] : snapshot(sha) { |tree| checked(tree, tests) }
        end

        private

        # `--relative` names paths from the project, which may sit inside a
        # larger repository, and drops the rest.
        def changed(sha, *filter)
          listed = git!({}, *diff(sha, "--name-only", "-z", "--no-renames", *filter))
          listed.stdout.split("\0").map { |path| path.force_encoding(FILESYSTEM) }
        end

        # Against the merge base, so a sibling's work already on the branch is
        # not judged as this commit's. A gate asked before the branch exists, or
        # over a commit unrelated to it, diffs the commit against its first
        # parent, so a merge commit lists what it brings in.
        def diff(sha, *flags)
          base = merge_base(sha)
          return ["diff", "--relative", *flags, "#{base}...#{sha}"] if base

          ["diff", "--relative", *flags, parent(sha), sha]
        end

        # A root commit's parent is the empty tree.
        def parent(sha)
          first = @git.run("rev-parse", "--verify", "--quiet", "#{sha}^1")
          return first.stdout.strip if Shell::Out.ok?(first)

          git!({}, "hash-object", "-t", "tree", File::NULL).stdout.strip
        end

        def merge_base(sha)
          tip = @base.tip
          tip if Shell::Out.ok?(@git.run("merge-base", tip, sha))
        rescue Isolation::WorkingBranch::Refused
          nil
        end

        def segments(path) = path.split("/").reject { _1.empty? || _1 == "." }

        def checked(tree, tests)
          guard = TestLayout::Guard.new(layout: @layout, root: tree)
          tests.map { |path| guard.check(path, File.read(File.join(tree, path))) }.select(&:refused?)
        end

        # A throwaway index, so the commit's tree is written out without
        # touching the parent's index or registering a worktree.
        def snapshot(sha)
          Dir.mktmpdir("lain-landing-layout") do |scratch|
            tree = File.join(scratch, "tree")
            index = { "GIT_INDEX_FILE" => File.join(scratch, "index") }
            git!(index, "read-tree", sha)
            git!(index, "checkout-index", "--all", "--force", "--prefix=#{tree}/")
            yield File.join(tree, git!({}, "rev-parse", "--show-prefix").stdout.strip)
          end
        end

        def git!(env, *args)
          @git.run!(*args, error: MisplacedTests, env:) do |shell|
            "the layout check could not run: git #{args.first} failed " \
              "(exit #{shell.exitstatus}): #{shell.stderr.strip}"
          end
        end
      end
    end
  end
end
