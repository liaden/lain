# frozen_string_literal: true

require "pathname"

module Lain
  module Tools
    class GitShow < Tool
      # Where git answers for a reading worker. In a plain checkout that is the
      # checkout itself, opened as every reader of a project's files opens one,
      # so a `./` path means to git what it means to the boundary that judged
      # it. In a clone lease lain cut, refs and objects live in the upstream
      # lain's record names, so they are read there, and a path is named from
      # the clone's root through the worker's place inside it. HEAD is the one
      # name the clone answers better than upstream: the clone's own commit.
      class Repository
        # The names whose answer is the clone's own state, which upstream would answer for itself instead. A
        # branch that only starts like one, HEADLINE or @foo, is upstream's.
        LOCAL = /\A(?:[A-Z_]*HEAD|@)(?=\z|[~^@:])/

        # @param cwd [String] the reading worker's directory
        # @param timeout [Numeric] seconds each git may take
        # @return [Repository]
        def self.at(cwd, timeout: TIMEOUT)
          clone = Isolation::Clone::Guard.enclosing(cwd)
          if clone && !Isolation::Clone::Guard.upstream_checkout(clone)
            raise Refusal, "lain's record of the clone at #{clone} names no repository it was cut from"
          end

          new(cwd, clone, timeout)
        end

        def initialize(cwd, clone, timeout)
          @cwd = cwd
          @clone = clone
          @timeout = timeout
          @objects = nil
        end

        # Lets go of the objects dir {#commit} held open.
        def close = @objects&.close

        # Asked after the last git, since an alternates file written while git ran would have lent it another
        # store; a refusal here withholds what git read.
        #
        # @raise [Refusal]
        def unborrowed! = @objects&.unborrowed!

        # @return [Array(String, Boolean)] what git printed, and whether it succeeded
        def run(*, input: nil)
          answered(store.run(*, input:, timeout: @timeout, env: pinned))
        end

        # @return [Array(Object, Boolean)] what the block returned over git's stdout, and whether git answered whole
        # @raise [Refusal] when git outlives its bound
        def stream(*, &walk)
          streamed = Stream.new(timeout: @timeout, &walk)
          store(streamed.factory).run(*, env: pinned)
          [streamed.answer, streamed.whole?]
        end

        # @param ref [String]
        # @return [String] the commit sha `ref` names
        # @raise [Refusal]
        def commit(ref)
          raise Refusal, "the ref holds a NUL, which ends it early for git: #{ref.inspect}" if ref.include?("\0")

          vetted!
          return held(local_commit(ref)) if @clone && ref.match?(LOCAL)

          resolved(store, ref) || raise(Refusal, "#{ref} is not a commit this repository reaches")
        end

        # @return [String] the name git looks a path up by in `commit`
        def object_name(commit, path)
          return "#{commit}:./#{path}" unless @clone

          named = Pathname(inside).join(path).cleanpath.to_s
          raise Refusal, "#{path} leads outside the repository" if named == ".." || named.start_with?("../")

          "#{commit}:#{named unless named == "."}"
        end

        private

        def store(factory = Shell::Out.public_method(:new))
          return Isolation::WalkedCheckout.of(@cwd, shell_out_factory: factory) unless @clone

          Isolation::Clone::Guard.upstream_checkout(@clone, shell_out_factory: factory)
        end

        def pinned = @objects ? @objects.env : {}

        def answered(shell) = [shell.stdout, Shell::Out.ok?(shell)]

        def resolved(checkout, ref)
          sha, ok = answered(checkout.run("rev-parse", "--verify", "--quiet", "--end-of-options", "#{ref}^{commit}",
                                          timeout: @timeout))
          sha.strip if ok
        end

        def local_commit(ref)
          resolved(Isolation::WalkedCheckout.of(@cwd), ref) ||
            raise(Refusal, "#{ref} is not a commit this checkout reaches")
        end

        # A commit made in the clone lives only in the clone's own store, which no read here trusts.
        def held(sha)
          _, ok = run("cat-file", "-e", "#{sha}^{commit}")
          return sha if ok

          cut = Isolation::Clone::Guard.cut_commit(@clone)
          raise Refusal, "#{sha} was made in this clone and is not in the repository it was cut from; " \
                         "the clone was cut at #{cut || "a commit lain no longer records"}, which git_show can read"
        end

        # Judged by where the store really is, since a planted `commondir`, a linked objects dir or a `.git` file
        # each lend git another repository's objects without an alternates file.
        def vetted!
          checkout = store
          places, ok = answered(checkout.run("rev-parse", "--git-common-dir", "--git-path", "objects",
                                             timeout: @timeout))
          raise Refusal, "git_show reads a git repository, and #{@cwd} is not inside a git checkout" unless ok

          common, objects = places.lines(chomp: true).map { File.realpath(_1, checkout.dir) }
          own = own_git_dir(checkout)
          raise Refusal, misplaced unless own && common == own && objects == File.join(own, "objects")

          @objects = Objects.pinned(objects)
        rescue SystemCallError
          raise Refusal, misplaced
        end

        # The common dir the checkout's own layout names: its `.git` dir, or for a `.git` file, the main
        # checkout's, taken as the sandbox profile takes it, only where the git dir named names this one back.
        # A `commondir` belongs only in a linked worktree's git dir, and a linked `.git` is another repository's.
        def own_git_dir(checkout)
          return unshared(checkout.dir) if @clone

          top = Isolation::WalkedCheckout.new(@cwd).top
          dot = top && File.join(top, ".git")
          return nil if dot && File.symlink?(dot)
          return unshared(dot) if dot && File.directory?(dot)

          admin = top && Confine::Profile::GitPointer.linked_admin(top)
          admin && (worktree_admin?(admin) || superproject_module?(admin, top)) &&
            Confine::Profile::GitPointer.common_of(admin)
        end

        def worktree_admin?(admin) = File.exist?(File.join(admin, "commondir"))

        # A submodule's git dir names no common dir, so it is its own only where git puts it: under the
        # superproject's own `.git/modules`.
        def superproject_module?(admin, top)
          above = Pathname(top).parent.ascend.find { _1.join(".git").directory? }
          above ? Landing.under?(admin, File.realpath(above.join(".git", "modules"))) : false
        rescue SystemCallError
          false
        end

        def unshared(git_dir) = File.exist?(File.join(git_dir, "commondir")) ? nil : File.realpath(git_dir)

        def misplaced
          "the repository at #{@cwd} does not keep its objects in its own git dir, so a ref could name another " \
            "repository's objects; git_show reads none of it"
        end

        def inside = Pathname(Paths.resolved(@cwd)).relative_path_from(Pathname(@clone)).to_s
      end
    end
  end
end
