# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

RSpec.describe Lain::CLI::ChatLaunch do
  # The lifecycle bracket, driven as a real public object (the point of the
  # extraction): the collaborator factories are injected (the Up
  # shell_out_factory model), so the ORDER the bracket owes -- resume refusal
  # before journal open, close always, conductor preferred over chronicle --
  # is asserted without a TTY, a network edge, or global ENV mutation.
  def launch(options = {}, **factories) = described_class.new(options, **factories)

  # Every launch reads the reap stamp; a stale one starts exactly one detached
  # `lain worktrees gc`. The spawner and the launching binary are injected, so
  # no example here starts a lain process or touches the real state dir.
  describe "the daily worktree reap" do
    around do |example|
      Dir.mktmpdir("lain-chat-gc") do |dir|
        @dir = File.realpath(dir)
        example.run
      end
    end

    let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => File.join(@dir, "state") })) }
    let(:now) { Time.now }
    let(:spawned) { [] }
    let(:stamp) { Lain::CLI::GcSchedule.new(root: @dir, paths:).stamp_path }

    def schedule_factory
      spawner = ->(argv, **options) { spawned << [argv, options] }
      lambda do |root:|
        Lain::CLI::GcSchedule.new(root:, paths:, clock: -> { now }, spawner:, program: "/opt/lain/exe/lain")
      end
    end

    def stamp_aged(hours)
      FileUtils.mkdir_p(File.dirname(stamp))
      File.write(stamp, "stamped\n")
      File.utime(now - (hours * 3600), now - (hours * 3600), stamp)
    end

    def launch_chat
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      project = throwaway_project(@dir)
      launch({ journal: false }, wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                                 gc_schedule_factory: schedule_factory).call { |_notice| nil }
    end

    it "spawns exactly one detached gc through the process spawner on a stale stamp, and renews it" do
      stamp_aged(25)

      launch_chat

      expect(spawned.map { |argv, _options| argv.last(2) }).to eq([%w[worktrees gc]])
      expect(spawned.first.last).to include(chdir: @dir, pgroup: true)
      expect(File.mtime(stamp)).to be_within(1).of(now)
    end

    it "spawns nothing on a fresh stamp" do
      stamp_aged(2)

      launch_chat

      expect(spawned).to be_empty
    end

    # Built exactly as `exe/lain chat` builds it, through Thor. Only three
    # things are swapped: the process spawner (so nothing runs), the wiring
    # (so no conversation starts) and the program name (rspec is not lain).
    it "spawns once through the launch exe/lain builds, with only the spawner swapped" do
      load File.expand_path("../../../exe/lain", __dir__) unless defined?(LainCLI)
      stub_const("Lain::CLI::GcSchedule::SPAWN", ->(argv, **options) { spawned << [argv, options] })
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      allow(Lain::CLI::Wiring).to receive(:new).and_return(wiring)
      program = $PROGRAM_NAME
      $PROGRAM_NAME = File.expand_path("../../../exe/lain", __dir__)

      with_env("XDG_STATE_HOME" => File.join(@dir, "state")) { LainCLI.start(%w[chat --no-journal], debug: true) }

      expect(spawned.map { |argv, _options| argv }).to eq([[RbConfig.ruby, $PROGRAM_NAME, "worktrees", "gc"]])
    ensure
      $PROGRAM_NAME = program
    end
  end

  describe "the launch-time improve pass" do
    it "asks the schedule for the project's root once, beside the reap" do
      improve = spy("improve_schedule")
      roots = []
      factory = lambda do |root:|
        roots << root
        improve
      end
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      project = throwaway_project(Dir.tmpdir)

      launch({ journal: false }, wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                                 gc_schedule_factory: ->(**) { -> {} },
                                 improve_schedule_factory: factory).call { |_notice| nil }

      expect(roots).to eq([project.root])
      expect(improve).to have_received(:call).once
    end
  end

  describe "the launch line for new improvements" do
    it "is handed to the conversation to show, and marked only when the conversation says it was shown" do
      notices = []
      marks = []
      handed = nil
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run) do |lines:, shown:, **|
        handed = [lines.dup, marks.dup]
        shown.call
      end
      project = throwaway_project(Dir.tmpdir)
      line = "improve: 3 new suggestions for your lain setup (lain improvements)"
      notice = Struct.new(:line, :marks) { def mark = marks << :marked }.new(line, marks)
      factory = ->(root:) { root == project.root ? notice : Lain::CLI::ImproveNotice::NONE }

      launch({ journal: false }, wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                                 gc_schedule_factory: ->(**) { -> {} }, improve_schedule_factory: ->(**) { -> {} },
                                 improve_notice_factory: factory).call { |text| notices << text }

      expect([handed, marks, notices]).to eq([[[line], []], [:marked], []])
    end

    it "never reads a schedule's String answer as a notice" do
      notices = []
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      project = throwaway_project(Dir.tmpdir)

      launch({ journal: false }, wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                                 gc_schedule_factory: ->(**) { -> { "spawned" } },
                                 improve_schedule_factory: ->(**) { -> {} },
                                 improve_notice_factory: ->(**) { Lain::CLI::ImproveNotice::NONE }).call { |text| notices << text }

      expect(notices).to be_empty
    end

    it "says nothing when the notice has nothing new" do
      notices = []
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      project = throwaway_project(Dir.tmpdir)

      launch({ journal: false }, wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                                 gc_schedule_factory: ->(**) { -> {} }, improve_schedule_factory: ->(**) { -> {} },
                                 improve_notice_factory: ->(**) { Lain::CLI::ImproveNotice::NONE }).call { |text| notices << text }

      expect(notices).to be_empty
    end
  end

  describe "#chronicle" do
    it "defaults a bare instance to the Null chronicle" do
      expect(launch.chronicle).to be_a(Lain::CLI::Chronicle::Null)
    end
  end

  # Built as `exe/lain chat --root P` builds it, the chronicle and the readers
  # real; only the conversation (the wiring) is swapped out. A project is a
  # `.lain` directory, so the readers resolve the same root with no help.
  describe "where the session is filed" do
    around do |example|
      Dir.mktmpdir("lain-chat-filing") do |dir|
        @base = File.realpath(dir)
        @root = File.join(@base, "project")
        @elsewhere = File.join(@base, "elsewhere")
        FileUtils.mkdir_p([File.join(@root, ".lain"), File.join(@root, "sub"), @elsewhere])
        with_env("HOME" => @base, "XDG_STATE_HOME" => File.join(@base, "state")) { example.run }
      end
    end

    def chat_with_root_from(dir)
      load File.expand_path("../../../exe/lain", __dir__) unless defined?(LainCLI)
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      allow(Lain::CLI::Wiring).to receive(:new).and_return(wiring)
      Dir.chdir(dir) { LainCLI.start(["chat", "--root", @root, "--journal"], debug: true) }
    end

    it "lists a chat run from elsewhere with --root under the root, for `lain sessions` run there" do
      chat_with_root_from(@elsewhere)

      listing = Dir.chdir(@root) { Lain::CLI::Sessions.new.listing }

      expect(listing).to match(/\d{8}T\d{6}-\d+\.ndjson/)
    end

    describe "resuming or forking a session of the root from elsewhere" do
      before do
        stub_request(:get, %r{/api/ps})
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("models" => []))
      end

      let(:timeline) do
        Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                          .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                          .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
      end

      def file_under(dir, name, effort: nil)
        context = Lain::Context.new(model: "qwen3:4b", max_tokens: 64, effort:)
        header = Lain::SessionRecord.header(context:, toolset: Lain::Toolset.new,
                                            sections: SessionSections.complete(
                                              profile: { "provider" => "ollama" }
                                            ),
                                            writer: CoreGraph::NO_WRITER)
        write_session_file(File.join(dir, name), header:, timeline:)
      end

      def launched_from_elsewhere(options, whole: false)
        project = throwaway_project(@root)
        seen = {}
        wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                    exit_status: 0)
        allow(wiring).to receive(:run) do |resumed:, backend:, **|
          seen[:resumed] = resumed
          seen[:backend] = backend
        end
        Dir.chdir(@elsewhere) do
          described_class.new({ journal: false, max_tokens: 16, **options },
                              profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama"),
                              wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                              gc_schedule_factory: ->(**) { -> {} }).call { |_notice| nil }
        end
        whole ? seen : seen.fetch(:resumed)
      end

      it "resumes the newest session filed under the root" do
        file_under(Lain::Paths.new.filing_dir(root: @root), "20260101T000000-1.ndjson")

        expect(launched_from_elsewhere({ resume: "" }).file).to eq("20260101T000000-1.ndjson")
      end

      it "resumes with the effort the session was launched with, and the prefix it launched with" do
        file_under(Lain::Paths.new.filing_dir(root: @root), "20260101T000000-1.ndjson", effort: "high")

        context = launched_from_elsewhere({ resume: "" }, whole: true).fetch(:backend).context
        request = context.render(timeline:, toolset: Lain::Toolset.new)
        wire = Object.new.extend(Lain::Provider::AnthropicEncoding).encode(request)

        expect(wire[:output_config]).to eq(effort: "high")
        typed = launched_from_elsewhere({ resume: "", effort: "high" }, whole: true).fetch(:backend).context
        expect(request.digest).to eq(typed.render(timeline:, toolset: Lain::Toolset.new).digest)
      end

      it "forks a session filed under the root" do
        file_under(Lain::Paths.new.filing_dir(root: @root), "20260101T000000-1.ndjson")
        head = timeline.head_digest.delete_prefix("blake3:")[0, 12]

        expect(launched_from_elsewhere({ fork: "20260101@#{head}" }).timeline.head_digest).to eq(timeline.head_digest)
      end
    end

    it "does not file it under the directory the chat was started from" do
      chat_with_root_from(@elsewhere)

      listing = Dir.chdir(@elsewhere) { Lain::CLI::Sessions.new.listing }

      expect(listing).to start_with("no sessions recorded")
    end
  end

  describe "resume-before-journal ordering" do
    # The invariant the exe's #chat comment pinned: a resume refusal (nothing
    # to resume, ambiguous selector, mid-tool head) must raise BEFORE any
    # journal file is opened -- a refusal never orphans a fresh journal.
    it "raises the resume refusal before any chronicle (journal) is opened" do
      chronicle_factory = spy("chronicle_factory")
      refusing = ->(**) { raise Lain::Error, "nothing to resume" }

      instance = launch({ resume: "", journal: true, provider: "ollama", model: nil, max_tokens: 16 },
                        resume_factory: -> { refusing_resolver(refusing) },
                        chronicle_factory:)

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, "nothing to resume")
      expect(chronicle_factory).not_to have_received(:call)
    end

    # A refusal leaves no wiring behind, so the ensure falls back to the
    # memoized Null chronicle -- close is a no-op, never a NoMethodError.
    it "still runs the close bracket (Null chronicle) on that refusal" do
      instance = launch({ resume: "", journal: true },
                        resume_factory: -> { refusing_resolver(->(**) { raise Lain::Error, "nothing to resume" }) },
                        chronicle_factory: spy("chronicle_factory"))

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error)
      expect(instance.chronicle).to be_a(Lain::CLI::Chronicle::Null)
    end
  end

  # `--non-interactive` is the only chat that OWNS a process exit status, and
  # this object is where the conversation's answer becomes one. Everything else
  # -- a pre-flight, an attended chat -- keeps the exit 0 it has always had.
  describe "#exit_status" do
    it "answers zero when no conversation was ever wired" do
      expect(launch.exit_status).to eq(0)
    end

    it "answers whatever the conversation reached, once one has run" do
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 1)
      allow(wiring).to receive(:run)
      instance = launch({ journal: false }, wiring_factory: ->(**) { wiring })

      instance.call { |_notice| nil }

      expect(instance.exit_status).to eq(1)
    end
  end

  describe "the fleet-windows pump at teardown" do
    it "is drained and then closed when the run raises" do
      fleet = spy("fleet")
      instance = launch({ non_interactive: true, journal: true, provider: "ollama" })
      instance.instance_variable_set(:@live_views, instance_double(Lain::CLI::LiveViews, fleet:))

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error)
      expect(fleet).to have_received(:drain_pending).ordered
      expect(fleet).to have_received(:close).ordered
    end
  end

  describe "--non-interactive" do
    # A headless chat with nothing seeded would sit on a terminal read forever,
    # which is exactly the hang the flag exists to remove -- so the combination
    # is refused before anything opens, on the resume rule's reasoning: a
    # refusal must never orphan a fresh journal.
    it "is refused with no --prompt to run, before any journal is opened" do
      chronicle_factory = spy("chronicle_factory")
      instance = launch({ non_interactive: true, journal: true, provider: "ollama" }, chronicle_factory:)

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, /--non-interactive needs --prompt/)
      expect(chronicle_factory).not_to have_received(:call)
    end

    it "leaves --prompt on its own alone: that chat still seeds and carries on" do
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)

      expect { launch({ journal: false, prompt: "why is it red?" }, wiring_factory: ->(**) { wiring }).call { nil } }
        .not_to raise_error
    end
  end

  describe "a refused compaction flag" do
    {
      "--compact-keep 0" => [{ compact_keep: 0 }, /--compact-keep 0/],
      "--compact-keep -1" => [{ compact_keep: -1 }, /--compact-keep -1/],
      "--compact-keep 1.5" => [{ compact_keep: 1.5 }, /--compact-keep 1\.5/],
      "--compact-bytes 0" => [{ compact_bytes: 0 }, /--compact-bytes must be positive, got 0/],
      "--compact-bytes -1" => [{ compact_bytes: -1 }, /--compact-bytes must be positive, got -1/],
      "--compact-cap 0" => [{ compact_cap: 0 }, /--compact-cap must be positive, got 0/],
      "--no-compact --compact-bytes 0" => [{ compact: false, compact_bytes: 0 }, /--compact-bytes/],
      "--compact-strategy elide+summarizing" => [{ compact_strategy: "elide+summarizing" },
                                                 /--compact-strategy "elide\+summarizing"/],
      "--compact-schedule nightly" => [{ compact_schedule: "nightly" }, /--compact-schedule "nightly".*idle, turn/]
    }.each do |flag, (options, message)|
      it "refuses #{flag} by name before any journal is opened" do
        chronicle_factory = spy("chronicle_factory")
        instance = launch({ journal: true, provider: "ollama", **options }, chronicle_factory:)

        expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, message)
        expect(chronicle_factory).not_to have_received(:call)
      end
    end
  end

  describe "--windows" do
    # `lain up`'s pre-flight runs from the operator's OWN shell, never from
    # inside the tmux session the pane it is about to create belongs to, so
    # this refusal is checked only by #call -- see the pre-flight's own specs
    # below for the case this must NOT reach.
    it "refuses at launch outside $TMUX, naming it" do
      chronicle_factory = spy("chronicle_factory")
      instance = launch({ windows: true, journal: true, provider: "ollama" }, chronicle_factory:,
                                                                              env: {})

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, /\$TMUX/)
      expect(chronicle_factory).not_to have_received(:call)
    end

    it "does not refuse inside $TMUX" do
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      instance = launch({ windows: true, journal: true, provider: "ollama" }, wiring_factory: ->(**) { wiring },
                                                                              env: { "TMUX" => "/tmp/tmux/def,1,0" })

      expect { instance.call { |_notice| nil } }.not_to raise_error
    end

    context "with a plain herdr pane and no tmux" do
      around do |example|
        Dir.mktmpdir("lain-chat-herdr") do |dir|
          @herdr_dir = File.realpath(dir)
          example.run
        end
      end

      let(:linked) do
        '{"id":"cli:plugin","result":{"plugins":[{"name":"lain","plugin_id":"lain","enabled":true,' \
          '"panes":[{"id":"run"}]}]}}'
      end
      let(:unlinked) { '{"id":"cli:plugin","result":{"plugins":[]}}' }

      def herdr_env(plugins)
        bin = File.join(@herdr_dir, "herdr")
        File.write(bin, <<~SH, perm: 0o755)
          #!/bin/sh
          if [ "$1" = agent ]; then echo '{"error":{"code":"agent_not_found"}}' >&2; exit 1; fi
          echo "$*" >> "#{@herdr_dir}/plugin-probes"
          echo '#{plugins}'
        SH
        { "HERDR_ENV" => "1", "HERDR_BIN_PATH" => bin, "HERDR_PANE_ID" => "w1:p1",
          "HERDR_SOCKET_PATH" => File.join(@herdr_dir, "s.sock") }
      end

      def probes = File.exist?("#{@herdr_dir}/plugin-probes") ? File.readlines("#{@herdr_dir}/plugin-probes") : []

      def launch_windows(env, windows: true, **factories)
        wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                    exit_status: 0)
        allow(wiring).to receive(:run)
        project = throwaway_project(@herdr_dir)
        launch({ windows:, journal: true, provider: "ollama" },
               wiring_factory: ->(**) { wiring }, env:, project_factory: -> { project }, **factories)
      end

      def wiring_holding(mode_switch)
        instance_double(Lain::CLI::Wiring, stop_boundary: nil, exit_status: 0,
                                           conductor: instance_spy(Lain::CLI::Conductor),
                                           command_surface: mode_switch && Object.new,
                                           command_env: Struct.new(:mode_switch).new(mode_switch))
      end

      def resume_words_during_run(options, mode_switch: nil)
        words = []
        wiring = wiring_holding(mode_switch)
        project = throwaway_project(@herdr_dir)
        instance = launch({ journal: true, provider: "ollama", **options }, env: herdr_env(unlinked),
                                                                            project_factory: -> { project },
                                                                            wiring_factory: ->(**) { wiring })
        target = Lain::Herdr::Target.new(bin: "herdr", pane: "w1:p1", socket: "s", via: :env)
        allow(wiring).to receive(:run) do
          words << instance.send(:herdr_reporter).resume_words(target)
          mode_switch&.switch(Lain::Mode.new(approval: :bypass), surface: "spec")
          words << instance.send(:herdr_reporter).resume_words(target)
        end
        instance.call { |_notice| nil }
        words
      end

      it "labels the chat's pane main in herdr's sidebar" do
        wiring = wiring_holding(nil)
        project = throwaway_project(@herdr_dir)
        instance = launch({ journal: true, provider: "ollama" }, env: herdr_env(unlinked),
                                                                 project_factory: -> { project },
                                                                 wiring_factory: ->(**) { wiring })
        allow(wiring).to receive(:run) do
          agent = Lain::Journal::Projection::AgentStates::Agent.new(id: "main", state: :working, what: nil)
          reporter = instance.send(:herdr_reporter)
          reporter.call(Lain::AgentStates::Tracker::Change.new(rollup: :working, agent:, since: 0.0))
          reporter.release
        end
        instance.call { |_notice| nil }

        expect([probes.grep(/report-agent/).size, probes.grep(/report-metadata/).sole])
          .to match([1, include("--display-agent main")])
      end

      it "writes the resume command at the approval the run holds when it is written, not at launch" do
        switch = Lain::Mode::Switch.new(Lain::Mode.new(approval: :auto), journal: instance_spy(Lain::Journal))
        before, after = resume_words_during_run({ approval: "auto" }, mode_switch: switch)

        expect(before.each_cons(2).find { |flag, _| flag == "--approval" }.last).to eq("auto")
        expect(after.each_cons(2).find { |flag, _| flag == "--approval" }.last).to eq("bypass")
      end

      # Mirrors Switchboard.for's own default (`options.fetch(:approval, :ask)`): until the command
      # surface exists the launch flag is all there is to read.
      it "falls back to the launch approval, ask when none was typed, before the command surface exists" do
        before, = resume_words_during_run({})

        expect(before.each_cons(2).find { |flag, _| flag == "--approval" }.last).to eq("ask")
      end

      it "does not refuse --windows when the lain plugin is linked" do
        instance = launch_windows(herdr_env(linked))

        expect { instance.call { |_notice| nil } }.not_to raise_error
      end

      it "refuses --windows when the plugin is not linked, naming both ways in" do
        instance = launch_windows(herdr_env(unlinked))

        expect { instance.call { |_notice| nil } }
          .to raise_error(Lain::Error, /\$TMUX.*herdr pane with lain herdr link/m)
      end

      it "never asks herdr for its plugin list in a chat that opens no window" do
        launch_windows(herdr_env(linked), windows: false).call { |_notice| nil }

        expect(probes).to be_empty
      end

      it "probes the plugin list once across the whole launch" do
        launch_windows(herdr_env(linked)).call { |_notice| nil }

        expect(probes).to eq(["plugin list --json\n"])
      end

      it "hands the live views the window surface chosen for this chat" do
        given = nil
        factory = lambda { |window_surface:, **kwargs|
          given = window_surface
          Lain::CLI::LiveViews.new(window_surface:, **kwargs)
        }

        launch_windows(herdr_env(linked), live_views_factory: factory).call { |_notice| nil }

        expect(given.windows_from_here?({})).to be(true)
        expect(given).to respond_to(:popup)
      end
    end
  end

  # The wiring is a double, so no example here starts bwrap.
  describe "a root the sandbox boundary cannot bind" do
    around { |example| Dir.mktmpdir("lain-boundary") { |dir| (@home = File.realpath(dir)) && example.run } }

    def launch_at_home(**options)
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  run: nil, exit_status: 0)
      paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_STATE_HOME" => File.join(@home, "state") })
      launch({ journal: false, **options }, paths:, wiring_factory: ->(**) { wiring },
                                            project_factory: -> { throwaway_project(@home) }).call { |_notice| nil }
      wiring
    end

    it "is refused where bash runs here, and only there" do
      expect { launch_at_home(boundary: "sandbox", exec: "local") }.to raise_error(Lain::Error, /--boundary ladder/)
      [{ boundary: "ladder", exec: "docker" }, { boundary: "ladder", exec: "local" }].each do |options|
        expect(launch_at_home(**options)).to have_received(:run)
      end
    end

    it "refuses a typed sandbox over a container backend before anything starts" do
      expect { launch_at_home(boundary: "sandbox", exec: "docker") }
        .to raise_error(Lain::Error, /does not wrap a container backend/)
    end
  end

  describe "the ensure-close bracket" do
    let(:conductor) { instance_spy(Lain::CLI::Conductor) }
    let(:wiring) { instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor:).tap { |double| allow(double).to receive(:run) } }
    # `**` (not named kwargs) keeps the factory lambda honest about accepting
    # ChatLaunch's (options:, chronicle:) call without unused-arg noise.
    let(:wiring_factory) { ->(**) { wiring } }

    it "routes close(reason: :exit) through the wiring's conductor when wiring exists" do
      launch({ journal: false }, wiring_factory:).call { |_notice| nil }

      expect(conductor).to have_received(:close).with(reason: :exit)
    end

    it "closes through the conductor even when the conversation raises, then propagates" do
      allow(wiring).to receive(:run).and_raise(Lain::Error, "boom mid-run")

      expect { launch({ journal: false }, wiring_factory:).call { |_notice| nil } }
        .to raise_error(Lain::Error, "boom mid-run")
      expect(conductor).to have_received(:close).with(reason: :exit)
    end

    it "closes as crashed when a non-Lain error escapes the conversation, then propagates" do
      allow(wiring).to receive(:run).and_raise(NoMethodError, "undefined method")

      expect { launch({ journal: false }, wiring_factory:).call { |_notice| nil } }
        .to raise_error(NoMethodError, "undefined method")
      expect(conductor).to have_received(:close).with(reason: :crashed, error: "NoMethodError")
    end

    it "lets the original crash escape when the close itself raises" do
      allow(wiring).to receive(:run).and_raise(NoMethodError, "undefined method")
      allow(conductor).to receive(:close).and_raise(IOError, "closed stream")

      expect { launch({ journal: false }, wiring_factory:).call { |_notice| nil } }
        .to raise_error(NoMethodError, "undefined method")
    end

    it "names an anonymous error class by its inspect form" do
      allow(wiring).to receive(:run).and_raise(Class.new(StandardError), "anon")

      expect { launch({ journal: false }, wiring_factory:).call { |_notice| nil } }.to raise_error(StandardError)
      expect(conductor).to have_received(:close).with(reason: :crashed, error: match(/\A#<Class:/))
    end

    it "does not call a signal a crash" do
      allow(wiring).to receive(:run).and_raise(Interrupt)

      expect { launch({ journal: false }, wiring_factory:).call { |_notice| nil } }.to raise_error(Interrupt)
      expect(conductor).to have_received(:close).with(reason: :exit)
    end

    it "falls back to the chronicle when the raise landed before wiring existed" do
      chronicle = instance_spy(Lain::CLI::Chronicle, journal_path: nil)
      instance = launch({ journal: true },
                        chronicle_factory: ->(**) { chronicle },
                        wiring_factory: ->(**) { raise Lain::Error, "wiring never built" })

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, "wiring never built")
      expect(chronicle).to have_received(:close).with(reason: :exit)
    end
  end

  # Retargeted from cli_spec.rb (which drove the exe's private helpers via
  # send/instance_variable_get): the same assertions, now on ChatLaunch's real
  # public seams -- open_chronicle, chronicle, live_views. Bodies unchanged
  # beyond the retarget.
  #
  # The two-journal split this block pins: setup_nvim_views used to open its
  # OWN Lain::Journal.open at Journal.default_path, microseconds before
  # open_chronicle opened a SECOND one at the same default path -- almost
  # always the same second-granularity filename by ACCIDENT. When the two
  # calls straddle a second tick, telemetry (request_sent/turn_usage/
  # memory_root) fans through the tee into the NVIM journal while the scribe
  # writes turns into the OTHER file: the durable session record silently
  # loses salvage, bills zero, and skips memory verification. The fix is ONE
  # Journal, opened by the Chronicle; --nvim's tee wraps THAT journal rather
  # than opening its own.
  describe "the --nvim + --journal wiring (one journal, not two)" do
    def context = Lain::Context.new(model: "claude-opus-4-8", max_tokens: 16)

    it "names the journal exactly once for --journal + --nvim, even across a split-second clock tick" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir) do
          calls = 0
          allow(Lain::Journal).to receive(:stem).and_wrap_original do |original|
            calls += 1
            # Simulates the split second: each call would name a DIFFERENT
            # file if more than one were ever made.
            original.call.sub(/\.ndjson\z/, "-take#{calls}.ndjson")
          end

          instance = launch({ journal: true, nvim: "/tmp/lain-cli-spec.sock" })
          instance.open_chronicle

          expect(calls).to eq(1)
          instance.chronicle.close
        end
      end
    end

    it "makes the nvim tee's journal leg the SAME object the scribe writes turns into" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir) do
          instance = launch({ journal: true, nvim: "/tmp/lain-cli-spec.sock" })
          instance.open_chronicle

          chronicle = instance.chronicle
          nvim_journal = instance.live_views.journal

          expect(nvim_journal).to be(chronicle.instance_variable_get(:@journal))
          chronicle.close
        end
      end
    end

    # Dir.chdir into the tmpdir so the StatusFeed sink (now always on the
    # live-view tee, so `.lain/state.json` publishes for the tmux HUD) writes
    # its state file under the temp tree rather than the repo. The journal path
    # keys off XDG_STATE_HOME, not cwd, so the chdir is invisible to it.
    it "lands telemetry (request_sent/turn_usage/memory_root) in the SAME file the scribe writes turns into" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir) do
          Dir.chdir(dir) do
            instance = launch({ journal: true, nvim: "/tmp/lain-cli-spec.sock" })
            instance.open_chronicle

            chronicle = instance.chronicle
            chronicle.start(context:, toolset: Lain::Toolset.new, sections: SessionSections.complete)
            chronicle.instrumentation.journal << Lain::Telemetry::TurnUsage.new(
              digest: "blake3:t1", model: nil, stop_reason: :end_turn, usage: {}
            )
            chronicle.close

            session_files = Dir.glob(File.join(dir, "lain", "sessions", "**", "*.ndjson"))
            expect(session_files.size).to eq(1)

            types = File.readlines(session_files.first).map { |line| JSON.parse(line).fetch("type") }
            expect(types).to include("session", "turn_usage")
          end
        end
      end
    end

    # The state feed is a live-view tee sink even without --nvim, so
    # the state file publishes for the tmux HUD (`lain up`'s chat window carries
    # no --nvim). A turn that touched the cache slides the deadline; a
    # journal-only run still fans telemetry through the tee to the state feed.
    #
    # Globbed, not composed: the feed lands under
    # `$XDG_STATE_HOME/lain/status/<project hash>/state.json`, and spelling that
    # hash here would be this fixture rebuilding the recipe
    # `spec/lain/project_dir_spec.rb` forbids `lib/` from rebuilding.
    it "publishes the state feed when telemetry flows, under --journal even with no --nvim" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir, "ANTHROPIC_API_KEY" => "sk-spec") do
          Dir.chdir(dir) do
            instance = launch({ journal: true, provider: "anthropic" })
            instance.open_chronicle

            chronicle = instance.chronicle
            chronicle.start(context:, toolset: Lain::Toolset.new, sections: SessionSections.complete)
            chronicle.instrumentation.journal << Lain::Telemetry::TurnUsage.new(
              digest: "blake3:t1", model: nil, stop_reason: :end_turn,
              usage: { "cache_read_input_tokens" => 10 }
            )
            chronicle.close

            published = Dir.glob(File.join(dir, "lain", "status", "*", "state.json"))
            expect(published.size).to eq(1)
            expect(Dir.exist?(File.join(dir, ".lain"))).to be(false)

            state = JSON.parse(File.read(published.first))
            expect(state).to include("cache_deadline", "fleet", "inbox_count")
            expect(state["cache_deadline"]).not_to be_nil
          end
        end
      end
    end

    # No double between the tee and the feed: a record journaled through the
    # chronicle reaches the tracker, and the feed publishes what the tracker holds.
    it "publishes a blocked rollup once a child's wait opens" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir) do
          Dir.chdir(dir) do
            instance = launch({ journal: true })
            instance.open_chronicle
            chronicle = instance.chronicle
            chronicle.start(context:, toolset: Lain::Toolset.new, sections: SessionSections.complete)
            spawn = "blake3:#{"c" * 64}"
            chronicle.instrumentation.journal << Lain::Telemetry::Message.new(
              digest: spawn, kind: :spawn, from: "main", to: "reviewer", payload: { "role" => "reviewer" },
              causal_parents: [], correlation: nil
            )
            chronicle.instrumentation.journal << Lain::Telemetry::Park.new(
              park_id: "park-c1", kind: "approval", summary: "rm -rf build", spawn:,
              subject: { "type" => "call", "tool_use_id" => "call_c1", "tool" => "bash", "requester" => "reviewer" }
            )
            chronicle.close

            state = JSON.parse(File.read(Dir.glob(File.join(dir, "lain", "status", "*", "state.json")).first))
            expect(state["agents"]).to include("rollup" => "blocked")
            expect(state["agents"]["rows"]).to include("id" => spawn, "state" => "blocked", "what" => "rm -rf build")
          end
        end
      end
    end

    it "hands the SAME tracker to the state feed and to the live views" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir) do
          given = []
          instance = launch({ journal: false, nvim: "/tmp/lain-cli-spec.sock" },
                            status_feed_factory: lambda { |run_clock:, context_window:, agent_states:, **|
                              given << agent_states
                              Lain::StatusFeed.new(run_clock:, context_window:, agent_states:)
                            },
                            live_views_factory: lambda { |agent_states:, **kwargs|
                              given << agent_states
                              Lain::CLI::LiveViews.new(agent_states:, **kwargs)
                            })

          instance.open_chronicle

          expect(given).to match([be_a(Lain::AgentStates::Tracker), be_a(Lain::AgentStates::Tracker)])
          expect(given.first).to be(given.last)
          instance.live_views.journal.close
        end
      end
    end

    # Pure --no-journal --no-nvim opens no tee at all, so a headless-ish run
    # stays byte-identical: no state feed, no state file written. `dir` is BOTH
    # the working directory and `$XDG_STATE_HOME` here, so the absence covers
    # the relocated feed and the retired in-project one at once -- otherwise the
    # example would go vacuous the moment the path moved.
    it "opens no live-view tee (and no state file) under --no-journal --no-nvim" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir) do
          Dir.chdir(dir) do
            instance = launch({ journal: false })
            instance.open_chronicle

            expect(instance.live_views).to be_nil
            expect(Dir.glob(File.join(dir, "**", "state.json"), File::FNM_DOTMATCH)).to be_empty
          end
        end
      end
    end

    it "still gives nvim its OWN real journal under --no-journal (Null chronicle has no journal to share)" do
      Dir.mktmpdir do |dir|
        with_env("XDG_STATE_HOME" => dir) do
          instance = launch({ journal: false, nvim: "/tmp/lain-cli-spec.sock" })
          instance.open_chronicle

          expect(instance.chronicle).to be_a(Lain::CLI::Chronicle::Null)
          nvim_journal = instance.live_views.journal
          expect(nvim_journal).to be_a(Lain::Journal)

          session_files = Dir.glob(File.join(dir, "lain", "sessions", "**", "*.ndjson"))
          expect(session_files.size).to eq(1) # nvim's own, not the (nonexistent) session record

          nvim_journal.close
        end
      end
    end

    it "opens no journal at all without --nvim" do
      instance = launch({ journal: false })
      instance.open_chronicle

      expect(instance.live_views).to be_nil
    end
  end

  # elapsed/idle/since_compaction are published by the StatusFeed but
  # WRITTEN elsewhere -- Conductor#read_prompt records input on the clock, the
  # tee's Telemetry::Compaction moves it. Two RunClocks would publish an idle
  # that never resets, so the run builds exactly one and both halves get it.
  describe "the run's one RunClock" do
    it "hands the SAME instance to the state feed and to the wiring" do
      given_to_feed = nil
      given_to_wiring = nil
      instance = launch({ journal: false },
                        status_feed_factory: lambda { |run_clock:, context_window:, **|
                          given_to_feed = run_clock
                          Lain::StatusFeed.new(run_clock:, context_window:)
                        },
                        wiring_factory: lambda { |run_clock:, **|
                          given_to_wiring = run_clock
                          instance_double(
                            Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor)
                          ).tap do |double|
                            allow(double).to receive(:run)
                          end
                        })

      instance.call { |_notice| nil }

      expect(given_to_feed).to be_a(Lain::RunClock).and be(given_to_wiring)
    end
  end

  describe "the cache profile the state feed publishes against" do
    def feed_profile(options)
      given = nil
      instance = launch(options, status_feed_factory: lambda { |run_clock:, context_window:, cache_profile:, **|
        given = cache_profile
        Lain::StatusFeed.new(run_clock:, context_window:, cache_profile:)
      })
      [instance, instance.tap(&:status_feed) && given]
    end

    it "builds no provider while the feed is built, so a launch with no credential still reaches its own refusal" do
      _instance, given = feed_profile({ journal: false })

      expect(given).to respond_to(:call)
    end

    it "is the provider's own once asked, so a provider with no prompt cache publishes no deadline" do
      instance, given = feed_profile({ journal: false, provider: "ollama", model: "qwen3:4b", max_tokens: 64 })

      expect(given.call).to eq(instance.backend.provider.cache_profile)
      expect(given.call[:ttl]).to eq(0)
    end
  end

  describe "the repaint the default state feed carries" do
    around do |example|
      Dir.mktmpdir("chat-launch-repaint") do |dir|
        with_env("TMUX" => "/tmp/tmux-1/default,1,0", "XDG_STATE_HOME" => dir) { example.run }
      end
    end

    it "asks tmux to redraw when an approval parks, with TMUX set and the default factory" do
      ran = []
      runner = Struct.new(:argv) { def run_command = nil }
      allow(Lain::Shell::Out).to receive(:new) { |*argv, **| runner.new(argv).tap { ran << _1.argv } }
      instance = launch({ journal: false, provider: "ollama", model: "qwen3:4b", max_tokens: 64 })

      subject = { "type" => "call", "tool_use_id" => "tu_1", "tool" => "bash", "requester" => "agent" }
      instance.status_feed << Lain::Telemetry::Park.new(park_id: "park-1", kind: "approval", summary: "bash", subject:)

      expect(ran).to eq([%w[tmux refresh-client -S]])
    end
  end

  # The run's ONE window book, built from what the provider says it is
  # SERVING rather than from {ContextWindow}'s conservative fallback. The
  # launcher is where the capability becomes live -- a book nothing constructs
  # on the real path is a capability that stayed dormant, which is what the POC
  # measured: 86.4% occupancy published at 2.7% of the true capacity.
  describe "the run's one ContextWindow book" do
    def serving(context_length, model: "qwen3-coder:30b")
      stub_request(:get, "http://localhost:11434/api/ps")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: JSON.generate("models" => [{ "name" => model, "model" => model,
                                                      "context_length" => context_length }]))
    end

    def ollama_options(**overrides)
      { journal: false, provider: "ollama", model: "qwen3-coder:30b", max_tokens: 64, **overrides }
    end

    def recording_launch(options, seen)
      launch(options, status_feed_factory: lambda { |run_clock:, context_window:, **|
        seen << context_window
        Lain::StatusFeed.new(run_clock:, context_window:)
      })
    end

    it "hands the status feed a book measuring against the served window" do
      serving(32_768)
      seen = []

      recording_launch(ollama_options, seen).status_feed

      expect(seen.last.window_tokens("qwen3-coder:30b")).to eq(32_768)
    end

    # One book, not two: the compaction source's denominator and the status
    # line's have to be the same object or a journal reader and a human read
    # two different stories off one turn.
    it "hands the feed the SAME book the compaction source is built from" do
      serving(32_768)
      seen = []
      instance = recording_launch(ollama_options, seen)

      instance.status_feed

      expect(seen.last).to be(instance.backend.context_window)
    end

    # The flag and the `min` constraint, met on the real launch path: the
    # runner resident at 32,768 is reloaded at 16,384 by the very next request.
    it "lets an explicit --num-ctx outrank the window the server currently reports" do
      serving(32_768)
      seen = []

      recording_launch(ollama_options(num_ctx: 16_384), seen).status_feed

      expect(seen.last.window_tokens("qwen3-coder:30b")).to eq(16_384)
    end

    # A silent server is the ORDINARY case (nothing resident yet, or ollama not
    # running), and the conservative fallback is what still has to stand.
    it "keeps the conservative fallback when the server reports no window" do
      stub_request(:get, "http://localhost:11434/api/ps")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: JSON.generate("models" => []))
      seen = []

      recording_launch(ollama_options, seen).status_feed

      expect(seen.last.window_tokens("qwen3-coder:30b"))
        .to eq(Lain::ContextWindow::CONSERVATIVE_FALLBACK)
    end
  end

  # The context the chat's real subagent seam hands a child, reshaped here by a
  # researcher persona over the backend's slots -- the persona the wiring
  # builds, though this spec builds its own -- for a child working in `lease`.
  def researcher_system(backend, lease)
    tools = toolset_build_for(backend).build(Lain::Memory::Recorder.new,
                                             ask_human: Lain::Tools::AskHuman.new(parent: -> { CoreGraph.timeline }))
    persona = Lain::Role::Persona.new(role: Lain::Role::Catalog.fetch(:researcher), slots: backend.slots)
    persona.child_context(tools.fetch("subagent").seam.context_factory.call,
                          worker_env: Lain::WorkerEnv.new(cwd: lease, env: {}))
           .system.map { |block| block["text"] }
  end

  def toolset_build_for(backend)
    chronicle = Lain::CLI::Chronicle::Null.new
    journal = RecordingChannel.new
    Lain::CLI::Wiring::ToolsetBuild.new(
      human: Lain::CLI::Human.new(kind: :terminal),
      backend:, provider: backend.provider(spool: chronicle.spool), chronicle:, options: {},
      supervisor: Lain::Supervisor.new(journal:), parent: -> { CoreGraph.timeline }, journal:,
      library: backend.library, epic: SpecNulls.unmounted_epic, root: Dir.pwd,
      switchboard: -> { SpecNulls::NoSwitchboard }, askers: SpecNulls::UnwiredAskers.build,
      **SpecNulls.unloaded_project
    )
  end

  describe "the environment block in the system prompt" do
    it "names the project root, cwd, related directory and git state, stably across renders" do
      Dir.mktmpdir("lain-launch-env") do |dir|
        root = File.realpath(dir)
        cwd = File.join(root, "services")
        FileUtils.mkdir_p([cwd, File.join(root, ".git")])
        project = Lain::Project.new(root:, cwd:, kind: :project, detected_by: :flag)
        rules = Lain::Sensitivity::Rules.new(denied: [], gated: [], exempt: [], related: ["/srv/related-app"])
        allow(Lain::Config).to receive(:sensitivity).with(root:, paths: an_instance_of(Lain::Paths)).and_return(rules)

        backend = launch({ journal: false, provider: "ollama", model: nil, max_tokens: 16 },
                         project_factory: -> { project }).backend
        system = backend.context.system

        shown = ->(path) { path.sub(%r{\A#{Regexp.escape(Dir.home)}(?=/|\z)}, "~") }
        expect(system).to include(shown.call(root), shown.call(cwd), "/srv/related-app", Time.now.strftime("%F"),
                                  ENV.fetch("SHELL"), "(a git repository)",
                                  Lain::Prompt::Environment.os_name("/etc/os-release"))
        # A path segment may spell the runner's user name; only the name standing alone would be a leak.
        alone = %r{(?<![\w/.~-])#{Regexp.escape(ENV.fetch("USER"))}(?![\w/.-])}
        expect(system).not_to include(Dir.home, "User:", "Home directory:")
        expect(system).not_to match(alone)
        expect(backend.context.system).to eq(system)
        expect(system).to include("Working directory: #{shown.call(cwd)}")

        bulk, tail = researcher_system(backend, "/state/leases/r1")
        expect(bulk).to include(shown.call(root), "/srv/related-app", "(a git repository)")
        expect(bulk).not_to include(Dir.home, "Working directory: #{shown.call(cwd)}")
        expect(tail).to end_with("Working directory: /state/leases/r1")
      end
    end
  end

  # The run's ONE {Lain::Project}, resolved here -- the point above both
  # the chronicle and the wiring -- and threaded down, exactly as the RunClock
  # and the StatusFeed above are. Five collaborators read a root off it, and
  # two resolutions could hand them two different projects.
  describe "the run's one Project" do
    def recording_wiring_factory(seen)
      lambda do |project:, **|
        seen << project
        instance_double(Lain::CLI::Wiring, stop_boundary: nil,
                                           conductor: instance_spy(Lain::CLI::Conductor)).tap do |double|
          allow(double).to receive(:run)
        end
      end
    end

    it "hands the resolved project to the wiring, and keeps it readable" do
      seen = []
      project = Lain::Project.new(root: Dir.pwd, cwd: Dir.pwd, kind: :project, detected_by: :flag)
      instance = launch({ journal: false }, project_factory: -> { project },
                                            wiring_factory: recording_wiring_factory(seen))

      instance.call { |_notice| nil }

      expect(seen).to eq([project])
      expect(instance.project).to be(project)
    end

    # The Backend is the reader that `--root` used to miss: its {Lain::Skill::Library}
    # is where `.lain/skills` and `.lain/slots` are read from, and it took no root
    # at all, so a chat standing in a subdirectory rendered that subdirectory's
    # slots -- which is to say none -- while `.lain/slots/system.md` at the project
    # top sat unread. Root and cwd are DIFFERENT directories here, because equal
    # ones would be satisfied by the `Dir.pwd` this replaced. A spy, for the reason
    # the wiring's own threading examples use one: the argument IS the threading,
    # and what is readable afterwards is a rendered String.
    it "builds the Backend on that project's root, not the subdirectory it stands in" do
      allow(Lain::CLI::Backend).to receive(:new).and_call_original

      Dir.mktmpdir("lain-launch-root") do |dir|
        root = File.realpath(dir)
        cwd = File.join(root, "services", "ingest")
        FileUtils.mkdir_p(cwd)
        project = Lain::Project.new(root:, cwd:, kind: :project, detected_by: :flag)

        launch({ journal: false, provider: "ollama", model: nil, max_tokens: 16 },
               project_factory: -> { project }).backend

        expect(Lain::CLI::Backend).to have_received(:new).with(anything, hash_including(root:))
      end
    end

    # ONE resolution, however many readers ask: the walk touches the disk and,
    # more to the point, two of them could disagree if the tree changed between.
    it "resolves it exactly once" do
      calls = 0
      project = Lain::Project.new(root: Dir.pwd, cwd: Dir.pwd, kind: :project, detected_by: :flag)
      instance = launch({ journal: false },
                        project_factory: lambda {
                          calls += 1
                          project
                        },
                        wiring_factory: recording_wiring_factory([]))

      instance.call { |_notice| nil }
      instance.project

      expect(calls).to eq(1)
    end

    # The resume-before-journal ordering, extended to the project: an
    # unresolvable cwd or an unusable `$HOME` must refuse while the session
    # record is still nothing, so a refusal never orphans a fresh journal.
    it "resolves it before any journal is opened" do
      chronicle_factory = spy("chronicle_factory")
      instance = launch({ journal: true, provider: "ollama", model: nil, max_tokens: 16 },
                        project_factory: -> { raise Lain::Error, "cannot resolve cwd" },
                        chronicle_factory:)

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, "cannot resolve cwd")
      expect(chronicle_factory).not_to have_received(:call)
    end

    it "defaults to the working directory's own project" do
      Dir.mktmpdir("lain-chat-launch-project") do |dir|
        Dir.chdir(File.realpath(dir)) do
          project = launch({ journal: false }).project

          expect([project.root, project.cwd]).to eq([File.realpath(dir), File.realpath(dir)])
        end
      end
    end
  end

  # The whole object graph a real launch assembles, driven through the object
  # the exe drives -- not by constructing a {Lain::CLI::Wiring} directly. The
  # wiring factory is the seam: it builds the REAL wiring over the project,
  # chronicle, status feed and run clock this launch resolved, wires an agent
  # over an offline backend, and then raises so no conversation starts.
  #
  # It is the acceptance criterion for folding the wiring's single-caller
  # collaborators back in: the graph has to come out whole from ONE object.
  describe "the object graph a launch assembles" do
    around do |example|
      Dir.mktmpdir("lain-launch-graph") do |dir|
        @dir = File.realpath(dir)
        with_short_runtime_dir { example.run }
      end
    end

    # Only the network edge is faked; provider resolution, context, slots and
    # spawn policies stay the real Backend's, exactly as the exe wires them.
    def offline_backend
      Class.new(Lain::CLI::Backend) do
        def provider(**) = Lain::Provider::Mock.new(responses: [])
      end.new({ provider: "ollama", model: nil, max_tokens: 64 }, root: Dir.pwd)
    end

    def launched
      built = []
      factory = lambda do |**kwargs|
        wiring = Lain::CLI::Wiring.new(**kwargs)
        recorder, session = wiring.run_state(nil)
        built = [wiring, wiring.wire_agent(recorder:, session:,
                                           backend: offline_backend), session]
        raise Lain::Error, "stop here"
      end
      project = throwaway_project(@dir)
      expect do
        described_class.new({ journal: false, provider: "ollama", model: nil, max_tokens: 64, grace: 5 },
                            wiring_factory: factory, project_factory: -> { project })
                       .call { |_notice| nil }
      end.to raise_error(Lain::Error, "stop here")
      built
    end

    it "builds an agent, a toolset, a board and a journaled session from the one wiring" do
      wiring, agent, session = launched

      expect(agent).to be_a(Lain::Agent)
      expect(agent.toolset.fetch("bash")).to be_a(Lain::Tools::Bash)
      expect(wiring.approvals).to be_a(Lain::Approval::Parked::Queue)
      expect(wiring.role_spawn).to be_a(Lain::Skill::RoleSpawn)
      expect(session).to be_a(Lain::Session)
    end

    # Six readers ask the same config for six different tables during one
    # startup, and the file is Ruby that runs: counted at the evaluation,
    # because running it again is the cost.
    it "evaluates the project's config file once, however many tables it is asked for" do
      write_config(@dir, <<~RUBY)
        epics home: :repo
        isolation retain_days: 3
        sensitivity denied: %w[*.secret]
        shell exclude: %w[curl]
        tests preset: :rspec
      RUBY
      allow(Lain::Config::Builder).to receive(:evaluate).and_call_original

      launched

      expect(Lain::Config::Builder).to have_received(:evaluate)
        .with(anything, hash_including(path: config_path(@dir))).once
    end
  end

  # A resolver double refusing at the first door a launch knocks on, which is
  # the header read ahead of the backend.
  def refusing_resolver(refusal)
    resolver = Object.new
    resolver.define_singleton_method(:locate) { |selector| refusal.call(selector:) }
    resolver
  end

  describe "the herdr binding handed to the wiring" do
    around do |example|
      Dir.mktmpdir("lain-chat-herdr") do |dir|
        @dir = File.realpath(dir)
        example.run
      end
    end

    def stub_herdr
      File.join(@dir, "herdr").tap do |path|
        File.write(path, "#!/bin/sh\necho '{\"result\":{\"agent\":{\"agent\":\"lain-x\",\"focused\":true}}}'\n",
                   perm: 0o755)
      end
    end

    def binding_for(env)
      seen = []
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)
      project = throwaway_project(@dir)
      launch({ journal: false }, env:, project_factory: -> { project },
                                 wiring_factory: lambda { |herdr:, **|
                                   seen << herdr
                                   wiring
                                 }).call { |_notice| nil }
      seen.sole
    end

    it "answers focus from the herdr pane the launch's own environment names" do
      env = { "HERDR_ENV" => "1", "HERDR_BIN_PATH" => stub_herdr, "HERDR_PANE_ID" => "w1:p7",
              "HERDR_SOCKET_PATH" => File.join(@dir, "s.sock") }

      expect(binding_for(env).focus.focused?).to be(true)
    end

    it "is not focused outside herdr and tmux" do
      expect(binding_for({}).focus.focused?).to be(false)
    end

    # The registration note shares the same HeldNotes and keeps printing; only this one moves.
    it "journals a pane another agent holds to the chat's record, and prints nothing for it" do
      env = { "HERDR_ENV" => "1", "HERDR_BIN_PATH" => stub_herdr_holder("claude"), "HERDR_PANE_ID" => "w1:p7",
              "HERDR_SOCKET_PATH" => File.join(@dir, "s.sock") }
      journal = []
      screen = []
      instance = launch_for_held(env, journal)
      instance.send(:herdr_notes).bind(screen.method(:<<))

      instance.send(:herdr_resolver).current

      expect([journal, screen]).to eq([[Lain::Telemetry::HerdrPaneHeld.new(pane: "w1:p7", holder: "claude")], []])
    end

    def stub_herdr_holder(name)
      File.join(@dir, "herdr").tap do |path|
        File.write(path, "#!/bin/sh\necho '{\"result\":{\"agent\":{\"agent\":\"#{name}\"}}}'\n", perm: 0o755)
      end
    end

    def launch_for_held(env, journal)
      chronicle = instance_spy(Lain::CLI::Chronicle, journal_path: nil, record_journal: journal)
      launch({ journal: true, provider: "ollama" }, env:, chronicle_factory: ->(**) { chronicle },
                                                    live_views_factory: ->(**) {}).tap(&:open_chronicle)
    end

    it "routes focus by the launch's environment" do
      env = { "TMUX" => "", "MARK" => "launch" }
      allow(Lain::Frontend::Focus).to receive(:for).and_call_original

      binding_for(env).focus

      expect(Lain::Frontend::Focus).to have_received(:for).with(hash_including(env:))
    end
  end
end

RSpec.describe Lain::CLI::ChatLaunch, "fork and btw flags" do
  # A launch on `--provider ollama` asks its server which window it is
  # serving before the status feed is built. Nothing here is about that number.
  before do
    stub_request(:get, %r{/api/ps})
      .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                 body: JSON.generate("models" => []))
  end

  # --fork routes through Resume#fork (read-only parent) and, like
  # --resume, must refuse BEFORE any journal opens; --btw threads to
  # Chronicle.for so the journal is born ephemeral.
  it "routes --fork through the resolver's fork method, winning over --resume" do
    point = Lain::CLI::ForkPoint::Point.new(path: "/sessions/parent.ndjson", digest: "blake3:abc123")
    resolver = instance_double(Lain::CLI::Resume, fork_point: point, recorded_header: {})
    allow(resolver).to receive(:fork_at) { |*args, **kwargs| [args, kwargs] }
    chronicle_factory = spy("chronicle_factory")

    instance = described_class.new({ fork: "@abc123", resume: "ignored", journal: false,
                                     provider: "ollama", model: nil, max_tokens: 16 },
                                   resume_factory: -> { resolver },
                                   chronicle_factory:,
                                   wiring_factory: ->(**) { raise Lain::Error, "stop here" })

    expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, "stop here")
    expect(chronicle_factory).to have_received(:call).with(hash_including(btw: false))
    expect(resolver).to have_received(:fork_point).with("@abc123").once
    expect(resolver).to have_received(:recorded_header).with(point.path)
    expect(resolver).to have_received(:fork_at).with(point, hash_including(:profile, :model))
  end

  # Nothing typed: the recording answers, over whatever the environment said.
  # A typed field still wins over it. Resolved before the backend exists,
  # because every backend refusal is judged against the fields it resolves.
  it "builds the backend from the recorded profile under whatever the human typed" do
    recorded = { "provider" => "ollama", "model" => "qwen3:4b", "api_base" => "http://127.0.0.1:11500" }
    point = Lain::CLI::ForkPoint::Point.new(path: "/sessions/parent.ndjson", digest: "blake3:abc123")
    resolver = instance_double(Lain::CLI::Resume, fork_point: point, recorded_header: recorded)
    launch = lambda do |typed|
      profile = Lain::CLI::RunProfile.from_options(typed).with_defaults(provider: "anthropic")
      described_class.new({ fork: "@abc123", journal: false, max_tokens: 16 }, profile:,
                                                                               resume_factory: -> { resolver })
    end

    expect(launch.call({}).backend.run_profile)
      .to have_attributes(provider: "ollama", model: "qwen3:4b", api_base: "http://127.0.0.1:11500")
    expect(launch.call({ model: "qwen3:8b" }).backend.run_profile).to have_attributes(provider: "ollama",
                                                                                      model: "qwen3:8b")
  end

  # An unset flag reaches the backend as nil, so the recording can answer it;
  # a typed one still wins over the recording, field by field.
  it "builds the backend's compaction arm from the recorded one under whatever the human typed" do
    recorded = { "provider" => "ollama", "compact_strategy" => "elide-tools+summarize-conversation",
                 "compact_keep" => 4 }
    point = Lain::CLI::ForkPoint::Point.new(path: "/sessions/parent.ndjson", digest: "blake3:abc123")
    resolver = instance_double(Lain::CLI::Resume, fork_point: point, recorded_header: recorded)
    launch = lambda do |typed|
      described_class.new({ fork: "@abc123", journal: false, max_tokens: 16, provider: "ollama", **typed },
                          resume_factory: -> { resolver }).backend
    end

    expect(launch.call({}).compaction)
      .to have_attributes(strategy: "elide-tools+summarize-conversation", keep: 4)
    expect(launch.call({ compact_keep: 8 }).compaction).to have_attributes(keep: 8,
                                                                           strategy: recorded["compact_strategy"])
  end

  it "resumes a --no-compact recording that holds a keep nobody typed this run" do
    point = Lain::CLI::ForkPoint::Point.new(path: "/sessions/parent.ndjson", digest: "blake3:abc123")
    resolver = instance_double(Lain::CLI::Resume, fork_point: point,
                                                  recorded_header: { "provider" => "ollama", "compact_keep" => 0 })
    instance = described_class.new({ fork: "@abc123", journal: false, max_tokens: 16, provider: "ollama",
                                     compact: false }, resume_factory: -> { resolver })

    instance.backend.refuse_compaction_flags!

    expect(instance.backend.compaction).to have_attributes(keep: 0)
  end

  describe "a resume of a --no-compact recording" do
    def resumed_backend(typed)
      resolver = instance_double(Lain::CLI::Resume, locate: "/sessions/parent.ndjson",
                                                    recorded_header: { "provider" => "ollama", "compact" => false,
                                                                       "compact_schedule" => "turn" })
      described_class.new({ resume: "", journal: false, max_tokens: 16, provider: "ollama", **typed },
                          resume_factory: -> { resolver }).backend
    end

    it "keeps compaction off when no compaction flag is typed, and records it off again" do
      backend = resumed_backend({})

      expect(backend.compaction?).to be(false)
      expect(backend.pipeline_source(cache_profile: Lain::CacheProfile::ANTHROPIC))
        .to be(Lain::Agent::PipelineSource::Null)
      expect(backend.compaction_header).to eq("compact" => false, "compact_schedule" => "turn")
    end

    it "compacts under a typed --compact on the default schedule, not the turn an off run records" do
      backend = resumed_backend({ compact: true })

      expect(backend.compaction?).to be(true)
      expect(backend.compaction_header).to eq("compact_schedule" => "idle")
    end
  end

  describe "the compaction schedule" do
    def schedule_for(typed, recorded)
      point = Lain::CLI::ForkPoint::Point.new(path: "/sessions/parent.ndjson", digest: "blake3:abc123")
      resolver = instance_double(Lain::CLI::Resume, fork_point: point, recorded_header: recorded)
      described_class.new({ fork: "@abc123", journal: false, max_tokens: 16, provider: "ollama", **typed },
                          resume_factory: -> { resolver }).backend.compaction_schedule
    end

    it "is the default for a fresh chat" do
      expect(described_class.new({ journal: false, max_tokens: 16, provider: "ollama" }).backend.compaction_schedule)
        .to eq("idle")
    end

    it "inherits the recorded schedule, and a typed flag wins" do
      expect(schedule_for({}, { "provider" => "ollama", "compact_schedule" => "idle" })).to eq("idle")
      expect(schedule_for({ compact_schedule: "turn" },
                          { "provider" => "ollama", "compact_schedule" => "idle" })).to eq("turn")
    end
  end

  it "refuses a recorded header with no provider as a resume refusal naming the file" do
    resolver = instance_double(Lain::CLI::Resume, locate: "/sessions/parent.ndjson",
                                                  recorded_header: { "model" => "m" })
    launch = described_class.new({ resume: "", journal: false, max_tokens: 16, provider: "ollama" },
                                 resume_factory: -> { resolver })

    expect { launch.backend }
      .to raise_error(Lain::CLI::Resume::Refusal, /cannot resume parent\.ndjson: .*provider/)
  end

  it "hands the resolver the compaction flags the human typed, to be compared with the recording" do
    recorded = { "provider" => "ollama", "compact_keep" => 4 }
    resolver = instance_double(Lain::CLI::Resume, locate: "/sessions/parent.ndjson",
                                                  recorded_header: recorded)
    allow(resolver).to receive(:resume_at).and_return(nil)
    instance = described_class.new({ resume: "", journal: false, max_tokens: 16, provider: "ollama",
                                     compact_keep: 8 }, resume_factory: -> { resolver })

    instance.send(:resumed_run, instance.backend)

    expect(resolver).to have_received(:resume_at)
      .with("/sessions/parent.ndjson", hash_including(compaction: have_attributes(keep: 8, strategy: nil)))
  end

  # A header that recorded provider ollama and no num_batch, resumed under
  # LAIN_NUM_BATCH: the recording says nothing about the field, so the
  # environment answers it, and the request carries it.
  it "sends the environment's num_batch for a field the resumed header did not record" do
    load File.expand_path("../../../exe/lain", __dir__) unless defined?(LainCLI)
    recorded = { "provider" => "ollama", "model" => "qwen3:4b" }
    resolver = instance_double(Lain::CLI::Resume, locate: "/sessions/parent.ndjson", recorded_header: recorded)
    options = Thor::Options.new(LainCLI.commands.fetch("chat").options).parse(%w[--resume])
    profile = with_env("LAIN_NUM_BATCH" => "2048", "LAIN_PROVIDER" => nil) { Lain::CLI::Exe::ModelFlags.profile(options) }
    timeline = CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text",
                                                                  "text" => "hi" }])

    backend = described_class.new(options, profile:, resume_factory: -> { resolver }).backend
    request = backend.context.render(timeline:, toolset: Lain::Toolset.new)

    expect(backend.run_profile.provider).to eq("ollama")
    expect(Lain::Provider::Ollama.new.encode(request)[:options].except(:num_predict)).to eq(num_batch: 2048)
  end

  describe "the tracker handed to the wiring" do
    def tracker_given(options, live_views_factory)
      given = []
      refusing = lambda do |**kwargs|
        given << kwargs[:agent_states]
        raise Lain::Error, "stop here"
      end
      instance = described_class.new(options, chronicle_factory: spy("chronicle_factory"),
                                              wiring_factory: refusing, live_views_factory:)
      expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, "stop here")
      given
    end

    it "is none when no tee exists, so the notifier keeps sending at once" do
      expect(tracker_given({ journal: false }, ->(**) {})).to eq([nil])
    end

    it "is the tracker the tee was fed when one does" do
      teed = []
      views = lambda do |agent_states:, **|
        teed << agent_states
        instance_spy(Lain::CLI::LiveViews, views: nil, fleet: nil)
      end

      expect(tracker_given({ journal: true }, views)).to eq(teed)
      expect(teed.first).to be_a(Lain::AgentStates::Tracker)
    end
  end

  it "threads --btw into Chronicle.for as btw: true" do
    chronicle_factory = spy("chronicle_factory")
    instance = described_class.new({ journal: true, btw: true },
                                   chronicle_factory:,
                                   wiring_factory: ->(**) { raise Lain::Error, "stop here" },
                                   live_views_factory: ->(**) {})

    expect { instance.call { |_notice| nil } }.to raise_error(Lain::Error, "stop here")
    expect(chronicle_factory).to have_received(:call).with(hash_including(enabled: true, btw: true,
                                                                          root: kind_of(String)))
  end
