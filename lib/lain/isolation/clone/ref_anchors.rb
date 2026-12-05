# frozen_string_literal: true

module Lain
  module Isolation
    class Clone
      # What a clone's removal owes upstream: an anchor for each commit a child kept in the clone's own refs and
      # reflogs (a stash, a branch, a tag, a commit it reset away from). They go with the clone, and its HEAD alone
      # misses them.
      class RefAnchors
        KEPT = "lain: anchored a removed clone's ref or reflog commit"

        # @param repo_root [String] any checkout of the repository
        # @param shell_out_factory [#call] builds the subprocess runner
        def initialize(repo_root:, shell_out_factory:)
          @shell_out_factory = shell_out_factory
          @repo = WalkedCheckout.of(repo_root, shell_out_factory:)
          @plain = Worktree::Anchorage.new(repo_root:, shell_out_factory:)
        end

        # A clone that is gone or was tampered with is read by no git: nothing in it is lain's to run.
        #
        # @param path [String] a clone
        # @raise [Worktree::Anchorage::Unwritten] when any of its commits could not be anchored
        def keep(path)
          return unless File.directory?(path) && Guard.tampered(path).empty?

          tree = Guarded.new(path, clone: path, shell_out_factory: @shell_out_factory)
          heads = tree.out("for-each-ref", "--format=%(objectname)").split |
                  tree.out("reflog", "show", "--all", "--format=%H").split
          fetched(path, heads)
          heads.each { |head| @plain.keep(held_entry(path, head), reason: KEPT) }
        rescue Checkout::Failed => e
          raise Worktree::Anchorage::Unwritten, "the refs of #{path} could not be read: #{e.message}"
        end

        private

        # One fetch for every commit, so the anchors that follow find them already in upstream.
        def fetched(path, heads)
          return if heads.empty?

          shell = @repo.run("fetch", "--quiet", "--no-tags", "--no-write-fetch-head", path, *heads,
                            pins: ["transfer.fsckObjects=true"])
          return if Shell::Out.ok?(shell)

          raise Worktree::Anchorage::Unwritten, "#{path} could not be fetched: #{shell.stderr.strip}"
        end

        def held_entry(path, head)
          Worktree::Registry::Entry.new(path:, head:, branch: "", lock: LeaseLock::UNLOCKED, seal: "")
        end
      end
    end
  end
end
