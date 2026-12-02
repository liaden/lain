# frozen_string_literal: true

require "shellwords"

module Lain
  module Isolation
    class Worktree
      # A worktree's lock as lain reads it once the tree no longer matches its registration: held against
      # everything, whatever its lock file says.
      Tampered = Data.define(:found, :path) do
        # @param found [String] what does not match
        # @param path [String] the tree
        # @return [String] the sentence every refusal of a tampered worktree carries
        def self.refusal(found, path)
          tree = Shellwords.escape(path)
          "#{found}; lain runs no git here, so a human must look: keep what you want from it, then run " \
            "`rm -rf #{tree}`, `git worktree unlock #{tree}` and `git worktree prune` in its repository"
        end

        def held?(_table) = true

        def abandoned?(_table) = false

        def why(_table) = self.class.refusal(found, path)

        def aged_from(created) = created
      end
    end
  end
end