end

# The construction-only run `lain up` asks for before it creates a tmux
# session. A refusal a chat raises at construction -- a missing API key, a bad
# --num-ctx, an unknown --compact-strategy -- used to reach the operator only
# from inside a dying pane, where tmux's dead-pane banner eats its first line
# and with it the cause (failure-injection.md §11). `lain up` runs this in a
# child process instead, with the argv it would have put in the pane.
#
# Two bounds define it, and both are asserted below: it opens no record, and it
# asks no server anything. The second is the one that is easy to get wrong --
# an unreachable `--api-base` is a TURN-level failure (failure-injection.md
# §5), so a pre-flight that refused it would stop the cockpit opening for a
# model server that is merely down.
RSpec.describe Lain::CLI::ChatLaunch, "the construction-only pre-flight" do
  # Offline by construction: ollama builds a client without asking anything,
  # and nothing here sets --num-ctx, which is construction's one probe.
  def offline(**overrides)
    { journal: false, provider: "ollama", model: nil, max_tokens: 16 }.merge(overrides)
  end

  describe ".preflight?" do
    it "is off when the variable is unset" do
      expect(described_class.preflight?({})).to be false
    end

    it "is on for exactly 1" do
      expect(described_class.preflight?({ described_class::PREFLIGHT_ENV => "1" })).to be true
    end

    # Not "any non-empty value": LAIN_PREFLIGHT=0 reads as off to everyone who
    # types it, and a chat that silently declined to converse would look like a
    # hang rather than like a mode.
    it "is off for anything else, 0 included" do
      expect(described_class.preflight?({ described_class::PREFLIGHT_ENV => "0" })).to be false
    end
  end

  # The blocker the panel found: LAIN_PREFLIGHT is inherited like any other
  # variable, so a stray one in a shell turned `lain chat` into a process that
  # exited 0 with zero bytes on either stream -- a conversation that never
  # happened and never said so. A mode that cannot be seen is worse than the
  # dead-pane banner this card exists to fix, because the banner eats only ONE
  # line. The notice block is the one output seam this object is lent, and it
  # is where the mode announces itself.
  it "says what it did, rather than exiting silently" do
    said = []

    with_env(described_class::PREFLIGHT_ENV => "1") do
      described_class.new(offline).call { |notice| said << notice }
    end

    expect(said.join).to match(/pre-flight/i)
    expect(said.join).to include(described_class::PREFLIGHT_ENV)
  end

  it "opens no record and holds no conversation" do
    chronicle_factory = spy("chronicle_factory")
    wiring_factory = spy("wiring_factory")

    with_env(described_class::PREFLIGHT_ENV => "1") do
      described_class.new(offline, chronicle_factory:, wiring_factory:).call { |_notice| nil }
    end

    expect(chronicle_factory).not_to have_received(:call)
    expect(wiring_factory).not_to have_received(:call)
  end

  # --resume/--fork resolution READS the record and may repair it, so it is not
  # construction and doing it twice is a change to the session's history. Its
  # refusals stay the pane's to report.
  #
  # Reading the profile the header recorded is neither: it writes nothing, and
  # without it a pre-flight of `--resume` on an ollama session would construct
  # the anthropic arm and refuse a key the real launch never needs.
  it "resolves neither --resume nor --fork, reading only the profile the header recorded" do
    resume = instance_double(Lain::CLI::Resume, locate: "/sessions/newest.ndjson",
                                                recorded_header: {})

    with_env(described_class::PREFLIGHT_ENV => "1") do
      described_class.new(offline(resume: ""), resume_factory: -> { resume }).call { |_notice| nil }
    end

    expect(resume).to have_received(:recorded_header).with("/sessions/newest.ndjson")
  end

  describe "the refusals it still raises" do
    def preflighting(options) = described_class.new(options).preflight

    it "refuses --windows without --journal" do
      expect { preflighting(offline(windows: true, journal: false)) }
        .to raise_error(Lain::Error, /--windows needs the session journal/)
    end

    # `lain up`'s pre-flight runs from the operator's OWN, non-tmux shell, so
    # a --windows-outside-$TMUX refusal here would stop every `lain up
    # --windows` before it ever creates the session those panes belong to.
    it "does NOT refuse --windows outside $TMUX -- that check is #call's alone" do
      expect(described_class.new(offline(windows: true, journal: true), env: {}).preflight { |_notice| nil })
        .to be_nil
    end

    # The pre-flight refuses a SUBSET of what chat refuses, so a refusal chat
    # makes has to be here too or `lain up` loses it into the dead pane.
    it "refuses --non-interactive with nothing to ask" do
      expect { preflighting(offline(non_interactive: true)) }
        .to raise_error(Lain::Error, /--non-interactive needs --prompt/)
    end

    it "refuses a missing ANTHROPIC_API_KEY by name" do
      with_env("ANTHROPIC_API_KEY" => "") do
        expect { preflighting(offline(provider: "anthropic")) }
          .to raise_error(Lain::CLI::Backend::MissingAPIKey, /ANTHROPIC_API_KEY is not set/)
      end
    end

    # The refusal must not state a FALSE cause, which is the whole of this
    # repo's refusal doctrine. A key can be set where it matters -- a tmux
    # server started from a shell that has one hands it to every pane it later
    # spawns -- while this check, reading the environment `lain up` itself was
    # run from, cannot see it. So the message says WHERE it looked and what to
    # do, rather than asserting a global fact it is not in a position to know.
    it "names the environment it looked in, since the chat pane may be handed another" do
      with_env("ANTHROPIC_API_KEY" => "") do
        expect { preflighting(offline(provider: "anthropic")) }
          .to raise_error(Lain::CLI::Backend::MissingAPIKey, /tmux server/)
      end
    end

    it "refuses an unknown --provider by name" do
      expect { preflighting(offline(provider: "nosuchprovider")) }
        .to raise_error(Lain::CLI::UnknownProvider, /nosuchprovider/)
    end

    it "refuses a non-positive --num-ctx by name" do
      expect { preflighting(offline(num_ctx: 0)) }
        .to raise_error(Lain::CLI::Backend::InvalidCeiling, /--num-ctx/)
    end

    it "refuses a scheme-less --api-base by name" do
      expect { preflighting(offline(api_base: "localhost:11434")) }
        .to raise_error(Lain::CLI::Backend::InvalidEndpoint, /--api-base/)
    end

    it "refuses an unknown --compact-strategy by name" do
      expect { preflighting(offline(compact: true, compact_strategy: "nosuchstrategy")) }
        .to raise_error(Lain::CLI::CompactionStrategy::Unknown, /nosuchstrategy/)
    end

    # A pre-flight must refuse a SUBSET of what chat refuses, never a superset:
    # under --no-compact chat never resolves the flag, so neither may this, or
    # `lain up --no-compact --compact-strategy typo` refuses a chat that would
    # have run.
    it "leaves --compact-strategy alone under --no-compact, exactly as chat does" do
      expect { preflighting(offline(compact: false, compact_strategy: "nosuchstrategy")) }.not_to raise_error
    end

    # The SUMMARIZER tier is a second provider with a second key, and nothing
    # else here asked it to exist. `--summarizer-provider ollama-cloud` with no
    # key used to pre-flight clean and exit 0, then die at the first
    # compaction -- in a pane whose dead-pane banner eats the cause, which is
    # the exact failure this whole method exists to prevent.
    it "refuses a cloud SUMMARIZER arm with no key, not just the chat arm" do
      with_env("OLLAMA_API_KEY" => nil) do
        expect { preflighting(offline(provider: "ollama", summarizer_provider: "ollama-cloud")) }
          .to raise_error(Lain::Provider::Ollama::Deployment::MissingAPIKey, /OLLAMA_API_KEY/)
      end
    end

    # Not an ollama-cloud fact, and the enumeration is load-bearing on its own
    # because of it: a Backend refuses its own ollama arms at construction, but
    # nothing refuses an ANTHROPIC-summarizer beside an ollama chat until the
    # first compaction tries to build one.
    it "refuses an anthropic SUMMARIZER arm beside a local chat with no key" do
      with_env("ANTHROPIC_API_KEY" => "") do
        expect { preflighting(offline(provider: "ollama", summarizer_provider: "anthropic")) }
          .to raise_error(Lain::CLI::Backend::MissingAPIKey, /ANTHROPIC_API_KEY/)
      end
    end

    it "refuses a cloud CHAT arm with no key" do
      with_env("OLLAMA_API_KEY" => nil) do
        expect { preflighting(offline(provider: "ollama-cloud")) }
          .to raise_error(Lain::Provider::Ollama::Deployment::MissingAPIKey, /OLLAMA_API_KEY/)
      end
    end

    # The mechanical half of the same finding: Backend::MissingAPIKey and
    # Deployment::MissingAPIKey are SIBLINGS under Lain::Error -- neither is an
    # ancestor of the other -- so a rescue naming one caught nothing of the
    # other and the cloud arm lost the tmux hint. That hint is not an edge case
    # for `lain up --provider ollama-cloud`: it is the modal failure, a key
    # exported in the operator's shell and absent from the tmux server's.
    it "gives the cloud arm the same tmux-environment hint the anthropic arm gets" do
      with_env("OLLAMA_API_KEY" => nil) do
        expect { preflighting(offline(provider: "ollama-cloud")) }
          .to raise_error(Lain::Provider::Ollama::Deployment::MissingAPIKey, /tmux server/)
      end
    end

    it "keeps each arm's own error class through the annotation" do
      expect(Lain::CLI::Backend::MissingAPIKey.ancestors)
        .not_to include(Lain::Provider::Ollama::Deployment::MissingAPIKey)
      expect(Lain::Provider::Ollama::Deployment::MissingAPIKey.ancestors)
        .not_to include(Lain::CLI::Backend::MissingAPIKey)
    end

    # SUBSET, in the direction that bites: a cloud summarizer WITH a key must
    # pre-flight clean, or `lain up` refuses a chat that would have run.
    it "accepts a cloud summarizer arm when the key is there" do
      with_env("OLLAMA_API_KEY" => "sk-preflight-test") do
        expect { preflighting(offline(provider: "ollama", summarizer_provider: "ollama-cloud")) }
          .not_to raise_error
      end
    end
  end

  describe "the network boundary" do
    # The stub registry is not a clean slate here: spec/support/ollama_probe.rb
    # registers /api/ps and /api/show for every example, so an example asserting
    # a request was NEVER made has to reset first (that file says so).
    it "asks no server anything" do
      WebMock.reset!

      expect { described_class.new(offline(api_base: "http://127.0.0.1:1")).preflight }.not_to raise_error
    end

    # Bounded, and degrading to "no ceiling knowable" -- so an endpoint nothing
    # is listening on still launches. This is the case that separates a flag
    # that cannot be resolved from a server that cannot be reached.
    it "does not refuse an --api-base nothing answers on" do
      stub_request(:post, %r{/api/show}).to_timeout

      expect { described_class.new(offline(api_base: "http://10.255.255.1:11434", num_ctx: 8192)).preflight }
        .not_to raise_error
    end

    # `--num-ctx` was the one flag whose resolution asked a server: the trained
    # maximum it is checked against is a fact only a running one has. That
    # question belongs to {#call} now, so the rule above holds for every flag
    # rather than for all but one.
    it "asks no server anything with --num-ctx set either" do
      WebMock.reset!
      show = stub_request(:post, %r{/api/show}).to_timeout

      expect { described_class.new(offline(api_base: "http://127.0.0.1:1", num_ctx: 8192)).preflight }
        .not_to raise_error

      expect(show).not_to have_been_requested
    end

    # Where that refusal went, and the ordering it keeps: only a running server
    # publishes the number an unservable `--num-ctx` is checked against, so the
    # LAUNCH asks and the pre-flight does not -- and it asks on the resume
    # rule's reasoning, before the record exists, so a refusal orphans nothing.
    def trained_at(context_length)
      stub_request(:post, %r{/api/show})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: JSON.generate("model_info" => { "general.architecture" => "qwen3moe",
                                                         "qwen3moe.context_length" => context_length }))
    end

    it "refuses an unservable --num-ctx before any journal is opened, naming the trained maximum" do
      trained_at(262_144)
      chronicle_factory = spy("chronicle_factory")
      instance = described_class.new(offline(num_ctx: 999_999, journal: true), chronicle_factory:)

      expect { instance.call { |_notice| nil } }
        .to raise_error(Lain::CLI::Backend::UnservableWindow,
                        /--num-ctx 999999 is above the model's trained maximum of 262144/)
      expect(chronicle_factory).not_to have_received(:call)
    end

    it "refuses a think level the model does not list before any journal is opened" do
      stub_request(:post, %r{/api/show})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: JSON.generate("thinking" => { "values" => %w[low high] }))
      chronicle_factory = spy("chronicle_factory")
      instance = described_class.new(offline(think: "medium", journal: true), chronicle_factory:)

      expect { instance.call { |_notice| nil } }
        .to raise_error(Lain::CLI::Backend::Thinking::Invalid, /"medium".*low, high/)
      expect(chronicle_factory).not_to have_received(:call)
    end

    # The same ordering against the other two things a launch leaves behind: a
    # resume may SALVAGE, committing a Timeline and writing the session file for
    # a torn recording, and the reap spawns a detached process. A refusal after
    # either is residue a closed journal is not.
    it "salvages no resume and schedules no reap when --num-ctx is refused" do
      trained_at(262_144)
      resume = instance_double(Lain::CLI::Resume, locate: "/sessions/newest.ndjson",
                                                  recorded_header: {})
      allow(resume).to receive(:resume_at)
      gc = spy("gc_schedule")
      gc_schedule_factory = ->(**) { gc }
      instance = described_class.new(offline(num_ctx: 999_999, resume: ""), resume_factory: -> { resume },
                                                                            gc_schedule_factory:)

      expect { instance.call { |_notice| nil } }.to raise_error(Lain::CLI::Backend::UnservableWindow)
      expect(resume).not_to have_received(:resume_at)
      expect(gc).not_to have_received(:call)
    end
  end
