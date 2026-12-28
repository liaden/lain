# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "socket"
require "tmpdir"

module Lain
  module Bench
    # Times the paths every chat turn, bash call and model call pays for, so a change that touches one
    # can be held to a ceiling. `bin/hot-path-bench` is the only caller; it records the rows and checks
    # them, the way `bin/runtime-census` guards the suite's wall.
    #
    # Each row is a median over its repetitions with the interquartile range as its spread: a run on a
    # shared box has outliers, and a range that ate them would make every row look too noisy to budget.
    class HotPaths
      Row = Data.define(:name, :median_ms, :spread_ms, :reps, :skipped)

      CHAT_BODY = ("lorem ipsum dolor sit amet " * 14).freeze
      SAMPLE_OUTPUT = "build ok\nAPI_TOKEN=sk-ant-api03-#{"a1B2c3D4" * 8}\ndone\n".freeze

      HISTORY_PATHS = 2_000
      HISTORY_SENSITIVE = 9
      HISTORY_REFS = 20
      TURN_RECORDS = 12
      LOCKFILE_BYTES = 100_000

      # @param turns [Integer] how long the rendered conversation is
      # @param reps [Integer] repetitions of a cheap row; the render cold row runs a tenth of them, at least 5
      # @param sizes [Array<Integer>] request body sizes in bytes; the largest also sizes the journal line
      # @param clock [#call] returns monotonic seconds
      # @param probe [Confine::Probe, nil] what the box offers the sandbox; nil asks this box
      # @param bash [#call] `call(probe:, scratch:)`, building what the bash rows run through
      def initialize(turns: 10_000, reps: 50, sizes: [100_000, 1_000_000], clock: RunClock::MONOTONIC,
                     probe: nil, bash: ->(**options) { Bash.new(**options) })
        @turns = turns
        @reps = reps
        @sizes = sizes
        @clock = clock
        @probe = probe
        @bash = bash
      end

      # @return [Array<Row>] one per measured row, in the table's order
      def rows
        [*render_rows, *bash_rows, mask_list_row, *request_rows, *journal_rows, mask_row, wire_row,
         *history_rows, journal_turn_row, journal_records_row, mask_lockfile_row]
      end

      # @param reps [Integer]
      # @param name [String, nil]
      # @return [Row]
      def measure(reps, name: nil)
        samples = Array.new(reps) do |rep|
          started = @clock.call
          yield rep
          (@clock.call - started) * 1000.0
        end
        Row.new(name:, median_ms: Stats.quantile(samples, 0.5), spread_ms: Stats.iqr(samples), reps:, skipped: nil)
      end

      private

      def skipped(name, reason) = Row.new(name:, median_ms: nil, spread_ms: nil, reps: 0, skipped: reason)

      def label = (@turns % 1000).zero? ? "#{@turns / 1000}k" : @turns.to_s

      def render_rows
        render = Corpus.render(turns: @turns)
        [measure(@reps, name: "render_chat_#{label}") { render.chat },
         measure([@reps / 10, 5].max.clamp(..@reps), name: "render_cold_#{label}") { render.cold }]
      end

      def bash_rows = [*profile_rows, masked_sandbox_row]

      def profile_rows
        Dir.mktmpdir("hot-path-workspace") do |scratch|
          git_init(scratch)
          bash = @bash.call(probe: @probe || Corpus.probe, scratch: File.realpath(scratch))
          %w[none traced workspace sandbox sandbox_proxied ro rw].map do |profile|
            reason = bash.unavailable(profile)
            if reason
              skipped("bash_true_#{profile}", reason)
            else
              call = bash.caller_for(profile)
              measure(@reps, name: "bash_true_#{profile}") { call.call }
            end
          end
        ensure
          bash&.close
        end
      end

      # The proxied row's call over a checkout whose untracked secrets each read as a decoy, as a project's
      # local keys and env files do: what the checkout's decoys cost a chat's call, against bash_true_sandbox_proxied.
      def masked_sandbox_row
        Dir.mktmpdir("hot-path-masked-sandbox") do |dir|
          scratch = File.realpath(dir)
          git_init(scratch)
          Corpus.masked_checkout(scratch)
          bash = @bash.call(probe: @probe || Corpus.probe, scratch:)
          reason = bash.unavailable("sandbox_masked")
          reason ? skipped("bash_true_sandbox_masked", reason) : measured_masked(bash)
        ensure
          bash&.close
        end
      end

      def measured_masked(bash)
        call = bash.caller_for("sandbox_masked")
        measure(@reps, name: "bash_true_sandbox_masked") { call.call }
      end

      # The warm refresh of the real list, since the bash rows run with none: a chat pays it before every call.
      def mask_list_row
        Dir.mktmpdir("hot-path-masks") do |dir|
          masks = Corpus.mask_list(File.realpath(dir))
          masks.masks
          measure(@reps, name: "mask_list_warm") { masks.masks }
        end
      end

      # The workspace row's root is a repository, so its call pays the git seals a chat's call in one pays.
      def git_init(dir)
        _, status = Open3.capture2e(GitEnv::SPAWN, "git", "init", "-q", dir)
        raise Error, "git init failed in #{dir}" unless status.success?
      end

      def request_rows
        Loopback.serving do |url|
          connection = Provider::HTTP::Connection.new(Loopback::Endpoint.new(url, true, {}),
                                                      Provider::HTTP::Configuration.new)
          @sizes.map do |size|
            body = "x" * size
            measure(@reps, name: "request_#{size}") { connection.post("/api/chat", Corpus.payload(body)) }
          end + [guarded_row(url)]
        end
      end

      # The steady state of a chat: the egress guard, bound to this process's environment, over a body
      # of the largest size whose history it has already sent, so each request adds one small message.
      def guarded_row(url)
        source = Sensitivity::Secrets::Source.new(child_env: Exec::ChildEnv::DEFAULT,
                                                  history: Sensitivity::HistoryLiterals::Null)
        config = Provider::HTTP::Configuration.new
        config.http_middleware = [Provider::HTTP::EgressGuard.entry(literals: source, journal: Channel::Null.instance,
                                                                    identity: Sensitivity::Secrets::Identity.session)]
        connection = Provider::HTTP::Connection.new(Loopback::Endpoint.new(url, true, {}), config)
        history = Corpus.history(@sizes.max)
        connection.post("/api/chat", Corpus.chat(history))
        measure(@reps, name: "request_guarded_#{@sizes.max}") do |rep|
          connection.post("/api/chat", Corpus.chat([*history, { role: "user", content: "and then #{rep}?" }]))
        end
      end

      # The chained rows open the file as a chat session does but without its fsync, which would
      # swamp the cost of linking that these rows exist to hold.
      def journal_rows
        Dir.mktmpdir("hot-path-journal") do |dir|
          [*journal_pair(File.join(dir, "bench.ndjson"), "journal"),
           *journal_pair(File.join(dir, "chained.ndjson"), "journal_chained", chain: true)]
        end
      end

      def journal_pair(path, prefix, chain: false)
        Journal.open(path, chain:) do |journal|
          line = { "type" => "request_sent", "body" => "x" * @sizes.max }
          [measure(@reps, name: "#{prefix}_small") { journal.record({ "type" => "turn", "n" => 1 }) },
           measure(@reps, name: "#{prefix}_#{@sizes.max}") { journal.record(line) }]
        end
      end

      def mask_row
        measure(@reps, name: "mask_first_output") do
          secrets = Sensitivity::Secrets.for(child_env: Exec::ChildEnv::DEFAULT, context: nil)
          Sensitivity::TextMask.new(secrets:).call(SAMPLE_OUTPUT)
        end
      end

      def wire_row
        Dir.mktmpdir("hot-path-wiring") do |dir|
          measure(@reps, name: "wire_ready") { Corpus.wire_agent(dir) }
        end
      end

      def history_rows
        Dir.mktmpdir("hot-path-history") do |dir|
          root = FileUtils.mkdir_p(File.join(File.realpath(dir), "repo")).first
          Corpus.history_repo(root, paths: HISTORY_PATHS, sensitive: HISTORY_SENSITIVE, refs: HISTORY_REFS)
          kept = Corpus.state(File.join(dir, "kept"))
          warm = Corpus.board_secrets(root, paths: kept)
          warm.for(nil)
          [measure(@reps, name: "secrets_for_warm") { warm.for(nil) }, *launch_rows(root, dir, kept)]
        end
      end

      # The first launch finds no pointer file; a relaunch reads the one the board's build wrote.
      def launch_rows(root, dir, kept)
        [measure(cold_reps, name: "history_scan_launch") do
          Corpus.literals(root, paths: Corpus.state(Dir.mktmpdir("first", dir))).split
        end,
         measure(cold_reps, name: "history_scan_relaunch") { Corpus.literals(root, paths: kept).split }]
      end

      def cold_reps = [@reps / 10, 5].max.clamp(..@reps)

      # What a chat pays for a turn: the records of one turn, then 1 sync, as the session's journal does.
      def journal_turn_row
        Dir.mktmpdir("hot-path-turn") do |dir|
          Journal.open(File.join(dir, "turn.ndjson"), fsync: :on_sync, chain: true) do |journal|
            measure(cold_reps, name: "journal_turn") do
              TURN_RECORDS.times { |n| journal.record({ "type" => "turn", "n" => n }) }
              journal.sync
            end
          end
        end
      end

      def journal_records_row
        # 20 lines' worth of the journal row's largest record, so a small-size run stays small.
        lines = Corpus.session_lines(@sizes.max * 20)
        measure(cold_reps, name: "journal_records_typed") { Journal.records(lines, type: "turn").count }
      end

      def mask_lockfile_row
        text = Corpus.lockfile(LOCKFILE_BYTES)
        secrets = Sensitivity::Secrets.for(child_env: Exec::ChildEnv::DEFAULT, context: nil)
        mask = Sensitivity::TextMask.new(secrets:)
        measure(@reps, name: "mask_lockfile_100k") { mask.call(text) }
      end

      # Median and interquartile range, by linear interpolation between ranks.
      module Stats
        module_function

        def quantile(samples, fraction) = Compare::Stats.percentile(samples, fraction)

        def iqr(samples) = quantile(samples, 0.75) - quantile(samples, 0.25)
      end

      # What each row measures over, built the way production builds it. The digest of the cold
      # request is pinned in the spec, so a card that changes the render cannot change what a
      # render row measures without a failing example saying so.
      module Corpus
        Prefixed = Data.define(:timeline, :advance) { def messages = advance.call(timeline).messages }
        Render = Struct.new(:timeline, :context, :toolset, :prefix, :turns_added, :prefix_chain) do
          def chat
            self.turns_added += 1
            role = turns_added.even? ? :user : :assistant
            self.timeline = timeline.commit(role:, content: Corpus.text("c#{turns_added}"))
            advance = ->(tl) { self.prefix = prefix.over(tl) }
            context.render(timeline: Prefixed.new(timeline:, advance:), toolset:, chain: prefix_chain)
          end

          def cold = context.render(timeline:, toolset:)
        end

        module_function

        def text(label) = [{ "type" => "text", "text" => "#{label} #{CHAT_BODY}" }]

        def render(turns:)
          store = Dag::Factory.store
          timeline = Dag::Factory.timeline(store:)
          turns.times { |i| timeline = timeline.commit(role: i.even? ? :user : :assistant, content: text(i)) }
          Render.new(timeline, Context.new(model: "bench", max_tokens: 64), Toolset.new([]),
                     Agent::RenderedPrefix.none, 0, Request::PrefixChain.new).tap(&:chat)
        end

        def cold_request(turns:) = render(turns:).cold

        # @param bytes [Integer]
        # @return [Array<Hash>] alternating turns of about 2,000 bytes each, filling `bytes`
        def history(bytes)
          Array.new([bytes / 2000, 1].max) do |turn|
            { role: turn.even? ? "user" : "assistant", content: ("lorem ipsum dolor #{turn} " * 100)[0, 2000] }
          end
        end

        # @param messages [Array<Hash>]
        # @return [Hash] a chat body as the caller hands it, before `request :json`
        def chat(messages) = { model: "bench", stream: false, messages: }

        def payload(body)
          request = Lain::Request.new(model: "bench", max_tokens: 64, stream: false,
                                      messages: [{ role: "user", content: body }])
          Canonical.dump(model: request.model, messages: request.messages, stream: false)
        end

        # 30 untracked secret files 2 and 3 deep, as 10 services' local env and key files lie.
        #
        # @param root [String] a directory the caller made
        # @return [Array<String>] each one's path, relative to the root
        def masked_checkout(root)
          paths = Array.new(10) do |i|
            %w[.env.local keys/server.pem config/.env.production].map { "services/svc#{i}/#{_1}" }
          end.flatten
          paths.each do |path|
            FileUtils.mkdir_p(File.dirname(File.join(root, path)))
            File.write(File.join(root, path), "SECRET=#{path}\n")
          end
        end

        # A repository whose ignored files are secrets, so the list has names to classify and restate.
        #
        # @return [Confine::MaskList]
        def mask_list(root)
          Open3.capture2e(GitEnv::SPAWN, "git", "init", "-q", root).last.success? or
            raise Error, "git init failed in #{root}"
          File.write(File.join(root, ".gitignore"), ".env\n")
          100.times do |i|
            FileUtils.mkdir_p(File.join(root, "pkg#{i}"))
            File.write(File.join(root, "pkg#{i}", ".env"), "TOKEN=#{i}\n")
          end
          sensitivity = Sensitivity.new(home: root, cwd: root, root:)
          policy = Sensitivity::Policy.new(sensitivity:, home: root, root:)
          Confine::MaskList.new(root:, policy: -> { policy })
        end

        LOCKFILE_SECRET = "sk-ant-api03-#{"a1B2c3D4" * 8}".freeze

        # @return [String] `Cargo.lock` stanzas filling about `bytes`, with 1 secret planted in the middle
        def lockfile(bytes)
          stanza = lambda { |i|
            "[[package]]\nname = \"crate-#{i}\"\nversion = \"1.#{i}.0\"\n" \
              "checksum = \"#{Digest::SHA256.hexdigest(i.to_s)}\"\n\n"
          }
          count = (bytes / stanza.call(0).bytesize).clamp(2..)
          stanzas = Array.new(count) { stanza.call(_1) }
          stanzas.insert(count / 2, "# API_TOKEN=#{LOCKFILE_SECRET}\n\n").join
        end

        # @return [String] the lockfile as the row's mask leaves it
        def masked_lockfile(bytes)
          secrets = Sensitivity::Secrets.for(child_env: Exec::ChildEnv::DEFAULT, context: nil)
          Sensitivity::TextMask.new(secrets:).call(lockfile(bytes)).text
        end

        # @return [Array<String>] session lines totalling about `bytes`, 85% of them in request_sent
        def session_lines(bytes)
          line = ->(type, size) { JSON.generate("type" => type, "body" => "x" * size) }
          group = [line.call("request_sent", 85_000)].concat(Array.new(15) { line.call("turn", 1_000) })
          Array.new((bytes / group.sum(&:bytesize)).clamp(1..)) { group }.flatten
        end

        # @param root [String] created here; never a checkout
        # @param files [Integer]
        def tree(root, files)
          files.times do |i|
            path = File.join(root, "dir#{i / 50}", "file#{i}.txt")
            FileUtils.mkdir_p(File.dirname(path))
            File.write(path, "content #{i}\n")
          end
        end

        # A repository of `paths` history paths, `sensitive` of them .env files holding a value each, and
        # `refs` branches.
        def history_repo(root, paths:, sensitive:, refs:)
          tree(root, paths - sensitive)
          sensitive.times do |i|
            FileUtils.mkdir_p(File.join(root, "svc#{i}"))
            File.write(File.join(root, "svc#{i}", ".env"), "DB_PASSWORD=#{Digest::SHA256.hexdigest("pw#{i}")[0, 24]}\n")
          end
          git = ->(*args) { system(GitEnv::SPAWN, "git", "-C", root, *args, exception: true) }
          git.call("init", "-q")
          git.call("add", "-A")
          git.call("-c", "user.name=bench", "-c", "user.email=bench@x", "commit", "-qm", "seed")
          refs.times { git.call("update-ref", "refs/heads/ref#{_1}", "HEAD") }
        end

        # @param root [String] the fixture repository
        # @param paths [Paths] whose state home keeps the pointer file; never the user's
        # @return [Sensitivity::HistoryLiterals] a new instance over `root`, as a launch builds one
        def literals(root, paths:) = Sensitivity::HistoryLiterals.new(root:, policy: policy(root), paths:)

        # @param root [String] the fixture repository
        # @param paths [Paths] whose state home keeps the pointer file; never the user's
        # @return [Sensitivity::Secrets::Remembered] the secret source as a chat's board builds it
        def board_secrets(root, paths:)
          project = Project.new(root:, cwd: root, kind: :project, detected_by: :flag)
          ::Lain::CLI::Wiring::BoardBuild.secrets(project:, sensitivity: policy(root), child_env: Exec::ChildEnv::DEFAULT,
                                                  paths:)
        end

        # @param dir [String] absolute, outside any fixture repository
        # @return [Paths] a home and state home under `dir`
        def state(dir) = Paths.new(env: { "HOME" => dir, "XDG_STATE_HOME" => File.join(dir, "state") })

        # @param root [String] the project root, also its home
        # @return [Sensitivity::Policy]
        def policy(root)
          Sensitivity::Policy.new(sensitivity: Sensitivity.new(home: root, cwd: root, root:), home: root, root:)
        end

        def probe = Confine::Probe.new(fence: Confine::Bwrap.fence_binary, journal: Channel::Null.instance)

        # The root sits beside the home and state dirs, as a chat's does, since the default sandbox arm refuses a
        # root that is or holds them.
        def wire_agent(dir)
          root = FileUtils.mkdir_p(File.join(dir, "project")).first
          project = Project.new(root:, cwd: root, kind: :project, detected_by: :flag)
          wiring = ::Lain::CLI::Wiring.new(human: ::Lain::Sandbox::Human.new(kind: :terminal),
                                           options: { grace: 5 }, chronicle: ::Lain::CLI::Chronicle::Null.new, project:,
                                           status_feed: StatusFeed.new(path: File.join(dir, "status.json")),
                                           paths: wired_paths(dir))
          recorder, session = wiring.run_state(nil)
          wiring.wire_agent(recorder:, session:, backend: offline_backend(root))
        end

        # An explicit runtime dir avoids the /tmp/lain fallback, which would put the unit under the state dir and
        # hit the path-length bound a socket has.
        def wired_paths(dir)
          Paths.new(env: { "HOME" => File.join(dir, "home"), "XDG_STATE_HOME" => File.join(dir, "state"),
                           "XDG_RUNTIME_DIR" => File.join(dir, "run") })
        end

        # The real Backend with only the network edge swapped for a mock.
        def offline_backend(dir)
          mock = Provider::Mock.new(responses: [])
          Class.new(::Lain::CLI::Backend) { define_method(:provider) { |**| mock } }
               .new({ provider: "ollama", max_tokens: 64 }, root: dir)
        end
      end

      # Runs `true` through {Exec::Sandboxed} under each profile the box can give, and through the sandbox boundary
      # as a call that holds the checkout read-only (`ro`) or writable with its round's snapshot primed (`rw`).
      class Bash
        STALE_FENCE = "stale lain-fence: run bundle exec rake compile"
        JUDGED = Approval::Escalation::Ruling.allow(rung: Approval::Judged::NAME, because: "bench")
        NoMasks = Struct.new(:nothing) do
          def masks = []
          def landed_on(_path) = []
        end
        NoTrace = Struct.new(:nothing) { def supports?(_layer) = false }

        # @param probe [#supports?, #fence_gap]
        # @param scratch [String] absolute; the repository the workspace row may write, so its writable
        #   profile never covers the checkout
        # @param journal [#<<] where each call's sandbox record lands
        # @param root [String, nil] the root the non-workspace profiles run in; the working directory when nil
        def initialize(probe:, scratch:, journal: Channel::Null.instance, root: nil)
          @probe = probe
          @scratch = scratch
          @root = root || Dir.pwd
          @journal = journal
          @started = []
          @state_dir = nil
        end

        # @return [void]
        def close
          @started.slice!(0..).each(&:stop)
          FileUtils.rm_rf(@state_dir) if @state_dir
          @state_dir = nil
        end

        # Every profile runs under the fence, and a missing or stale one exits 127 or 125 at once,
        # which would read as a fast row.
        #
        # @return [String, nil] why this box cannot run the profile, nil when it can
        def unavailable(profile)
          gap = case profile
                when "traced" then ("no strace" unless @probe.supports?(:trace))
                when "workspace" then workspace_gap
                when "sandbox" then ("no bwrap" unless @probe.supports?(:bwrap))
                when "sandbox_proxied", "ro", "rw", "sandbox_masked" then proxied_gap
                end
          gap || fence_gap
        end

        # @param profile [String] the profile's name
        # @param snapshots [#call] answers the slot the call primes when its profile can write the root
        # @return [#call] one `true` through the profile
        def caller_for(profile, snapshots: -> { Agent::SnapshotSlot::Null })
          return boundary_caller(proxied: false) if profile == "sandbox"
          return boundary_caller(proxied: true) if %w[sandbox_proxied sandbox_masked].include?(profile)
          return checkout_caller(profile.to_sym) if %w[ro rw].include?(profile)

          sandboxed = Exec::Sandboxed.new(inner: Exec::Local.new(paths: unit_paths),
                                          launcher: Confine::Bwrap.new(fence: Confine::Bwrap.fence_binary),
                                          profiles: Exec::Priming::ByProfile.new(profiles(profile), snapshots:),
                                          journal: @journal)
          request = request_for(profile)
          cwd = root_for(profile)
          -> { sandboxed.call(command: "true", cwd:, env: {}, timeout: 10, confinement: request) }
        end

        private

        # The plain row runs in no call, where the proxy part adds nothing; the proxied row starts the unit and runs
        # in a call, so its command has the forwarder and its socket.
        def boundary_caller(proxied:)
          exec = boundary_exec
          run = -> { exec.call(command: "true", cwd: @scratch, env: {}, timeout: 10) }
          return run unless proxied

          start(unit)
          call = CallContext.mint(turn: "bench", index: 0, tool_use_id: "bench")
          -> { CallContext.within(call, &run) }
        end

        # A chat's bash exec: the unit started, as a chat's is, and the round's snapshot primed unless the call holds
        # the checkout read-only. Each call opens a round, as a turn does, so every rep stages a baseline.
        def checkout_caller(checkout)
          start(unit) unless @started.include?(unit)
          exec = Exec::Priming.over(boundary_exec, snapshots: -> { slot }, sandbox_holds_checkout: true)
          call = CallContext.mint(turn: "bench", index: 0, tool_use_id: "bench").with(checkout:)
          lambda do
            slot.arm if checkout == :rw
            CallContext.within(call) { exec.call(command: "true", cwd: @scratch, env: {}, timeout: 10) }
          end
        end

        def boundary_exec
          Sandbox::Exec.new(inner: Exec::Local.new(paths: unit_paths), units: Sandbox::Units.new(chat: -> { unit }))
        end

        # Its shadow store lives under a state home of its own, never the user's.
        def slot
          @slot ||= Agent::SnapshotSlot.new(root: @scratch, scope: :shadow_git, paths: Corpus.state(state_dir))
        end

        def state_dir = @state_dir ||= Dir.mktmpdir("hot-path-state")

        def start(unit)
          @started << unit
          unit.start
        end

        def unit
          @unit ||= begin
            paths = unit_paths
            chat = Sensitivity.new(home: Dir.home, cwd: @scratch, records: Sensitivity::Records.of(paths))
            policy = Sensitivity::Policy.new(sensitivity: chat, home: Dir.home, root: @scratch)
            sensitivity = -> { policy }
            Sandbox::Unit.for_chat(root: @scratch, paths:, journal: @journal, home: Dir.home, sensitivity:)
          end
        end

        # The runtime dir stays the caller's, since a socket beneath it has a length bound the row measures; the
        # sensitivity and the sandbox's home still name the real home, which is what its masking is timed against.
        def unit_paths
          runtime = ENV.fetch("XDG_RUNTIME_DIR", nil)
          env = { "HOME" => state_dir, "XDG_STATE_HOME" => File.join(state_dir, "state") }
          Paths.new(env: runtime ? env.merge("XDG_RUNTIME_DIR" => runtime) : env)
        end

        def proxied_gap
          ("no bwrap" unless @probe.supports?(:bwrap)) || fence_gap || unproxied || socket_gap
        end

        def unproxied = ("no proxy part in the sandbox's parts" unless unit.parts.any?(Sandbox::ProxyPart))

        # A call's socket is named beneath the runtime dir, and a path past sun_path cannot be bound.
        def socket_gap
          dir = Sandbox::Unit::RuntimeDir
          return unless unit.runtime_dir.bytesize > dir::SUN_PATH - dir::SOCKET

          "the runtime dir is too long for a socket beneath it"
        end

        def workspace_gap
          missing = %i[bwrap landlock].reject { @probe.supports?(_1) }
          "no #{missing.join(" and no ")}" if missing.any?
        end

        def fence_gap
          fence = Confine::Bwrap.fence_binary
          return "no lain-fence at #{fence}: run bundle exec rake compile" unless File.executable?(fence)

          STALE_FENCE if fence_stale?(fence)
        end

        def profiles(profile)
          probe = profile == "none" ? NoTrace.new : @probe
          Confine::Profiles.new(masks: NoMasks.new, probe:, home: Dir.home, root: root_for(profile),
                                fresh: Shell::Executable::Fresh.for_lineage([]))
        end

        def root_for(profile) = profile == "workspace" ? @scratch : @root

        def request_for(profile)
          return Confine::Request::NONE unless profile == "workspace"

          root = root_for(profile)
          Confine::Request.new(ruling: JUDGED, executables: [], cwd: root, root:, tool_use_id: "bench")
        end

        def fence_stale?(fence)
          built = File.mtime(fence)
          sources = Dir.glob(File.join(Paths::Shipped::GEM_ROOT, "crates/lain-fence/{src/**/*.rs,Cargo.toml}"))
          sources.any? { File.mtime(_1) > built }
        end
      end
      private_constant :Bash

      # A loopback HTTP server that reads one request and answers an empty chat completion.
      class Loopback
        REPLY = JSON.generate("model" => "bench", "message" => { "role" => "assistant", "content" => "ok" },
                              "done" => true, "done_reason" => "stop").freeze

        Endpoint = Struct.new(:api_base, :configured?, :headers) { def parse_error(_response) = nil }

        # @yieldparam url [String] the server's base URL
        def self.serving
          server = TCPServer.new("127.0.0.1", 0)
          acceptor = Thread.new { loop { Thread.new(server.accept) { |socket| answer(socket) } } }
          yield "http://127.0.0.1:#{server.addr[1]}"
        ensure
          acceptor&.kill
          server&.close
        end

        def self.answer(socket)
          length = 0
          while (line = socket.gets) && line != "\r\n"
            length = line.split(":").last.to_i if line.downcase.start_with?("content-length:")
          end
          socket.read(length)
          socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{REPLY.bytesize}\r\n" \
                       "Connection: close\r\n\r\n#{REPLY}")
        ensure
          socket.close
        end
      end
      private_constant :Loopback

      # Merges the same rows measured under different environment paddings, which move memory layout:
      # the median of the medians is the row, and how far they range is the layout noise, the figure a
      # gap between two trees has to beat before it is a finding.
      module Sweep
        module_function

        # @param runs [Array<Array<Row>>] one row list per padding
        # @return [Array<Row>]
        def merge(runs)
          runs.flatten.group_by(&:name).map { |name, rows| merged(name, rows) }
        end

        def merged(name, rows)
          gap = rows.find(&:skipped)
          return gap if gap

          medians = rows.map(&:median_ms)
          Row.new(name:, median_ms: Stats.quantile(medians, 0.5), spread_ms: medians.max - medians.min,
                  reps: rows.sum(&:reps), skipped: nil)
        end
      end

      # One recorded run: the rows and the conditions they were taken under.
      Log = Data.define(:rows, :sha, :loadavg, :workers) do
        def self.parse(text)
          data = JSON.parse(text)
          new(rows: data.fetch("rows").map { |row| Row.new(**row.transform_keys(&:to_sym)) },
              sha: data.fetch("sha"), loadavg: data.fetch("loadavg"), workers: data.fetch("workers"))
        end

        def dump
          JSON.pretty_generate("sha" => sha, "loadavg" => loadavg, "workers" => workers, "rows" => rows.map(&:to_h))
        end
      end

      # The last few logs, newest last, in one directory.
      class Records
        KEEP = 3

        # @param dir [String]
        def initialize(dir:)
          @dir = dir
        end

        # @param text [String]
        def write(text)
          FileUtils.mkdir_p(@dir)
          File.write(File.join(@dir, "#{Time.now.strftime("%Y%m%d-%H%M%S-%6N")}.json"), text)
          Array(files[0...-KEEP]).each { File.delete(_1) }
        end

        # @return [Array<String>]
        def texts = files.map { File.read(_1) }

        private

        def files = Dir.glob(File.join(@dir, "*.json"))
      end

      # Holds recorded logs to their ceilings: a row passes when it is at or under its ceiling in at
      # least 2 of 3 logs, and fails when it is over in 2 of 3. A skipped row is not measured, so it
      # never counts as a pass.
      class Check
        NEEDED = 3

        # @param ceilings [Hash{String => Numeric, nil}] milliseconds; nil is a row not yet seeded
        def initialize(ceilings)
          @ceilings = ceilings
        end

        # @param logs [Array<Array<Row>>] the rows of each recorded log
        # @return [Array<String>] one line per failure
        def failures(logs)
          return ["need #{NEEDED} recorded logs, found #{logs.size}"] unless logs.size == NEEDED

          @ceilings.flat_map do |name, ceiling|
            found = logs.map { |rows| rows.find { |row| row.name == name } }
            ceiling ? row_failures(name, ceiling, found) : ["#{name} has no ceiling; seed it from 3 quiet-box logs"]
          end
        end

        private

        def row_failures(name, ceiling, rows)
          measured = rows.compact.reject(&:skipped).map(&:median_ms)
          over = measured.count { |median| median > ceiling }
          return [] if measured.size - over >= 2

          ["#{name} #{verdict(ceiling, over, measured.size - over)} of #{NEEDED} logs (medians #{shown(rows)} ms)"]
        end

        def verdict(ceiling, over, under)
          return "is over its #{ceiling.to_f} ms ceiling in #{over}" if over >= 2

          "is under its #{ceiling.to_f} ms ceiling in only #{under}"
        end

        def shown(rows) = rows.map { |row| row ? cell(row) : "missing" }.join(", ")

        def cell(row) = row.skipped ? "skipped: #{row.skipped}" : row.median_ms.to_s
      end
    end
  end
end
