# frozen_string_literal: true

module Lain
  module Epic
    # WHICH artifact each stage submits. Two of the four are the epic's own
    # documents; the other two are about ONE issue, so they take what only the
    # caller can know and refuse BY NAME when it is missing -- rather than
    # letting {Epic::Submission} refuse in its own vocabulary, one frame away
    # from the flag to pass.
    class Artifacts
      # Read off the record itself, so the type the gate looks for cannot drift from the one written.
      REVIEWER_READS = Telemetry::ReviewerReads.allocate.journal_type

      # `reviews` answers the session records a reviewer's reads are found in, read only when an
      # implementation is submitted.
      def initialize(home:, root:, issue: nil, digest: nil, tests: nil, reviews: -> { [] })
        @home = home
        @root = root
        @issue = issue
        @digest = digest
        @tests = tests
        @reviews = reviews
      end

      # An `else` that RAISES: {Epic::STAGES}' closure is enforced over there,
      # not here, so a fifth stage added to the pipeline would otherwise be
      # absorbed by whichever branch happened to be last and gated as somebody
      # else's artifact.
      def submission(stage)
        case stage.name
        when "research"
          Submission.research(text: @home.research.read, slug: @home.slug, sources: @home.sources)
        when "epic_plan" then Submission.epic_plan(graph: @home.read_epic, slug: @home.slug)
        when "issue_plan" then issue_plan(stage)
        when "implementation" then implementation(stage)
        else raise UnknownStage, unnamed_artifact(stage)
        end
      end

      # What must already be approved before this stage's gate may open: an
      # implementation needs its issue's plan, rebuilt from the files as they
      # stand now, so an edited plan or criterion is caught here.
      def required(stage) = stage.name == "implementation" ? [plan_for(issue!(stage))] : []

      # What the stage boundary reads an earlier stage's approval against.
      #
      # @param stage [#to_s] an earlier stage than the one opening
      # @return [String, nil] the artifact's digest as it stands now; nil when the
      #   artifact is gone, or when an issue-scoped stage was asked with no issue,
      #   so the boundary reads either as not approved
      def digest(stage)
        stage = Stage.new(stage)
        return if stage.issue_scoped? && @issue.to_s.strip.empty?

        submission(stage).digest
      rescue Home::MissingArtifact
        nil
      end

      private

      def unnamed_artifact(stage)
        "the #{stage} stage is in the pipeline but `lain epic submit` knows no artifact for it -- " \
          "the stages it can submit are #{STAGES.join(", ")}"
      end

      def issue_plan(stage) = plan_for(issue!(stage))

      # The view refuses an issue the epic does not hold -- before anything
      # is decided.
      def plan_for(id)
        Submission.issue_plan(view: IssueView.read(@home, id), slug: @home.slug,
                              issue_id: id)
      end

      def implementation(stage)
        id = issue!(stage)
        digest = implemented!(id, stage)
        view = IssueView.read(@home, id)
        split!(view, digest)
        review = newest_review(id)
        scenarios = view.criteria.scenarios
        commands = Acceptance.of(view.issue.level, scenarios:).manual_commands
        Submission.implementation(slug: @home.slug, issue_id: id, digest:, tests: @tests,
                                  manual_commands: commands,
                                  procedure: commands && Acceptance.procedure(scenarios),
                                  reviewer_reads: review, review_drift: review_drift(review, digest),
                                  **changes(digest, view))
      end

      # Only a spike's split lands, so a gate over the whole tip would approve what can never land.
      def split!(view, digest)
        return unless view.kind == SpikeSplit::KIND

        splits = SpikeSplit.anchored(checkout, slug: @home.slug, issue_id: view.issue.id)
        return if splits.any? { |sha, _| sha == digest }

        raise Error, "issue #{view.issue.id} is a spike, and #{digest} is not a split of it: only a spike's " \
                     "allowed paths land, so the epic driver splits its tip into a commit holding only them " \
                     "before the gate -- #{unsplit_remedy(splits)}"
      end

      def unsplit_remedy(splits)
        return "run the issue through the epic driver, which splits it" if splits.empty?

        "submit a split instead: #{splits.map { |sha, ref| "#{ref} at #{sha}" }.join("; ")}"
      end

      # Read through the landing's own placement, so the gate lists what the landing will judge.
      def changes(digest, view)
        placement = Forge::LocalLanding::Placement.new(
          repo_root: @root, layout: TestLayout::None, base: epic_branch,
          shell_out_factory: Shell::Out.public_method(:new)
        )
        { diffstat: placement.diffstat(digest),
          outside_scope: placement.outside_scope(digest, allowed: view.allowed_paths, admitted: []) }
      end

      def review_drift(review, digest)
        return if review.nil?

        shell = checkout.run("diff", "--name-only", "--no-renames", "--end-of-options", "#{review.sha}..#{digest}",
                             env: { "LC_ALL" => "C" })
        Shell::Out.ok?(shell) ? shell.stdout.lines(chomp: true) : :unreachable
      end

      def epic_branch
        name = Isolation::WorkingBranch.epic_name(@home.slug)
        Isolation::WorkingBranch.new(name, repo_root: @root, git: checkout)
      end

      # The newest, not the one at the gate's commit: the reviewer read the tip it was cut from, and the
      # handback the gate is asked about can be a later commit. A line that will not rebuild reads back
      # untyped, and is passed over rather than failing the gate.
      def newest_review(id)
        Journal.records(@reviews.call, type: REVIEWER_READS, typed: true).grep(Telemetry::ReviewerReads)
               .select { _1.epic_slug == @home.slug && _1.issue_id == id }.to_a.last
      end

      # The red step's commit passes every gate a real changeset does, so an
      # approval of it would land failing tests as the issue's implementation.
      def implemented!(id, stage)
        digest = digest!(stage)
        red = RedCommit.new(git: checkout, base: "refs/heads/epic/#{@home.slug}")
        return digest unless red.only?(digest)

        raise Error, "that commit holds only #{id}'s failing tests; re-run the issue"
      end

      def issue!(stage)
        return @issue unless @issue.to_s.strip.empty?

        # Said apart from "the artifact is missing", because the remedies
        # differ: this one names no issue at all.
        raise Error, "the #{stage} stage gates one issue's work, and nothing named the issue -- " \
                     "#{Remedy.submit(stage, @home.slug, issue: "ISSUE_ID")}"
      end

      def commit!(digest)
        raise Error, not_a_commit(digest) unless digest.match?(/\A\h{4,64}\z/)

        found = verify(digest)
        return found.stdout.strip if Shell::Out.ok?(found)

        raise Error, "the implementation digest #{digest} is ambiguous in #{@root}; give more of the sha" if
          found.stderr.include?("ambiguous")

        raise Error, not_a_commit(digest)
      end

      def not_a_commit(digest) = "the implementation digest #{digest} is not a commit in #{@root}"

      # LC_ALL=C because "ambiguous" is read back from git's own stderr.
      def verify(digest)
        checkout.run("rev-parse", "--verify", "--end-of-options", "#{digest}^{commit}", env: { "LC_ALL" => "C" })
      end

      def checkout = Isolation::WalkedCheckout.of(@root)

      def digest!(stage)
        return commit!(@digest) unless @digest.to_s.strip.empty?

        # The implementation stage gates a CHANGESET, and no artifact in the epic
        # home addresses one. Nothing here re-hashes a working tree to invent it:
        # something else already computed that address, and a second opinion on the
        # same content is how two records of one thing start disagreeing.
        raise Error, "the #{stage} stage gates a changeset, and no artifact in the epic home addresses " \
                     "one -- #{Remedy.submit(stage, @home.slug, issue: "ISSUE_ID", digest: "ADDRESS")}"
      end
    end
  end
end