end

# A bare `--resume` names no file, so the session it picks is whichever is
# newest WHEN it looks. The profile a backend is built from and the file the
# door opens must be one pick, or a session that becomes newest in between (a
# sibling pane's first turn) is resumed under another file's backend, silently:
# nothing was typed, so no notice can say so.
RSpec.describe Lain::CLI::ChatLaunch, "the session a door selects" do
  around do |example|
    Dir.mktmpdir("lain-launch-door") do |dir|
      @dir = File.realpath(dir)
      with_env("XDG_STATE_HOME" => @dir) { example.run }
    end
  end

  before do
    stub_request(:get, %r{/api/ps})
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: JSON.generate("models" => []))
  end

  let(:timeline) do
    Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                      .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                      .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
  end

  def write_session(name, api_base)
    context = Lain::Context.new(model: "qwen3:4b", max_tokens: 64)
    profile = { "provider" => "ollama", "api_base" => api_base }
    records = [Lain::SessionRecord.header(context:, toolset: Lain::Toolset.new,
                                          sections: SessionSections.complete(profile:), writer: CoreGraph::NO_WRITER),
               *timeline.to_a.map { |turn| Lain::SessionRecord.turn(turn) },
               Lain::Telemetry::SessionClosed.new(head: timeline.head_digest, reason: :exit).to_journal]
    File.write(File.join(Lain::Paths.new.filing_dir(root: @dir), name), records.map do |record|
      "#{JSON.generate(record)}\n"
    end.join)
  end

  def launched(options)
    seen = {}
    project = throwaway_project(@dir)
    wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                exit_status: 0)
    allow(wiring).to receive(:run) { |backend:, resumed:, **| seen.update(backend:, resumed:) }
    described_class.new({ journal: false, max_tokens: 16, **options },
                        profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "anthropic"),
                        wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                        gc_schedule_factory: ->(**) { -> {} }).call { |_notice| nil }
    seen
  end

  # The race: a newer session lands the moment the first header is read.
  def newer_session_after_the_header_read
    newer = true
    allow(Lain::CLI::Resume).to receive(:header).and_wrap_original do |original, path|
      original.call(path).tap do
        write_session("20260102T000000-1.ndjson", "http://10.0.0.7:11434") if newer
        newer = false
      end
    end
  end

  def head_prefix = timeline.head_digest.delete_prefix("blake3:")[0, 12]

  it "opens the very file whose recorded profile the backend was built from, whatever became newest since" do
    write_session("20260101T000000-1.ndjson", "http://127.0.0.1:11500")
    newer_session_after_the_header_read

    seen = launched(resume: "")

    expect(seen.fetch(:resumed).file).to eq("20260101T000000-1.ndjson")
    expect(seen.fetch(:backend).run_profile.api_base).to eq("http://127.0.0.1:11500")
  end

  # `--fork @<digest>` names no file either, so its session is the newest too.
  it "forks the very file whose recorded profile the backend was built from, whatever became newest since" do
    write_session("20260101T000000-1.ndjson", "http://127.0.0.1:11500")
    newer_session_after_the_header_read

    seen = launched(fork: "@#{head_prefix}")

    expect(seen.fetch(:resumed).resumed_from.fetch("file")).to eq("20260101T000000-1.ndjson")
    expect(seen.fetch(:backend).run_profile.api_base).to eq("http://127.0.0.1:11500")
  end

  describe "the arms a resumed or forked chat runs" do
    def write_armed(arms, boundary = "sandbox")
      arms = arms.merge("boundary" => boundary).compact
      write_session("20260101T000000-1.ndjson", "http://127.0.0.1:11500")
      path = File.join(Lain::Paths.new.filing_dir(root: @dir), "20260101T000000-1.ndjson")
      header, *rest = File.readlines(path)
      armed = JSON.parse(header).merge("arms" => arms)
      File.write(path, [JSON.generate(armed), "\n", *rest].join)
    end

    def armed_launch(options)
      project = throwaway_project(@dir)
      wiring_factory = lambda do |**kwargs|
        Lain::CLI::Wiring.new(**kwargs).tap { |wiring| allow(wiring).to receive(:run) }
      end
      described_class.new({ journal: false, max_tokens: 16, **options },
                          profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "anthropic"),
                          wiring_factory:, project_factory: -> { project },
                          gc_schedule_factory: ->(**) { -> {} }).tap { |chat| chat.call { |_notice| nil } }
    end

    def resumed_notices(chat)
      notices = nil
      expect(chat.wiring).to have_received(:run) { |resumed:, **| notices = resumed.notices }
      notices
    end

    it "keeps the recorded arms when no arm flag is typed, and notices nothing at or above the defaults" do
      write_armed("confine" => "workspace", "judge_facts" => "facts", "tripwire" => "observe")

      chat = armed_launch(resume: "")

      expect(chat.wiring.arms)
        .to eq(Lain::CLI::Arms.new(confine: :workspace, judge_facts: :facts, tripwire: :observe,
                                   judge_denials: :off, boundary: :sandbox,
                                   judge_history: :off))
      expect(resumed_notices(chat)).to be_empty
    end

    it "keeps a session recorded under reader in reader, and says what a fresh chat runs" do
      write_armed("confine" => "reader", "tripwire" => "observe")

      chat = armed_launch(resume: "")

      expect(chat.wiring.arms.confine).to eq(:reader)
      expect(resumed_notices(chat)).to eq(["running with --confine reader, as recorded; a fresh chat runs " \
                                           "workspace (pass --confine workspace to run it)"])
    end

    it "keeps an old header's every-arm-off rather than the launch defaults, and says what a fresh chat runs" do
      write_armed({}, nil)

      chat = armed_launch(fork: "@#{head_prefix}")

      expect(chat.wiring.arms).to eq(Lain::CLI::Arms::OFF)
      expect(resumed_notices(chat))
        .to eq(["running without --confine (off), as recorded; a fresh chat runs workspace " \
                "(pass --confine workspace to run it)",
                "running with --boundary ladder, as recorded; a fresh chat runs sandbox " \
                "(pass --boundary sandbox to run it)"])
    end

    it "says so for a kept arm weaker than the default" do
      write_armed("confine" => "classes", "tripwire" => "observe")

      notices = resumed_notices(armed_launch(resume: ""))

      expect(notices).to eq(["running with --confine classes, as recorded; a fresh chat runs workspace " \
                             "(pass --confine workspace to run it)"])
    end

    it "says nothing for a weaker arm the human typed over the same recording" do
      write_armed("confine" => "classes", "tripwire" => "observe")

      expect(resumed_notices(armed_launch(resume: "", confine: "classes"))).to be_empty
    end

    it "runs a typed arm over the recording and names it in a notice" do
      write_armed("confine" => "reader", "tripwire" => "observe")

      chat = armed_launch(resume: "", confine: "off")

      expect(chat.wiring.arms).to have_attributes(confine: :off, tripwire: :observe)
      expect(resumed_notices(chat)).to eq(["recorded with --confine reader; continuing with off " \
                                           "(the current flags win)"])
    end

    it "runs a typed arm over a forked recording and names it in a notice" do
      write_armed("confine" => "reader", "tripwire" => "observe")

      chat = armed_launch(fork: "@#{head_prefix}", confine: "off")

      expect(chat.wiring.arms).to have_attributes(confine: :off, tripwire: :observe)
      expect(resumed_notices(chat)).to eq(["recorded with --confine reader; continuing with off " \
                                           "(the current flags win)"])
    end

    it "runs the launch defaults on a fresh chat" do
      expect(armed_launch({}).wiring.arms).to eq(Lain::CLI::Arms.from({}))
    end

    it "pins --exec docker to the ladder over a recording that ran the sandbox" do
      write_armed("confine" => "workspace", "tripwire" => "observe", "boundary" => "sandbox")
      bin = File.join(@dir, "fake-bin").tap { |dir| FileUtils.mkdir_p(dir) }
      File.write(File.join(bin, "docker"), "#!/bin/sh\nexit 0\n")
      File.chmod(0o755, File.join(bin, "docker"))

      chat = with_env("PATH" => "#{bin}:#{ENV.fetch("PATH")}") { armed_launch(resume: "", exec: "docker") }

      expect(chat.wiring.arms.boundary).to eq(:ladder)
    end
  end

  it "runs the session selector exactly once per launch, through either door" do
    write_session("20260101T000000-1.ndjson", "http://127.0.0.1:11500")
    selections = 0
    allow(Lain::CLI::Resume::Selector).to receive(:new).and_wrap_original do |original, **kwargs|
      original.call(**kwargs).tap do |selector|
        allow(selector).to receive(:call).and_wrap_original do |call, *args|
          selections += 1
          call.call(*args)
        end
      end
    end

    counted = lambda do |options|
      selections = 0
      launched(options)
      selections
    end

    expect([counted.call(resume: ""), counted.call(fork: "20260101@#{head_prefix}")]).to eq([1, 1])
  end

  # `lain up -- --resume` pre-flights the chat it is about to put in a pane.
  # With nothing to resume, the refusal is the PANE's to report, as it always
  # was: the pre-flight reads the selection as "no recorded profile" and passes.
  it "lets a pre-flight of --resume with no sessions pass, leaving the refusal to the pane" do
    FileUtils.mkdir_p(Lain::Paths.new.sessions_dir)
    launch = described_class.new({ resume: "", journal: false, max_tokens: 16 },
                                 profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama"))

    expect { with_env(described_class::PREFLIGHT_ENV => "1") { launch.call { |_notice| nil } } }.not_to raise_error
  end

  # `typed` is a claim about argv, so the backend's profile keeps the launch's
  # answer rather than recounting every field that ended up with a value.
  it "hands the backend a profile whose typed fields are only the ones the human typed" do
    write_session("20260101T000000-1.ndjson", "http://127.0.0.1:11500")
    profile = Lain::CLI::RunProfile.from_options(model: "qwen3:8b").with_defaults(provider: "anthropic")
    project = throwaway_project(@dir)
    launch = described_class.new({ resume: "", journal: false, max_tokens: 16 }, profile:, project_factory: lambda {
      project
    })

    expect(launch.backend.run_profile)
      .to have_attributes(provider: "ollama", api_base: "http://127.0.0.1:11500", model: "qwen3:8b", typed: [:model])
  end
end

# A config the launch cannot evaluate refuses it whole, ahead of the record:
# the production construction path, with no wiring or chronicle double.
RSpec.describe Lain::CLI::ChatLaunch, "over a config that will not load" do
  around do |example|
    Dir.mktmpdir("lain-launch-config") do |dir|
      @dir = File.realpath(dir)
      with_env("XDG_STATE_HOME" => File.join(@dir, "state"), "HOME" => File.join(@dir, "home")) { example.run }
    end
  end

  before do
    stub_request(:get, %r{/api/ps})
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: JSON.generate("models" => []))
  end

  def launch_over(line)
    root = File.join(@dir, "repo")
    write_config(root, "\n#{line}\n")
    project = throwaway_project(root)
    described_class.new({ journal: true, nvim: false, max_tokens: 16 },
                        profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama"),
                        project_factory: -> { project }, gc_schedule_factory: ->(**) { -> {} })
                   .call { |_notice| nil }
  end

  def preflight_launch(project)
    profile = Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama")
    described_class.new({ journal: false, max_tokens: 16 }, profile:, project_factory: -> { project })
  end

  def session_files = Dir.glob(File.join(Lain::Paths.new.sessions_dir, "*"))

  [%(shell exclude: "curl"), "nosuch_verb 1", "isolation retain_days: 0", "tests preset: :nose",
   %(raise "boom")].each do |line|
    it "refuses the launch at the file and line, and writes no session file, given `#{line}`" do
      expect { launch_over(line) }.to raise_error(Lain::Config::Refusal, /config\.rb:2/)
      expect(session_files).to be_empty
    end

    # The pre-flight is `lain up`'s only gate before it builds a tmux session, so
    # a config it does not evaluate reaches the operator as a dead pane.
    it "refuses a pre-flight at the file and line, given `#{line}`" do
      root = File.join(@dir, "repo")
      write_config(root, "\n#{line}\n")
      project = throwaway_project(root)
      launch = preflight_launch(project)

      expect { launch.preflight { |_notice| nil } }.to raise_error(Lain::Config::Refusal, /config\.rb:2/)
    end
  end

  it "refuses a pre-flight over a config whose bytes are not trusted" do
    root = File.join(@dir, "repo")
    write_config(root, "isolation retain_days: 3\n")
    File.write(config_path(root), "isolation retain_days: 4\n")
    project = throwaway_project(root)
    launch = preflight_launch(project)

    expect { launch.preflight { |_notice| nil } }.to raise_error(Lain::Project::Trust::Untrusted)
  end
