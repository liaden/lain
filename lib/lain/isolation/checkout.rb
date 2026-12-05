# frozen_string_literal: true

module Lain
  module Isolation
    # One git working tree, questioned: a parent checkout and a leased worktree
    # are the same kind of thing here, so they are one object. One invocation
    # shape, scrubbed exactly as `Worktree` scrubs, always answering with the
    # shell instead of raising -- `Worktree::Handback` lives inside a promise
    # that nothing escapes it, and {WorkingBranch} names its own refusals.
    class Checkout
      # All three marker shapes, in order, is what tells a real unresolved
      # hunk from a line of prose (or a diff fixture) that merely starts like
      # one. A false positive costs one round trip and a handback can always be
      # abandoned; a false negative commits `<<<<<<<` into the parent's history
      # under a `:merged` outcome, which is the one thing an LLM resolver
      # cannot check for itself.
      CONFLICTED = /^<<<<<<< .*^=======$.*^>>>>>>> /m

      # A repository's own config can name a program as `core.fsmonitor`; every call into a tree a sandbox wrote to
      # pins it off.
      FSMONITOR_OFF = ["core.fsmonitor=false"].freeze

      GRAFTS = File.join(File::NULL, "grafts")

      # A worktree shares its repository's refs and `info/`, so a replace ref or a grafts file a child wrote there
      # would change what every checkout of it reads, the human's own included: a commit grafted onto a branch reads
      # as reached, and is left unanchored. lain reads the history the commits name. A shallow file is left alone: a
      # real shallow clone cannot be read without it, and one a child wrote only hides history, which keeps more.
      # The grafts file is one no file can be, under a file: git warns on every read of one it can open.
      NO_REPLACE = { "GIT_NO_REPLACE_OBJECTS" => "1", "GIT_GRAFT_FILE" => GRAFTS }.freeze

      # The exit of a git that died, which is how a read meeting an object a partial clone never fetched ends.
      FATAL = 128

      # Asked of git's config rather than read off its stderr, which is translated. Older git names the
      # promisor remote in `extensions.partialclone`; newer git marks the remote itself.
      PROMISOR_KEYS = '^(extensions\.partialclone|remote\..*\.promisor)$'
      PROMISOR = /\A(?:extensions\.partialclone (?<remote>.+)|remote\.(?<remote>.+)\.promisor (?:true|yes|on|1))\z/i
      private_constant :GRAFTS, :NO_REPLACE, :FATAL, :PROMISOR_KEYS, :PROMISOR

      # What a step that is not a git command answers, read as a shell is.
      Done = Data.define(:exitstatus, :stdout, :stderr) do
        def self.ok = new(exitstatus: 0, stdout: "", stderr: "")
        def self.refused(why) = new(exitstatus: 1, stdout: "", stderr: why)
      end

      class Failed < Error; end

      # {#update_ref}'s old value when the write is unconditional.
      ANY = Object.new.freeze
      private_constant :ANY

      # A lease's checkout: a clone lain cut is questioned only through the
      # repository it pins ({Clone::Guard}), a worktree lain cut only through
      # the one it registered ({Worktree::Registration}), and any other is as
      # written.
      #
      # @param dir [String]
      # @param shell_out_factory [#call]
      # @return [Checkout]
      def self.of(dir, shell_out_factory: Shell::Out.public_method(:new))
        registration = Worktree::Registration.enclosing(dir) unless Clone::Guard.enclosing(dir)
        return Clone::Guard.checkout(dir, shell_out_factory:) unless registration

        Worktree::Leased.new(dir, registration:, shell_out_factory:)
      end

      # @return [Hash{String => String}] the env that stops git reading a replace ref or a graft
      def self.unreplaced = NO_REPLACE

      # A checkout of a tree that is not a lease, whose git runs the way a lease's does: no filter, hook,
      # fsmonitor or replace ref the repository names is honoured.
      #
      # @param dir [String]
      # @param shell_out_factory [#call]
      # @return [Checkout]
      def self.sealed(dir, shell_out_factory: Shell::Out.public_method(:new))
        new(dir, shell_out_factory:).extend(SealedGit)
      end

      # @param dir [String] the working tree every command runs in
      # @param shell_out_factory [#call] builds the subprocess runner
      # @param env [Hash] merged beneath each call's own env
      # @param pins [Array<String>] config spelled before each call's own pins
      def initialize(dir, shell_out_factory: Shell::Out.public_method(:new), env: {}, pins: [])
        @dir = dir
        @shell_out_factory = shell_out_factory
        @env = env
        @pins = pins
      end

      # @return [String] the working tree every command runs in
      attr_reader :dir

      # The positional arguments are the git subcommand and its arguments.
      # @param env [Hash] merged over the scrub, so a caller adds to it and never
      #   replaces it: a bare `GIT_INDEX_FILE` is the one trap this class exists
      #   to keep shut
      # @param timeout [Numeric, nil] seconds, passed on only when given
      # @param input [String, nil] the child's stdin, passed on only when given
      # @param pins [Array<String>] `key=value` config, each spelled `-c key=value`
      # @return [Shell::Out, Done] the finished command; its status is the caller's to read. A failure in a
      #   partial clone answers a {Done} whose stderr says how to make the clone whole.
      def run(*, env: {}, timeout: nil, input: nil, pins: [])
        explained(spawned(*, env:, timeout:, input:, pins:))
      end

      # {#run} for the caller that cannot go on without the answer.
      # @param args [Array<String>] as for {#run}
      # @param error [Class] raised on a non-zero exit, so each caller keeps its own refusal
      # @yieldparam shell [Shell::Out] the failed command, to word the message from
      # @raise [Class] `error`
      def run!(*args, error:, **)
        shell = run(*args, **)
        return shell if Shell::Out.ok?(shell)

        raise error, (block_given? ? yield(shell) : failure(args, shell))
      end

      # What git printed, for a read whose failure must not pass as an empty answer.
      # @param error [Class] raised on a non-zero exit; the other arguments are {#run}'s
      # @yieldparam shell [Shell::Out] the failed command, to word the message from
      # @return [String] stdout
      # @raise [Class] `error`
      def out(*, error: Failed, **, &block) = run!(*, error:, **, &block).stdout

      # {SealedGit#raw}, where this checkout is sealed.
      # @return [Hash] {#run}'s keywords, none for a plain checkout
      def raw(**) = {}

      # {SealedGit#converted?}, where this checkout is sealed. A plain one reads the attributes itself, so what its
      # `status` lists is a change.
      def converted?(_entries) = false

      # {SealedGit#drivers?}, where this checkout is sealed.
      def drivers? = false

      # {SealedGit#driven}, where this checkout is sealed.
      def driven(_names) = []

      def head = run("rev-parse", "HEAD")

      # @return [String] the ref HEAD points at, or "" on a detached HEAD
      def symbolic_head
        shell = run("symbolic-ref", "--quiet", "HEAD")
        Shell::Out.ok?(shell) ? shell.stdout.strip : ""
      end

      # The branch landed work is judged against. A repo that never had a
      # `main` is not one lain should silently reap nothing from, so the
      # remote's HEAD and the configured default come first, then the two
      # conventional names; with none of them present the answer is
      # {WorkingBranch::TRUNK}, which matches nothing and so reaps nothing.
      # @return [String]
      def trunk
        candidates = [remote_head, configured_default, WorkingBranch::TRUNK, "master"].reject(&:empty?)
        candidates.find { |name| resolves?("refs/heads/#{name}") } || WorkingBranch::TRUNK
      end

      # Every shape of "git is half way through something", which is not the
      # same question as {#merging?} and was measured not to be: a conflicted
      # rebase, a cherry-pick, a revert and a bisect all answer `false` there,
      # and so does a rebase stopped at a `break`, which leaves no pseudo-ref
      # at ALL and parks HEAD behind the work. A reader that diffs such a tree
      # gets a partial answer, or an empty one, with nothing to say it is not
      # the truth. A merely DIRTY tree is not one of these: it has no operation
      # to finish, and a commit-to-commit question cannot see it.
      #
      # `--git-path` in one call rather than six stats, for {#merging?}'s
      # reason -- a linked worktree keeps these somewhere `.git/` is not -- and
      # it answers relative to the working dir, so an absolute reply is left
      # alone by `expand_path`.
      IN_PROGRESS = %w[MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG].freeze

      def operation_in_progress?
        asked = IN_PROGRESS.flat_map { |marker| ["--git-path", marker] }
        out("rev-parse", *asked).split("\n").any? { |path| File.exist?(File.expand_path(path, @dir)) }
      end

      # MERGE_HEAD is git's own record that a merge is under way. Asked of git
      # rather than stat'ed on disk, because a LINKED worktree keeps it
      # somewhere `.git/MERGE_HEAD` is not.
      def merging? = Shell::Out.ok?(run("rev-parse", "--verify", "--quiet", "MERGE_HEAD"))

      # Whether `commit` is reachable from `of`. `of` defaults to HEAD because
      # that is the common question, but it is a PARAMETER: pinning it meant
      # every caller asking about a branch, a tip or another commit re-spelled
      # the invocation, and five such spellings had accumulated around this one.
      # @param commit [String] the possible ancestor
      # @param of [String] what it would be an ancestor of
      def ancestor?(commit, of = "HEAD") = Shell::Out.ok?(run("merge-base", "--is-ancestor", commit, of))

      # `--quiet` makes a missing ref exit 1 and leaves any other status as a
      # read that went wrong, which must not pass as a ref that is not there.
      # @return [String, nil] what `ref` points at, nil when it points at nothing
      # @raise [Failed] when git could not answer
      def target(ref)
        shell = run("rev-parse", "--verify", "--quiet", ref)
        return shell.stdout.strip if Shell::Out.ok?(shell)
        raise Failed, failure(["rev-parse"], shell) unless shell.exitstatus == 1
      end

      # Git's own compare-and-swap: with `held`, `update-ref` refuses unless
      # the ref still holds it, where "" means it must not exist at all, so the
      # loser of a race fails loudly instead of overwriting. With no `held` the
      # write is unconditional, and a nil one is refused: it is what a missing
      # ref reads as, and must never silently widen "create" into "overwrite".
      #
      # `--create-reflog` is not decoration: git's default
      # `core.logAllRefUpdates` logs only refs/heads, refs/remotes, refs/notes
      # and HEAD, so for `refs/lain/` a bare `-m` is accepted and silently
      # dropped (measured, git 2.43).
      def update_ref(ref, commit, held = ANY, reason:)
        raise ArgumentError, "the old value of #{ref} is nil: pass \"\" to create it, or leave it out" if held.nil?

        run("update-ref", "--create-reflog", "-m", reason, ref, commit, *(held unless held.equal?(ANY)))
      end

      # A shared clone's commits live in its own store until fetched, so a ref
      # here naming one would point at nothing. upload-pack runs in the source
      # and reads its git dir, so a clone a call tampered with is never fetched
      # from. Fetched by SHA onto no ref:
      # the caller's compare-and-swapped `update-ref` is what makes it
      # reachable. fsck'd, because the objects come from a tree an agent wrote.
      #
      # @param source [String] the repository that holds `commit`
      # @param commit [String] a full SHA
      # @return [Shell::Out] the fetch, or the check that found nothing to fetch
      def fold_in(source, commit)
        held = run("cat-file", "-e", "#{commit}^{commit}")
        return held if Shell::Out.ok?(held)

        refusal = [Worktree::Registration.enclosing(source)&.refusal, Clone::Guard.refusal(source)].join
        return Done.refused(refusal) unless refusal.empty?

        run("fetch", "--quiet", "--no-tags", "--no-write-fetch-head", source, commit,
            pins: ["transfer.fsckObjects=true"])
      end

      # {#fold_in} for the caller that cannot go on without the commit.
      # @param source [String] as for {#fold_in}
      # @param commit [String] as for {#fold_in}
      # @param error [Class] raised when the commit cannot be fetched, so each caller keeps its own refusal
      # @return [Shell::Out]
      # @raise [Class] `error`
      def fold_in!(source, commit, error:)
        folded = fold_in(source, commit)
        return folded if Shell::Out.ok?(folded)

        raise error, "#{commit} could not be fetched from #{source}: #{folded.stderr.strip}"
      end

      # `-z`, because the default output runs every path through
      # `core.quotePath`: a conflict on `föö.txt` is reported as
      # `"f\303\266\303\266.txt"`, which no resolver can open and no `git add
      # --` pathspec matches. NUL termination also keeps a filename holding a
      # newline in one piece. The bytes then need re-TAGGING, not converting.
      def unmerged
        paths = out("diff", "--name-only", "--diff-filter=U", "-z").split("\0")
        paths.map { |path| path.force_encoding(FILESYSTEM) }
      end

      # Which of `paths` are still not actually resolved. Only the paths asked
      # about are scanned: a marker-shaped line anywhere else in the checkout
      # is none of this operation's business.
      def unresolved(paths) = paths.select { |path| read(path).match?(CONFLICTED) }

      private

      # A tree git cannot read has no trunk, which {#trunk} answers by reaping nothing.
      def resolves?(ref) = Shell::Out.ok?(run("rev-parse", "--verify", "--quiet", ref))

      def remote_head
        shell = run("symbolic-ref", "--quiet", "refs/remotes/origin/HEAD")
        Shell::Out.ok?(shell) ? shell.stdout.strip.delete_prefix("refs/remotes/origin/") : ""
      end

      def configured_default
        shell = run("config", "--get", "init.defaultBranch")
        Shell::Out.ok?(shell) ? shell.stdout.strip : ""
      end

      def spawned(*, env: {}, timeout: nil, input: nil, pins: [])
        options = { environment: GitEnv.scrubbed_spawn.merge(NO_REPLACE, @env, env), timeout:, input: }.compact
        shell = @shell_out_factory.call("git", "-C", @dir, *[*@pins, *pins].flat_map { |pin| ["-c", pin] }, *,
                                        **options)
        shell.run_command
        shell
      end

      def explained(shell)
        remote = shell.exitstatus == FATAL ? promisor : nil
        return shell if remote.nil?

        stderr = "#{shell.stderr}#{partial_clone(remote)}\n"
        Done.new(exitstatus: shell.exitstatus, stdout: shell.stdout, stderr:)
      end

      # @return [String, nil] the remote a partial clone fetches missing objects from, or nil for a full clone
      def promisor
        listed = spawned("config", "--get-regexp", PROMISOR_KEYS)
        listed.stdout.to_s.each_line(chomp: true).filter_map { PROMISOR.match(_1)&.[](:remote) }.first
      end

      def partial_clone(remote)
        "#{@dir} is a partial clone, and lain's git does not fetch objects it is missing: if git could not " \
          "read an object above, run `git config --unset remote.#{remote}.partialclonefilter`, then " \
          "`git fetch --refetch #{remote}` there, or use a full clone"
      end

      def failure(args, shell)
        "git #{args.first} failed in #{@dir} (exit #{shell.exitstatus}): #{shell.stderr.strip}"
      end

      # Binary, because a conflicted file may hold anything and a regex
      # against invalid bytes raises. "" when there is nothing readable there
      # (a delete/modify conflict leaves no file to scan).
      def read(path)
        File.binread(File.join(@dir, path))
      rescue SystemCallError
        ""
      end
    end
  end
end
