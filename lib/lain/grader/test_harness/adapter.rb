# frozen_string_literal: true

require "json"

module Lain
  module Grader
    class TestHarness
      # How a test framework is DRIVEN and READ, as a duck three methods wide:
      #
      #   command(out_path:, paths:) -> argv  # writes the machine-readable result to a FILE
      #   stdout?                             # true: parse the child's stdout, not the FILE
      #   parse(document, exit_status)        # -> {passed:, failed:, errors:} name lists
      #   registration(subject:, root:)       # -> [Registration] edits the red step makes before its run
      #
      # `paths` narrow the run to those roots or files and follow the adapter's
      # own arguments; empty runs the whole suite.
      #
      # Writing to a FILE is the load-bearing choice: a child project's own
      # stdout warnings and deprecations then never interleave with the result
      # TestHarness parses. `Command` proves the duck with an explicit argv and
      # regexes, needing no second language installed.
      module Adapter
        # The framework's result file was unreadable as the format the adapter
        # expects (an empty file from a runner that died before writing, a
        # truncated document). Loud, because a silently-zeroed grade would read
        # as "everything failed" and hide the real breakage.
        class Unparseable < Lain::Error; end

        # One line the red step appends to a file so a framework compiles the subject's new file.
        Registration = Data.define(:path, :line)

        # One framework's fingerprint: what it is, what its presence looks like on
        # disk, the predicate that checks it, and how to build its adapter (nil
        # when the framework is recognized but its adapter is still a follow-up).
        Probe = Data.define(:framework, :looks_for, :match, :build)

        def self.rspec_root?(root)
          File.exist?(File.join(root, "Gemfile")) && Dir.exist?(File.join(root, "spec"))
        end

        def self.jest_root?(root)
          package = File.join(root, "package.json")
          File.exist?(package) && File.read(package).include?('"jest"')
        end

        def self.pytest_root?(root)
          File.exist?(File.join(root, "pyproject.toml")) || File.exist?(File.join(root, "pytest.ini"))
        end

        # A Cargo.toml sits beside an rspec project's Gemfile in a mixed repo, so
        # matching it would make detection ambiguous; cargo is chosen by name only.
        def self.declared_only?(_root) = false

        # rspec and cargo are the implemented runtimes; jest and pytest are recognized so
        # a match on them fails LOUD ("detected but unimplemented") rather than
        # silently pretending an unwritten adapter exists.
        PROBES = [
          Probe.new(framework: "rspec", looks_for: "a Gemfile beside a spec/ directory",
                    match: method(:rspec_root?), build: ->(_root, **) { Rspec.new }),
          Probe.new(framework: "cargo", looks_for: "nothing: a tests preset names it",
                    match: method(:declared_only?), build: ->(root, **kept) { Cargo.new(root, **kept) }),
          Probe.new(framework: "jest", looks_for: %(a package.json declaring "jest"),
                    match: method(:jest_root?), build: nil),
          Probe.new(framework: "pytest", looks_for: "a pyproject.toml or a pytest.ini",
                    match: method(:pytest_root?), build: nil)
        ].freeze

        # @param root [String] the project directory to fingerprint
        # @return [#command,#parse] the adapter for the single framework detected
        # @raise [Error] on no match, ambiguity, or an unimplemented match
        def self.detect(root)
          matched = PROBES.select { |probe| probe.match.call(root) }
          choose(root, matched)
        end

        # The framework's name without building its adapter, for a caller
        # choosing a test layout's preset: a layout needs only the name, so a
        # framework whose adapter is not written yet still has one.
        # @return [String, nil] nil when nothing matched or several did
        def self.framework(root)
          matched = PROBES.select { |probe| probe.match.call(root) }
          matched.first.framework if matched.one?
        end

        # The adapter builder for a framework a project DECLARED, so no file has
        # to betray it: a checkout without a Gemfile is still an rspec project.
        # @param name [String] a framework name, as a test layout's preset names it
        # @return [#call] `(root, mapping: nil, box: HostBox.detect) -> adapter`; the mapping is the project's TestLayout::Mapping,
        #   the box what an adapter that shells out runs in
        # @raise [Error] naming the framework when no probe has an adapter for it
        def self.for(name)
          probe = PROBES.find { |candidate| candidate.framework == name }
          unless probe
            raise Error,
                  "no adapter for test framework #{name}: not one of #{PROBES.map(&:framework).join(", ")}"
          end
          raise Error, "the #{name} adapter is not implemented yet" if probe.build.nil?

          probe.build
        end

        def self.choose(root, matched)
          # Detection could not single out a framework: nothing matched, more than
          # one did, or the one that matched has no adapter written yet. It names
          # every probe it tried so the failure is diagnosable, and it never
          # guesses -- an explicit `adapter:` is the way past it.
          raise Error, "no test framework detected in #{root} -- probed for #{probed}" if matched.empty?

          if matched.size > 1
            names = matched.map(&:framework).join(", ")
            raise Error, "ambiguous test framework in #{root}: #{names} all matched"
          end

          probe = matched.first
          if probe.build.nil?
            raise Error, "detected #{probe.framework} in #{root}, but its adapter is not implemented yet"
          end

          probe.build.call(root)
        end

        def self.probed
          PROBES.map { |probe| "#{probe.framework} (#{probe.looks_for})" }.join("; ")
        end

        # RSpec via its JSON formatter written to a file. A failing example is
        # named by its `full_description` so `#why` reads.
        class Rspec
          # The line rspec quotes a failure on, whatever leads the message ("An
          # error occurred ...", "While loading ... a `raise SyntaxError`"), and
          # whether or not it is coloured; its notes carry no such line.
          ERROR_MESSAGE = %r{^(?:\e\[[\d;]*m)*Failure/Error:}
          def stdout? = false

          def lockfile = "Gemfile.lock"

          def build_dir = nil

          def registration(**) = []

          # A test written before its subject describes a constant only the
          # subject will define; any other missing constant stays a load error.
          def awaiting_subject?(errors, subject:, root:, **)
            return false if File.exist?(File.join(root, subject))

            wanted = File.basename(subject, ".rb").camelize
            errors.all? { |text| missing_constants(text).then { |names| names.any? && names.all?(wanted) } }
          end

          def command(out_path:, paths: [])
            ["rspec", "--format", "json", "--out", out_path, *paths]
          end

          def parse(document, exit_status)
            report = JSON.parse(document)
            examples = report.fetch("examples", [])
            { passed: names(examples, "passed"),
              failed: names(examples, "failed"),
              errors: errors_of(report) }
          rescue JSON::ParserError => e
            raise Unparseable, "rspec produced no parseable JSON result (exit #{exit_status}): #{e.message}"
          end

          private

          def missing_constants(text)
            text.scan(/uninitialized constant (\S+)/).flatten.map { |name| name.split("::").last }
          end

          def names(examples, status)
            examples.select { |example| example["status"] == status }
                    .map { |example| example.fetch("full_description") }
          end

          # A load crash is counted in the summary AND described in the
          # document's `messages` -- rspec routes it through the formatter, so
          # it lands in the FILE, not on stderr. Those messages are the real
          # diagnostic; the generic label is a fallback for a count with no text.
          # The summary's count is the number, and only messages quoting a
          # failure describe one: rspec's notes ("Run options: ...", "No
          # examples found.") share the list, before and after the errors.
          def errors_of(report)
            count = report.dig("summary", "errors_outside_of_examples_count").to_i
            described = report.fetch("messages", []).grep(ERROR_MESSAGE)
            described + (described.size...count).map { |i| "error outside of examples ##{i + 1}" }
          end
        end

        # A runtime-free adapter: an explicit argv built around the out-file
        # path, plus regexes naming the cases in that file. Any tool that can be
        # told to write its results to a path fits, which is how the seam is
        # proven without a second language runtime. A regex's first capture
        # group names the case; absent a group, the whole match names it.
        class Command
          MATCHES_NOTHING = /(?!)/

          def initialize(out_argv:, passed:, failed:, errors: MATCHES_NOTHING)
            @out_argv = out_argv
            @passed = passed
            @failed = failed
            @errors = errors
          end

          def command(out_path:, paths: []) = @out_argv.call(out_path) + paths

          def stdout? = false

          def lockfile = nil

          def build_dir = nil

          def awaiting_subject?(*, **) = false

          def registration(**) = []

          def parse(document, _exit_status)
            { passed: scan(document, @passed),
              failed: scan(document, @failed),
              errors: scan(document, @errors) }
          end

          private

          def scan(document, pattern)
            document.lines.filter_map { |line| named(line, pattern) }
          end

          def named(line, pattern)
            match = pattern.match(line)
            match && (match[1] || match[0]).strip
          end
        end
      end
    end
  end
end