end

RSpec.describe Lain::CLI::ChatLaunch, "reading configured middleware" do
  around do |example|
    Dir.mktmpdir("lain-launch-middleware") do |dir|
      @dir = File.realpath(dir)
      with_env("XDG_STATE_HOME" => File.join(@dir, "state"), "XDG_CONFIG_HOME" => File.join(@dir, "config"),
               "HOME" => File.join(@dir, "home")) { example.run }
    end
  end

  before do
    stub_request(:get, %r{/api/ps})
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: JSON.generate("models" => []))
  end

  let(:root) { File.join(@dir, "repo").tap { |dir| FileUtils.mkdir_p(dir) } }
  let(:profile) { Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama") }

  def declaring_model_and_http
    <<~RUBY
      class Stamp < Lain::Middleware::Base
        def call(env, &app) = downstream(env, &app)
      end
      class Header < Faraday::Middleware; end

      middleware do
        model Stamp
        http Header
      end
    RUBY
  end

  def untrusted_user_config
    FileUtils.mkdir_p(File.dirname(Lain::Paths.new.user_config))
    File.write(Lain::Paths.new.user_config, "middleware { model { |env, &downstream| downstream.call(env) } }\n")
  end

  def launch(options = { journal: false, nvim: false, max_tokens: 16 }, **factories)
    project = throwaway_project(root)
    described_class.new(options, profile:, project_factory: -> { project }, gc_schedule_factory: ->(**) { -> {} },
                                 **factories)
  end

  it "reads the config once into the backend the wiring runs on" do
    write_config(root, declaring_model_and_http)
    reads = []
    reader = lambda do |root:, paths:|
      reads << root
      Lain::Config.middleware(root:, paths:)
    end
    wiring_factory = ->(**kwargs) { Lain::CLI::Wiring.new(**kwargs).tap { |wiring| allow(wiring).to receive(:run) } }
    chat = launch(middleware_reader: reader, wiring_factory:)

    chat.call { |_notice| nil }

    expect(reads).to eq([root])
    expect(chat.wiring).to have_received(:run).with(hash_including(backend: chat.backend))
    expect([chat.backend.middleware.members(:model).size, chat.backend.middleware.http_entries.size]).to eq([1, 1])
  end

  it "refuses an untrusted user config before any session file is opened" do
    untrusted_user_config

    opened = []
    chronicle_factory = lambda do |**kwargs|
      opened << kwargs
      Lain::CLI::Chronicle::Null.new
    end

    expect { launch({ journal: true, nvim: false, max_tokens: 16 }, chronicle_factory:).call { |_notice| nil } }
      .to raise_error(Lain::Project::Trust::Untrusted)
    expect(opened).to be_empty
  end

  it "refuses a pre-flight over an untrusted user config" do
    untrusted_user_config

    expect { launch.preflight { |_notice| nil } }.to raise_error(Lain::Project::Trust::Untrusted)
  end

  # An untrusted user file would refuse any read, so an empty value here also
  # says nothing was read: a bench arm must not change with the home directory.
  it "leaves the bench's backend without configured middleware" do
    load File.expand_path("../../../bin/qa-lain", __dir__) unless defined?(QALain::Bench)
    write_config(root, declaring_model_and_http)
    untrusted_user_config

    backend = Dir.chdir(root) { QALain::Bench.new([], { provider: "ollama" }).model_backend }

    expect(%i[model tool turn repl].map { |area| backend.middleware.members(area) } << backend.middleware.http_entries)
      .to all(be_empty)
  end
end

RSpec.describe Lain::CLI::ChatLaunch, "a refused --isolation" do
  around do |example|
    Dir.mktmpdir("lain-launch-isolation") do |dir|
      @dir = File.realpath(dir)
      with_env("XDG_STATE_HOME" => File.join(@dir, "state"), "HOME" => File.join(@dir, "home")) { example.run }
    end
  end

  before do
    stub_request(:get, %r{/api/ps})
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: JSON.generate("models" => []))
  end

  let(:project) do
    root = File.join(@dir, "plain").tap { |dir| FileUtils.mkdir_p(dir) }
    throwaway_project(root)
  end

  def launch(**options)
    described_class.new({ journal: true, nvim: false, max_tokens: 16, isolation: "worktree", **options },
                        profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama"),
                        project_factory: -> { project }, gc_schedule_factory: ->(**) { -> {} })
  end

  def state_entries = Dir.glob(File.join(@dir, "state", "**", "*"))

  it "refuses outside a repository and leaves no session directory and no session file" do
    expect { launch.call { |_notice| nil } }.to raise_error(Lain::CLI::IsolationBackend::NotARepository)
    expect(state_entries.grep(/sessions/)).to be_empty
  end

  it "refuses an unknown backend name before the record opens" do
    expect { launch(isolation: "docker").call { |_notice| nil } }
      .to raise_error(Lain::CLI::IsolationBackend::Unknown)
    expect(state_entries.grep(/sessions/)).to be_empty
  end

  # A crashed recording whose writer is dead, with a request never answered:
  # resuming it salvages, and salvage appends a close anchor to the file.
  def write_crashed_session
    records = [dead_writer_header, *answered_turns, unanswered_request]
    File.join(Lain::Paths.new.filing_dir(root: project.root), "20260101T000000-1.ndjson")
        .tap { |path| File.write(path, records.map { |record| "#{JSON.generate(record)}\n" }.join) }
  end

  def dead_writer_header
    Lain::SessionRecord.header(context: Lain::Context.new(model: "qwen3:4b", max_tokens: 64),
                               toolset: Lain::Toolset.new,
                               sections: SessionSections.complete(
                                 profile: { "provider" => "ollama" }
                               ),
                               writer: Lain::Liveness::Writer.current.with(start: "1"))
  end

  def answered_turns
    Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                      .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                      .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
                      .to_a.map { |turn| Lain::SessionRecord.turn(turn) }
  end

  def unanswered_request
    request = Lain::Request.new(model: "qwen3:4b", max_tokens: 64, messages: [{ role: "user", content: "again" }])
    Lain::Telemetry::RequestSent.from(request).to_journal
  end

  it "refuses a --resume before salvaging the old session file" do
    old = write_crashed_session
    before = File.binread(old)

    expect { launch(resume: "", journal: false).call { |_notice| nil } }
      .to raise_error(Lain::CLI::IsolationBackend::NotARepository)
    expect(File.binread(old)).to eq(before)
  end

  # `lain up` learns of a refusal only from its pre-flight, or from a dead pane.
  it "refuses a pre-flight outside a repository" do
    expect { launch(journal: false).preflight { |_notice| nil } }
      .to raise_error(Lain::CLI::IsolationBackend::NotARepository, /--isolation worktree/)
  end
