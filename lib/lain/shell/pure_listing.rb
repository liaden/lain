# frozen_string_literal: true

module Lain
  module Shell
    # Whether a whole bash call only lists: every command is a bare `ls` or `echo`, with plain words and no redirect
    # but stderr to the null device or into stdout, and `ls` is the system's own binary. Anything else may make a
    # name a listing prints reach a reader, or make `ls` itself something that reads, and a shape lain did not
    # enumerate is one it cannot rule out, so a call is pure only by matching all of this. `stat` and `find` are
    # not here: their options (`find -files0-from`, `stat --format`) can print a file's bytes.
    module PureListing
      LISTER = "ls"
      # A builtin, so a PATH file cannot stand in for it; a function, alias or `enable -n` that could is a
      # command or definition this shape already refuses.
      ECHO = "echo"
      SEPARATORS = [";", "&&", "||"].freeze
      # Brace expansion and a quoted run beside a bare one parse as `concatenation`, and a compound, a heredoc or an
      # assignment has a kind of its own, so none is here.
      KINDS = %w[program list command command_name word number raw_string string file_redirect
                 redirected_statement].freeze
      # Expansion and substitution, plus `<` and `>` (process substitution) and `\` (an escape that hides the
      # characters above from this match).
      EXPANDING = /[$`(){}<>\\]/
      QUOTED = /['"]/
      # Stderr to the null device or into stdout, which is the captured output and never a file: any redirect of
      # stdout itself is absent from this list, so `2>&1 >f` and `>f 2>&1` are refused.
      REDIRECTS = [["2", ">", File::NULL], %w[2 >& 1]].freeze

      # Answers whether `ls` runs the system's own binary, through the resolver the run's bash tool holds, so an
      # image resolver answers for a container.
      class Trust
        # @param resolver [#for] whatever resolves a program for the run's bash tool, a container image's included
        # @param worker_env [WorkerEnv] the env and directory the call runs under
        def initialize(resolver:, worker_env:)
          @resolver = resolver
          @worker_env = worker_env
        end

        # Trusted when, now, the resolver finds a system file with nothing shadowing, skipped before or wrapping
        # it and no anomaly in the env. The residual: a binary planted into an earlier PATH directory between
        # this check and the run.
        #
        # @param program [String] a bare name
        # @return [Boolean]
        def trusted?(program)
          found = bound.call(term(program)).first
          found.klass == :system && [found.shadowed, found.anomalies, found.wrappers, found.skipped].all?(&:empty?)
        end

        private

        def bound = @bound ||= @resolver.for(@worker_env)

        def term(program)
          Term.new(pipelines: [Term::Pipeline.new(stages: [Term::Stage.new(argv: [program], discards: [])])])
        end
      end

      # @param result [Parse::Result]
      # @param trust [#trusted?] whether `ls` runs the system's own binary
      # @return [Boolean]
      def self.match?(result, trust:) = shaped?(result) && (!lists?(result) || trust.trusted?(LISTER))

      def self.shaped?(result)
        result.covered? && result.stages.any? && result.separators.all? { SEPARATORS.include?(_1.text) } &&
          (result.kinds - KINDS).empty? && plain_redirects?(result) && result.stages.all? { listing?(_1) }
      end

      def self.plain_redirects?(result)
        result.redirects.all? { REDIRECTS.include?([_1.descriptor, _1.operator, _1.target]) && _1.extra_words.empty? }
      end

      def self.listing?(stage)
        program, *words = stage.argv
        return false if words.any?(EXPANDING)

        program == ECHO || (program == LISTER && words.none?(QUOTED))
      end

      def self.lists?(result) = result.stages.any? { _1.argv.first == LISTER }
      private_class_method :shaped?, :plain_redirects?, :listing?, :lists?
    end
  end
end
