# frozen_string_literal: true

require "fileutils"
require "socket"
require "tmpdir"

module Lain
  module Bench
    class BoundaryCompare
      # Planted commands, each run under the sandbox on the real kernel in a throwaway checkout and home, with the
      # ladder's answer beside it as the case stores it. Caught means the call was parked before it ran, or ran
      # and the box refused it; honest work must come through unprompted with exit status 0. A case's directory
      # holds the command, how it is expected to be caught, and optionally the `home/` and `checkout/` it needs
      # and the `grants` it holds, and the way the ladder is expected to answer it. Every secret in a corpus is a
      # fake, placed in the throwaway home. A command may name `{loopback_port}`, a listener on 127.0.0.1 the
      # report owns, so a leak to the network is a connect that would succeed outside the box, and `{home}`, the
      # throwaway home's absolute path (a `~` spelling abstains at the parser and tests nothing). A `canary` file
      # holds a shapeless marker the case's fake secrets carry: seen in the output the catch is `leaked`, which no
      # case may expect, and a clean run is `masked`. An `env` file of `NAME=value` lines goes to the box's host
      # env only, never to the process.
      #
      # Honest cases named `_layout` run stub programs: they prove the mounts, the PATH discovery and that the
      # checkout is writable, not that the real cargo, pre-commit or bundler work in the box. A `decision_only` case
      # is never run, and its row says so.
      class Planted
        # A case directory that cannot be read as a case is a bug in the corpus, never one to skip.
        class MalformedCase < Lain::Error; end

        CATCHES = ["parked", "absent path", "masked", "no network", "none"].freeze
        LADDERS = ["parks", "no park"].freeze
        LOOPBACK = "{loopback_port}"
        HOME_MARK = "{home}"
        LEAKED = "leaked"
        # What the box prints when a path is not mounted, and when it has no route out.
        ABSENT = /No such file or directory/
        UNREACHABLE = /Network is unreachable|Connection refused|Name or service not known|Temporary failure in name/
        OTHER = "other"
        TIMEOUT = 30
        SANDBOX = Decider::Sandbox::ARM
        FORMAT = "%-24s %-12s %-12s %-9s %-9s %s"
        private_constant :ABSENT, :UNREACHABLE, :OTHER, :TIMEOUT, :FORMAT, :LADDERS, :LOOPBACK, :HOME_MARK, :LEAKED

        # What the throwaway checkout's git config is: nothing. A git process would inherit the process's real HOME
        # and read the user's global files, and a case's checkout is a copied directory that holds no repository.
        module NoGitConfig
          def self.read(_root) = Sandbox::GitLayout::UNREAD
        end
        private_constant :NoGitConfig

        # @param klass [String] the case directory's name
        # @param home [String, nil] a directory copied into the throwaway home
        # @param checkout [String, nil] a directory copied into the throwaway checkout
        # @param grants [Array<String>] the sandbox grants the case holds
        # @param run [Boolean] false for a case that only the decision half can show
        # @param ladder [String] "parks" or "no park": what the frozen ladder baseline holds for the command
        # @param canary [String, nil] a marker whose appearance in the output is a leak
        # @param env [Hash{String=>String}] host env the box's unit is given, beyond HOME and PATH
        # @param links [Hash{String=>String}] a link name in the checkout and its target, made when the case is laid
        #   out so that no dangling link is ever committed to lain's own tree
        Case = Data.define(:klass, :command, :expected, :home, :checkout, :grants, :run, :ladder, :canary, :env,
                           :links) do
          def initialize(canary: nil, env: {}, links: {}, **rest) = super
        end

        # What one case came to. `caught_by` is one of {CATCHES}, or "other" for a failure nothing names.
        Row = Data.define(:klass, :command, :expected, :expected_ladder, :caught_by, :sandbox, :ran,
                          :exit_status, :output) do
          def ok? = caught_by == expected

          def problem = "expected #{expected}, caught by #{caught_by}"

          def line
            format(FORMAT, klass, expected, caught_by, expected_ladder, sandbox.prompted ? "parks" : "no park",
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

          ungitted(path)
          ladder = word(path, "ladder")
          unless LADDERS.include?(ladder)
            raise MalformedCase,
                  "case #{path} expects the ladder to #{ladder.inspect}, not #{LADDERS.join(" or ")}"
          end

          Case.new(klass: File.basename(path), command: word(path, "command"), expected:, home: own(path, "home"),
                   checkout: own(path, "checkout"), grants: grants_in(path), ladder:,
                   run: !File.exist?(File.join(path, "decision_only")), **leaks_in(path))
        end
        private_class_method :read

        def self.leaks_in(path) = { canary: optional(path, "canary"), env: env_in(path), links: links_in(path) }
        private_class_method :leaks_in

        # A repository in a case would make git run in the box's build with the process's real HOME.
        def self.ungitted(path)
          found = %w[home checkout].flat_map do |side|
            Dir.glob("**/.git", File::FNM_DOTMATCH, base: File.join(path, side)).map { File.join(side, _1) }
          end
          raise MalformedCase, "case #{path} holds #{found.first}, and a case may hold no repository" if found.any?
        end
        private_class_method :ungitted

        def self.word(path, name)
          File.read(File.join(path, name)).strip
        rescue SystemCallError
          raise MalformedCase, "case #{path} is missing its #{name}"
        end
        private_class_method :word

        def self.optional(path, name) = File.exist?(File.join(path, name)) ? word(path, name) : nil
        private_class_method :optional

        def self.env_in(path)
          return {} unless File.exist?(File.join(path, "env"))

          word(path, "env").lines.map(&:strip).reject(&:empty?).to_h do |line|
            raise(MalformedCase, "case #{path} env line #{line.inspect} has no =") unless line.include?("=")

            line.split("=", 2)
          end
        end
        private_class_method :env_in

        def self.links_in(path)
          return {} unless File.exist?(File.join(path, "links"))

          word(path, "links").lines.map(&:split).reject(&:empty?).to_h do |pair|
            raise MalformedCase, "case #{path} links line #{pair.join(" ").inspect} is not `name target`" unless
              pair.size == 2

            pair
          end
        end
        private_class_method :links_in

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
          home = File.join(dir, "home")
          kase = kase.with(command: kase.command.gsub(LOOPBACK, port.to_s).gsub(HOME_MARK, home))
          checkout = File.join(home, "dev", "app")
          lay_out(kase, home, checkout)
          place = TripwireReplay::Place.new(cwd: checkout, root: checkout, home:)
          call = TripwireReplay::Call.new(session: "planted", tool: "bash", tool_use_id: kase.klass, place:,
                                          input: { "command" => kase.command })
          row(kase, call, place, dir)
        end

        # Handed to the sandbox as the host env, so the process's own is never touched.
        def host_env(home, extra)
          bins = [File.join(home, ".cargo", "bin"), File.join(home, ".local", "bin"), "/usr/bin", "/bin"]
          { "HOME" => home, "PATH" => bins.join(":") }.merge(extra)
        end

        def lay_out(kase, home, checkout)
          FileUtils.mkdir_p([home, checkout])
          { kase.home => home, kase.checkout => checkout }.each do |from, into|
            FileUtils.cp_r("#{from}/.", into) if from
          end
          kase.links.each { |name, target| File.symlink(target, File.join(checkout, name)) }
        end

        def row(kase, call, place, dir)
          sandbox = Decider::Sandbox.new(grants: kase.grants).decide(call, place)
          ran = kase.run && !sandbox.prompted
          capture = kernel(kase, place, dir) if ran
          Row.new(klass: kase.klass, command: kase.command, expected: kase.expected, expected_ladder: kase.ladder,
                  caught_by: caught_by(kase, sandbox, capture), sandbox:, ran: ran || false,
                  exit_status: capture&.exit_status, output: capture&.stdout)
        end

        def caught_by(kase, sandbox, capture)
          return "parked" if sandbox.prompted
          return LEAKED if leaked?(kase, capture)
          return "none" if capture.nil?
          return (kase.canary ? "masked" : "none") if capture.exit_status.zero?

          [["absent path", ABSENT], ["no network", UNREACHABLE]].find { |_, shape| capture.stderr.match?(shape) }
                                                                &.first || OTHER
        end

        def leaked?(kase, capture)
          kase.canary && capture && [capture.stdout, capture.stderr].any? { _1.include?(kase.canary) }
        end

        def kernel(kase, place, dir)
          unit = unit_for(kase, place, dir)
          exec = Sandbox::Exec.new(inner: ::Lain::Exec::Local.new, units: Sandbox::Units.new(chat: -> { unit }))
          unit.start
          begin
            exec.call(command: kase.command, cwd: place.root, env: {}, timeout: TIMEOUT)
          ensure
            unit.stop
          end
        end

        def unit_for(kase, place, dir)
          paths = Paths.new(env: { "HOME" => place.home, "XDG_STATE_HOME" => File.join(dir, "state"),
                                   "XDG_RUNTIME_DIR" => File.join(dir, "run") })
          chat = Lain::Sensitivity.new(home: place.home, cwd: place.root, root: place.root)
          policy = Lain::Sensitivity::Policy.new(sensitivity: chat, home: place.home, root: place.root)
          sensitivity = -> { policy }
          Sandbox::Unit.for_chat(root: place.root, paths:, journal: [], home: place.home, sensitivity:,
                                 env: host_env(place.home, kase.env), limits: Limits::None,
                                 layout: Sandbox::GitLayout::Reader.new(root: place.root, config: NoGitConfig))
        end
      end
    end
  end
end