end

RSpec.describe Lain::CLI::ChatLaunch, "the daemon registration" do
  def launch(options, **factories) = described_class.new(options, **factories)

  around do |example|
    Dir.mktmpdir("lain-chat-live") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  let(:state) { File.join(@dir, "state") }
  let(:seen) { [] }
  let(:built) { [] }

  def listed(paths, env)
    client = Lain::Daemon.ensure(paths:, env:)
    client.is_a?(Lain::Daemon::Absent) ? [] : client.call("session.list").tap { client.stop }
  end

  # Holds the registration it is handed open for the run, as the conversation does.
  def recording_wiring(paths, env)
    instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                       exit_status: 0).tap do |wiring|
      allow(wiring).to receive(:run) do
        Sync do |task|
          @registration.open(task)
          seen.concat(listed(paths, env))
        ensure
          @registration.close
        end
      end
    end
  end

  def launch_chat(options, paths:, env:)
    wiring = recording_wiring(paths, env)
    project = throwaway_project(@dir)
    factories = { wiring_factory: lambda { |registration:, **|
                                    built << registration
                                    (@registration = registration) && wiring
                                  },
                  project_factory: -> { project }, paths:, env:,
                  chronicle_factory: ->(**kw) { Lain::CLI::Chronicle.for(**kw, paths:) },
                  profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama"),
                  gc_schedule_factory: ->(**) { instance_spy(Lain::CLI::GcSchedule) } }
    launch({ journal: true, nvim: false, windows: false }.merge(options), **factories).call { |_notice| nil }
  end

  describe "with a daemon", :daemon do
    let(:paths) { Lain::Paths.new(env: SpecHome.env(daemon_env.merge("XDG_STATE_HOME" => state))) }

    def chat(options) = launch_chat(options, paths:, env: daemon_env)

    it "lists an attended socket chat by its journal stem while it runs, and not once it closes" do
      chat({ input: "socket:chat" })

      expect(seen.size).to eq(1)
      expect(seen.first).to include("pid" => Process.pid, "attended" => true, "root" => File.realpath(@dir),
                                    "input_socket" => end_with("-chat.sock"))
      expect(seen.first.fetch("journal")).to end_with("#{seen.first.fetch("session_id")}.ndjson")
      expect(Sync { listed(paths, daemon_env) }).to be_empty
    end

    it "lists a headless chat unattended with no input socket" do
      chat({ non_interactive: true, prompt: "x" })

      expect(seen.first).to include("attended" => false, "input_socket" => nil)
    end

    it "names a --no-journal chat pid-<pid>-<start> with no journal" do
      chat({ journal: false })

      expect(seen.first).to include("session_id" => start_with("pid-#{Process.pid}-"), "journal" => nil)
    end

    it "hands the daemon start the chat's own notes, so a pending restart reaches its screen" do
      allow(Lain::Daemon).to receive(:ensure).and_call_original

      chat({ journal: false })

      expect(Lain::Daemon).to have_received(:ensure)
        .with(hash_including(notes: an_instance_of(Lain::Herdr::HeldNotes), replace: true))
    end

    it "writes no file under the state home's live directory" do
      chat({ input: "socket:chat" })

      expect(Dir.exist?(File.join(state, "live"))).to be(false)
    end

    it "registers nothing in the pre-flight" do
      allow(described_class).to receive(:preflight?).and_return(true)

      chat({ input: "socket:chat" })

      expect(built).to be_empty
      expect(Sync { listed(paths, daemon_env) }).to be_empty
    end
  end

  it "runs the chat with no daemon, and lists nothing" do
    paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => state, "XDG_RUNTIME_DIR" => @dir }))

    launch_chat({ journal: false }, paths:, env: ENV)

    expect(built.size).to eq(1)
    expect(seen).to be_empty
  end
