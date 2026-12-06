# frozen_string_literal: true

module Lain
  module Sandbox
    class NestedRepos
      # What git lists as untracked in the checkout, with no ignore rule applied and every wholly untracked directory
      # collapsed to one entry. A directory that holds a `.git` is its own entry wherever it lies, which is what makes
      # this a cheap way to find the places a repository can be.
      #
      # Asked of lain's pinned git as the box audit asks it, with the settings that would run a program, or trust a
      # cache a call could have written, forced off.
      class Untracked
        # A config that includes a fifo holds git's read for ever, so the ask is bounded.
        TIMEOUT = 10
        ARGV = %w[git -c core.fsmonitor=false -c core.untrackedCache=false ls-files -z --others --directory].freeze

        # @param root [String] the checkout, absolute
        def initialize(root:)
          @root = root
        end

        # @return [Array<String>, nil] each path relative to the checkout, a directory with a trailing slash; nil
        #   when the checkout is no repository git will read, or lain does not run git there
        def entries
          return unless File.exist?(File.join(@root, ".git")) && Isolation::Clone::Guard.refusal(@root).empty?

          env = GitEnv::SPAWN.merge("GIT_CEILING_DIRECTORIES" => File.dirname(@root))
          out = Shell::Out.new(*ARGV, environment: env, cwd: @root, timeout: TIMEOUT).run_command
          out.stdout.b.split("\0").map { _1.force_encoding(Encoding::UTF_8) } if Shell::Out.ok?(out)
        rescue Shell::Out::Timeout, SystemCallError
          nil
        end
      end
    end
  end
end
