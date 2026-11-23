# frozen_string_literal: true

module Lain
  module Review
    module Source
      # A changeset read from a local branch.
      #
      # THE MERGE BASE IS RESOLVED, NEVER IMPLIED. `git diff base..head` reports
      # the base branch's OWN independent commits as deletions, because it
      # compares two tips; `base...head` compares against the merge base instead.
      # Getting this wrong shifts every old-side anchor, so this class does not
      # spell the three-dot form and hope: it resolves the merge base to a SHA up
      # front, records it as {#base_ref}, and diffs `merge_base head` two-dot --
      # the same changeset, and reproducible afterwards. That is the whole reason
      # `base_ref` exists as a message: a source that kept "main" symbolically
      # would answer a different diff the next time main moved, and nothing
      # downstream could tell.
      #
      # Every subprocess is an argv array -- the `shell_out_factory` seam
      # {Forge::Gh} and eight siblings use, so there is no place to put a command
      # string and no shell to reach.
      class LocalBranch
        # {#files} and {#identity}, over this class's own {#diff}. Included
        # rather than written out, because {GithubPr} owes the same two answers
        # over DIFFERENT bytes -- see the module's own note.
        include Diffed

        # git's own field separators inside `--format`: NUL starts a record (git
        # forbids NUL in a commit message, so it cannot collide), unit separator
        # divides sha/subject/body, and record separator ends the header so the
        # numstat block that follows is unambiguous. A newline-delimited format
        # could not survive a multi-line body.
        LOG_FORMAT = "%x00%H%x1f%s%x1f%b%x1e"

        # A textconv filter, an external diff driver, a forced colour setting or
        # a changed context width each rewrite the bytes the parser depends on.
        # None is a hypothetical: they are ordinary things to find in a
        # developer's git config. `diff.noprefix` is the sharpest of them --
        # it turns the header into `diff --git a.rb a.rb`, and every
        # `^diff --git a/… b/…` reader downstream, including this class's own
        # spec, stops matching.
        DIFF_HYGIENE = %w[
          --no-color --no-ext-diff --no-textconv
          --src-prefix=a/ --dst-prefix=b/ -U3
        ].freeze

        # Config that changes the BYTES rather than the content, pinned with `-c`
        # so the answer is the same however the setting arrives -- global,
        # repo-local, or `GIT_CONFIG_*`. Scrubbing the environment cannot reach
        # any of these, because they are configuration, not environment.
        #
        # `core.quotePath` defaults to ON, which renders `café.rb` as the literal
        # `"caf\303\251.rb"` -- not a filename any caller can open. It is quiet
        # rather than loud because the diff header quotes it too, so the numstat
        # and the diff agree with each other on the wrong answer. Paths carrying
        # a tab or a newline stay quoted regardless, so `split("\t", 3)` is
        # unaffected by turning this off.
        PINS = %w[core.quotePath=false].freeze

        # {PINS} as argv, for the callers that spell git themselves.
        CONFIG_PINS = PINS.flat_map { |pin| ["-c", pin] }.freeze

        # A `cat-file --batch` header for an object it found; a missing name
        # reads `<name> missing` and matches nothing.
        FOUND = /\A\h+ (?<type>\w+) (?<size>\d+)\z/n
        private_constant :FOUND

        # @param base [String] the ref the changeset is reviewed against; the
        #   MERGE BASE of this and `head` becomes {#base_ref}
        # @param head [String] the ref under review
        # @param repo_root [String] the repository to read
        # @param shell_out_factory [#call] builds the subprocess runner, injected
        #   as a factory exactly as {Forge::Gh} does, so a spec substitutes it
        # @raise [UnknownRef] if either ref does not resolve, or they share no
        #   history
        def initialize(base:, head: "HEAD", repo_root: Dir.pwd,
                       shell_out_factory: Shell::Out.public_method(:new))
          @repo_root = File.expand_path(repo_root)
          @git = Isolation::WalkedCheckout.of(@repo_root, shell_out_factory:)
          @head_ref = resolve!("head", head)
          @base_ref = merge_base!(base, head)
        end

        # @return [String] the merge base sha, frozen
        attr_reader :base_ref

        # @return [String] the head sha, frozen
        attr_reader :head_ref

        # @return [String] raw unified diff bytes. Binary-encoded on purpose: a
        #   diff carries whatever bytes the files carry, and a latin-1 hunk must
        #   not raise on its way to the parser.
        # @raise [Isolation::Checkout::Failed] when git cannot produce it, which is not an empty review
        def diff = @diff ||= @git.out("diff", *DIFF_HYGIENE, @base_ref, @head_ref, pins: PINS).b.freeze

        # @return [Array<Commit>] oldest-first, each carrying its own numstat.
        #   One subprocess for the whole walk: at the 810-file changeset §3.7
        #   measured, a `git show` per commit would be the dominant cost.
        # @raise [Isolation::Checkout::Failed] as {#diff} does
        def commits = @commits ||= parse_log(log_output).freeze

        # One file, as one revision holds it -- the only port message that
        # answers about a single path rather than the whole changeset.
        #
        # It exists because a diff is not enough to DRAW one: an editor showing
        # the old side against the new needs the whole old file, and a unified
        # diff carries only the hunks and three lines around them. Reading the
        # blob HERE rather than at the editor's diff opener is what keeps every
        # git invocation behind one method -- argv form, config pins and env
        # scrub included.
        #
        # A path the revision does not carry answers nil rather than raising:
        # "this file did not exist yet" is an ordinary fact about an added file,
        # and the caller distinguishing an empty old side from a missing one is
        # what makes it a fact rather than an error.
        #
        # @param revision [String] a commit-ish; {#base_ref} and {#head_ref} are
        #   the two this port resolves
        # @param path [String] repository-relative, as the diff spells it
        # @return [String, nil] the file's bytes, binary-encoded for {#diff}'s
        #   reason -- a file carries whatever bytes it carries, and a latin-1
        #   one must not raise on its way to a buffer
        def file_at(revision, path)
          shell = @git.run("show", "--end-of-options", "#{revision}:#{path}", pins: PINS)
          Shell::Out.ok?(shell) ? shell.stdout.b.freeze : nil
        end

        # {#file_at} for many sides through 1 `cat-file --batch -Z`, so a review
        # of N files costs 1 process instead of 2N. NUL framing is what lets a
        # name holding a newline be asked and answered; a missing name or a
        # non-blob (a directory, a submodule) answers nil. A failed batch raises
        # (an older git without `-Z`), never a per-file retry.
        #
        # @param requests [Array<Array(String, String)>] `[revision, path]` pairs
        # @return [Hash{Array, String, String => String, nil}] each pair's binary bytes
        def files_at(requests)
          return {} if requests.empty?

          shell = @git.run!("cat-file", "--batch", "-Z", error: Error,
                                                         input: requests.map { |rev, path| "#{rev}:#{path}\0" }.join)
          answers = blobs(shell.stdout.b)
          raise Error, "git cat-file answered #{answers.size} records for #{requests.size} requests" unless
            answers.size == requests.size

          requests.zip(answers).to_h
        end

        # The port's fifth message, answered by the source that never asks
        # anyone: the objects are in the local database and nothing fell back to
        # them.
        #
        # A Null Object, and its point is at the CONSUMER. Without it a renderer
        # asks `respond_to?(:diff_origin)` and branches on WHICH source it holds
        # -- a type test in duck costume -- and {Source}'s module doc records what
        # that conditional actually cost.
        # @return [DiffOrigin] always `fell_back? == false`
        def diff_origin = DiffOrigin.already_local

        # Whether the working tree holds this path exactly as {#head_ref} does,
        # which is when an editor may show the file on disk as the new side.
        #
        # @param path [String] repository-relative, as the diff spells it
        # @return [Boolean]
        def checked_out?(path)
          Checkout.new(head_ref: @head_ref) { |*argv, **opts| @git.run(*argv, pins: PINS, **opts) }.holds?(path)
        end

        private

        # One record per request, in order: `<sha> <type> <size>` NUL, the
        # bytes, NUL; or `<name> missing` NUL. {HistoryLiterals}' batch parser
        # splits headers on newlines, which a -Z header does not end with.
        def blobs(output)
          offset = 0
          answers = []
          while offset < output.bytesize
            stop = output.index("\0", offset)
            found = FOUND.match(output.byteslice(offset...stop))
            size = found ? found[:size].to_i : 0
            answers << (found && found[:type] == "blob" ? output.byteslice(stop + 1, size).freeze : nil)
            offset = stop + 1 + (found ? size + 1 : 0)
          end
          answers
        end

        # `--diff-merges=first-parent` is what stops a merge from silently losing
        # data: by default `git log --numstat` reports NOTHING for a merge, so a
        # file changed only by a hand resolution appears in {#diff} and in no
        # commit's numstat at all. First-parent is the reviewer's question --
        # "what did this merge bring onto the branch" -- and it also re-reports
        # what came in from the side, which is why the walk's line totals are a
        # lower bound on the diff's rather than equal to them.
        #
        # `--topo-order` because `--reverse` alone is DATE order: a commit whose
        # timestamp precedes its parent's would otherwise walk first, making
        # "oldest-first" a coincidence rather than a guarantee.
        #
        # Read as bytes, then decoded per field -- see {#text}.
        # `--encoding=UTF-8` makes git TRANSCODE a message from the encoding its
        # commit header declares, rather than handing over the original bytes for
        # {#text} to scrub into U+FFFD. A declared latin-1 `café` arrives as
        # proper UTF-8; scrubbing is then only the backstop for genuinely
        # undeclared or mislabelled bytes, which is what it should be.
        def log_output
          @git.out("log", "--reverse", "--topo-order", "--numstat", "--no-ext-diff",
                   "--encoding=UTF-8", "--diff-merges=first-parent", "--format=#{LOG_FORMAT}",
                   "--end-of-options", "#{@base_ref}..#{@head_ref}", pins: PINS).b
        end

        # A runner's stdout encoding is its own choice: a runner may tag it UTF-8 only
        # when the bytes HAPPEN to be valid and BINARY when not, {Shell::Out} always
        # UTF-8, so without this a field's encoding depends on the runner.
        # Records are NUL-separated, so the leading empty split is dropped rather
        # than indexed around.
        def parse_log(output)
          output.split("\0").reject(&:empty?).map { |record| parse_record(record) }
        end

        # These fields are journalled as JSON, where a BINARY string
        # warns today and raises in json 3.0, and invalid bytes raise now -- into
        # NDJSON, where one bad line breaks the parse of the experiment record.
        # Only {#diff} stays raw, because a diff carries whatever the files do.
        def parse_record(record)
          header, numstat = record.split("\x1e", 2)
          sha, subject, body = header.split("\x1f", 3)
          Commit.new(sha: Utf8.legible(sha).freeze, subject: Utf8.legible(subject).freeze,
                     body: Utf8.legible(body).strip.freeze, numstat: parse_numstat(numstat.to_s))
        end

        def parse_numstat(block)
          block.each_line.map(&:chomp).reject(&:empty?)
               .map { |line| file_stat(line.split("\t", 3)) }
               .freeze
        end

        # git spells a binary file's counts as `-`, and that is preserved as nil
        # rather than coerced to 0 -- see `FileStat`.
        #
        # UNQUOTED before it is decoded, and {PINS}' `core.quotePath=false`
        # is not enough on its own: that setting governs NON-ASCII paths, while a
        # name carrying a quote, a backslash, a tab or a newline is C-quoted
        # regardless. Left encoded, this side reports `"we\"ird.rb"` while the
        # DIFF side (which does unquote) reports `we"ird.rb`, and any consumer
        # that JOINS the two answers breaks on an ordinary file --
        # {Review::Changeset} groups files by commit by doing exactly that, and
        # refused a whole changeset over it. One decoder, at the edge both sides
        # cross: {Wire.unquote}.
        def file_stat((added, deleted, path))
          FileStat.new(path: Utf8.legible(Wire.unquote(path)).freeze,
                       added: count(added), deleted: count(deleted))
        end

        def count(field) = field == "-" ? nil : Integer(field, 10)

        # `--verify --quiet` exits nonzero with no output when the ref names
        # nothing, which is the whole check. `^{commit}` is what refuses a ref
        # that resolves to a tree or a blob rather than something diffable, and
        # `--end-of-options` makes leading-dash safety STRUCTURAL rather than
        # relying on rev-parse happening to reject `--upload-pack=…` as an
        # unknown option.
        def resolve!(role, ref)
          shell = @git.run("rev-parse", "--verify", "--quiet", "--end-of-options", "#{ref}^{commit}", pins: PINS)
          raise UnknownRef.unresolved(role, ref, @repo_root, shell) unless Shell::Out.ok?(shell)

          Utf8.legible(shell.stdout).strip.freeze
        end

        # Two roots have no merge base. Diffing against the empty tree instead
        # would silently present the entire branch as additions, which reads as a
        # successful review of a changeset nobody wrote.
        def merge_base!(base, head)
          shell = @git.run("merge-base", "--end-of-options", "#{base}^{commit}", @head_ref, pins: PINS)
          return Utf8.legible(shell.stdout).strip.freeze if Shell::Out.ok?(shell)

          # Only a failure pays for telling the two refusals apart.
          resolve!("base", base)
          raise UnknownRef.no_merge_base(base, head, @repo_root)
        end

        # One path of the working tree, measured against a head -- a class of its
        # own because {GithubPr} owes the same answer through its own `git`, and
        # must reach it without the fetch its object database would cost.
        #
        # BOTH halves, because either alone lies. A clean path under a HEAD
        # elsewhere is the head's bytes in a checkout whose every OTHER file --
        # the ones a language server resolves against -- is another revision;
        # HEAD at the head with the path edited is bytes nobody reviewed.
        class Checkout
          # git takes its pathspec mode from these, and GIT_LITERAL_PATHSPECS makes
          # `:(top,literal)` a filename matching nothing -- an edited file then
          # reads clean. Unset for the status call alone, `nil` deleting each in
          # the child as the shared scrub's own entries do.
          PATHSPEC_MODES = %w[GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS
                              GIT_ICASE_PATHSPECS].to_h { |name| [name, nil] }.freeze

          # @param head_ref [String] the sha the working tree is measured against
          # @yield [*argv, env:] runs one git command in the repository, with
          #   `env` merged over its usual environment, answering the finished
          #   shell out
          def initialize(head_ref:, &git)
            @head_ref = head_ref
            @git = git
          end

          # @param path [String] repository-relative
          # @return [Boolean]
          def holds?(path) = at_head? && clean?(path)

          private

          # An unborn branch answers nonzero and empty, which compares unequal.
          def at_head? = @git.call("rev-parse", "--verify", "--quiet", "HEAD").stdout.strip == @head_ref

          # `status` rather than `diff HEAD`, because an untracked file at a path
          # the head does not carry is dirty too and only status reports it --
          # ignored ones included, since `--ignored=matching` is what makes it
          # say so. An edit hidden by `--assume-unchanged` or `--skip-worktree`
          # reads clean: the human told git to look away, and this asks git.
          #
          # The pathspec is `top` so a source started in a subdirectory still
          # reads the path from the repository's root, and `literal` so `a[1].rb`
          # is a name and not a glob matching `a1.rb`. `--no-optional-locks`
          # keeps a QUERY from rewriting the human's index under their own git.
          def clean?(path)
            shell = @git.call("--no-optional-locks", "status", "--porcelain", "--untracked-files=all",
                              "--ignored=matching", "--", ":(top,literal)#{path}", env: PATHSPEC_MODES)
            Shell::Out.ok?(shell) && shell.stdout.empty?
          end
        end
      end
    end
  end
end