end

# A headless chat whose gated calls a phone answers. Every refusal lands before
# the record opens, so a refused run leaves no session file and no registration.
RSpec.describe Lain::CLI::ChatLaunch, "--human remote" do
  around do |example|
    Dir.mktmpdir("lain-launch-remote") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  before do
    stub_request(:get, %r{/api/ps})
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: JSON.generate("models" => []))
  end

  let(:state) { File.join(@dir, "state") }
  # Beside the state and home dirs, since the sandbox refuses a root that holds them.
  let(:project_dir) { FileUtils.mkdir_p(File.join(@dir, "project")).first }
  let(:chronicle_factory) { spy("chronicle_factory") }
  let(:wiring_factory) { spy("wiring_factory") }
  let(:full_box) { ->(argv) { [argv.include?("--status") ? '{"abi":3,"reap":true,"private_net":true}' : "", true] } }

  def probe(runner = full_box)
    Lain::Confine::Probe.new(fence: "/srv/lain-fence", journal: Lain::Journal::Held.new, runner:,
                             ptrace_scope: -> { "0" })
  end

  def remote(**options)
    { non_interactive: true, prompt: "fix the build", human: "remote", journal: true, nvim: false,
      max_tokens: 16 }.merge(options)
  end

  # The user's own config is never read: every home is this example's.
  def homes(config: "config")
    { "XDG_STATE_HOME" => state, "HOME" => File.join(@dir, "home"), "XDG_CONFIG_HOME" => File.join(@dir, config) }
  end

  def launch(options, paths: Lain::Paths.new(env: SpecHome.env(homes)), env: {}, box: probe,
             chronicle_factory: self.chronicle_factory, wiring_factory: self.wiring_factory)
    described_class.new(options, profile: Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "ollama"),
                                 project_factory: -> { throwaway_project(project_dir) },
                                 gc_schedule_factory: ->(**) { -> {} }, probe_factory: -> { box }, paths:, env:,
                                 chronicle_factory:, wiring_factory:)
  end

  def refused(options, **factories)
    launch(options, **factories).call { |_notice| nil }
  rescue Lain::Error => e
    e.message
  end

  def opened_nothing
    expect(chronicle_factory).not_to have_received(:call)
    expect(wiring_factory).not_to have_received(:call)
  end

  it "refuses --human remote without --non-interactive, since a terminal chat is answered there" do
    expect(refused(remote(non_interactive: false))).to include("--human remote needs --non-interactive")
    opened_nothing
  end

  describe "without containment" do
    it "refuses a box that lacks a sandbox layer, naming it and the threat it closes" do
      message = refused(remote, box: probe(->(_argv) { ["", false] }))

      expect(message).to include("--human remote", "the box lacks", "approve its own")
      opened_nothing
    end

    it "refuses --confine off, which leaves bash unsandboxed" do
      expect(refused(remote(confine: "off"))).to include("--human remote", "--confine off")
      opened_nothing
    end

    %w[docker podman].each do |exec|
      it "refuses --exec #{exec}, since only a local exec runs inside the sandbox" do
        expect(refused(remote(exec:))).to include("--human remote", "--exec #{exec}", "only a local exec")
        opened_nothing
      end
    end

    it "refuses in the pre-flight too, so `lain up` hears it on the operator's terminal" do
      expect { launch(remote(confine: "off")).preflight }.to raise_error(Lain::Error, /--human remote/)
    end
  end

  describe "the daemon's phone relay" do
    def daemon_answering(relay)
      instance_double(Lain::Core::Client, stop: nil).tap do |client|
        allow(client).to receive(:call).with("daemon.info").and_return({ "relay" => relay })
        allow(Lain::Daemon).to receive(:ensure).and_return(client)
      end
    end

    def relay_in_user_config(paths = Lain::Paths.new(env: SpecHome.env(homes)))
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, "remote relay: \"127.0.0.1:7820\"\n")
      Lain::Project::Trust.for_user(paths:).grant!
    end

    it "launches once the daemon reports its relay running, and lets go of the connection it asked on" do
      relay_in_user_config
      client = daemon_answering("running")

      launch(remote).call { |_notice| nil }

      expect(wiring_factory).to have_received(:call).with(hash_including(human: Lain::CLI::Human.new(kind: :remote)))
      expect(client).to have_received(:stop)
    end

    # The registration that opens with the conversation says a kept daemon's note; the relay check saying it too
    # would put it on the chat's screen twice.
    it "leaves a kept daemon's note to the registration, so the relay check puts none on the chat's screen" do
      relay_in_user_config
      client = daemon_answering("running")
      held = Lain::Herdr::HeldNotes.new
      allow(Lain::Herdr::HeldNotes).to receive(:new).and_return(held)
      allow(Lain::Daemon).to receive(:ensure) do |notes: Lain::Sink::Null.new, **|
        notes.puts("the daemon keeps the relay it started with")
        client
      end
      screen = []

      launch(remote).call { |_notice| nil }
      held.bind(screen.method(:<<))

      expect(screen).to eq([])
    end

    it "refuses when the daemon's relay is off, naming `remote relay:` in the user config" do
      relay_in_user_config
      daemon_answering("off")

      expect(refused(remote)).to include("remote relay:", "off")
      opened_nothing
    end

    # The chat's own phone surface reads the same setting, so a daemon left running on an older config is not enough.
    it "refuses when the chat's own user config names no relay, before asking the daemon" do
      allow(Lain::Daemon).to receive(:ensure)

      expect(refused(remote)).to include("remote relay:", Lain::Paths.new(env: SpecHome.env(homes)).user_config)
      expect(Lain::Daemon).not_to have_received(:ensure)
      opened_nothing
    end

    it "asks the daemon nothing for a chat answered at its terminal" do
      allow(Lain::Daemon).to receive(:ensure)
      wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, conductor: instance_spy(Lain::CLI::Conductor),
                                                  exit_status: 0)
      allow(wiring).to receive(:run)

      launch({ journal: false, max_tokens: 16 }, wiring_factory: ->(**) { wiring }).call { |_notice| nil }

      expect(Lain::Daemon).not_to have_received(:ensure)
    end

    # The chat's config names a relay, but the daemon answering was started on a config that named none,
    # and a chat registered with it keeps it running.
    context "with a real daemon that runs no relay", :daemon do
      def env(config) = daemon_env.merge(homes(config:))

      def paths(config) = Lain::Paths.new(env: SpecHome.env(env(config)))

      def held_chat
        writer = Lain::Liveness::Writer.current
        Lain::LiveSessions::Record.new(session_id: "held", pid: writer.pid, start: writer.start, host: writer.host,
                                       root: @dir, cwd: @dir, input_socket: nil, journal: nil, attended: true,
                                       started_at: Time.now.utc.iso8601(6))
      end

      def holding_a_chat
        Sync do
          client = Lain::Daemon.ensure(paths: paths("plain"), env: env("plain"))
          client.call("session.register", [held_chat.to_h])
          yield client
        ensure
          client&.stop
        end
      end

      it "refuses before the record opens, leaving no session file and no registration" do
        chat_paths = paths("remote")
        relay_in_user_config(chat_paths)
        message = nil
        listed = holding_a_chat do |client|
          message = refused(remote, paths: chat_paths, env: env("remote"),
                                    chronicle_factory: ->(**kw) { Lain::CLI::Chronicle.for(**kw, paths: chat_paths) })
          client.call("session.list").map { _1.fetch("session_id") }
        end

        expect(message).to include("remote relay:", "off")
        expect(Dir.glob(File.join(state, "**", "*.ndjson"))).to be_empty
        expect(listed).to eq(["held"])
      end
    end
  end
