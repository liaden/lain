# frozen_string_literal: true

require "tmpdir"

module Lain
  module Epic
    # A spike's anchored work, split before its implementation gate so only its
    # deliverable lands. 1 commit over the base the tip stands on holds the
    # tip's version of each allowed path it changed, and nothing else; the
    # whole tip is kept on `refs/heads/spike/<slug>/<issue-id>`. The split is
    # anchored beside the attempt's own anchor, which is where `lain epic land`
    # looks, so the tip's tests, the gate and the landing all see the commit
    # that lands.
    #
    # The split carries the old tip's author and committer, so splitting the
    # same tip again answers the same commit and the same gate address. Refs
    # are never forced: a spike branch moves only forward onto a tip that
    # descends from the one it keeps, and an anchor is created against "must
    # not exist". The issue branch is left alone.
    class SpikeSplit
      # A {Lain::Error}, so the run reports it against the issue and lands nothing.
      class Refused < Error; end

      KIND = "spike"
      BRANCH = "refs/heads/#{Isolation::WorkingBranch::SPIKE}".freeze
      # Leads an attempt's lane in its split's anchor, so the landing tells a split from the tip it was cut from.
      PREFIX = "spike."
      KEPT = "lain: kept a spike's whole tip before splitting out its allowed paths"
      ANCHORED = "lain: anchored a spike's allowed paths for its gate"
      IDENTITY = /^(?<role>author|committer) (?<name>.*) <(?<email>.*)> (?<date>\d+ [+-]\d{4})$/
      NAMESPACE = Isolation::Worktree::Handback::Naming::REF_NAMESPACE

      # @param slug [String] the epic
      # @param issue_id [String]
      # @return [String] the branch a spike's whole tip is kept on
      def self.branch(slug, issue_id) = "#{BRANCH}/#{slug}/#{issue_id}"

      # @param lane [String] the attempt's worker id, as its own anchor is named
      # @return [String] the ref that attempt's split is anchored on
      def self.anchor(lane) = Isolation::Worktree::Handback::Naming.new("#{PREFIX}#{lane}").ref

      # @param git [Isolation::Checkout] over the repository
      # @param slug [String] the epic
      # @param issue_id [String]
      # @return [Array<Array(String, String)>] each split anchored for the issue, as its commit and its ref
      def self.anchored(git, slug:, issue_id:)
        attempts = Forge::LocalLanding::Attempts.new(epic_slug: slug, issue_id:, lead: PREFIX)
        git.out("for-each-ref", "--format=%(objectname) %(refname)", "#{NAMESPACE}/").lines(chomp: true)
           .map { _1.split(" ", 2) }.select { |_, ref| attempts.match?(ref) }
      end

      # @param repo_root [String] the project, inside the repository the anchors live in
      # @param slug [String] the epic
      # @param base [Isolation::WorkingBranch] `epic/<slug>`
      # @param shell_out_factory [#call] builds the subprocess runner
      def initialize(repo_root:, slug:, base:, shell_out_factory: Shell::Out.public_method(:new))
        @slug = slug
        @base = base
        @git = Isolation::WalkedCheckout.of(repo_root, shell_out_factory:)
        @placement = Forge::LocalLanding::Placement.new(repo_root:, layout: TestLayout::None, base:,
                                                        shell_out_factory:)
      end

      # @param view [IssueView] the issue as it reads now
      # @param report [#sha, #with] the retirement's anchored commit
      # @param lane [String] the attempt's worker id
      # @return [#sha, #ref] the report as given for an issue that is not a spike; else the report with the
      #   split commit and its anchor
      # @raise [Refused] for a spike with no Allowed paths section, one that changed none of them, a split
      #   that would carry anything else, or a ref that already holds a commit it cannot move from
      def call(view, report, lane:)
        return report unless view.kind == KIND

        id = view.issue.id
        allowed = allowed!(view)
        sha = split!(id, report.sha, allowed)
        kept!(id, report.sha)
        report.with(sha:, ref: anchored!(id, lane, sha))
      end

      private

      def allowed!(view)
        allowed = view.allowed_paths
        return allowed unless allowed.nil?

        raise Refused, "issue #{view.issue.id} is a spike with no `## Allowed paths` section, so lain cannot " \
                       "tell its deliverable from its scratch work and lands none of it -- list the paths that " \
                       "land under that heading in its issue file"
      end

      def split!(id, tip, allowed)
        base = merge_base!(id, tip)
        tree = tree(tip, base, deliverable!(id, tip, base, allowed))
        refuse(id, tip, "carries nothing over #{base}") if tree == git!("rev-parse", "#{base}^{tree}").strip
        sha = committed(id, tip, base, tree)
        stray = @placement.outside_scope(sha, allowed:, admitted: [])
        refuse(id, tip, "would carry #{stray.join(", ")}, outside its allowed paths") unless stray.empty?
        sha
      end

      def refuse(id, tip, why) = raise(Refused, "issue #{id}'s spike tip #{tip} was not split: its split #{why}")

      def merge_base!(id, tip)
        @git.out("merge-base", @base.tip, tip, error: Refused) do
          "issue #{id}'s tip #{tip} shares no history with #{@base.ref}, so there is nothing to split it over"
        end.strip
      end

      # The landing's own scope rule decides what is allowed, so the split and the landing cannot disagree.
      # @return [Hash{String => Boolean}] each allowed path the tip changed, and whether it deleted it
      def deliverable!(id, tip, base, allowed)
        listed = git!("diff", "--relative", "--name-status", "-z", "--no-renames", base, tip).split("\0")
        changed = listed.each_slice(2).to_h { |status, path| [path.force_encoding(FILESYSTEM), status == "D"] }
        paths = changed.except(*@placement.outside_scope(tip, allowed:, admitted: []))
        return paths unless paths.empty?

        raise Refused, "issue #{id}'s spike tip #{tip} changed none of its allowed paths " \
                       "(#{allowed.join(", ")}), so there is nothing to land"
      end

      # A throwaway index, so neither the parent's index nor any checkout is touched.
      def tree(tip, base, paths)
        Dir.mktmpdir("lain-spike-split") do |scratch|
          index = { "GIT_INDEX_FILE" => File.join(scratch, "index") }
          git!("read-tree", base, env: index)
          git!("update-index", "-z", "--index-info", input: entries(tip, paths), env: index)
          git!("write-tree", env: index).strip
        end
      end

      # git prints a path as raw bytes, so both sides are read in the filesystem's encoding before they meet.
      # A deletion is written as mode 0; a path git lists no entry for that it did not delete is refused.
      def entries(tip, paths)
        prefix = git!("rev-parse", "--show-prefix").strip.force_encoding(FILESYSTEM)
        listed = git!("ls-tree", "-r", "-z", "--full-name", tip, "--", *paths.keys,
                      env: { "GIT_LITERAL_PATHSPECS" => "1" }).split("\0").map { _1.force_encoding(FILESYSTEM) }
        present = listed.to_h { [_1.split("\t", 2).last, _1] }
        paths.map { |path, deleted| entry(present, "#{prefix}#{path}", deleted, tip) }.sum("") { "#{_1}\0" }
      end

      def entry(present, path, deleted, tip)
        present.fetch(path) do
          raise Refused, "#{tip} lists no entry for #{path}, which it did not delete, so it was not split" unless
            deleted

          "0 #{"0" * tip.size}\t#{path}"
        end
      end

      def committed(id, tip, base, tree)
        message = "spike #{id}: the allowed paths of #{tip}\n\n" \
                  "Its whole tip is kept on #{SpikeSplit.branch(@slug, id)}.\n"
        env = identity(tip)
        git!("commit-tree", "--no-gpg-sign", tree, "-p", base, "-m", message, env:).strip
      end

      # Read off the commit's header rather than through `log`, which a user's config can reformat.
      def identity(tip)
        header = git!("cat-file", "commit", tip).split("\n\n", 2).first
        header.scan(IDENTITY).each_with_object({}) do |said, env|
          role, name, email, date = said
          prefix = "GIT_#{role.upcase}"
          env.merge!("#{prefix}_NAME" => name, "#{prefix}_EMAIL" => email, "#{prefix}_DATE" => date)
        end
      end

      # A relaunch after a denial builds on the tip it keeps, so the branch moves forward onto it.
      def kept!(id, tip)
        ref = SpikeSplit.branch(@slug, id)
        held = @git.target(ref)
        return if held == tip
        return moved!(ref, tip, held || "") if held.nil? || @git.ancestor?(held, tip)

        raise Refused, "#{ref} already keeps #{held}, and issue #{id}'s tip #{tip} does not descend from it, so " \
                       "the spike was not split -- keep that commit elsewhere and delete the branch, then submit " \
                       "the issue again"
      end

      def moved!(ref, tip, held)
        moved = @git.update_ref(ref, tip, held, reason: KEPT)
        raise Refused, "#{ref} could not be written: #{Utf8.legible(moved.stderr).strip}" unless Shell::Out.ok?(moved)
      end

      def anchored!(id, lane, sha)
        ref = SpikeSplit.anchor(lane)
        return ref if Shell::Out.ok?(@git.update_ref(ref, sha, "", reason: ANCHORED)) || @git.target(ref) == sha

        raise Refused, "#{ref} already holds another commit, not issue #{id}'s split #{sha}, so it was not anchored"
      end

      def git!(*, **) = @git.out(*, error: Refused, **)
    end
  end
end
