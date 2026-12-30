# frozen_string_literal: true

require "tmpdir"

module Lain
  module Grader
    # Grade a project by running its OWN test suite -- the deterministic grader
    # for a code-writing arm, where "how good was this?" is answered by the
    # subject's tests, not a rubric. `#grade` shells the suite out under the
    # subject's WorkerEnv (cwd = the checkout under test), reads the framework's
    # machine-readable result (a file, or stdout for an adapter that says so), and
    # folds the pass/fail counts into a {Grader::Grade}: score is the passing fraction,
    # it passes only when nothing failed or errored, and `#why` names the
    # failing cases.
    #
    # Two hazards this class is built around. First, a file adapter reads its
    # result from a file, so a child project's deprecation noise cannot corrupt
    # the parse; an adapter that declares `stdout?` accepts
    # that risk. Second, the child must not
    # inherit the HOST's framework context: a Lain suite runs under
    # `bundle exec`, whose BUNDLE_*/BUNDLER_*/RSPEC_* vars and RUBYOPT would make the child resolve
    # LAIN's Gemfile and config instead of the subject's. That scrub lives on
    # {Lain::Exec}, where every backend that spawns a child reads it.
    #
    # LIMITATION worth stating honestly: because BUNDLE_GEMFILE is scrubbed, the
    # subject's tests run under the HOST's gem resolution, not the subject's own
    # Gemfile.lock -- a subject cannot opt back into its own bundle through this
    # harness. True per-subject dependency isolation belongs to an out-of-process
    # exec boundary, not to this env override.
    #
    # The framework is a duck ({Adapter}); detection is loud (no silent guess),
    # and an explicit `adapter:` always wins.
    class TestHarness
      # The child ran past its bound. Wraps {Shell::Out::Timeout} in an error
      # naming the command and the limit, so a caller catches one type here.
      class Timeout < Lain::Error; end

      STDERR_KEPT = 2000

      # A hung or runaway suite (an infinite loop in a test, a wedged child) must
      # not stall the bench that grades it, so the child is always bounded. 300s
      # is generous enough for a substantial real suite yet finite; a spec injects
      # a tiny value, and a slow real suite raises it deliberately at the call
      # site rather than inheriting the runner's 600s default.
      DEFAULT_TIMEOUT = 300

      # rspec reports a load crash (SyntaxError, a missing require) in the JSON
      # document's `messages`, not on stderr -- and the diagnostic LEADS, with the
      # backtrace trailing. So the errored `why` carries the HEAD of the error
      # text (where the error type and location live), not a tail that would drop
      # the very line that names the failure.
      ERROR_DETAIL_LINES = 12

      # The framework adapter, for a caller that must ask it what a run's errors mean.
      attr_reader :adapter

      # @param root [String] the project directory whose framework is detected
      # @param adapter [#command,#stdout?,#parse, nil] an explicit adapter; nil auto-detects
      # @param timeout [Numeric] seconds the child suite may run before {Timeout}
      # @param shell_out_factory [#call] the subprocess runner, injected as a
      #   factory as {Tools::Bash} and the isolation backends do
      # @param box [#wrap, #audited] wraps the suite's command and audits the checkout around it; the suite is
      #   agent-written code, so it is boxed wherever bwrap and a user namespace work, and only the env scrub elsewhere
      def initialize(root, adapter: nil, timeout: DEFAULT_TIMEOUT,
                     shell_out_factory: Shell::Out.public_method(:new), box: Isolation::HostBox.detect)
        @root = File.expand_path(root.to_s)
        @adapter = adapter || Adapter.detect(@root)
        @timeout = timeout
        @shell_out_factory = shell_out_factory
        @box = box
        freeze
      end

      # A path asked to run is not there. Refused before anything spawns:
      # rspec would take it for a file to load, and a LoadError graded as a
      # failing suite reads as broken work rather than a missing directory.
      class MissingPaths < Lain::Error; end

      # What one run reported: the example names in each state, and the
      # child's stderr for a runner that writes its crash there instead.
      Run = Data.define(:passed, :failed, :errors, :stderr) do
        def total = passed.size + failed.size + errors.size
        def clean? = failed.empty? && errors.empty?
      end

      # @param worker_env [#cwd,#env] where and under what env the suite runs
      # @param paths [Array<String>] see {#run}
      # @return [Lain::Grader::Grade] score = passing fraction; passes iff nothing failed/errored
      def grade(worker_env, paths: [])
        to_grade(run(worker_env, paths:))
      end

      # The result file lives in a fresh tempdir, not the project, so running
      # leaves the subject's tree untouched. A box hides the system tmp, so the
      # dir is bound writable or the parse would read an empty file.
      #
      # @param worker_env [#cwd,#env] where and under what env the suite runs
      # @param paths [Array<String>] what to run, relative to the worker's cwd
      #   -- a level root, so a unit-level criterion runs the unit tests; empty
      #   runs the whole suite
      # @return [Run]
      # @raise [MissingPaths] naming each path absent from the worker's cwd
      def run(worker_env, paths: [])
        present!(worker_env.cwd, paths)
        Dir.mktmpdir("lain-test-harness") do |dir|
          out_path = File.join(dir, "result")
          argv = @adapter.command(out_path:, paths:)
          shell = @box.audited(worker_env.cwd) do |git|
            boxed = @box.wrap(argv, cwd: worker_env.cwd, env: Exec.child_env(worker_env.env), writable: [dir], git:)
            @shell_out_factory.call(*boxed.argv, cwd: worker_env.cwd, environment: boxed.env, timeout: @timeout)
                              .tap { capture(_1, argv) }
          end
          outcome(out_path, shell)
        end
      end

      private

      def present!(cwd, paths)
        absent = paths.reject { |path| File.exist?(File.expand_path(path, cwd)) }
        raise MissingPaths, "#{absent.join(", ")} not found under #{cwd}; nothing was run" unless absent.empty?
      end

      def outcome(out_path, shell)
        document = @adapter.stdout? ? shell.stdout.to_s : file_document(out_path)
        Run.new(**@adapter.parse(document, shell.exitstatus), stderr: shell.stderr)
      rescue Adapter::Unparseable => e
        raise Adapter::Unparseable, "#{e.message}#{last_words(shell.stderr)}"
      end

      # Bounded and escaped, since the suite writes these bytes and the message reaches a terminal and the Journal.
      def last_words(stderr)
        tail = Utf8.legible(stderr).strip
        tail.empty? ? "" : "\nstderr:\n#{Utf8.escaped(tail[-STDERR_KEPT..] || tail, keep: "\n")}"
      end

      def file_document(out_path) = File.exist?(out_path) ? File.read(out_path) : ""

      def capture(shell, argv)
        shell.run_command
      rescue Shell::Out::Timeout => e
        raise Timeout, "test command `#{argv.join(" ")}` exceeded the #{@timeout}s timeout: #{e.message}"
      end

      def to_grade(run)
        # The child ran under the detected framework but reported zero examples --
        # a broken run, not a passing one, so it fails loud rather than dividing by
        # zero into a meaningless score.
        raise Error, "the suite in #{@root} reported no examples -- nothing to grade" if run.total.zero?

        Grade.new(score: run.passed.size.fdiv(run.total), pass: run.clean?, why: why(run))
      end

      def why(run)
        return "all #{run.total} examples passed" if run.clean?

        problems = run.failed.map { |name| "failed: #{name}" }
        problems += ["errored: #{error_detail(run.errors, run.stderr)}"] unless run.errors.empty?
        "#{run.passed.size}/#{run.total} examples passed; #{problems.join("; ")}"
      end

      # The real diagnostic, from wherever the runner put it (the parsed error
      # names, then the child's stderr), ANSI-stripped and bounded to the leading
      # lines so a full backtrace never floods the Grade.
      def error_detail(errors, stderr)
        text = (errors + [stderr.to_s]).join("\n").gsub(/\e\[[0-9;]*m/, "")
        text.lines.map(&:rstrip).reject(&:empty?).first(ERROR_DETAIL_LINES).join("\n")
      end
    end
  end
end