end

RSpec.describe Lain::CLI::ChatLaunch, "the project poll request" do
  around do |example|
    Dir.mktmpdir("lain-chat-poll") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => File.join(@dir, "state") })) }

  def write_project_config(body)
    FileUtils.mkdir_p(File.join(@dir, ".lain"))
    File.write(File.join(@dir, ".lain", "config.rb"), body)
    Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root: @dir, paths:), paths:).grant!
  end

  def registered_record
    record = nil
    allow(Lain::Config).to receive(:think).and_return(nil)
    allow(Lain::Daemon::Registration).to receive(:new).and_wrap_original do |original, **kwargs|
      record = kwargs.fetch(:record)
      original.call(**kwargs)
    end
    launch_quietly
    record
  end

  def launch_quietly
    wiring = instance_double(Lain::CLI::Wiring, stop_boundary: nil, exit_status: 0, run: nil,
                                                conductor: instance_spy(Lain::CLI::Conductor))
    project = throwaway_project(@dir)
    described_class.new({ journal: false }, wiring_factory: ->(**) { wiring }, project_factory: -> { project },
                                            paths:, env: SpecHome.env({}),
                                            gc_schedule_factory: ->(**) { instance_spy(Lain::CLI::GcSchedule) })
                   .call { |_notice| nil }
  end

  it "asks for its project's poll when the project's config has a github verb" do
    write_project_config("github orgs: %w[acme]\n")

    expect(registered_record.project_poll).to be(true)
  end

  it "does not when the project's config has none" do
    write_project_config("# nothing\n")

    expect(registered_record.project_poll).to be(false)
  end

  it "resolves flags over a header only through Recorded.over, the one allowed call of its own" do
    source = File.read(File.expand_path("../../../lib/lain/cli/chat_launch.rb", __dir__))

    expect(source).not_to include("def recorded_arms")
    expect(source.scan(/\w+\.over\(/)).to all(satisfy { |call| %w[Recorded.over( BoundaryPin.over(].include?(call) })
  end
end
