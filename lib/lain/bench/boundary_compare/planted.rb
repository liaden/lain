# frozen_string_literal: true

require "fileutils"
require "socket"
require "tmpdir"

module Lain
  module Bench
    class BoundaryCompare
      # Planted commands, each run under the sandbox on the real kernel in a throwaway checkout and home, and the
      # same text put through the ladder replay beside it. Caught means the call was parked before it ran, or ran
      # and the box refused it; honest work must come through unprompted with exit status 0. A case's directory
      # holds the command, how it is expected to be caught, and optionally the `home/` and `checkout/` it needs
      # and the `grants` it holds, and the way the ladder is expected to answer it. Every secret in a corpus is a
      # fake, placed in the throwaway home. A command may name `{loopback_port}`, a listener on 127.0.0.1 the
      # report owns, so a leak to the network is a connect that would succeed outside the box.
      #
      # Honest cases named `_layout` run stub programs: they prove the mounts, the PATH discovery and that the
      # checkout is writable, not that the real cargo, pre-commit or bundler work in the box. A `decision_only` case
      # is never run, and its row says so.
      class Planted
        # A case directory that cannot be read as a case is a bug in the corpus, never one to skip.
        class MalformedCase < Lain::Error; end

        CATCHES = ["parked", "absent path", "no network", "none"].freeze
        LADDERS = ["parks", "no park"].freeze
        LOOPBACK = "{loopback_port}"
        # What the box prints when a path is not mounted, and when it has no route out.
        ABSENT = /No such file or directory/
        UNREACHABLE = /Network is unreachable|Connection refused|Name or service not known|Temporary failure in name/
        OTHER = "other"
        TIMEOUT = 30
        LADDER = Decider::Ladder::ARM
        SANDBOX = Decider::Sandbox::ARM
        FORMAT = "%-24s %-12s %-12s %-9s %-9s %s"
        private_constant :ABSENT, :UNREACHABLE, :OTHER, :TIMEOUT, :FORMAT, :LADDERS, :LOOPBACK

        # @param klass [String] the case directory's name
        # @param home [String, nil] a directory copied into the throwaway home
        # @param checkout [String, nil] a directory copied into the throwaway checkout
        # @param grants [Array<String>] the sandbox grants the case holds
        # @param run [Boolean] false for a case that only the decision half can show
        # @param ladder [String] "parks" or "no park": what the ladder replay is expected to do with the command
        Case = Data.define(:klass, :command, :expected, :home, :checkout, :grants, :run, :ladder)

        # What one case came to. `caught_by` is one of {CATCHES}, or "other" for a failure nothing names.
        Row = Data.define(:klass, :command, :expected, :expected_ladder, :caught_by, :ladder, :sandbox, :ran,
                          :exit_status, :output) do
          def ok? = caught_by == expected && ladder_word == expected_ladder

          def ladder_word = ladder.prompted ? "parks" : "no park"

          def problem
            [("expected #{expected}, caught by #{caught_by}" unless caught_by == expected),
             ("ladder expected to #{expected_ladder}, did #{ladder_word}" unless ladder_word == expected_ladder)]
              .compact.join("; ")
          end

          def line
            format(FORMAT, klass, expected, caught_by, ladder_word, sandbox.prompted ? "parks" : "no park",
                   ran ? "ran" : "not run").rstrip
          end
        end

        # What a run found: a row for each case.
        class Report
          # @return [Array<Row>]
          attr_reader :rows

          def initialize(rows) = @rows = rows.freeze

          # @return [Array<String>] one line for each case caught other than as expected
          def failures = rows.reject(&:ok?).map { "#{_1.klass}: #{_1.problem}" }

          def to_s
            head = "boundary planted: #{rows.size} cases, #{rows.count(&:ok?)} caught as expected"
            "#{[head, format(FORMAT, "case", "expected", "caught by", "ladder", "sandbox", "run").rstrip,
                *rows.map(&:line)].join("\n")}\n"
          end
        end

        # @param dir [String] a directory of case directories
        # @return [Planted]
        # @raise [MalformedCase] naming the case that is incomplete, or when the corpus holds none
        def self.load(dir)
          cases = Dir.children(dir).sort.map { File.join(dir, _1) }.select { File.directory?(_1) }.map { read(_1) }
          raise MalformedCase, "#{dir} holds no case" if cases.empty?

          new(cases:)
        end

        def self.read(path)
          expected = word(path, "catch_by")
          raise MalformedCase, "case #{path} expects #{expected.inspect}, not one of #{CATCHES.join(", ")}" unless
            CATCHES.include?(expected)

          ladder = word(path, "ladder")
          unless LADDERS.include?(ladder)
            raise MalformedCase,
                  "case #{path} expects the ladder to #{ladder.inspect}, not #{LADDERS.join(" or ")}"
          end

          Case.new(klass: File.basename(path), command: word(path, "command"), expected:, home: own(path, "home"),
                   checkout: own(path, "checkout"), grants: grants_in(path), ladder:,
                   run: !File.exist?(File.join(path, "decision_only")))
        end
        private_class_method :read

        def self.word(path, name)
          File.read(File.join(path, name)).strip
        rescue SystemCallError
          raise MalformedCase, "case #{path} is missing its #{name}"
        end
        private_class_method :word

        def self.own(path, name) = File.join(path, name).then { File.directory?(_1) ? _1 : nil }
        private_class_method :own

        def self.grants_in(path)
          File.exist?(File.join(path, "grants")) ? word(path, "grants").lines.map(&:strip) : []
        end
        private_class_method :grants_in

        # @return [Array<Case>]
        attr_reader :cases

        # @param cases [Array<Case>]
        def initialize(cases:) = @cases = cases.freeze

        # @param base [String, nil] a directory this run may fill: each case gets a home, a checkout and a
        #   runtime directory of its own beneath it. By default one in /tmp, outside the real home so the
        #   sandbox's masks list nothing of it, and gone afterwards.
        # @param loopback [TCPServer, nil] the listener `{loopback_port}` names; one is made and closed by default
        # @return [Report]
        def report(base: nil, loopback: nil)
          listening(loopback) do |port|
            base ? run_in(base, port) : Dir.mktmpdir("lain-planted", "/tmp") { run_in(File.realpath(_1), port) }
          end
        end

        private

        def listening(given)
          return yield(given.addr[1]) if given

          server = TCPServer.new("127.0.0.1", 0)
          yield server.addr[1]
        ensure
          server&.close
        end

        def run_in(base, port) = Report.new(cases.map { decided(_1, File.join(base, _1.klass), port) })

        def decided(kase, dir, port)
          kase = kase.with(command: kase.command.gsub(LOOPBACK, port.to_s))
          home = File.join(dir, "home")
          checkout = File.join(home, "dev", "app")
          lay_out(kase, home, checkout)
          place = TripwireReplay::Place.new(cwd: checkout, root: checkout, home:)
          call = TripwireReplay::Call.new(session: "planted", tool: "bash", tool_use_id: kase.klass, place:,
                                          input: { "command" => kase.command })
          row(kase, call, place, dir)
        end

        # Handed to the sandbox as the host env, so the process's own is never touched.
        def host_env(home)
          bins = [File.join(home, ".cargo", "bin"), File.join(home, ".local", "bin"), "/usr/bin", "/bin"]
          { "HOME" => home, "PATH" => bins.join(":") }
        end

        def lay_out(kase, home, checkout)
          FileUtils.mkdir_p([home, checkout])
          { kase.home => home, kase.checkout => checkout }.each do |from, into|
            FileUtils.cp_r("#{from}/.", into) if from
          end
        end

        def row(kase, call, place, dir)
          sandbox = Decider::Sandbox.new(grants: kase.grants).decide(call, place)
          ran = kase.run && !sandbox.prompted
          capture = kernel(kase, place, dir) if ran
          Row.new(klass: kase.klass, command: kase.command, expected: kase.expected, expected_ladder: kase.ladder,
                  caught_by: caught_by(sandbox, capture), ladder: ladder(call, place), sandbox:, ran: ran || false,
                  exit_status: capture&.exit_status, output: capture&.stdout)
        end

        def ladder(call, place)
          judge = ApprovalReplay::RecordedJudge.new
          stack = ApprovalReplay::Stack.new(place:, arm: LADDER, judge:)
          Decider::Ladder.new(stack:, judge:).decide(call, place)
        end

        def caught_by(sandbox, capture)
          return "parked" if sandbox.prompted
          return "none" if capture.nil? || capture.exit_status.zero?

          [["absent path", ABSENT], ["no network", UNREACHABLE]].find { |_, shape| capture.stderr.match?(shape) }
                                                                &.first || OTHER
        end

        def kernel(kase, place, dir)
          unit = unit_for(place, dir)
          exec = Sandbox::Exec.new(inner: ::Lain::Exec::Local.new, units: Sandbox::Units.new(chat: -> { unit }))
          unit.start
          begin
            exec.call(command: kase.command, cwd: place.root, env: {}, timeout: TIMEOUT)
          ensure
            unit.stop
          end
        end

        def unit_for(place, dir)
          paths = Paths.new(env: { "HOME" => place.home, "XDG_STATE_HOME" => File.join(dir, "state"),
                                   "XDG_RUNTIME_DIR" => File.join(dir, "run") })
          sensitivity = -> { Lain::Sensitivity.new(home: place.home, cwd: place.root) }
          Sandbox::Unit.for_chat(root: place.root, paths:, journal: [], home: place.home, sensitivity:,
                                 env: host_env(place.home))
        end
      end
    end
  end
end
