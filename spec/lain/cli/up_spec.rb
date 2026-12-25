# frozen_string_literal: true

require "digest"
require "tmpdir"
require "fileutils"
require "io/console"
require "json"
require "open3"
require "pty"
require "shellwords"
require "tempfile"
require "time"

# The PATH/`--` argv split and the `--root`/`--cwd` flags are Thor's work, so
# the examples at the foot of this file drive the REAL command parser. exe/lain
# is a script, not a lib file: it ends in `LainCLI.start(ARGV)` guarded by
# `$PROGRAM_NAME == __FILE__`, so this `load` defines the class without parsing
# rspec's ARGV -- the same seam spec/lain/cli_spec.rb and chat_flags_spec use.
load File.expand_path("../../../exe/lain", __dir__)

# `lain up` -- create/attach the "lain" tmux session, session-scoped so the
# global theme is untouched, with a status-right HUD (warmth/fleet/inbox) read
# from the status feed's published state file (see lib/lain/status_feed.rb for
# the exact keys). Two kinds of examples:
#
# * "against a real tmux server" shells out to an ACTUAL tmux on a scratch
#   socket (`-L lain-spec-...`), never Joel's real session. It skips outright
#   (never fails) when no tmux binary is on PATH -- an environment gap, not a
#   lain regression, the same idiom spec/support/tags.rb uses for :nvim.
# * "degrading loudly" injects a FAKE shell_out_factory, so the no-tmux /
#   broken-tmux / no-nvim scenarios run on every machine regardless of what is
#   actually installed there.
#
# A Shell::Out double satisfying the one duck #run exercises:
# #run_command (a no-op -- the real one blocks until the child exits; this
# object is already "done" the instant it's built) and #exitstatus/#stderr/
# #stdout (nil-safe: most examples never set it). Defined at the top level
# (not inside RSpec.describe) so it is a plain constant, not one assigned
# inside a block.
FakeShellOut = Struct.new(:exitstatus, :stderr, :stdout) do
  def run_command = self
  def stdout = self[:stdout] || ""
end

Tmux36 = lambda do |factory|
  lambda do |*args|
    args.include?("-V") ? FakeShellOut.new(0, "", "tmux 3.6") : factory.call(*args)
  end
end

# The `filesystem:` seam of Shell::Path.find: only the listed paths are executable files.
FakePathFiles = Struct.new(:files) do
  def file?(path) = files.include?(path)
  def executable?(path) = files.include?(path)
end

RSpec.describe Lain::CLI::Up do
  def tmux_present? = system("tmux", "-V", out: File::NULL, err: File::NULL)

  # THIS checkout's executable, for the one example that runs a real `lain
  # chat` child. `$PROGRAM_NAME` is rspec here, which is exactly why the
  # pre-flight takes its binary as an argument.
  def lain_exe = File.expand_path("../../../exe/lain", __dir__)

  # Strips tmux's `#(job)` status-right wrapper and runs the job directly
  # through a real shell -- proves what the HUD would render WITHOUT relying
  # on tmux's own async status-bar refresh timing (a real render was verified
  # once, by hand, against a PTY-attached tmux 3.8; asserting on that timing
  # in the suite would be flaky where this is not).
  def eval_status_job(raw_value)
    job = raw_value.strip.delete_prefix("#(").delete_suffix(")")
    out, = Open3.capture3("sh", "-c", job)
    out.strip
  end

  describe "against a real tmux server" do
    before { skip("tmux not found on PATH") unless tmux_present? }

    around do |example|
      # The pane's chat runs under the sandbox arm, which seeds its caches from the cache variables before the home,
      # so all of them go: the seed then finds only an empty home.
      socket_tmpdir("lain-up-home") do |home|
        socket_tmpdir do |dir|
          @state_dir = dir
          cleared = { "HOME" => home, "XDG_CACHE_HOME" => nil, "PRE_COMMIT_HOME" => nil, "CARGO_HOME" => nil,
                      "MISE_CACHE_DIR" => nil }
          with_env(cleared) { with_short_runtime_dir { example.run } }
        end
      end
    end

    let(:socket) { "lain-spec-#{Process.pid}-#{object_id}" }
    let(:state_path) { File.join(@state_dir, "state.json") }
    let(:session) { "lain" }
    # The real pre-flight SPAWNS the launching binary, which under rspec is
    # rspec -- so every example in this group would read a refusal from that
    # instead of driving tmux. Handed a no-op here on purpose: the seam has its
    # own group below, over a fake factory, where both the call it makes and
    # the verdict it draws are visible.
    let(:no_preflight) { ->(_chat_args) { [] } }
    let(:up) { described_class.new(session:, socket:, state_path:, chat_preflight: no_preflight) }

    after { system("tmux", "-L", socket, "kill-server", out: File::NULL, err: File::NULL) }

    # The status job prints a FIELD now, so a fixture has to carry the one a
    # real publish would have stamped -- composed through the same object
    # StatusFeed composes it with, so a fixture cannot agree with a renderer
    # that both got wrong.
    def write_state(cache_deadline:, fleet:, inbox_count:)
      struct = PublishedFeedState.build("cache_deadline" => cache_deadline, "fleet" => fleet,
                                        "inbox_count" => inbox_count)
      hud = Lain::StatusFeed::Reading.new(struct).hud(now: Time.now)
      File.write(state_path, JSON.generate(struct.merge("hud" => hud)))
      File.write(File.join(@state_dir, "hud.txt"), hud)
    end

    def tmux(*args) = Open3.capture2("tmux", "-L", socket, *args).first.strip

    def session_count
      Open3.capture2("tmux", "-L", socket, "list-sessions").first.lines.size
    end

    # tmux reaps an exited pane on its OWN event loop, so this waits for the
    # fact instead of sleeping a guessed interval -- and answers false rather
    # than hanging when the window (or the whole server) is gone, which is
    # exactly the regression it guards. The deadline is only ever paid on
    # failure.
    #
    # Asked of the CHAT PANE by the id `up` recorded, not of the window: the
    # window holds the input pane too, and its health is a different question.
    def dead_chat_pane?
      chat = tmux("show-options", "-v", "-t", session, Lain::CLI::Up::Panes::CHAT)
      # `#{pane_dead}` is tmux's own format syntax, not Ruby interpolation.
      # rubocop:disable-next Lint/InterpolationCheck
      probe = -> { tmux("display-message", "-p", "-t", chat, '#{pane_dead}') == "1" }
      deadline = Time.now + 5
      sleep(0.01) until probe.call || Time.now > deadline
      probe.call
    end

    it "creates the session with a session-scoped status-right derived from state.json" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a b], inbox_count: 3)

      report = up.call

      expect(report.name).to eq(session)
      expect(report.created).to be true
      expect(session_count).to eq(1)
      status_right = tmux("show-options", "-v", "-t", session, "status-right")
      expect(eval_status_job(status_right)).to eq("🔥 agents 2 · inbox 3")
    end

    describe "recording the herdr pane" do
      let(:holder_answer) { FakeShellOut.new(1, '{"error":{"code":"agent_not_found"}}', "") }
      let(:herdr_calls) { [] }
      let(:up) do
        asked = lambda do |*argv, **kwargs|
          next Lain::Shell::Out.new(*argv, **kwargs) unless argv.first == "/opt/herdr"

          herdr_calls << [argv, kwargs[:environment]]
          holder_answer
        end
        described_class.new(session:, socket:, state_path:, chat_preflight: no_preflight, shell_out_factory: asked,
                            chat_command: "sleep 30")
      end

      def pane_environment
        chat = tmux("show-options", "-v", "-t", session, Lain::CLI::Up::Panes::CHAT)
        pid = tmux("display-message", "-p", "-t", chat, "\#{pane_pid}")
        File.read("/proc/#{pid}/environ").split("\0")
      end

      def herdr_env(pane)
        { "HERDR_ENV" => "1", "HERDR_BIN_PATH" => "/opt/herdr", "HERDR_PANE_ID" => pane,
          "HERDR_SOCKET_PATH" => "/run/herdr.sock" }
      end

      def recorded = tmux("show-options", "-v", "-t", session, Lain::Herdr::Target::OPTION)

      context "when herdr reports the pane held by an agent" do
        let(:holder_answer) { FakeShellOut.new(0, "", '{"result":{"agent":{"agent":"claude"}}}') }

        it "records nothing" do
          up.call(env: herdr_env("w1:p3"))

          expect(recorded).to be_empty
        end

        it "clears a record an earlier launch left behind" do
          up.call(env: {})
          tmux("set-option", "-t", session, Lain::Herdr::Target::OPTION,
               '{"bin":"/opt/herdr","pane":"w1:p3","socket":"/s"}')
          up.call(env: herdr_env("w1:p3"))

          expect(recorded).to be_empty
        end
      end

      context "when herdr gives no readable answer" do
        let(:holder_answer) { FakeShellOut.new(1, "", "") }

        it "records nothing and says so in the launch report" do
          report = up.call(env: herdr_env("w1:p3"))

          expect(recorded).to be_empty
          expect(report.warnings).to include(a_string_matching(/herdr did not answer/))
        end
      end

      it "records the pane, binary and socket when it creates the cockpit from a herdr pane" do
        up.call(env: herdr_env("w1:p3"))

        expect(Lain::Herdr::Target.from_option(recorded))
          .to eq(Lain::Herdr::Target.from_env(herdr_env("w1:p3")).with(via: :cockpit))
      end

      it "records the new pane when it reattaches from another herdr pane" do
        up.call(env: herdr_env("w1:p3"))
        up.call(env: herdr_env("w2:p1"))

        expect(Lain::Herdr::Target.from_option(recorded).pane).to eq("w2:p1")
      end

      it "clears the record when it reattaches from a plain terminal" do
        up.call(env: herdr_env("w1:p3"))
        up.call(env: {})

        expect(recorded).to be_empty
      end

      it "never records when the launch is nested, whatever HERDR_* it inherited" do
        up.call(env: herdr_env("w1:p3"), nested: true)

        expect(recorded).to be_empty
      end

      it "decides nested by the caller's word, not by TMUX in the environment" do
        up.call(env: herdr_env("w1:p3").merge("TMUX" => ""), nested: true)

        expect(recorded).to be_empty
      end

      it "leaves a recorded pane alone when a nested launch reattaches" do
        up.call(env: herdr_env("w1:p3"))
        up.call(env: herdr_env("w2:p1"), nested: true)
        up.call(env: {}, nested: true)

        expect(Lain::Herdr::Target.from_option(recorded).pane).to eq("w1:p3")
      end

      it "asks herdr who holds the pane, on the pane's own server" do
        up.call(env: herdr_env("w1:p3"))

        expect(herdr_calls).to eq([[%w[/opt/herdr agent get w1:p3], { "HERDR_SOCKET_PATH" => "/run/herdr.sock" }]])
      end

      it "asks herdr about the pane even when the launch inherits TMUX" do
        up.call(env: herdr_env("w1:p3").merge("TMUX" => "/tmp/outer,1,0"))

        expect(Lain::Herdr::Target.from_option(recorded).pane).to eq("w1:p3")
      end

      it "starts its tmux server with no HERDR_ name in the environment" do
        with_env(herdr_env("w1:p3")) { up.call(env: ENV.to_h) }

        expect(tmux("show-environment", "-g").lines.grep(/\AHERDR_/)).to be_empty
        expect(pane_environment.grep(/\AHERDR_/)).to be_empty
      end

      it "keeps HERDR_ names out of its panes on a running server without touching the global environment" do
        with_env(herdr_env("w1:p3")) do
          system("tmux", "-L", socket, "-f", File::NULL, "new-session", "-d", "-s", "control")
          up.call(env: ENV.to_h)
        end

        expect(pane_environment.grep(/\AHERDR_/)).to be_empty
        expect(tmux("show-environment", "-g").lines.grep(/\AHERDR_PANE_ID=w1:p3/)).not_to be_empty
      end
    end

    it "gives the session a status-right-length that holds the whole HUD, leaving the global one alone" do
      system("tmux", "-L", socket, "-f", File::NULL,
             "new-session", "-d", "-s", "control", "-x", "80", "-y", "24")
      before = tmux("show-options", "-g", "status-right-length")

      up.call

      expect(tmux("show-options", "-v", "-t", session, "status-right-length")).to eq("120")
      expect(tmux("show-options", "-g", "status-right-length")).to eq(before)
    end

    it "shows a cold glyph once the cache deadline has passed" do
      write_state(cache_deadline: (Time.now - 300).utc.iso8601, fleet: [], inbox_count: 0)

      up.call

      status_right = tmux("show-options", "-v", "-t", session, "status-right")
      expect(eval_status_job(status_right)).to eq("❄ agents 0 · inbox 0")
    end

    it "never blanks the HUD before StatusFeed's first publish (state.json not written yet)" do
      # No write_state call: this is the ordinary fresh-`up` window, before
      # any turn has run and StatusFeed has ever published. The extractor
      # finds nothing (no such file) -- the assertion on the raw option value
      # is deterministic (no reliance on tmux's async status-bar refresh
      # timing); the live-render check below reuses #eval_status_job for the
      # same reason the other examples do.
      up.call

      status_right = tmux("show-options", "-v", "-t", session, "status-right")
      expect(status_right).to include("|| echo")
      expect(eval_status_job(status_right)).to eq("lain: no state yet")
    end

    it "creates its own session rather than attaching to one it is a prefix of" do
      system("tmux", "-L", socket, "-f", File::NULL, "new-session", "-d", "-s", "#{session}-old", "-x", "80", "-y",
             "24")

      report = up.call

      expect(report.created).to be true
      names = tmux("list-sessions", "-F", "\#{session_name}").lines.map(&:strip)
      expect(names).to contain_exactly("#{session}-old", session)
    end

    it "turns mouse mode on for the session only" do
      system("tmux", "-L", socket, "-f", File::NULL, "new-session", "-d", "-s", "control", "-x", "80", "-y", "24")
      before = tmux("show-options", "-g", "mouse")

      up.call

      expect(tmux("show-options", "-v", "-t", session, "mouse")).to eq("on")
      expect(tmux("show-options", "-g", "mouse")).to eq(before)
      expect(tmux("show-options", "-v", "-t", "control", "mouse")).to eq("")
    end

    it "turns the server's extended-keys on and says it changed a server option" do
      system("tmux", "-L", socket, "-f", File::NULL, "new-session", "-d", "-s", "control", "-x", "80", "-y", "24")
      system("tmux", "-L", socket, "set-option", "-s", "extended-keys", "off")

      report = up.call

      expect(tmux("show-options", "-sv", "extended-keys")).to eq("on")
      expect(report.warnings).to include(a_string_matching(/extended-keys.*server/))
    end

    it "stays quiet about extended-keys when the server already has it on" do
      system("tmux", "-L", socket, "-f", File::NULL, "new-session", "-d", "-s", "control", "-x", "80", "-y", "24")
      system("tmux", "-L", socket, "set-option", "-s", "extended-keys", "on")

      report = up.call

      expect(report.warnings).not_to include(a_string_matching(/extended-keys/))
    end

    it "leaves a server already on extended-keys always as it is, without a notice" do
      system("tmux", "-L", socket, "-f", File::NULL, "new-session", "-d", "-s", "control", "-x", "80", "-y", "24")
      system("tmux", "-L", socket, "set-option", "-s", "extended-keys", "always")

      report = up.call

      expect(tmux("show-options", "-sv", "extended-keys")).to eq("always")
      expect(report.warnings.grep(/extended-keys/)).to eq([])
    end

    it "sets monitor-bell on the spawned chat window" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

      up.call

      expect(tmux("show-window-options", "-t", "#{session}:chat", "monitor-bell")).to eq("monitor-bell on")
    end

    # How the 2026-08-06 "starts and immediately crashes" report looked from
    # the outside: `chat` refused a missing API key, printed a perfectly clear
    # line, exited 1 -- and because it was the session's ONLY pane, tmux tore
    # down the whole server and took the message with it. The cause was legible
    # only from a probe socket with this option forced on.
    #
    # `failed`, not `on`: a clean exit still closes the pane, so this holds the
    # screen only when there is something left to read.
    it "keeps a FAILED chat pane on screen, so its refusal outlives the process" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

      up.call

      expect(tmux("show-window-options", "-t", "#{session}:chat", "remain-on-exit"))
        .to eq("remain-on-exit failed")
    end

    # The example above pins the option's VALUE; this one pins WHEN it lands,
    # which is the half that was broken. tmux reads remain-on-exit at
    # pane-DEATH time, and `keep_failed_pane` used to be the last thing
    # #configure_session did -- four tmux invocations after the pane was
    # already running chat -- so a chat that refused instantly died into a
    # window with no option yet and took window, session and the whole SERVER
    # with it, and #call itself then raised TmuxUnavailable ("no server
    # running") instead of leaving a corpse.
    #
    # Forced with `exit 1` rather than waited for. The race is load-sensitive,
    # so the wild version of this only reddens on a busy box (it is the
    # `-- chat args` example's recorded flake); an instant failing exit makes
    # it deterministic -- 9 losses in 20 repeats against the old ordering, 0 in
    # 20 against this one, measured with tmux alone.
    it "survives a chat that dies INSTANTLY, keeping the corpse rather than the server" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

      report = described_class.new(session:, socket:, state_path:, chat_command: "exit 1",
                                   chat_preflight: no_preflight).call

      expect(report.created).to be true
      expect(dead_chat_pane?).to be(true)
      expect(tmux("show-window-options", "-t", "#{session}:chat", "remain-on-exit"))
        .to eq("remain-on-exit failed")
    end

    # The other side of the example above. Keeping the corpse is what makes it
    # READABLE; it does not put it in front of the operator, who gets attached
    # to a dead pane and left to work out what happened. So `#launch_plan`
    # refuses to attach and hands the pane's own screen back instead.
    #
    # The assertion is on the FIRST line deliberately. tmux draws its dead-pane
    # banner into the pane, which scrolls the content up by exactly one line:
    # measured on tmux 3.7b, a plain `capture-pane -p` comes back missing
    # `no API key found`, and `-S -` (the scrollback) still has it. The first
    # line is where a refusal names its cause, so a capture that reads only the
    # visible region delivers everything EXCEPT the answer.
    it "hands back the dead chat pane's screen -- first line included -- instead of attaching to a corpse" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      chat_command = %(printf 'no API key found for anthropic\\nexport ANTHROPIC_API_KEY\\n' >&2; exit 1)

      expect do
        described_class.new(session:, socket:, state_path:, chat_command:, corpse_grace: 5.0,
                            chat_preflight: no_preflight).launch_plan(nested: false)
      end.to raise_error(described_class::ChatDied, /no API key found for anthropic.*export ANTHROPIC_API_KEY/m)
    end

    it "reports a chat that refuses slowly, given a grace longer than the delay" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      chat_command = %(sleep 0.5; printf 'no API key found for anthropic\\nexport ANTHROPIC_API_KEY\\n' >&2; exit 1)

      expect do
        described_class.new(session:, socket:, state_path:, chat_command:, corpse_grace: 5.0,
                            chat_preflight: no_preflight).launch_plan(nested: false)
      end.to raise_error(described_class::ChatDied, /no API key found for anthropic.*export ANTHROPIC_API_KEY/m)
    end

    it "still attaches to a chat that stays alive, with the default grace" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

      plan = described_class.new(session:, socket:, state_path:, chat_command: "sleep 30",
                                 chat_preflight: no_preflight).launch_plan(nested: false)

      expect(plan.argv).to eq(["tmux", "-L", socket, "attach", "-t", "=#{session}:"])
    end

    # The degrade, against real tmux with only the probe faked -- which is the
    # shape of the two cases that reach it in the wild: a tmux too old for
    # `remain-on-exit failed` (so the pane, window, session and server are all
    # gone before anything can be read) and a server that exited under us.
    # Either way the answer is "could not tell", and a diagnostic that cannot
    # answer must not close the cockpit -- the rule {#keep_failed_pane} and the
    # status job's own never-blank fallback already follow.
    it "launches anyway when tmux will not say whether the pane died -- a diagnostic never fails `lain up`" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      mute_probe = lambda do |*args, **options|
        next FakeShellOut.new(1, "no server running") if args.include?("display-message")

        Lain::Shell::Out.new(*args, **options)
      end

      plan = described_class.new(session:, socket:, state_path:, chat_command: "exit 1",
                                 shell_out_factory: mute_probe, chat_preflight: no_preflight)
                            .launch_plan(nested: false)

      expect(plan.argv).to eq(["tmux", "-L", socket, "attach", "-t", "=#{session}:"])
    end

    # Opening the window before putting the command in it costs the property
    # HEAD had for free: `new-session` carried the command, so it either
    # produced a session already running chat or produced nothing at all, and a
    # failed `lain up` was always safe to retry. Split the two and a failure
    # between them strands a session called `lain` whose `chat` window is a
    # bare login shell -- and because `configure_session` never ran, the retry
    # reports `created=false`, says "reattaching to 'lain'", carries NO
    # warnings, and drops the operator at a shell prompt. So creation stays
    # all-or-nothing on purpose.
    #
    # Real tmux for every call except the one under test: sabotaging
    # `respawn-pane` alone is what makes the half-built state reachable, and
    # nothing else about the run is faked.
    it "leaves NO session behind when the pane command cannot be spawned" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      sabotage = lambda do |*args, **options|
        real = Lain::Shell::Out.new(*args, **options)
        args.include?("respawn-pane") ? FakeShellOut.new(1, "forced respawn-pane failure") : real
      end

      expect do
        described_class.new(session:, socket:, state_path:, shell_out_factory: sabotage,
                            chat_preflight: no_preflight).call
      end
        .to raise_error(described_class::TmuxUnavailable, /respawn-pane/)

      expect(tmux("list-sessions")).not_to include(session)
    end

    # The other half of the same property, and the one the operator actually
    # feels: the retry after a failed `up` must CREATE, never report itself as
    # reattaching to the wreck.
    it "lets the retry after a failed spawn create cleanly, rather than reattaching to a bare shell" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      sabotage = lambda do |*args, **options|
        real = Lain::Shell::Out.new(*args, **options)
        args.include?("respawn-pane") ? FakeShellOut.new(1, "forced respawn-pane failure") : real
      end
      expect do
        described_class.new(session:, socket:, state_path:, shell_out_factory: sabotage,
                            chat_preflight: no_preflight).call
      end
        .to raise_error(described_class::TmuxUnavailable)

      retried = described_class.new(session:, socket:, state_path:, chat_command: "sleep 30",
                                    chat_preflight: no_preflight).call

      expect(retried.created).to be true
      expect(retried.warnings.reject { |warning| warning.include?("extended-keys") }).to eq([])
      expect(session_count).to eq(1)
    end

    it "threads -- chat args into the spawned window's command, each argument shell-escaped" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      chat_args = ["--model", "claude-fable-5", "--no-journal"]

      described_class.new(session:, socket:, state_path:, chat_args:, chat_preflight: no_preflight).call

      # `#{pane_start_command}` is tmux's OWN format-string syntax, not Ruby
      # interpolation -- single-quoted so it reaches tmux byte-for-byte.
      # rubocop:disable-next Lint/InterpolationCheck
      pane_command = tmux("list-panes", "-t", "#{session}:chat", "-F", '#{pane_start_command}')
      expect(pane_command).to include("chat --input socket:lain --model claude-fable-5 --no-journal")
    end

    # The one example that drives the REAL pre-flight -- a genuine `lain chat`
    # child, booted from this checkout's own exe -- against a REAL tmux. Every
    # other example in this file fakes one side or the other, and the blocker
    # the review found lived exactly in the interaction: LAIN_PREFLIGHT is
    # inherited like any variable, a tmux server hands its environment to
    # every pane, and the chat pane pre-flighted itself into a silent exit
    # that took the server down.
    #
    # So the environment carries one, deliberately. What must hold is that the
    # session is still built, nothing is warned about, and the pane's own line
    # neutralises the variable whatever the server it landed on holds. The pane
    # here execs this checkout's own `lain chat`, so it stays up at `you>`
    # until the server is torn down, and then it must end with it. (What the
    # pane's SHELL does with the scrub is pinned separately, against a real `sh`.)
    it "creates for real, with a real pre-flight, even when LAIN_PREFLIGHT is exported", :seam do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      spawned = Lain::CLI::Up::ChatPreflight.spawning(Lain::Shell::Out.public_method(:new), executable: lain_exe)
      real_preflight = Lain::CLI::Up::ChatPreflight.new(run: spawned, cwd: @state_dir)

      chat_args = ["--provider", "ollama", "--no-journal"]

      report = with_env("LAIN_PREFLIGHT" => "1") do
        described_class.new(session:, socket:, state_path:, chat_preflight: real_preflight, chat_args:,
                            chat_command: "#{pane_command_class.scrubs}exec #{lain_exe} chat " \
                                          "#{chat_args.join(" ")}").call
      end

      chat = chat_pane_pid
      expect(report.created).to be true
      expect(report.warnings.reject { |warning| warning.include?("extended-keys") }).to eq([])
      expect(session_survives_its_own_launch?).to be true
      expect(lain_chat?(chat)).to be true
      expect(outlives_its_server?(chat)).to be false
    ensure
      kill_leftover_chat(chat)
    end

    # The chat pane's process, which `exec` makes the lain chat itself.
    def chat_pane_pid
      # rubocop:disable-next Lint/InterpolationCheck
      tmux("list-panes", "-t", "#{session}:chat", "-F", '#{pane_pid}').lines.first.to_i
    end

    # Tearing the server down hangs the chat up. One that outlived it once sat
    # orphaned with no terminal, deaf to every later signal, until a SIGKILL.
    def outlives_its_server?(pid)
      system("tmux", "-L", socket, "kill-server", out: File::NULL, err: File::NULL)
      deadline = Time.now + 10
      sleep(0.05) while Time.now < deadline && lain_chat?(pid)
      lain_chat?(pid)
    end

    # By its command line, so a pid the kernel has since handed to another
    # process is never mistaken for the chat.
    def lain_chat?(pid)
      pid.to_i.positive? && File.read("/proc/#{pid}/cmdline").split("\0").each_cons(2).include?([lain_exe, "chat"])
    rescue Errno::ENOENT, Errno::ESRCH
      false
    end

    def kill_leftover_chat(pid)
      Process.kill("KILL", pid) if lain_chat?(pid)
    rescue Errno::ESRCH
      nil
    end

    # The blocker's signature, and why THIS is the assertion rather than "the
    # pane is alive": a pane that pre-flighted itself exited **0** about a
    # second in, and an exit-0 pane is not what `remain-on-exit failed` holds
    # -- so the window, the session and the whole server went with it. Every
    # OTHER way for a chat to die exits non-zero, which the option does hold.
    # So "the session outlives its own chat pane" is exactly the property the
    # scrub restores, and nothing else about a chat's health disturbs it.
    # Ends at the prompt, the point a chat has booted, so the check never
    # outwaits a boot; a pane that dies first (listed dead or gone) fails at once, by name.
    def session_survives_its_own_launch?
      chat = tmux("show-options", "-v", "-t", session, "@lain_chat_pane")
      shown = wait_until(timeout: 10, reason: "chat pane #{chat} to show you>") do
        # rubocop:disable-next Lint/InterpolationCheck
        if tmux("list-panes", "-s", "-t", session, "-F",
                '#{pane_id} #{pane_dead}').lines.map(&:strip).include?("#{chat} 0")
          tmux("capture-pane", "-p", "-t", chat).include?("you>")
        else
          :gone
        end
      end
      raise "chat pane #{chat} exited before showing you>" if shown == :gone

      tmux("list-sessions").include?(session)
    end

    it "attaches instead of duplicating on a second call" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

      first = up.call
      second = described_class.new(session:, socket:, state_path:, chat_preflight: no_preflight).call

      expect(first.created).to be true
      expect(second.created).to be false
      expect(session_count).to eq(1)
    end

    it "leaves the global theme untouched -- only the lain session/window carry the options" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
      # A control session started on the SAME server, never touched by Up, is
      # the honest baseline: if global options had changed, this sibling
      # would inherit the change too.
      #
      # `-f File::NULL`, and it has to be THIS command: a scratch `-L` server
      # sources the developer's own tmux.conf, and this box's ends in
      # `run -b '.../tpm/tpm'` -- BACKGROUND. Measured on a fresh scratch
      # server, global `status-right` is rewritten twice while nobody is
      # looking: tmux-continuum prepends its save job at ~300ms and the theme
      # plugin blanks it at ~500ms. `up.call` sits between this example's two
      # samples, so either write lands inside the comparison and reddens it
      # for a reason that has nothing to do with `lain up`. `-f` is read when
      # the SERVER is created, and the control session is what creates it --
      # `start-server` cannot do the job, because a tmux server holding no
      # sessions exits immediately.
      system("tmux", "-L", socket, "-f", File::NULL,
             "new-session", "-d", "-s", "control", "-x", "80", "-y", "24")
      before_status_right = tmux("show-options", "-g", "status-right")
      before_bell = tmux("show-window-options", "-g", "monitor-bell")

      up.call

      expect(tmux("show-options", "-g", "status-right")).to eq(before_status_right)
      expect(tmux("show-window-options", "-g", "monitor-bell")).to eq(before_bell)
      expect(tmux("show-options", "-v", "-t", "control", "status-right")).to eq("")
      # `control:^` (tmux's "first window"), never `control:1`: the developer's
      # conf sets `base-index 1`, the `-f File::NULL` above reverts it to 0, and
      # `show-window-options -t control:1` then exits 1 with `no such window` on
      # STDERR -- which capture2 discards, so `eq("")` would pass because the
      # window is ABSENT rather than because the option is unset. Verified by
      # swapping in `control:99`, which cannot exist and still passed.
      expect(tmux("show-window-options", "-t", "control:^", "monitor-bell")).to eq("")
      expect(tmux("show-options", "-v", "-t", session, "status-right")).not_to eq("")
    end

    describe "#launch_plan" do
      # Both pane commands are pinned, and neither is decoration. The default
      # ones re-exec $PROGRAM_NAME, which under rspec is rspec, and rspec
      # REFUSES `--input` and `--socket` outright -- "invalid option", exit 1,
      # fast enough to land inside {PaneCorpse::GRACE} and put a corpse's
      # sentence into a subject that is about the messages and the argv. Panes
      # that stay up is what this example needs of them; both corpses have
      # their own examples.
      it "performs the up for real (creates the session) and returns messages + exec argv" do
        write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

        plan = described_class.new(session:, socket:, state_path:, chat_command: "sleep 30",
                                   input_command: "sleep 30",
                                   chat_preflight: no_preflight).launch_plan(nested: false)

        expect(session_count).to eq(1)
        expect(plan.messages.reject { |message| message.include?("extended-keys") })
          .to eq(["HUD state: #{state_path}", "created tmux session '#{session}'"])
        expect(plan.argv).to eq(["tmux", "-L", socket, "attach", "-t", "=#{session}:"])
      end
    end

    # The human's pane, against a live tmux. What `lain up` writes is two pane
    # commands that name one socket before either process exists, so what has
    # to hold here is geometry and agreement rather than a conversation:
    # the chat over a short input pane, both recorded on the session, and the
    # cursor left in the one the human types at.
    describe "the input pane" do
      # The chat pane outlives every assertion below (`sleep 30`), so the
      # window cannot collapse under one. The input pane re-execs
      # $PROGRAM_NAME -- rspec, here -- and dies at once; `remain-on-exit
      # failed` is what keeps it in the list either way, the trade every pane
      # example in this file already makes.
      def lay_out(**keywords)
        write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
        described_class.new(session:, socket:, state_path:, chat_command: "sleep 30",
                            chat_preflight: no_preflight, **keywords).call
      end

      # A human's own pane, split into the window after `lain up` built it --
      # which the leftover-pane reading counted as an editor.
      def human_splits_a_shell = tmux("split-window", "-t", "#{session}:chat", "sleep 30")

      def pane_rows(format) = tmux("list-panes", "-t", "#{session}:chat", "-F", format).lines.map(&:strip)

      def session_option(name) = tmux("show-options", "-v", "-t", session, name)

      def seating_hook
        tmux("show-hooks", "-w", "-t", "#{session}:chat").lines.grep(/window-layout-changed/).join
      end

      def input_pane_height
        # tmux's own format syntax, not Ruby interpolation.
        # rubocop:disable-next Lint/InterpolationCheck
        tmux("display-message", "-p", "-t", session_option(described_class::Panes::INPUT), '#{pane_height}').to_i
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def client_height = tmux("list-clients", "-F", "\#{client_height}").to_i

      # The hook's redistribution lands after the resize is reported.
      def laid_out(rows, quiet: 0.25, limit: 10)
        deadline = clock + limit
        sleep(0.01) until client_height == rows || clock > deadline
        raise "client never reached #{rows} rows in #{limit}s" unless client_height == rows

        layout_quiet(quiet, deadline)
      end

      def layout_quiet(quiet, deadline)
        last = nil
        since = clock
        until (now = clock) - since >= quiet || now > deadline
          layout = tmux("display-message", "-p", "-t", session, "\#{window_layout}")
          since = now unless layout == last
          last = layout
          sleep(0.02)
        end
        raise "layout still changing before the deadline, last #{last}" unless clock - since >= quiet
      end

      # A real tmux CLIENT on a real pty, which is what `lain up` execs and
      # the only thing that reproduces the redistribution. The pty is ours, so
      # its TERM is too: a client refuses to start without one, and CI sets none.
      def attached(rows)
        reader, writer, pid = PTY.spawn({ "TERM" => "xterm-256color" }, "tmux", "-L", socket, "attach", "-t",
                                        "=#{session}:")
        writer.winsize = [rows, 100]
        laid_out(rows)
        yield(writer)
      ensure
        Process.kill("TERM", pid) if pid
        reader&.close
        writer&.close
      end

      it "lays a short input pane under the chat, even with no editor beside it" do
        lay_out(nvim: nil)

        # `#{...}` is tmux's OWN format syntax here, not Ruby interpolation.
        # rubocop:disable-next Lint/InterpolationCheck
        rows = pane_rows('#{pane_top} #{pane_height} #{pane_start_command}').map { |row| row.split(" ", 3) }
        above, below = rows.sort_by { |top,| top.to_i }

        expect(rows.size).to eq(2)
        expect(above.last).to include("sleep 30")
        expect(below.last).to include("input --socket ")
        # The literal, not the constant: `eq(described_class::INPUT_PANE_HEIGHT)`
        # holds for every value of it, which is how the height went unexamined.
        expect(below[1].to_i).to eq(6)
      end

      describe "pane titles" do
        # tmux's own format syntax, not Ruby interpolation.
        # rubocop:disable-next Lint/InterpolationCheck
        def titles = pane_rows('#{pane_title}').sort

        def border_status = tmux("show-options", "-wv", "-t", "#{session}:chat", "pane-border-status")

        it "titles chat and input on the top border when there is no editor" do
          lay_out(nvim: nil)

          expect([border_status, titles]).to eq(["top", %w[chat input]])
        end

        it "leaves the input pane its 6 rows" do
          lay_out(nvim: nil)

          expect(input_pane_height).to eq(6)
        end

        it "sets the titles again when a reattach finds them cleared" do
          lay_out(nvim: nil)
          pane_rows("\#{pane_id}").each { |id| tmux("select-pane", "-t", id, "-T", "") }
          tmux("set-window-option", "-t", "#{session}:chat", "pane-border-status", "off")

          described_class.new(session:, socket:, state_path:, chat_preflight: no_preflight).call

          expect([border_status, titles]).to eq(["top", %w[chat input]])
        end

        it "keeps a title when the program in the pane sets its own" do
          lay_out(nvim: nil, input_command: "printf '\\033]2;hijack\\033\\\\'; sleep 30")
          sleep(0.5)

          expect(titles).to eq(%w[chat input])
        end

        it "turns title setting off in every pane lain made" do
          lay_out(nvim: nil)

          expect(pane_rows("\#{pane_id}").map { |id| tmux("show-options", "-pv", "-t", id, "allow-set-title") })
            .to eq(%w[off off])
        end

        it "does not stop the title of a pane lain did not make" do
          lay_out(nvim: nil)
          human_splits_a_shell

          expect(tmux("show-options", "-pv", "-t", "#{session}:chat.2", "allow-set-title")).not_to eq("off")
        end
      end

      it "records both pane ids on the session, in tmux's own spelling of them" do
        lay_out(nvim: nil)

        # rubocop:disable-next Lint/InterpolationCheck
        ids = pane_rows('#{pane_id}')
        expect([session_option(described_class::Panes::CHAT), session_option(described_class::Panes::INPUT)])
          .to eq(ids)
      end

      describe "adopting a replacement input pane" do
        let(:up) do
          described_class.new(session:, socket:, state_path:, chat_command: "sleep 30", chat_preflight: no_preflight)
        end
        let(:chat_socket) { File.join(socket_tmpdir("lain-adopt"), "chat.sock") }

        def new_pane(target = "#{session}:chat")
          tmux("split-window", "-d", "-P", "-F", "\#{pane_id}", "-t", target, "sleep 30")
        end

        def adopt(pane) = described_class.adopt_input(pane, socket:)

        before do
          write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
          up.call
        end

        after { FileUtils.rm_rf(File.dirname(chat_socket)) }

        it "records the new pane in its own session and aims the floor hook at it" do
          tmux("kill-pane", "-t", session_option(described_class::Panes::INPUT))
          replacement = new_pane

          expect(adopt(replacement)).to be_nil
          expect(session_option(described_class::Panes::INPUT)).to eq(replacement)
          expect(seating_hook).to include("resize-pane -t #{replacement}")
        end

        it "leaves a live recorded pane alone" do
          recorded = session_option(described_class::Panes::INPUT)

          adopt(new_pane)

          expect(session_option(described_class::Panes::INPUT)).to eq(recorded)
        end

        it "records nothing in a session with no cockpit, and says why" do
          tmux("new-session", "-d", "-s", "bare", "sleep 30")

          expect(adopt(new_pane("bare"))).to match(/no cockpit.*bare/)
          expect(tmux("show-options", "-v", "-t", "bare", described_class::Panes::INPUT)).to eq("")
        end

        it "never touches an unrelated session named chat" do
          tmux("new-session", "-d", "-s", "chat", "sleep 30")
          tmux("kill-pane", "-t", session_option(described_class::Panes::INPUT))

          adopt(new_pane)

          expect(tmux("show-options", "-v", "-t", "chat", described_class::Panes::INPUT)).to eq("")
        end

        it "does not adopt, and names the socket it would wait on, when nothing listens" do
          reason = described_class.adopt_input("%1", chat_socket:)

          expect(reason).to include(chat_socket).and include("not adopted")
        end

        it "does not adopt when the socket path is too long to connect to" do
          long = File.join(File.dirname(chat_socket), "#{"a" * 200}.sock")

          expect(described_class.adopt_input("%1", chat_socket: long)).to include("not adopted")
        end

        it "goes on to adopt when a chat is listening" do
          server = UNIXServer.new(chat_socket)
          tmux("kill-pane", "-t", session_option(described_class::Panes::INPUT))
          pane = new_pane

          reason = described_class.adopt_input(pane, socket:, chat_socket:)

          expect([reason, session_option(described_class::Panes::INPUT)]).to eq([nil, pane])
        ensure
          server&.close
        end
      end

      it "leaves the cursor in the pane the human types at, not in the transcript" do
        lay_out(nvim: nil)

        # rubocop:disable-next Lint/InterpolationCheck
        expect(tmux("display-message", "-p", "-t", "#{session}:chat", '#{pane_id}'))
          .to eq(session_option(described_class::Panes::INPUT))
      end

      # The escalation this layout causes: the chat pane is no longer the
      # window's ACTIVE pane, so a corpse probe that names the window reads
      # the input pane instead -- and `lain up` then attaches to a dead chat
      # having quoted somebody else's screen. The chat's own line is the
      # discriminator: only a capture of the chat pane can contain it.
      it "hands back the CHAT pane's screen when it dies, though the input pane holds the focus" do
        write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

        chat_command = %(printf 'the chat pane refused\\n'; exit 1)

        expect do
          described_class.new(session:, socket:, state_path:, chat_command:,
                              chat_preflight: no_preflight).launch_plan(nested: false)
        end.to raise_error(described_class::ChatDied, /the chat pane refused/)
      end

      # A FLOOR: never under its rows, and tmux's own larger share when a
      # growth hands it one -- see the trade in {Up::Panes::SEAT_INPUT}.
      #
      # THE BLOCKER, against a live client rather than a client-less session:
      # tmux hands the window's rows out again on every attach and resize and
      # takes them off the bottom pane first, so before the layout hook a
      # 24-row terminal left this pane at ONE row with the HUD gone. Measured
      # then: 40 rows -> 1, 30 -> 1, 24 -> 1.
      #
      # A real pty, because `window-size latest` is what a real `tmux attach`
      # goes through and a `resize-window` does not reproduce it.
      it "never falls under its rows when a real client attaches, or whenever that client is resized" do
        lay_out(nvim: nil, input_command: "sleep 30")

        attached(60) do |client|
          expect(input_pane_height).to be >= 6
          [40, 24, 60, 24].each do |rows|
            client.winsize = [rows, 100]
            laid_out(rows)
            expect(input_pane_height).to be >= 6
          end
        end
      end

      # A FLOOR, not a fixed height. The hook fires on a deliberate
      # `resize-pane` too, so seating unconditionally made `prefix + arrow`
      # on this pane inert -- a human who asked for fifteen rows, or for
      # three, got six back. What the trade costs is in
      # {Up::Panes::SEAT_INPUT}'s comment: a pane already taller than its
      # seat is left where the human (or tmux) put it.
      it "leaves a human who wants a taller prompt alone, and restores one they shrank under the floor" do
        lay_out(nvim: nil, input_command: "sleep 30")
        pane = session_option(described_class::Panes::INPUT)

        attached(40) do
          tmux("resize-pane", "-t", pane, "-y", "15")
          laid_out(40)
          expect(input_pane_height).to eq(15)

          tmux("resize-pane", "-t", pane, "-y", "3")
          laid_out(40)
          expect(input_pane_height).to eq(6)
        end
      end

      # A session built before these hooks existed -- an upgrade with a
      # cockpit open, which is exactly when `lain up` is the command a human
      # reaches for. `keep_failed_pane` is re-asserted on reattach for this
      # reason and says so; the seating is the same argument, and the ids it
      # needs are the ones the session already records.
      it "arms the seating on a reattach, so a cockpit built before it existed is seated too" do
        lay_out(nvim: nil, input_command: "sleep 30")
        tmux("set-hook", "-u", "-t", session, "window-layout-changed")
        # `-w`, because tmux files this one on the WINDOW however it is
        # targeted: `show-hooks -t <session>` lists `client-attached` and not
        # this, which is a fact about where it lands rather than about scope
        # lain chose.
        expect(seating_hook).to be_empty

        described_class.new(session:, socket:, state_path:, chat_preflight: no_preflight).call

        expect(seating_hook).to include("resize-pane")
        attached(24) { expect(input_pane_height).to eq(6) }
      end

      # `remain-on-exit failed` REMOVES a pane that exits 0, and `lain up --
      # --help` is the reachable spelling of a chat that does. Measured before
      # the fix, five runs: four raised a raw `tmux split-window failed: can't
      # find pane` past the sentence {ChatDied} exists to write, and the fifth
      # attached the operator to a lone input pane waiting forever.
      it "reports a chat that exits CLEANLY as a death, quoting what it printed" do
        write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
        chat_command = %(printf 'usage: lain chat\n'; exit 0)

        expect do
          described_class.new(session:, socket:, state_path:, chat_command:, input_command: "sleep 30",
                              chat_preflight: no_preflight).launch_plan(nested: false)
        end.to raise_error(described_class::ChatDied, /exited 0.*usage: lain chat/m)
        expect(tmux("has-session", "-t", session)).not_to include("no server")
      end

      # A dead INPUT pane is said, not raised: the transcript is still worth
      # attaching to, and a chat reading its human from a pane reads no stdin
      # of its own, so nothing else would tell the human why their keyboard
      # does nothing.
      it "says the cockpit has no keyboard when the input pane dies, and attaches anyway" do
        write_state(cache_deadline: nil, fleet: [], inbox_count: 0)

        plan = described_class.new(session:, socket:, state_path:, chat_command: "sleep 30",
                                   input_command: %(printf 'the input pane refused\n'; exit 1),
                                   chat_preflight: no_preflight).launch_plan(nested: false)

        expect(plan.messages.first).to include("no keyboard").and include("the input pane refused")
        expect(plan.argv).to eq(["tmux", "-L", socket, "attach", "-t", "=#{session}:"])
      end

      # A reattach cannot build the cockpit, so it has to SAY the editor is
      # missing -- and this window has two panes, which is what the old
      # un-split probe called a cockpit.
      it "still warns that a chat over its input pane has no editor when --nvim reattaches" do
        lay_out(nvim: nil)

        report = described_class.new(session:, socket:, state_path:, nvim: "",
                                     chat_preflight: no_preflight).call

        expect(report.created).to be(false)
        expect(report.warnings.join).to include("already exists without the nvim pane")
      end

      # The editor is a pane lain NAMED, so a third pane the human made is not
      # mistaken for one -- the false negative both the old pane count and the
      # leftover reading had.
      it "warns on a --nvim reattach onto a window the human has split a shell into" do
        lay_out(nvim: nil)
        human_splits_a_shell

        report = described_class.new(session:, socket:, state_path:, nvim: "",
                                     chat_preflight: no_preflight).call

        expect(report.warnings.join).to include("already exists without the nvim pane")
      end
    end

    # The whole-cockpit AC against a live tmux AND a live nvim (:nvim-gated,
    # LAIN_NVIM=1): three panes, one shared editor socket string, one shared
    # input socket, and -- the escalation trigger's check -- one shared cwd,
    # asserted from tmux's own pane_current_path rather than assumed from
    # default-path behavior.
    describe "--nvim cockpit", :nvim do
      it "opens nvim, the chat and the input pane, sharing one editor socket, one rail and one cwd" do
        write_state(cache_deadline: nil, fleet: [], inbox_count: 0)
        socket_tmpdir do |runtime|
          socket_tmpdir do |project|
            paths = Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => runtime }))
            expected_socket = File.join(paths.runtime_dir, "nvim-#{paths.project_hash(project)}.sock")
            # The chat pane's command re-execs $PROGRAM_NAME (rspec here) and
            # dies quickly; remain-on-exit pins the dead pane so the two-pane
            # assertion cannot race its collapse. Server-wide (-g) is fine on
            # this scratch -L server, but it needs a session to exist first.
            system("tmux", "-L", socket, "new-session", "-d", "-s", "keeper", "-x", "80", "-y", "24")
            system("tmux", "-L", socket, "set-option", "-g", "remain-on-exit", "on")

            described_class.new(session:, socket:, state_path:, nvim: "", cwd: project, paths:,
                                chat_args: ["--no-journal"], chat_preflight: no_preflight).call

            # `#{...}` here is tmux's format-string syntax, not Ruby
            # interpolation -- single-quoted so it reaches tmux byte-for-byte.
            # rubocop:disable-next Lint/InterpolationCheck
            panes = tmux("list-panes", "-t", "#{session}:chat", "-F",
                         '#{pane_start_command}@@#{pane_current_path}@@#{pane_dead}').lines.map(&:strip)
            expect(panes.size).to eq(3)
            # The -1 limit is load-bearing: a dead pane reports an EMPTY
            # pane_current_path, and a default String#split drops that trailing
            # empty field -- which used to hand `.last` the pane's own command
            # string and File.realpath an Errno::ENOENT that read like a defect
            # in `up` rather than a pane that had simply exited.
            fields = panes.map { |pane| pane.split("@@", -1) }
            commands = fields.map(&:first)
            expect(commands.find { |cmd| cmd.include?("--listen") }).to include("nvim --listen #{expected_socket}")
            # One rail, named from both ends: the chat by the session's name
            # and the pane by the path that name derives in this project.
            expect(commands.find { |cmd| cmd.include?(" chat ") })
              .to include("chat --nvim #{expected_socket} --input socket:#{session} --no-journal")
            expect(commands.find { |cmd| cmd.include?(" input ") })
              .to include("input --socket #{Lain::CLI::InputSocket.path(cwd: project, name: session, paths:)}")
            # Still tmux's OWN pane_current_path, never what `up` was passed,
            # and asked of the EDITOR pane because it is the only one that can
            # answer honestly. The other two re-exec $PROGRAM_NAME -- rspec,
            # here -- which both dies and, while it lives, chdirs to the
            # SUITE's own project root, so their pane_current_path reports
            # lain's checkout rather than where tmux started them. Their `-c`
            # is pinned in the argv examples instead.
            editor = fields.find { |pane| pane.first.include?("--listen") }
            expect(editor.last).to eq("0")
            expect(File.realpath(editor[1])).to eq(File.realpath(project))
          end
        end
      end
    end
  end

  # Pure argv construction -- no shell-out at all, so unlike the other
  # groups this needs neither a real tmux binary nor a fake shell_out_factory.
  # `nested:` is a plain kwarg (never real ENV), so these never depend on
  # whether THIS process happens to be running inside tmux.
  describe "#attach_command" do
    it "attaches when the caller is not already inside a tmux client" do
      up = described_class.new(session: "lain", socket: nil, state_path: "/irrelevant")

      expect(up.attach_command(nested: false)).to eq(%w[tmux attach -t =lain:])
    end

    it "switch-clients instead of attaching when the caller is already inside tmux" do
      up = described_class.new(session: "lain", socket: nil, state_path: "/irrelevant")

      expect(up.attach_command(nested: true)).to eq(%w[tmux switch-client -t =lain:])
    end

    it "threads the socket flag through either verb" do
      up = described_class.new(session: "lain", socket: "lain-socket", state_path: "/irrelevant")

      expect(up.attach_command(nested: false)).to eq(%w[tmux -L lain-socket attach -t =lain:])
      expect(up.attach_command(nested: true)).to eq(%w[tmux -L lain-socket switch-client -t =lain:])
    end
  end

  describe "Report#announcement" do
    def report(created:)
      described_class::Report.new(name: "lain", kind: "tmux session", created:, warnings: [], state_path: "/s.json")
    end

    it "announces a fresh creation" do
      expect(report(created: true).announcement).to eq("created tmux session 'lain'")
    end

    it "announces reattaching to an already-running session" do
      expect(report(created: false).announcement).to eq("reattaching to 'lain'")
    end

    # The state feed moved to `$XDG_STATE_HOME/lain/status/<12 hex>/state.json`.
    # An operator used to find it with `ls .lain/`; now this line is the only
    # thing in the whole program that names it, and a HUD stuck on "lain: no
    # state yet" is undiagnosable without it.
    it "names the file the HUD polls, which nothing else in the program does" do
      expect(report(created: true).hud_line).to eq("HUD state: /s.json")
    end
  end

  # launch_plan's own composition rules (message order, argv branching) --
  # all pure/fake, no real tmux needed, mirroring "degrading loudly"'s style
  # so these run on every machine. Each example builds its OWN Up instance
  # per launch_plan call rather than reusing one across two calls: #call
  # (which launch_plan invokes internally) accumulates @warnings on the
  # instance, so calling it twice on one Up would double-count a warning --
  # a fresh instance per call sidesteps that entirely rather than relying on
  # it.
  describe "#launch_plan composition" do
    let(:state_path) { "/tmp/irrelevant-for-these-examples/state.json" }

    it "orders messages as warnings first, the announcement last" do
      # has-session must miss (nonzero) so #call actually creates -- the
      # announcement under test is "created", not "reattaching".
      tmux_only = ->(*args) { FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "") }
      no_nvim = Lain::CLI::Up::Binaries.new(path: "/fake/bin", filesystem: FakePathFiles.new([]))

      plan = described_class.new(session: "lain", state_path:, nvim: true, shell_out_factory: Tmux36[tmux_only],
                                 binaries: no_nvim).launch_plan(nested: false)

      expect(plan.messages).to eq(
        ["nvim not found on PATH -- opening the plain chat window instead of the cockpit " \
         "(install neovim for the editor pane, or pass --no-nvim to stop asking)",
         "HUD state: #{state_path}",
         "created tmux session 'lain'"]
      )
    end

    # The path is printed on EVERY launch, not only a degraded one: a HUD that
    # renders fine still leaves the operator with no way to find the file it is
    # rendering from.
    it "names the state file even when nothing is wrong" do
      always_ok = ->(*args) { FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "") }

      plan = described_class.new(session: "lain", state_path:,
                                 shell_out_factory: Tmux36[always_ok]).launch_plan(nested: false)

      expect(plan.messages).to eq(["HUD state: #{state_path}", "created tmux session 'lain'"])
    end

    it "branches the exec argv on nested:, independent of the warnings" do
      always_ok = ->(*_args) { FakeShellOut.new(0, "") }

      attach_plan = described_class.new(session: "lain", state_path:,
                                        shell_out_factory: Tmux36[always_ok]).launch_plan(nested: false)
      switch_plan = described_class.new(session: "lain", state_path:,
                                        shell_out_factory: Tmux36[always_ok]).launch_plan(nested: true)

      expect(attach_plan.argv).to eq(%w[tmux attach -t =lain:])
      expect(switch_plan.argv).to eq(%w[tmux switch-client -t =lain:])
    end
  end

  # `lain up` reads the same reap stamp chat does. The schedule is injected
  # with a recording spawner and a stated binary: the real one would spawn
  # the launching program, which under rspec is rspec.
  describe "the daily worktree reap" do
    around do |example|
      socket_tmpdir("lain-up-gc") do |dir|
        @dir = File.realpath(dir)
        example.run
      end
    end

    let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => File.join(@dir, "state") })) }
    let(:now) { Time.now }
    let(:spawned) { [] }
    let(:schedule) do
      Lain::CLI::GcSchedule.new(root: @dir, paths:, clock: -> { now }, program: "/opt/lain/exe/lain",
                                spawner: ->(argv, **options) { spawned << [argv, options] })
    end
    let(:tmux) { ->(*args, **) { FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "") } }

    def stamp_aged(hours)
      FileUtils.mkdir_p(File.dirname(schedule.stamp_path))
      File.write(schedule.stamp_path, "stamped\n")
      File.utime(now - (hours * 3600), now - (hours * 3600), schedule.stamp_path)
    end

    def up
      described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir,
                          shell_out_factory: Tmux36[tmux], gc_schedule: schedule)
    end

    it "spawns no gc process on a fresh stamp" do
      stamp_aged(2)

      up.call

      expect(spawned).to be_empty
    end

    it "spawns exactly one on a stale stamp" do
      stamp_aged(25)

      up.call

      expect(spawned.map { |argv, _options| argv.last(2) }).to eq([%w[worktrees gc]])
    end

    it "runs its improve schedule on every launch, beside the reap" do
      improve = instance_spy(Lain::CLI::ImproveSchedule)

      described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir,
                          shell_out_factory: Tmux36[tmux], gc_schedule: schedule, improve_schedule: improve).call

      expect(improve).to have_received(:call).once
    end

    it "says the improve line in its warnings, never in the inbox count" do
      line = "improve: 2 new suggestions for your lain setup (lain improvements)"

      report = described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir,
                                   shell_out_factory: Tmux36[tmux], gc_schedule: schedule,
                                   improve_notice: -> { line }).call

      expect(report.warnings).to include(line)
    end

    it "builds its improve schedule for the project its chat pane resolves too" do
      allow(Lain::CLI::ImproveSchedule).to receive(:for).and_call_original

      described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir,
                          shell_out_factory: Tmux36[tmux])

      expect(Lain::CLI::ImproveSchedule).to have_received(:for).with(cwd: @dir, paths: anything)
    end

    it "builds its schedule for the project its chat pane resolves, not the raw directory" do
      allow(Lain::CLI::GcSchedule).to receive(:for).and_call_original

      described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir,
                          shell_out_factory: Tmux36[tmux])

      expect(Lain::CLI::GcSchedule).to have_received(:for).with(cwd: @dir, paths: anything)
    end
  end

  describe "the hint at a session a reboot left open" do
    around do |example|
      socket_tmpdir("lain-up-unclosed") do |dir|
        @dir = File.realpath(dir)
        example.run
      end
    end

    let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => File.join(@dir, "state") })) }
    let(:existing) { false }
    let(:tmux) { ->(*args, **) { FakeShellOut.new(args[1] == "has-session" && !existing ? 1 : 0, "") } }
    let(:probe) { Lain::Liveness::Probe.new }
    let(:chat_args) { [] }
    let(:name) { "20260727T090000-111.ndjson" }
    let(:writer) { Lain::Liveness::Writer.current.with(start: "1") }

    def leave_open(writer:)
      context = Lain::Context.new(model: "recorded-model", max_tokens: 512, system: "be terse")
      header = Lain::SessionRecord.header(context:, toolset: Lain::Toolset.new([EchoTool.new]), writer:,
                                          sections: SessionSections.complete)
      FileUtils.mkdir_p(paths.filing_dir(root: @dir))
      File.write(File.join(paths.filing_dir(root: @dir), name), "#{JSON.generate(header)}\n")
    end

    def messages
      described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir, paths:,
                          shell_out_factory: Tmux36[tmux], chat_args:, chat_preflight: ->(_args) { [] },
                          gc_schedule: -> {})
                     .launch_plan(nested: false, env: { "HOME" => Dir.home }, probe:).messages
    end

    it "names the session and the command that resumes it" do
      leave_open(writer:)

      expect(messages).to include("last session #{name} was not closed: lain up -- --resume #{name}")
    end

    it "still names the session when the chat args only seed a first question" do
      leave_open(writer:)
      seeded = %w[--prompt hi]

      plan = described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir, paths:,
                                 shell_out_factory: Tmux36[tmux], chat_args: seeded, chat_preflight: ->(_args) { [] },
                                 gc_schedule: -> {})
                            .launch_plan(nested: false, env: { "HOME" => Dir.home }, probe:)

      expect(plan.messages).to include("last session #{name} was not closed: lain up -- --resume #{name}")
    end

    it "says nothing while the session's writer still runs" do
      leave_open(writer: Lain::Liveness::Writer.current)

      expect(messages.grep(/was not closed/)).to be_empty
    end

    it "says nothing when the chat args already pick a session" do
      leave_open(writer:)

      expect(described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir, paths:,
                                 shell_out_factory: Tmux36[tmux], chat_args: ["--resume", name],
                                 chat_preflight: ->(_args) { [] }, gc_schedule: -> {})
        .launch_plan(nested: false, env: { "HOME" => Dir.home }, probe:).messages.grep(/was not closed/)).to be_empty
    end

    it "still launches, with no hint, when HOME is unusable" do
      leave_open(writer:)

      plan = described_class.new(session: "lain", state_path: "/irrelevant/state.json", cwd: @dir, paths:,
                                 shell_out_factory: Tmux36[tmux], chat_args:, chat_preflight: ->(_args) { [] },
                                 gc_schedule: -> {})
                            .launch_plan(nested: false, env: { "HOME" => nil }, probe:)

      expect(plan.messages.grep(/was not closed/)).to be_empty
    end

    context "when the cockpit already exists" do
      let(:existing) { true }

      it "says nothing" do
        leave_open(writer:)

        expect(messages.grep(/was not closed/)).to be_empty
      end
    end
  end

  # The status feed, this HUD and the TTY prompt all default to the project's
  # `.lain/state.json`. Each used to carry its own literal; all three now name
  # the ONE locator, which is a THIRD object none of them owns -- so the
  # deliberate "the feed and `lain up` do not depend on each other's private
  # path helper" decision this file's comment records still holds.
  describe "the default state path" do
    # The locator is stubbed to answer a path it would never derive from the
    # working directory, so a default composed HERE cannot produce it -- which
    # is what makes this an assertion about delegation rather than about two
    # spellings of the same string.
    #
    # The double answers the two OTHER names the locator now owns because the
    # gc schedule's project walk asks every candidate directory for its config
    # file and its marker directory on the way past. They point nowhere, so the
    # walk finds nothing and this example stays about the feed.
    it "asks the ONE project locator for the HUD's state file rather than composing one" do
      elsewhere = "/tmp/the-locator-said-here/state.json"
      allow(Lain::ProjectDir).to receive(:new)
        .and_return(instance_double(Lain::ProjectDir, state_path: elsewhere,
                                                      config: "/tmp/the-locator-said-here/config.rb",
                                                      dir: "/tmp/the-locator-said-here/.lain"))
      calls = []
      spy = lambda do |*args|
        calls << args
        next FakeShellOut.new(0, "", "tmux 3.6") if args.include?("-V")

        FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
      end

      described_class.new(session: "lain", shell_out_factory: Tmux36[spy],
                          improve_notice: Lain::CLI::ImproveNotice::NONE).call

      expect(calls.find { |args| args.include?("status-right") }.last).to include("/tmp/the-locator-said-here/hud.txt")
    end
  end

  # {PaneCommand} used to be Up's own child, exercised only through this file
  # the way {Up::Cockpit}'s and {Up::Hud}'s still are -- but it has three
  # production callers outside `up.rb` (/fork's window, /btw's popup and
  # {FleetWindows}) besides Up's own two, so it was
  # promoted to a full sibling, `Lain::CLI::PaneCommand`, with its own file
  # and its own spec (`pane_command_spec.rb`). What stays here is only what
  # is genuinely about {Up}: that its default chat command and its cockpit's
  # split pane are built through the recipe at all.
  def pane_command_class = Lain::CLI::PaneCommand

  # `lain up -- ARGS` threads the trailing chat flags into the spawned
  # window's command. `chat` validates its own flags -- Up never parses
  # `chat_args`, only Shellwords-escapes each element, so these examples
  # assert on the composed STRING, never on flag semantics.
  describe "-- chat args pass-through" do
    let(:state_path) { "/tmp/irrelevant-for-these-examples/state.json" }

    # `respawn-pane`, not `new-session`: the window is opened bare so
    # remain-on-exit can be pinned before any command runs, and the chat
    # command lands in the pane a beat later. See Up#create_session.
    def capture_chat_pane_command(chat_args:)
      calls = []
      spy = lambda do |*args|
        calls << args
        next FakeShellOut.new(0, "", "tmux 3.6") if args.include?("-V")

        FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
      end

      described_class.new(session: "lain", state_path:, chat_args:,
                          shell_out_factory: Tmux36[spy]).call

      calls.find { |args| args.include?("respawn-pane") }.last
    end

    it "shell-escapes every chat arg onto the default chat command" do
      command = capture_chat_pane_command(chat_args: ["--model", "claude-fable-5", "--no-journal"])

      # The env preamble is {PaneCommand.call}'s own subject (pinned in
      # pane_command_spec.rb); what THIS pair is about is the argv tail, so
      # the prefix is delegated rather than duplicated -- the same way
      # btw_spec and fork_spec compare against the recipe.
      expect(command).to eq("#{pane_command_class.scrubs}#{pane_command_class.gem_exports}" \
                            "#{pane_command_class.runtime_exports}" \
                            "exec #{$PROGRAM_NAME} chat --input socket:lain --model claude-fable-5 --no-journal")
    end

    it "leaves the chat command untouched when no chat args are given" do
      command = capture_chat_pane_command(chat_args: [])

      expect(command).to eq("#{pane_command_class.scrubs}#{pane_command_class.gem_exports}" \
                            "#{pane_command_class.runtime_exports}" \
                            "exec #{$PROGRAM_NAME} chat --input socket:lain")
    end

    it "keeps a hostile chat arg inert -- it reaches chat as one literal argument, never shell syntax" do
      socket_tmpdir do |marker|
        hostile = "; touch #{marker}/pwned $(touch #{marker}/pwned2)"

        command = capture_chat_pane_command(chat_args: [hostile])
        Open3.capture3("sh", "-c", command)

        expect(Dir.children(marker)).to be_empty
      end
    end

    it "shell-escapes a hostile arg as a single Shellwords-escaped token" do
      hostile = "; rm -rf /"

      command = capture_chat_pane_command(chat_args: [hostile])

      expect(command).to end_with(Shellwords.escape(hostile))
    end
  end

  # A construction refusal reaches the operator's OWN terminal, before a
  # session exists to hide it. `lain up` asks `chat` whether it would refuse
  # by running it -- in a child process, with the same argv it would have put
  # in the pane -- and reads the exit status and stderr back.
  #
  # Why it cannot be answered any other way: `chat`'s flag surface is Thor's,
  # declared in exe/lain, and Up is forbidden to parse it (`Up
  # #default_chat_command`'s note -- "Up never parses or knows the flag
  # names"). So the check runs the flags' own owner and reports its verdict.
  # These examples therefore assert on the CALL Up makes and on what it does
  # with the answer; what the child then checks is chat_launch_spec's subject.
  describe "the provider key check" do
    let(:state_path) { "/tmp/irrelevant-for-these-examples/state.json" }

    def run_up(calls, key_held: false, chat_args: ["--provider", "ollama-cloud"], session_exists: false)
      spy = lambda do |*args|
        calls << args
        absent = args.include?("show-environment") && !key_held
        FakeShellOut.new((args[1] == "has-session" && !session_exists) || absent ? 1 : 0, "")
      end
      with_env("LAIN_PROVIDER" => nil) do
        described_class.new(session: "lain", state_path:, chat_args:,
                            shell_out_factory: Tmux36[spy]).call
      end
    end

    def warnings_for(chat_args, key: "sk-the-secret", provider_env: nil)
      with_env("OLLAMA_API_KEY" => key, "LAIN_PROVIDER" => provider_env) do
        spy = ->(*args) { FakeShellOut.new(args[1] == "has-session" || args.include?("show-environment") ? 1 : 0, "") }
        described_class.new(session: "lain", state_path:, chat_args:,
                            shell_out_factory: Tmux36[spy]).call.warnings
      end
    end

    it "reads the provider from LAIN_PROVIDER when no --provider is typed" do
      expect(warnings_for([], provider_env: "ollama-cloud").join).to include("OLLAMA_API_KEY")
    end

    it "strips the provider value the way EnvDefaults does" do
      expect(warnings_for([], provider_env: " ollama-cloud ").join).to include("OLLAMA_API_KEY")
    end

    it "reads the --provider=value spelling" do
      expect(warnings_for(["--provider=ollama-cloud"]).join).to include("OLLAMA_API_KEY")
    end

    it "treats a blank key in the shell as unset" do
      expect(warnings_for(["--provider", "ollama-cloud"], key: "  ")).to be_empty
    end

    it "neither warns nor asks the server when the shell lacks the key" do
      calls = []
      report = with_env("OLLAMA_API_KEY" => nil) { run_up(calls) }

      expect(report.warnings).to be_empty
      expect(calls).not_to include(a_collection_including("show-environment", "OLLAMA_API_KEY"))
    end

    it "asks nothing when reattaching, since no chat pane is spawned" do
      calls = []
      with_env("OLLAMA_API_KEY" => "sk-the-secret") { run_up(calls, session_exists: true) }

      expect(calls.flatten).not_to include("show-environment")
    end

    it "warns that the chat pane will not see OLLAMA_API_KEY, names the fix, and never the value" do
      calls = []
      report = with_env("OLLAMA_API_KEY" => "sk-the-secret") { run_up(calls, key_held: false) }

      expect(report.warnings.join).to include("OLLAMA_API_KEY", "tmux set-environment -g OLLAMA_API_KEY")
      expect(calls.flatten.join(" ")).not_to include("sk-the-secret")
      expect(report.warnings.join).not_to include("sk-the-secret")
    end

    it "says nothing when the server's global environment holds the key" do
      report = with_env("OLLAMA_API_KEY" => "sk-the-secret") { run_up([], key_held: true) }

      expect(report.warnings).to be_empty
    end

    it "asks nothing for a provider that needs no key" do
      calls = []
      run_up(calls, key_held: false, chat_args: ["--provider", "ollama"])

      expect(calls).not_to include(a_collection_including("show-environment", "OLLAMA_API_KEY"))
    end
  end

  describe "the chat pre-flight" do
    let(:state_path) { "/tmp/irrelevant-for-these-examples/state.json" }

    # One fake factory for both callees, told apart the way the subject tells
    # them apart: tmux is invoked as "tmux", the pre-flight as the launching
    # binary. `calls` is the example's own array so it survives a refusal --
    # what did NOT happen afterwards is half of what these examples assert.
    # `session_exists` drives the create-vs-reattach branch.
    def run_up(calls, chat_args: [], preflight: FakeShellOut.new(0, ""), session_exists: false, **keywords)
      spy = lambda do |*args|
        calls << args
        # Only the launching binary gets the example's answer; handing tmux a
        # refusal would prove the wrong thing.
        others = FakeShellOut.new(args[1] == "has-session" && !session_exists ? 1 : 0, "")
        args.first == $PROGRAM_NAME ? preflight : others
      end
      described_class.new(session: "lain", state_path:, chat_args:, shell_out_factory: Tmux36[spy],
                          **keywords).call
    end

    # By the BINARY, not by "the call that is not tmux".
    def preflight_call(calls) = calls.find { |args| args.first == $PROGRAM_NAME }

    # The raised object, for the examples that assert on the message rather
    # than on which call was or was not made.
    def refusal_from(answer, chat_args: [])
      run_up([], chat_args:, preflight: answer)
      raise "expected a ChatRefused"
    rescue Lain::CLI::Up::ChatRefused => e
      e
    end

    it "refuses in chat's own words, and no tmux session is created" do
      refusal = "ANTHROPIC_API_KEY is not set; --provider anthropic needs it to build a client\n"
      calls = []

      expect { run_up(calls, preflight: FakeShellOut.new(1, refusal)) }
        .to raise_error(Lain::CLI::Up::ChatRefused, refusal.strip)
      expect(calls.flatten).not_to include("new-session")
    end

    # The exe maps a Lain::Error to a Thor::Error, which prints the message
    # and nothing else -- so what the message carries IS what the operator
    # reads. A backtrace frame here would reach them verbatim.
    it "carries the refusal verbatim, with no backtrace frames" do
      thor_refusal = "ERROR: \"lain chat\" was called with arguments [\"--nosuchflag\"]\nUsage: \"lain chat\"\n"

      error = refusal_from(FakeShellOut.new(1, thor_refusal), chat_args: ["--nosuchflag"])

      expect(error.message).to eq(thor_refusal.strip)
      expect(error.message).not_to match(/\.rb:\d+:in/)
    end

    # The real pre-flight, shelling to this checkout's own exe: the child exits
    # at the pre-flight and leaves no chat behind. A project config that will
    # not load must refuse here, on the operator's terminal, and not in a pane.
    it "refuses in the config's own words when the project's config.rb will not load", :seam do
      socket_tmpdir("lain-up-config") do |dir|
        root = File.realpath(dir)
        FileUtils.mkdir_p(File.join(root, ".git"))
        with_env("XDG_STATE_HOME" => File.join(root, "state"), "HOME" => File.join(root, "home")) do
          write_config(root, "\nraise \"boom\"\n")
          spawned = Lain::CLI::Up::ChatPreflight.spawning(Lain::Shell::Out.public_method(:new), executable: lain_exe)
          real = Lain::CLI::Up::ChatPreflight.new(run: spawned, cwd: root)

          expect { real.call(["--epic", "demo", "--provider", "ollama", "--no-journal"]) }
            .to raise_error(Lain::CLI::Up::ChatRefused, /config\.rb:2/)
        end
      end
    end

    # The one message on this path that lain did not write. A refusal is a
    # line; a CRASHING child is a backtrace, and the acceptance criterion
    # promises the operator never reads a frame -- so the frames are dropped
    # rather than relayed, and what is left is capped, since this ends up on a
    # terminal.
    it "relays what the child said without its backtrace frames, and caps a runaway stderr" do
      crash = +"/x/y.rb:12:in 'boom': something broke (RuntimeError)\n" \
               "\tfrom /x/y.rb:30:in 'block in <main>'\n" \
               "\tfrom /x/y.rb:9:in 'Kernel#loop'\n" \
               "chat could not start\n"
      crash << ("noise\n" * 1_000_000) # ~6MB, the shape the review measured at 8

      error = refusal_from(FakeShellOut.new(1, crash))

      expect(error.message).not_to match(/:\d+:in /)
      expect(error.message).to include("chat could not start")
      expect(error.message.bytesize).to be <= described_class::ChatPreflight::MAX_BYTES
    end

    # The half that "drop the frames" gets wrong if it drops LINES: Ruby puts
    # the frame and the cause on the same first line
    # (`path:n:in 'method': MESSAGE (Class)`), so a line-wise filter hands the
    # operator "refused these arguments (exit 1)" about a chat that said
    # exactly what went wrong. The frame goes; the sentence stays.
    #
    # Driven off a REAL uncaught exception rather than a hand-typed one --
    # the format is Ruby's to change, and it has (the method label was
    # backtick-quoted before 3.4).
    it "keeps the cause on the line the frame shares with it" do
      _, crashed, = Open3.capture3(RbConfig.ruby, "-e", 'raise "boom from inside chat"')

      error = refusal_from(FakeShellOut.new(1, crashed))

      expect(error.message).to include("boom from inside chat")
      expect(error.message).not_to match(/:\d+:in /)
    end

    it "replaces bytes that are not valid UTF-8 rather than handing them to a terminal" do
      error = refusal_from(FakeShellOut.new(1, (+"bad \xC3\x28 byte").force_encoding(Encoding::BINARY)))

      expect(error.message.encoding).to eq(Encoding::UTF_8)
      expect(error.message).to be_valid_encoding
    end

    it "hands chat the argv it would have put in the pane, one element per argument" do
      hostile = "; rm -rf /"

      calls = []
      run_up(calls, chat_args: ["--model", "claude-fable-5", hostile])

      expect(preflight_call(calls).take(5)).to eq([$PROGRAM_NAME, "chat", "--model", "claude-fable-5", hostile])
    end

    # LAIN_PREFLIGHT is what stops the child opening a conversation, and the
    # timeout is what stops `lain up` hanging on a check.
    it "runs the child in the project's directory, in pre-flight mode, under a bounded wait" do
      calls = []
      run_up(calls, cwd: "/some/project")

      expect(preflight_call(calls).last)
        .to eq(cwd: "/some/project", environment: { Lain::CLI::ChatLaunch::PREFLIGHT_ENV => "1" },
               timeout: described_class::ChatPreflight::TIMEOUT)
    end

    it "passes environment:, cwd: and timeout: to the default Shell::Out factory" do
      calls = []
      allow(Lain::Shell::Out).to receive(:new) do |*args|
        calls << args
        next FakeShellOut.new(0, "", "tmux 3.6") if args.include?("-V")

        FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
      end

      described_class.new(session: "lain", state_path:, cwd: "/some/project").call

      expect(preflight_call(calls).last)
        .to eq(cwd: "/some/project", environment: { Lain::CLI::ChatLaunch::PREFLIGHT_ENV => "1" },
               timeout: described_class::ChatPreflight::TIMEOUT)
    end

    it "warns and opens anyway when the check outlives its timeout" do
      calls = []
      hung = lambda do |*args|
        calls << args
        raise Lain::Shell::Out::Timeout, "chat took too long" if args.first == $PROGRAM_NAME

        FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
      end

      report = described_class.new(session: "lain", state_path:, shell_out_factory: Tmux36[hung]).call

      expect(report.warnings.join).to include("chat took too long")
      expect(calls.flatten).to include("new-session")
    end

    it "creates the session and spawns the chat pane as before when chat accepts the argv" do
      calls = []
      report = run_up(calls, chat_args: ["--no-journal"])

      expect(calls.flatten).to include("new-session")
      expect(calls.find { |args| args.include?("respawn-pane") }.last)
        .to eq("#{pane_command_class.scrubs}#{pane_command_class.gem_exports}" \
               "#{pane_command_class.runtime_exports}" \
               "exec #{$PROGRAM_NAME} chat --input socket:lain --no-journal")
      expect(report.warnings).to be_empty
    end

    # Reattaching respawns nothing, so there is no launch to pre-empt -- and
    # a check that refused here would lock an operator out of a session that
    # is already running perfectly well.
    it "asks nothing when reattaching, since no chat pane is spawned" do
      calls = []
      run_up(calls, session_exists: true)

      expect(preflight_call(calls)).to be_nil
    end

    # Degraded is never silent, and it is never fatal either: a check that
    # cannot run is not a refusal, so the cockpit still opens.
    it "warns and opens anyway when the check itself cannot run" do
      calls = []
      cannot_run = lambda do |*args|
        calls << args
        raise Errno::ENOENT, "no such file or directory - lain" if args.first == $PROGRAM_NAME

        FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
      end

      report = described_class.new(session: "lain", state_path:,
                                   shell_out_factory: Tmux36[cannot_run]).call

      expect(report.warnings.join).to match(/pre-flight|preflight/i)
      expect(calls.flatten).to include("new-session")
    end

    # A child with NO exit status was signalled, which answers neither
    # question -- so it degrades with the rest rather than reading as a
    # refusal (or dying on `nil.zero?`, which is how it read before).
    it "warns and opens anyway when the child was killed before it could answer" do
      calls = []
      report = run_up(calls, preflight: FakeShellOut.new(nil, ""))

      expect(report.warnings.join).to include("killed before it could answer")
      expect(calls.flatten).to include("new-session")
    end

    # What `exe/lain up` wires in: chat run in a fork of the process that has
    # already loaded lain, so the check costs no second boot.
    describe "forked from the loaded process" do
      before { skip "this host cannot fork" unless Process.respond_to?(:fork) }

      let(:forked) { LainCLI::ChatPreflightFork.wiring.fetch(:preflight_run) }
      let(:calls) { [] }
      let(:tmux_spy) do
        lambda do |*args|
          calls << args
          FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
        end
      end

      def up_with(preflight, chat_args: [])
        described_class.new(session: "lain", state_path:, chat_args:, shell_out_factory: Tmux36[tmux_spy],
                            chat_preflight: preflight)
      end

      it "refuses a bad chat flag in the words `lain chat` prints, before any tmux session", :seam do
        _, printed, = Open3.capture3(lain_exe, "chat", "--nosuchflag")
        preflight = Lain::CLI::Up::ChatPreflight.new(run: forked, cwd: Dir.pwd)

        up = up_with(preflight, chat_args: ["--nosuchflag"])

        expect { up.call }.to raise_error(Lain::CLI::Up::ChatRefused) do |refusal|
          expect(printed).not_to be_empty
          expect(refusal.message).to eq(printed.strip)
        end
        expect(calls.flatten).not_to include("new-session")
      end

      # The marker is written by a wrapper that exists only in this loaded
      # image, so a chat that booted afresh could not write it; the at_exit
      # marker proves the child left by `exit!`.
      it "answers from a fork, booting no Ruby and running none of this process's at_exit hooks", :seam do
        socket_tmpdir("lain-up-fork") do |dir|
          answered_in = File.join(dir, "preflight-pid")
          marker = File.join(dir, "at-exit-ran")
          parent = Process.pid
          at_exit { File.write(marker, "") if Process.pid != parent && File.directory?(dir) }
          allow(Lain::CLI::ChatLaunch).to receive(:new).and_wrap_original do |new, *args, **keywords|
            new.call(*args, **keywords).tap do |launch|
              allow(launch).to receive(:preflight).and_wrap_original do |preflight, &notice|
                File.write(answered_in, Process.pid.to_s)
                preflight.call(&notice)
              end
            end
          end

          preflight_mode = { Lain::CLI::ChatLaunch::PREFLIGHT_ENV => "1" }
          answer = forked.call(%w[--provider ollama --no-journal], cwd: dir, timeout: 15, environment: preflight_mode)

          expect(answer.exitstatus).to eq(0)
          expect(answer.stdout + answer.stderr).to include("pre-flight only")
          answered_by = File.read(answered_in)
          expect(answered_by).to match(/\A\d+\z/)
          expect(answered_by).not_to eq(parent.to_s)
          expect(File).not_to exist(marker)
        end
      end

      it "kills a check that does not finish in time, and opens the cockpit with a warning saying so" do
        stub_const("Lain::CLI::Up::ChatPreflight::TIMEOUT", 0.5)
        socket_tmpdir("lain-up-hang") do |dir|
          pid_file = File.join(dir, "pid")
          unwound = File.join(dir, "unwound")
          hangs = LainCLI::ChatPreflightFork.new(starter: lambda do |_args|
            File.write(pid_file, Process.pid.to_s)
            sleep 60
          ensure
            File.write(unwound, "")
          end)

          report = up_with(Lain::CLI::Up::ChatPreflight.new(run: hangs, cwd: dir)).call

          expect(report.warnings.join).to include("did not finish")
          expect(calls.flatten).to include("new-session")
          expect { Process.kill(0, Integer(File.read(pid_file))) }.to raise_error(Errno::ESRCH)
          expect(File).to exist(unwound) # TERM unwound the child; a KILL would not have
        end
      end

      it "kills and reaps the check when lain up is interrupted part way" do
        socket_tmpdir("lain-up-interrupt") do |dir|
          pid_file = File.join(dir, "pid")
          hangs = LainCLI::ChatPreflightFork.new(starter: lambda do |_args|
            File.write("#{pid_file}.part", Process.pid.to_s)
            File.rename("#{pid_file}.part", pid_file)
            sleep 60
          end)
          check = Thread.new { hangs.call([], cwd: dir, environment: {}, timeout: 60) }
          check.report_on_exception = false
          started = wait_until(timeout: 10, reason: "the check to start") do
            File.exist?(pid_file) && File.read(pid_file)
          end
          child = Integer(started)

          check.raise(Interrupt)

          expect { check.join }.to raise_error(Interrupt)
          expect { Process.kill(0, child) }.to raise_error(Errno::ESRCH)
        ensure
          leftover(child)
        end
      end

      def leftover(pid)
        return unless pid

        Process.kill("KILL", pid)
        Process.wait(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end

      it "reports a check that a signal ended as killed, not as a refusal" do
        socket_tmpdir("lain-up-signalled") do |dir|
          terms_itself = LainCLI::ChatPreflightFork.new(starter: lambda do |_args|
            Process.kill("TERM", Process.pid)
            sleep 10
          end)

          warnings = Lain::CLI::Up::ChatPreflight.new(run: terms_itself, cwd: dir).call([])

          expect(warnings.join).to include("killed before it could answer")
        end
      end

      it "relays an error outside StandardError in its own words" do
        socket_tmpdir("lain-up-crash") do |dir|
          crash = ->(_args) { raise LoadError, "cannot load such file -- nowhere" }
          crashes = LainCLI::ChatPreflightFork.new(starter: crash)

          answer = crashes.call([], cwd: dir, environment: {}, timeout: 10)

          expect(answer.exitstatus).to eq(1)
          expect(answer.stderr).to include("cannot load such file -- nowhere")
        end
      end

      it "refuses in the config's own words when the project's config.rb will not load", :seam do
        socket_tmpdir("lain-up-config") do |dir|
          root = File.realpath(dir)
          FileUtils.mkdir_p(File.join(root, ".git"))
          with_env("XDG_STATE_HOME" => File.join(root, "state"), "HOME" => File.join(root, "home")) do
            write_config(root, "\nraise \"boom\"\n")
            check = Lain::CLI::Up::ChatPreflight.new(run: forked, cwd: root)

            expect { check.call(["--epic", "demo", "--provider", "ollama", "--no-journal"]) }
              .to raise_error(Lain::CLI::Up::ChatRefused, /config\.rb:2/)
          end
        end
      end

      # This process may have evaluated the same config.rb already, from another
      # directory and another environment; the pane's chat will evaluate it afresh.
      it "evaluates the project's config afresh in the pane's directory, as the spawned check does", :seam do
        socket_tmpdir("lain-up-cwd-config") do |dir|
          base = File.realpath(dir)
          root = File.join(base, "project")
          FileUtils.mkdir_p(File.join(root, ".git"))
          with_env("XDG_STATE_HOME" => File.join(base, "state"), "HOME" => File.join(base, "home")) do
            write_config(root, "raise \"evaluated in \#{Dir.pwd}\" unless Dir.pwd == #{root.dump}\n")
            expect do
              Lain::Config.load(root:, paths: Lain::Paths.new)
            end.to raise_error(Lain::Config::Refusal, /evaluated in/)
            spawned = Lain::CLI::Up::ChatPreflight.spawning(Lain::Shell::Out.public_method(:new), executable: lain_exe)
            args = %w[--provider ollama --no-journal]

            expect(Lain::CLI::Up::ChatPreflight.new(run: spawned, cwd: root).call(args)).to eq([])
            expect(Lain::CLI::Up::ChatPreflight.new(run: forked, cwd: root).call(args)).to eq([])
          end
        end
      end
    end
  end

  # The pre-flight above removes the refusals `up` can PREDICT; this
  # covers the ones it cannot -- a pathological login shell, an exec that
  # fails, a crash on the way up. All fake-factory, so the verdict `up` draws
  # from each tmux answer is visible on every machine; the live-tmux pair sits
  # in the real-server group above, where the banner it defeats is real.
  #
  # The check hangs off `#launch_plan`, never `#call`, and that is a decision:
  # `#call` builds a session and it BUILT one -- with a corpse in it, which is
  # what `remain-on-exit failed` is for. What the corpse changes is whether
  # attaching is the right next move, and "what the exe does after the session
  # exists" is exactly `#launch_plan`'s domain.
  describe "a chat pane that dies at once" do
    let(:state_path) { "/tmp/irrelevant-for-these-examples/state.json" }

    # Told apart by tmux VERB rather than by binary: the corpse probe is
    # `display-message`, its capture is `capture-pane`, and `has-session`
    # drives the create-vs-reattach branch. The pre-flight is stubbed out entirely -- the construction-refusal
    # group above is where it is exercised, and the real one would spawn rspec.
    # `input_dead` is nil rather than a status, on purpose: it keeps the
    # input pane's own health independent of the chat's `dead:`/`probe_exit:`
    # pair, so a test asking only after the chat never has to say what the
    # input pane was doing. Left nil, the input pane answers "exited nonzero
    # but still LISTED" -- {PaneCorpse#probe} reads that as tmux declining to
    # say rather than as a death, which is instant (no grace to wait out) and
    # writes nothing into any message, exactly like a pane nobody killed.
    def launch(calls, dead: "1 1", captured: "boom", probe_exit: 0, session_exists: false, raises: nil,
               listed: nil, input_dead: nil, **keywords)
      spy = lambda do |*a|
        calls << a and answer(a, dead:, captured:, probe_exit:, session_exists:, raises:,
                                 listed: listed || [chat_pane, input_pane], input_dead:)
      end
      described_class.new(session: "lain", state_path:, shell_out_factory: Tmux36[spy],
                          chat_preflight: ->(_args) { [] }, **keywords).launch_plan(nested: false)
    end

    # `new-session` and `split-window` answer with the id of the pane they
    # made, which is how the chat pane is told from the input pane below it --
    # and the input pane is the ACTIVE one, so a probe that still named the
    # window would read the wrong screen.
    def answer(args, dead:, captured:, probe_exit:, session_exists:, raises:, listed:, input_dead:)
      verb = args[1] == "-L" ? args[3] : args[1]
      raise Errno::EACCES, "tmux" if verb == raises

      case verb
      when "has-session" then FakeShellOut.new(session_exists ? 0 : 1, "")
      when "display-message" then display_message(args, dead:, probe_exit:, input_dead:)
      when "capture-pane" then FakeShellOut.new(0, "", captured)
      when "new-session" then FakeShellOut.new(0, "", chat_pane)
      when "split-window" then FakeShellOut.new(0, "", input_pane)
      # A real server always lists its panes, and the corpse reads that list
      # to tell a pane that EXITED from a probe that could not run.
      when "list-panes" then FakeShellOut.new(0, "", "#{listed.join("\n")}\n")
      else FakeShellOut.new(0, "")
      end
    end

    # The target, not the verb, is what tells the two probes apart: both ask
    # `display-message` with the same format string, so only the id in `-t`
    # says which pane's health this particular call is about.
    def display_message(args, dead:, probe_exit:, input_dead:)
      return FakeShellOut.new(probe_exit, "", dead) unless args.include?(input_pane)
      return FakeShellOut.new(1, "", "") if input_dead.nil?

      FakeShellOut.new(0, "", input_dead)
    end

    # A plain `lain up` puts the chat in the window's own pane and splits the
    # input pane off it, so these are the two ids tmux hands back, in order.
    def chat_pane = "%0"
    def input_pane = "%1"

    def corpse_error(**keywords)
      launch([], **keywords)
      raise "expected a ChatDied"
    rescue Lain::CLI::Up::ChatDied => e
      e
    end

    def capture_call(calls) = calls.find { |args| args.include?("capture-pane") }
    def probe_call(calls) = calls.find { |args| args.include?("display-message") }

    # A Lain::Error and nothing more exotic, because that is the entire
    # mechanism: exe/lain wraps the launch in `rescue Lain::Error => e; raise
    # Thor::Error, e.message`, so raising here both skips the unconditional
    # `Kernel.exec` below it and prints one clean line with no backtrace. No
    # "do not attach" flag to thread, and no edit to the exe.
    it "is a Lain::Error, which is what stops the exe's exec without a flag to thread" do
      expect(described_class::ChatDied.new("x")).to be_a(Lain::Error)
    end

    # The refusal used to stop at "there is nothing to attach to", which is
    # true for exactly one command: the session survives around the corpse, so
    # the very next `lain up` reports "reattaching to \'lain\'" and execs
    # straight into the dead pane -- no diagnostic, and tmux\'s banner eating
    # the first line again. Whatever else is done about that, the sentence has
    # to stop being false. So it names what survived and what a re-run will
    # actually do with it.
    it "names the session that survived and what a re-run of `lain up` will do with it" do
      error = corpse_error

      expect(error.message).to include("Session 'lain' survives")
        .and include("another `lain up` attaches").and include("tmux kill-session -t lain")
    end

    it "names the tmux socket in the remedy when lain up was given one" do
      error = corpse_error(socket: "qa")

      expect(error.message).to include("`tmux -L qa kill-session -t lain`")
    end

    it "refuses to attach, quoting what the pane held and the status it died of" do
      error = corpse_error(dead: "1 127", captured: "lain: command not found")

      expect(error.message).to include("lain: command not found").and include("127")
    end

    # `-S -` is the whole point: tmux's banner has already displaced the pane's
    # first line out of the visible region by the time anyone can read it.
    it "reads the pane's SCROLLBACK, not the visible region the banner has already eaten" do
      calls = []
      expect { launch(calls) }.to raise_error(described_class::ChatDied)

      expect(capture_call(calls)).to eq(["tmux", "capture-pane", "-p", "-S", "-", "-t", chat_pane])
    end

    # The two halves of {PaneCorpse#vanished}, which the build order made
    # unreachable in the happy case -- the chat pane is held with
    # `remain-on-exit on`, so it is never unlisted -- and which therefore has
    # to be held by unit examples rather than by a real-tmux race.
    #
    # A pane the SERVER no longer lists has exited and was not held: there is
    # no status left to read, but it is a death. Attaching to a cockpit with
    # no chat in it and saying nothing is what this closes.
    it "reads a chat pane the server no longer lists as a death, though the probe could not answer" do
      error = corpse_error(probe_exit: 1, listed: [input_pane])

      expect(error.message).to include("the chat pane died moments after")
    end

    # The dangerous inversion, and the reason the question is asked of the
    # pane LIST rather than of `has-session`: a probe that merely could not
    # run must stay "tmux would not say" and let the launch through. A
    # diagnostic that cannot tell must never close a cockpit that would
    # otherwise open.
    it "still attaches when the probe cannot answer but the server still lists the chat pane" do
      calls = []

      plan = launch(calls, probe_exit: 1)

      expect(plan.argv).to eq(%w[tmux attach -t =lain:])
    end

    # The window is no longer a name for the chat pane: tmux resolves a window
    # target to whichever pane is ACTIVE, and `lain up` leaves that the input
    # pane so the human can type. A probe still naming the window asks after
    # the wrong pane's health and captures the wrong pane's screen -- a live
    # input pane hides a dead chat outright.
    it "asks after the CHAT pane by id, never the window whose active pane is the input one" do
      calls = []
      expect { launch(calls) }.to raise_error(described_class::ChatDied)

      expect(probe_call(calls)).to eq(["tmux", "display-message", "-p", "-t", chat_pane,
                                       described_class::PaneCorpse::FORMAT])
      expect(calls).to include(["tmux", "select-pane", "-t", input_pane])
    end

    it "attaches as before when the pane is alive, having asked" do
      calls = []
      plan = launch(calls, dead: "0 ")

      expect(plan.argv).to eq(%w[tmux attach -t =lain:])
      expect(probe_call(calls)).not_to be_nil
    end

    # Reattaching respawns nothing, so there is no launch to judge -- and a
    # corpse from an EARLIER `lain up` is a thing the operator is entitled to
    # attach to and read. Refusing here would lock them out of their own
    # evidence. Same create-only rule the pre-flight follows.
    it "asks nothing when reattaching, and never refuses a corpse the operator came back for" do
      calls = []
      plan = launch(calls, session_exists: true)

      expect(probe_call(calls)).to be_nil
      expect(plan.argv).to eq(%w[tmux attach -t =lain:])
    end

    # `Tmux#run` turns only Errno::ENOENT into a named Lain error, so every
    # OTHER subprocess failure -- EACCES on the binary, EMFILE out of fork --
    # escapes as something exe/lain:924 does not rescue. That puts a full
    # backtrace on the operator's terminal AND kills a launch that would
    # otherwise have worked, which is this object's own rule inverted: a
    # diagnostic never fails `lain up`. The rescue is therefore on the
    # BEHAVIOUR (any failure to ask) rather than on one errno.
    it "launches anyway when the probe explodes with something other than a missing tmux" do
      calls = []
      plan = launch(calls, raises: "display-message")

      expect(plan.argv).to eq(%w[tmux attach -t =lain:])
      expect(capture_call(calls)).to be_nil
    end

    # The other half, and it fails the opposite way: the pane IS dead, so the
    # refusal is right and only the evidence is missing. Losing the capture
    # must not lose the refusal.
    it "still refuses, saying it could not read the screen, when the capture explodes" do
      error = corpse_error(dead: "1 9", raises: "capture-pane")

      expect(error.message).to include("9").and include("would not hand back")
    end

    it "launches unchecked rather than failing when the probe itself cannot answer" do
      calls = []
      plan = launch(calls, probe_exit: 1, dead: "")

      expect(plan.argv).to eq(%w[tmux attach -t =lain:])
      expect(capture_call(calls)).to be_nil
    end

    # A pane can die with nothing on screen -- an exec that failed silently, a
    # shell that exited. The status is then the only fact there is, and it is
    # more use than an empty message.
    it "names the exit status when the pane left nothing to read" do
      error = corpse_error(dead: "1 2", captured: "   \n\n  ")

      expect(error.message).to include("2").and include("nothing")
    end

    # tmux 2.6-2.8 has `pane_dead` but not `pane_dead_status`, so the death is
    # known and the number is not. The sentence has to survive saying so rather
    # than reading "the chat pane exited  moments after".
    it "still reports the death when tmux is too old to name the status" do
      error = corpse_error(dead: "1", captured: "the shell exited")

      expect(error.message).to include("the chat pane died moments after").and include("the shell exited")
    end

    # A pane is a fixed grid, so most of a capture is tmux padding rows it was
    # given -- measured end to end, twenty blank lines between the cause and
    # the dead-pane banner. They are tmux's, not the program's, and they would
    # also have been twenty of the line cap. One blank line survives, because
    # that one might be the program's own paragraph break.
    it "squeezes the blank rows tmux pads a pane with, keeping a paragraph break the program wrote" do
      error = corpse_error(captured: "cause\n\nwhy\n#{"\n" * 20}Pane is dead (status 1)\n")

      expect(error.message).to end_with("cause\n\nwhy\n\nPane is dead (status 1)")
    end

    it "caps a pane that scrolled, rather than spending a screenful of history on the terminal" do
      error = corpse_error(captured: "#{"noise\n" * 500}tail")

      expect(error.message.lines.size).to be <= described_class::PaneCorpse::MAX_LINES + 4
      expect(error.message.bytesize).to be <= described_class::PaneCorpse::MAX_BYTES + 500
    end

    # A pane is a terminal: it can hold any bytes at all, and this string is
    # about to be printed by the exe. Same treatment the pre-flight gives its
    # child's stderr, for the same reason.
    it "replaces bytes that are not valid UTF-8 rather than handing them to a terminal" do
      error = corpse_error(captured: (+"cause: \xC3\x28 here").force_encoding(Encoding::BINARY))

      expect(error.message).to include("cause: ?( here")
      expect(error.message).to be_valid_encoding
    end

    # The tax on the common case, pinned. The grace is counted from the moment
    # the pane was given its command, NOT from the moment the check starts, so
    # every tmux call `up` makes in between is time the healthy path does not
    # pay twice -- and a slow box, which is where the wait would hurt, spends
    # the grace on work rather than on sleeping. This bound is the worst case:
    # fakes make the intervening work free, so nothing has been deducted.
    #
    # `GRACE * 2` and not `GRACE + 0.5`: a 650ms ceiling on a 150ms guarantee
    # cannot see a 4x regression, which makes it decoration rather than a test.
    # This one fails the moment the wait doubles, and still leaves room for the
    # sleep cadence and a loaded box's scheduling.
    it "bounds what it costs a HEALTHY launch by the grace it states" do
      elapsed = monotonic { launch([], dead: "0 ") }

      expect(elapsed).to be < described_class::PaneCorpse::GRACE * 2
    end

    # The other half of "not a fixed wait", and the half that makes a FAILING
    # launch cost nothing: a pane already known to be dead ends the poll at
    # once rather than sleeping out a grace whose answer has already arrived.
    it "does not wait out the grace once the pane is known to be dead" do
      elapsed = monotonic { corpse_error }

      expect(elapsed).to be < described_class::PaneCorpse::GRACE / 2
    end

    def monotonic
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end

    # `raise ChatDied, died if died` used to run before the input pane was
    # ever asked, so the two deaths could never be reported together: an
    # operator who lost both panes at once heard only "so this did not
    # attach", with no word that the keyboard was gone too and every reason
    # left in the refusal to go looking for one.
    describe "when the input pane dies alongside the chat pane" do
      it "names the input pane's death too, so the operator hears about the keyboard as well" do
        error = corpse_error(input_dead: "1 1")

        expect(error.message).to include("the chat pane exited 1 moments after")
          .and include("no keyboard")
      end

      # Read literally: refusing to attach is exactly what "so this did not
      # attach" already covers, so the second sentence is additive, not a
      # replacement -- both consequences survive on the one raised error.
      it "keeps naming the chat's own death alongside the input pane's" do
        error = corpse_error(input_dead: "1 1")

        expect(error.message).to include("so this did not attach")
      end
    end

    # The mirror of the section above: an input pane that dies ALONE still
    # warns rather than refuses, unchanged from the single-corpse behaviour --
    # proven here against the fake factory rather than only against a real
    # tmux, now that probing the input pane no longer depends on the chat
    # pane being alive to reach it.
    it "still only warns, and still attaches, when the input pane alone dies" do
      calls = []
      plan = launch(calls, dead: "0 ", input_dead: "1 1")

      expect(plan.messages.first).to include("no keyboard")
      expect(plan.argv).to eq(%w[tmux attach -t =lain:])
    end

    # The clean end of the spectrum: neither pane died, so neither corpse has
    # anything to say, and the plan's messages are exactly what a launch with
    # no corpse in it has always produced.
    it "carries no corpse sentence at all when both panes live" do
      calls = []
      plan = launch(calls, dead: "0 ", input_dead: "0 ")

      expect(plan.messages).to eq(["HUD state: #{state_path}", "created tmux session 'lain'"])
    end

    # The two bounds above prove `Up` wires the REAL clock and that the whole
    # path stays inside the grace. They cannot say more than that, because a
    # wall-time assertion on a shared box has to leave slack. These say the
    # rest of it exactly, by driving `PaneCorpse` directly over the repo's
    # `clock:` seam: a probe COUNT is the precise statement of "it stops the
    # moment it knows", and it costs the suite nothing and never flakes.
    #
    # The clock advances by `tick` on every reading, INCLUDING the one
    # `.watching` takes to start the grace -- so `tick: GRACE` is a launch
    # whose intervening tmux work already outlasted the whole grace, and
    # `tick: GRACE / 4` is one with four readings' worth of it left.
    describe "the poll, counted rather than timed" do
      def poll(answers, tick:)
        calls = []
        now = 0.0
        corpse = described_class::PaneCorpse.watching(
          tmux: described_class::Tmux.new(socket: nil, shell_out_factory: answering(answers, calls)),
          target: "%0", session: "lain", noun: "chat", consequence: "so this did not attach",
          clock: -> { now += tick }
        )
        [corpse.call, calls.count { |args| args.include?("display-message") }]
      end

      # Each answer is one reading of `pane_dead`; the list running out means
      # "still alive", so a poll can be scripted by its first few answers alone.
      def answering(answers, calls)
        lambda do |*args|
          calls << args
          FakeShellOut.new(0, "", args.include?("capture-pane") ? "what it held" : (answers.shift || "0 "))
        end
      end

      def grace = described_class::PaneCorpse::GRACE

      # The short-circuit, exactly: a pane already known to be dead is asked
      # ONCE and the clock is never read again. Bounding this in wall time can
      # only say "fast"; this says "it did not poll".
      it "asks once and stops when the first answer is already a death" do
        verdict, probes = poll(["1 1"], tick: grace / 4)

        expect(probes).to eq(1)
        expect(verdict).to include("what it held")
      end

      # The other end of the same property, and the one that makes the grace
      # "counted from the spawn" rather than a fixed wait: a launch whose own
      # tmux work already spent the grace pays for no extra poll at all.
      it "asks once and gives up when the grace was already spent before the question" do
        verdict, probes = poll([], tick: grace)

        expect(probes).to eq(1)
        expect(verdict).to be_nil
      end

      it "keeps asking while the grace lasts, then answers that the pane is alive" do
        verdict, probes = poll([], tick: grace / 4)

        expect(probes).to eq(4)
        expect(verdict).to be_nil
      end

      # Death arriving mid-poll ends it there rather than at the deadline --
      # the case a real `respawn-pane` produces, since tmux reaps on its own
      # event loop a few milliseconds later.
      it "stops on the reading that finds the death, not on the deadline" do
        verdict, probes = poll(["0 ", "0 ", "1 5"], tick: grace / 4)

        expect(probes).to eq(3)
        expect(verdict).to include("exited 5")
      end
    end
  end

  # Covered indirectly by every nvim degrade example above, and directly
  # here, because the indirect coverage all runs through `Up` and so pins the
  # DECISIONS rather than the probe. The probe is where the one interesting
  # rule lives: a binary that is not installed is a degrade, never an error.
  describe "Binaries, the PATH probe the cockpit uses" do
    def binaries(*executables)
      described_class::Binaries.new(path: "/opt/bin:/usr/bin", filesystem: FakePathFiles.new(executables))
    end

    it "answers true when an executable of that name sits in a PATH directory" do
      expect(binaries("/usr/bin/nvim").present?("nvim")).to be true
    end

    # THE rule, and the reason this is an object rather than a line: `lain up`
    # must open a cockpit on a machine with no nvim at all.
    it "answers false rather than raising when the binary is not on PATH at all" do
      expect(binaries("/usr/bin/vim").present?("nvim")).to be false
    end

    it "answers false for a PATH that is empty" do
      empty = described_class::Binaries.new(path: "", filesystem: FakePathFiles.new(["nvim"]))

      expect(empty.present?("nvim")).to be false
    end

    it "spawns nothing, so a real directory named nvim on PATH is not a binary" do
      socket_tmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "nvim"))

        expect(described_class::Binaries.new(path: dir).present?("nvim")).to be false
      end
    end
  end

  # `lain up --nvim` splits the chat window into a cockpit -- one pane
  # `nvim --listen <socket>`, one pane `lain chat --nvim <socket> ...` -- with
  # the socket computed ONCE, in Ruby, and handed to both panes explicitly, so
  # agreement is by construction rather than by each side re-deriving it. All
  # fake-factory: command COMPOSITION runs on every machine; the live cockpit
  # example sits with the real-tmux group, :nvim-gated.
  describe "--nvim cockpit composition" do
    let(:state_path) { "/tmp/irrelevant-for-these-examples/state.json" }
    let(:cwd) { "/some/project" }

    # `binaries` marks a program present (the default) or absent (false) on a
    # fake PATH; tmux itself always answers, with has-session missing so #call creates.
    def cockpit_up(calls, nvim:, binaries: {}, chat_args: [], paths: Lain::Paths.new(env: SpecHome.env({})))
      on_path = binaries.fetch("nvim", true) ? ["/fake/bin/nvim"] : []
      spy = lambda do |*args|
        calls << args

        FakeShellOut.new(args.first == "tmux" && args[1] == "has-session" ? 1 : 0, "", made_pane(args))
      end
      path_probe = Lain::CLI::Up::Binaries.new(path: "/fake/bin", filesystem: FakePathFiles.new(on_path))
      described_class.new(session: "lain", state_path:, nvim:, cwd:, paths:, chat_args:, shell_out_factory: Tmux36[spy],
                          binaries: path_probe)
    end

    it "builds the editor pane for an nvim on PATH without ever running nvim" do
      calls = []

      cockpit_up(calls, nvim: "").call

      expect(calls).not_to include(%w[nvim --version])
      expect(calls.flatten.join(" ")).to include("--listen")
    end

    # tmux answers `-P -F '#{pane_id}'` with the id of the pane it has just
    # made, and every id `up` stores or targets is one of those answers -- so
    # a fake that returns nothing hands the argv under test a row of empty
    # strings and asserts nothing about which pane is which.
    def pane_ids = @pane_ids ||= %w[%0 %1 %2].each

    def made_pane(args)
      %w[new-session split-window].include?(args[1]) ? pane_ids.next : ""
    end

    def new_session_call(calls) = calls.find { |args| args.include?("new-session") }
    def split_calls(calls) = calls.select { |args| args.include?("split-window") }
    def split_call(calls) = split_calls(calls).first

    # The input pane is the LAST split in both shapes: the cockpit splits the
    # chat off nvim first, a `--no-nvim` window splits nothing else at all.
    def input_split_call(calls) = split_calls(calls).last

    # `new-session` opens the window BARE so remain-on-exit can be pinned
    # before anything runs in it (Up#create_session), so the first pane's
    # real command -- nvim's, or chat's when the cockpit degrades -- arrives on
    # the respawn. That is where every command assertion below reads it.
    def respawn_calls(calls) = calls.select { |args| args.include?("respawn-pane") }
    def first_pane_call(calls) = respawn_calls(calls).first

    # And the chat's command arrives on the LAST respawn in both shapes: the
    # cockpit respawns the editor first, and a plain window has only this one.
    # Every pane is split before any pane is given a command, so the `-h`
    # split that opens the chat pane carries none.
    def chat_pane_call(calls) = respawn_calls(calls).last

    it "derives the plugin's deterministic socket and threads it into both panes" do
      socket_tmpdir do |runtime|
        calls = []
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => runtime }))
        socket = File.join(paths.runtime_dir, "nvim-#{paths.project_hash(cwd)}.sock")

        cockpit_up(calls, nvim: "", paths:).call

        # The `-c` is a ternary, not `if … | … | endif` (nvim 0.12's `-c` takes
        # ONE Ex command and dies on E488 at the first `|`) and not `silent!`
        # (which swallows a real failure inside :LainStart -- how a layout that
        # never opened went unnoticed). Both were measured; see
        # `Up::Cockpit::LAIN_START`.
        tokens = Shellwords.split(first_pane_call(calls).last)
        loader_at = tokens.index { |token| token.start_with?("lua ") }
        expect(tokens[loader_at]).to include(paths.nvim_plugin_root)
        expect(tokens.values_at(*(0...tokens.size).to_a - [loader_at - 1, loader_at]))
          .to eq(["nvim", "--cmd", "set rtp+=#{paths.nvim_plugin_root}", "--listen", socket,
                  "-c", Lain::CLI::Up::Cockpit::NO_SWAPFILE,
                  "-c", Lain::CLI::Up::Cockpit::SCRATCH_BUFFER,
                  "-c", Lain::CLI::Up::Cockpit::LAIN_START])
        expect(loader_at).to be_between(tokens.index(Lain::CLI::Up::Cockpit::SCRATCH_BUFFER),
                                        tokens.index(Lain::CLI::Up::Cockpit::LAIN_START))
        expect(chat_pane_call(calls).last).to end_with("chat --nvim #{Shellwords.escape(socket)} --input socket:lain")
      end
    end

    # The bug this guards: the scratch buffer's name is a CONSTANT
    # (`SCRATCH_BUFFER`), so two cockpits on two different projects collide on
    # one swap path. The scratch buffer is DIRTY as soon as a view lands --
    # its steady state -- and that is exactly what trips nvim's E325 recovery
    # prompt on a second cockpit; it blocks the pane before it serves RPC, so
    # `lain://approval`/`:LainAnswer` are unreachable while the chat pane
    # looks healthy from outside. The fix has to be scoped to the buffer, not
    # the process: the neighbouring `annotate_spec.rb`'s editor `around` block
    # reaches for the process-wide `-n`/`set noswapfile` form, on purpose, for
    # its own unrelated reason -- a live demonstration of the shape this must
    # NOT copy, since that one would silently kill swap recovery for every
    # file a human later opens in the review tab.
    #
    # Presence alone is not the bug: `:file` is what CREATES the buffer's
    # swapfile, so a `setlocal noswapfile` placed AFTER `SCRATCH_BUFFER` in
    # the argv is too late -- the collision with a dirty peer has already
    # happened and nvim is blocked on "Press ENTER" before that `-c` is ever
    # reached. The property that actually decides this card is order, not
    # membership -- measured directly against a real nvim, `OLD -> NEW`
    # (flag after) still reproduces the collision, `OLD -> FIRST` (flag
    # before) does not.
    it "disables the swapfile for the scratch buffer before the buffer is opened, not for the whole process" do
      calls = []

      cockpit_up(calls, nvim: "").call

      tokens = Shellwords.split(first_pane_call(calls).last)
      expect(tokens.index(Lain::CLI::Up::Cockpit::NO_SWAPFILE))
        .to be < tokens.index(Lain::CLI::Up::Cockpit::SCRATCH_BUFFER)
    end

    # The other half of the same AC: the fix must not touch the name snacks'
    # guard reads for (see `SCRATCH_BUFFER`'s docstring) -- this is a live
    # re-check of that constant alongside the swapfile change, not a new rule.
    it "keeps the scratch buffer's name and scheme unchanged by the swapfile fix" do
      expect(Lain::CLI::Up::Cockpit::SCRATCH_BUFFER).to start_with("file ")
      expect(Lain::CLI::Up::Cockpit::SCRATCH_BUFFER).to include("lain-cockpit://")
      expect(Lain::CLI::Up::Cockpit::SCRATCH_BUFFER).not_to include("lain://")
    end

    # A dashboard plugin (snacks.nvim here, but alpha/dashboard-nvim/
    # mini.starter all do it) draws over exactly the empty unnamed buffer the
    # cockpit's nvim boots into, hiding the cockpit until the first view lands.
    # Naming the buffer is what trips snacks' own guard -- measured against
    # nvim 0.12.4, which bailed with reason "buffer has a name".
    it "names the startup buffer, so a user's dashboard plugin does not cover the cockpit" do
      socket_tmpdir do |runtime|
        calls = []

        cockpit_up(calls, nvim: "", paths: Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => runtime }))).call

        expect(first_pane_call(calls).last)
          .to include("-c #{Shellwords.escape(Lain::CLI::Up::Cockpit::SCRATCH_BUFFER)}")
      end
    end

    # NOT `lain://`-prefixed: init.lua's fallback scan collects every
    # `^lain://` buffer as layout-eligible, and this one is a placeholder the
    # runtime never created, so a matching name would offer the layout a buffer
    # that is not a view.
    it "keeps the scratch name out of the lain:// namespace the plugin scans" do
      expect(Lain::CLI::Up::Cockpit::SCRATCH_BUFFER).not_to include("lain://")
    end

    # The gem's own plugin/nvim ships the layout sugar this AC is about --
    # putting it on the pane's runtimepath is what makes :LainStart exist with
    # zero user config, and the `exists()` ternary (asserted above) is what
    # keeps a bare `nvim --listen` unharmed either way.
    # There was a refusal here for a socket that was really the swallowed first
    # chat flag: `--nvim` took an OPTIONAL value, so written last before `--`
    # Thor handed it "--provider" and the shared socket the cockpit exists to
    # establish silently was not there. `--nvim` is a valueless boolean now and
    # the socket has its own `--nvim-socket`, so nothing in that argv position
    # can be consumed -- the guard was retired with the ambiguity rather than
    # left inert, and `RSpec.describe LainCLI` below is where the replacement
    # coverage lives: it pins that `lain up --nvim /tmp/repo` keeps the PATH.

    it "puts the gem's plugin/nvim directory on the runtimepath, guarded ahead of --listen" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      expect(first_pane_call(calls).last)
        .to include("--cmd #{Shellwords.escape("set rtp+=#{Lain::Paths::NVIM_PLUGIN_ROOT}")} --listen")
    end

    # The degrade AC: a shipped plugin directory that cannot be located is a
    # runtimepath-sugar loss, not a cockpit failure -- the split still
    # happens (mirrors the missing-nvim-binary fallback's "never silent"
    # rule, but the fallback itself differs: THAT one drops to a single
    # pane, this one keeps both, skips --cmd, and adds a lua -c that reports
    # the missing plugin inside nvim).
    it "still opens the cockpit with a plain nvim pane, warning namedly, when the shipped plugin is missing" do
      calls = []
      missing_root = "/nonexistent/lain-plugin-nvim"
      paths = Lain::Paths.new(env: SpecHome.env({}), nvim_plugin_root: missing_root)

      report = cockpit_up(calls, nvim: "", paths:).call

      expect(first_pane_call(calls).last).not_to include("--cmd")
      expect(first_pane_call(calls).last).to include("--listen")
      expect(first_pane_call(calls).last).to include(":LainStart").and include(missing_root)
      expect(split_call(calls)).not_to be_nil
      expect(report.warnings.join).to include(missing_root)
    end

    it "creates the derived socket's directory, private to the user, so nvim --listen can bind" do
      socket_tmpdir do |runtime|
        calls = []
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => runtime }))

        cockpit_up(calls, nvim: "", paths:).call

        dir = paths.runtime_dir
        expect(File.directory?(dir)).to be(true)
        expect(File.stat(dir).mode & 0o777).to eq(0o700)
      end
    end

    it "hands an explicit --nvim SOCKET to both panes untouched" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      expect(first_pane_call(calls).last).to include("--listen /x/explicit.sock")
      expect(chat_pane_call(calls).last).to include("chat --nvim /x/explicit.sock")
    end

    it "orders the chat pane's flags as the cockpit's own first, then the -- passthrough args" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock", chat_args: ["--model", "claude-fable-5"]).call

      expect(chat_pane_call(calls).last)
        .to end_with("chat --nvim /x/explicit.sock --input socket:lain --model claude-fable-5")
    end

    # Which is the whole of why `--input` goes ahead of the passthrough args:
    # Thor takes the LAST spelling of a flag, so an operator who named their
    # own socket past the `--` is answered rather than overridden -- and a
    # cockpit whose chat is listening somewhere else is a thing they asked
    # for, not a thing `up` has to prevent.
    it "leaves an operator's own --input in charge, since it arrives after the derived one" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock", chat_args: ["--input", "socket:mine"]).call

      expect(chat_pane_call(calls).last).to end_with("--input socket:lain --input socket:mine")
    end

    # The escalation trigger's same-cwd guarantee: both panes are pinned to
    # the SAME directory with tmux's own -c, never left to default-path
    # inheritance -- the socket hash and the panes' cwd cannot diverge.
    it "pins both panes to the same cwd via -c" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      # Three calls now carry the directory, not two: the window is opened
      # bare and then respawned into, so the -c has to survive BOTH halves of
      # the first pane's creation or the pane lands in the server's cwd.
      expect(new_session_call(calls).each_cons(2)).to include(["-c", cwd])
      expect(first_pane_call(calls).each_cons(2)).to include(["-c", cwd])
      expect(split_call(calls).each_cons(2)).to include(["-c", cwd])
    end

    # The editor degrades; the human's own pane does not. A missing nvim
    # costs the cockpit its left-hand side and nothing else, so the one split
    # left is the input pane's.
    it "degrades to the chat over its input pane, warning namedly, when nvim is missing" do
      calls = []

      report = cockpit_up(calls, nvim: "", binaries: { "nvim" => false }).call

      expect(split_calls(calls).size).to eq(1)
      expect(input_split_call(calls).last).to include("input --socket ")
      expect(first_pane_call(calls).last).not_to include("--nvim")
      expect(first_pane_call(calls).last).to include("chat")
      expect(report.warnings.join).to include("nvim not found on PATH")
    end

    it "splits the input pane off the CHAT pane, six rows tall, so the editor keeps its own" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      expect(input_split_call(calls)[0..-2])
        .to eq(["tmux", "split-window", "-v", "-l", "6", "-t", "%1", "-c", cwd, "-P", "-F", described_class::PANE_ID])
    end

    # The two halves of one rail, written before either process exists. The
    # chat is told the NAME and derives the path where it runs; the pane is
    # told the path outright, because it has no project of its own to derive
    # one from.
    it "names one input socket in both pane commands: the chat's --input and the pane's --socket" do
      socket_tmpdir do |runtime|
        calls = []
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => runtime }))

        cockpit_up(calls, nvim: "/x/explicit.sock", paths:).call

        expect(chat_pane_call(calls).last).to include("--input socket:lain")
        expect(input_split_call(calls).last)
          .to end_with("input --socket #{Lain::CLI::InputSocket.path(cwd:, name: "lain", paths:)}")
      end
    end

    it "leaves the human in the pane they type at, not in the transcript above it" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      expect(calls).to include(["tmux", "select-pane", "-t", "%2"])
    end

    # What a reattach reads instead of counting panes -- a chat over its input
    # pane is two panes and so is half a cockpit, so the count answers
    # nothing. The ids are tmux's own, from each pane's `-P -F`.
    it "records the chat, input and editor pane ids on the session" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      expect(calls).to include(["tmux", "set-option", "-t", "=lain:", "@lain_chat_pane", "%1"])
        .and include(["tmux", "set-option", "-t", "=lain:", "@lain_input_pane", "%2"])
        .and include(["tmux", "set-option", "-t", "=lain:", "@lain_editor_pane", "%0"])
    end

    # A window lain built with no editor says so, rather than saying nothing:
    # an unset option is how a session lain never touched answers, and the two
    # must not be the same answer.
    it "records the ABSENCE of an editor when there is none, rather than leaving the option unset" do
      calls = []

      cockpit_up(calls, nvim: "", binaries: { "nvim" => false }).call

      expect(calls).to include(["tmux", "set-option", "-t", "=lain:", "@lain_editor_pane",
                                described_class::Panes::NO_EDITOR])
    end

    # tmux hands a window's rows out afresh on every attach and resize, off
    # the BOTTOM pane first, so `split-window -l` buys the input pane six rows
    # only until somebody looks at the cockpit. The hook is what makes the
    # height a rule instead of an opening offer -- and `window-layout-changed`
    # is the one event that fires AFTER the new geometry is in place.
    it "arms the session to give the input pane its rows back whenever the layout settles" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      seated = format(described_class::Panes::SEAT_INPUT, input: "%2", rows: described_class::INPUT_PANE_HEIGHT,
                                                          too_short: described_class::SEATED_WINDOW_HEIGHT - 1)

      expect(calls).to include(["tmux", "set-hook", "-t", "=lain:", "window-layout-changed", seated])
    end

    # The guard is the degrade: a window too short to seat both panes is left
    # to tmux rather than squeezed, and the rule is stated in the hook itself
    # rather than discovered by a human on a short terminal.
    it "asks for the rows only while the window can seat both panes" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      hook = calls.find { |args| args.include?("window-layout-changed") }.last
      expect(hook).to include("resize-pane -t %2 -y 6")
      # Both halves of the condition, in the arithmetic tmux's own comparison
      # operators cannot do: the window must be taller than the tallest one
      # that cannot seat both, and the pane must be UNDER its seat -- which is
      # what keeps the hook a floor rather than a fixed height.
      # tmux's own format syntax, not Ruby interpolation.
      # rubocop:disable-next Lint/InterpolationCheck
      expect(hook).to include('e|-:12,#{window_height}').and include('e|-:#{pane_height},6')
      expect(described_class::SEATED_WINDOW_HEIGHT).to eq(13)
    end

    # `remain-on-exit failed` REMOVES a pane that exits 0, so a chat that
    # exited cleanly during start-up left nothing to quote. Held on ANY exit
    # while `lain up` is deciding, handed back to the window's own rule the
    # moment a human attaches, so an ordinary `/exit` still closes the pane.
    it "holds the chat pane's screen on any exit until a human attaches" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      expect(calls).to include(["tmux", "set-option", "-p", "-t", "%1", "remain-on-exit", "on"])
        .and include(["tmux", "set-hook", "-t", "=lain:", "client-attached",
                      format(described_class::Panes::RELEASE_CHAT, chat: "%1")])
    end

    # The race this closes: the input pane splits off the CHAT pane, and a
    # pane that exits 0 is removed -- so a chat given its command first could
    # be gone before the split, taking the session with it (measured four
    # times in five) or leaving a cockpit with no chat and no warning. A
    # login shell cannot vanish in between.
    it "splits every pane before any pane is given a command" do
      calls = []

      cockpit_up(calls, nvim: "/x/explicit.sock").call

      building = %w[split-window respawn-pane]
      verbs = calls.filter_map { |args| args[1] if building.include?(args[1]) }
      expect(verbs).to eq(%w[split-window split-window respawn-pane respawn-pane])
    end

    def pane_option_names
      panes = described_class::Panes
      [panes::CHAT, panes::INPUT, panes::EDITOR]
    end

    # A panel fix: reattaching with --nvim cannot build the cockpit (the
    # session is already there), and a window with no EDITOR pane in it means
    # the request is being ignored -- degraded is never silent, so it warns
    # namedly.
    #
    # `recorded` is what the session's three `@lain_*_pane` options answer, in
    # chat/input/editor order, and `pane_ids` is what its window holds. The
    # editor is a pane lain NAMED, never "whatever is left over": the pane
    # count stopped being able to answer (a chat over its input pane is two
    # panes, exactly like the old cockpit) and so did the leftovers, since a
    # human who splits a shell into the window has not installed an editor.
    def reattaching_up(calls, pane_ids:, recorded: %w[%0 %1 %2], paths: Lain::Paths.new(env: SpecHome.env({})))
      # `recorded: []` is a session lain never built: no option is set, so
      # tmux answers the probe nonzero rather than with an empty value.
      options = pane_option_names.zip(recorded).to_h.compact
      spy = lambda do |*args|
        calls << args
        # has-session hits (the session already exists); the other two are
        # the probes the reattach path reads.
        FakeShellOut.new(args[1] == "show-options" && !options.key?(args.last) ? 1 : 0, "",
                         args[1] == "list-panes" ? pane_ids.join("\n") : options.fetch(args.last, ""))
      end
      described_class.new(session: "lain", state_path:, nvim: "", cwd:,
                          paths:, shell_out_factory: Tmux36[spy])
    end

    it "leaves an already-running session alone, warning that a window of lain's own has no editor" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%0 %1], recorded: ["%0", "%1", ""]).call

      expect(report.created).to be(false)
      expect(new_session_call(calls)).to be_nil
      expect(first_pane_call(calls)).to be_nil
      expect(split_calls(calls)).to be_empty
      expect(report.warnings.join).to include("already exists without the nvim pane")
    end

    # A window lain never built records no ids, so there is nothing to call an
    # editor -- and guessing that its one pane is one would leave a `--nvim`
    # request silently unmet, which is the whole failure this warning exists
    # for.
    it "warns about a window lain did not build, which records no pane ids at all" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%7], recorded: []).call

      expect(report.warnings.join).to include("already exists without the nvim pane")
    end

    it "does not warn on reattach when the editor pane it recorded is still in the window" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%0 %1 %2], recorded: %w[%1 %2 %0]).call

      expect(report.created).to be(false)
      expect(report.warnings).to be_empty
    end

    # The false negative the leftover-pane reading had, and the reason the
    # editor is a pane lain NAMES: a human who splits a shell into a plain
    # chat window has not installed an editor, and a `--nvim` reattach that
    # went silent there is the "degraded is never silent" failure the warning
    # exists for.
    it "warns though the window holds a THIRD pane, when that pane is not the editor lain recorded" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%0 %1 %9], recorded: ["%0", "%1", ""]).call

      expect(report.warnings.join).to include("already exists without the nvim pane")
    end

    # The other half: an editor recorded but no longer there. The human killed
    # the nvim pane, and `lain up --nvim` cannot put it back on a reattach, so
    # it has to say so.
    it "warns when the editor it recorded has gone from the window" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%1 %2], recorded: %w[%1 %2 %0]).call

      expect(report.warnings.join).to include("already exists without the nvim pane")
    end

    it "warns that the chat has ended when the chat pane it recorded has gone from the window" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%1 %2], recorded: %w[%0 %1 %2]).call

      expect(report.warnings.join).to include("chat has ended").and include("tmux kill-session -t lain")
    end

    it "does not say the chat has ended when the chat pane it recorded is still live" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%0 %1 %2]).call

      expect(report.warnings.join).not_to include("chat has ended")
    end

    it "does not say the chat has ended for a session that records no pane ids" do
      calls = []

      report = reattaching_up(calls, pane_ids: %w[%7], recorded: []).call

      expect(report.warnings.join).not_to include("chat has ended")
    end

    # The upgrade path, at the argv: a reattach builds no pane and so has no
    # id of its own, and reads the two it needs back out of the session.
    it "arms both session hooks on a reattach, from the pane ids the session records" do
      calls = []

      reattaching_up(calls, pane_ids: %w[%0 %1 %2], recorded: %w[%1 %2 %0]).call

      expect(calls).to include(["tmux", "set-hook", "-t", "=lain:", "client-attached",
                                format(described_class::Panes::RELEASE_CHAT, chat: "%1")])
      expect(calls.find { |args| args.include?("window-layout-changed") }.last).to include("-t %2")
    end

    # A window lain never built records no ids, so there is nothing to arm --
    # and a hook naming an empty pane would be a tmux error on every layout
    # change rather than a missing nicety.
    it "arms nothing on a reattach into a session that records no pane ids" do
      calls = []

      reattaching_up(calls, pane_ids: %w[%7], recorded: []).call

      expect(calls.select { |args| args.include?("set-hook") }).to be_empty
    end

    # An escalation trigger: the plugin-root probe must be create-path only --
    # a reattach that finds the cockpit already there must stay silent even
    # when the shipped plugin cannot be located, because #call never rebuilds
    # the pane commands on that path.
    it "stays silent on reattach even when the shipped plugin is missing" do
      calls = []
      paths = Lain::Paths.new(env: SpecHome.env({}), nvim_plugin_root: "/nonexistent/lain-plugin-nvim")

      report = reattaching_up(calls, pane_ids: %w[%0 %1 %2], recorded: %w[%1 %2 %0], paths:).call

      expect(report.created).to be(false)
      expect(report.warnings).to be_empty
    end
  end

  # The HUD's own job, driven straight through `sh` rather than through a tmux
  # server, so it is pinned on every machine rather than only on one that also
  # has tmux. What the job DOES is read one field: StatusFeed publishes the line
  # already rendered, and every segment of it is pinned in
  # spec/lain/status_feed/reading_spec.rb -- so what is left to prove here is
  # that this renderer prints what a real feed wrote, and says so honestly when
  # there is nothing to print.
  describe "Hud, printing the line the state feed published" do
    around do |example|
      socket_tmpdir { |dir| @state_dir = dir and example.run }
    end

    let(:state_path) { File.join(@state_dir, "state.json") }

    def job = Lain::CLI::Up::Hud.new(state_path:).status_right

    # A REAL StatusFeed at the very path the job is handed -- real JSON, real
    # emoji, a real atomic publish. This is what replaced the byte-for-byte
    # comparison against the jq filter the shipped plugin script embedded: the
    # two renderers agree because there is one line and both print it, and that
    # is checkable end to end rather than by diffing two program texts.
    it "prints the line a real StatusFeed published" do
      now = Time.utc(2026, 9, 13, 12, 0, 0)
      feed = Lain::StatusFeed.new(path: state_path, clock: -> { now })
      feed << Lain::Ext::Event.new(kind: :spawn, payload_digest: "blake3:spawn-a", from: "parent", to: nil)

      expect(eval_status_job(job)).to eq(feed.state["hud"].strip)
      expect(eval_status_job(job)).to eq("\u2744 agents 1 · inbox 0")
    end

    # The never-blank contract, at both of the two ways there is nothing to
    # print: no file at all (the ordinary fresh `up` window, before the first
    # publish) and a file from a lain too old to publish the field.
    it "says so in words rather than blanking, when there is no line to print" do
      expect(eval_status_job(job)).to eq("lain: no state yet")

      File.write(File.join(@state_dir, "hud.txt"), "")

      expect(eval_status_job(job)).to eq("lain: no state yet")
    end

    it "cats hud.txt beside the state file, with no JSON extraction of the state line" do
      expect(job).to include("cat #{File.join(@state_dir, "hud.txt")}")
      expect(job).not_to include("sed -n")
    end

    it "reads a state directory whose name the shell would split or run" do
      dir = File.join(@state_dir, "it's a; home")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "hud.txt"), "lain \u00b7 idle")
      hud = Lain::CLI::Up::Hud.new(state_path: File.join(dir, "state.json"), interval: 1)

      expect(eval_status_job(hud.status_right)).to eq("lain \u00b7 idle")
    end

    # A client attached on a PTY, so the server really runs the job and draws the line. The
    # text is awaited, never timed: the budget only bounds a failure.
    def with_attached_client(&block)
      skip("tmux not found on PATH") unless tmux_present?
      socket = "lain-spec-hud-#{Process.pid}-#{object_id}-#{(@hud_sockets ||= []).size}"
      @hud_sockets << socket
      run = ->(*args) { Open3.capture2("tmux", "-L", socket, *args).first.strip }
      run.call("new-session", "-d", "-s", "hud", "-x", "120", "-y", "10")
      { "status-interval" => "1", "status-right-length" => "100", "status-right" => job }
        .each { |name, value| run.call("set-option", "-t", "hud", name, value) }
      reader, writer, pid = PTY.spawn({ "TERM" => "xterm-256color" }, "tmux", "-L", socket, "attach-session", "-t",
                                      "hud")
      reader.winsize = [10, 120]
      yield(reader)
    ensure
      detach(reader, writer, pid, socket)
    end

    def detach(reader, writer, pid, socket)
      (Process.kill("KILL", pid) and Process.wait(pid)) if pid
      [reader, writer].compact.each(&:close)
      system("tmux", "-L", socket, "kill-server", out: File::NULL, err: File::NULL)
    end

    def screen_has?(reader, text, seen)
      seen << reader.read_nonblock(65_536)
      seen.join.include?(text.b)
    rescue IO::WaitReadable
      seen.join.include?(text.b)
    rescue Errno::EIO
      false
    end

    it "shows the status line the job prints on a real attached tmux client" do
      File.write(File.join(@state_dir, "hud.txt"), "lain · idle")
      seen = []

      with_attached_client do |reader|
        wait_until(timeout: 15, reason: "the status line drawing lain · idle") do
          screen_has?(reader, "lain · idle", seen)
        end
      end

      expect(seen.join).to include("lain · idle".b)
    end

    # A server just told to die still owns its socket for a moment, and a new-session sent
    # to it fails silently, leaving the client attached to nothing.
    it "gives every attached client a tmux server of its own" do
      2.times { with_attached_client { nil } }

      expect(@hud_sockets.uniq.size).to eq(2)
    end

    # cat passes raw bytes, so what keeps these inert is that the job's OUTPUT is never run as a
    # command. The payloads come straight from the file, bypassing the feed's own stripping.
    it "runs nothing a hud.txt payload names, drawn by a real attached client" do
      marker = File.join(@state_dir, "ran")
      payloads = ["a\e[31mb", "x#(touch #{marker}-1)y", "x#[fg=red]y", "q\"'z", "back\\slash",
                  "x$(touch #{marker}-2)y"]
      payloads.each_with_index do |payload, index|
        File.write(File.join(@state_dir, "hud.txt"), "BEGIN#{index} #{payload} END#{index}")
        seen = []
        with_attached_client do |reader|
          wait_until(timeout: 15, reason: "the status line drawing payload #{index}") do
            screen_has?(reader, "BEGIN#{index}", seen)
          end
        end
      end

      expect(Dir.glob("#{marker}*")).to be_empty
    end
  end

  describe "Hud, with a review count beside the state" do
    around do |example|
      socket_tmpdir { |dir| @state_dir = dir and example.run }
    end

    let(:state_path) { File.join(@state_dir, "state.json") }
    let(:reviews_path) { File.join(@state_dir, "reviews.json") }

    def job = Lain::CLI::Up::Hud.new(state_path:, reviews_path:).status_right

    before { File.write(File.join(@state_dir, "hud.txt"), "❄ agents 0 · inbox 0 ") }

    it "shows the segment once, after the state's line" do
      File.write(reviews_path, JSON.generate("hud" => "reviews 7+2", "stale" => false))

      expect(eval_status_job(job)).to eq("❄ agents 0 · inbox 0 · reviews 7+2")
    end

    it "prints what it printed before when there is no reviews file" do
      expect(eval_status_job(job)).to eq("❄ agents 0 · inbox 0")
    end

    it "marks a stale count" do
      File.write(reviews_path, JSON.generate("hud" => "reviews 7+2", "stale" => true))

      expect(eval_status_job(job)).to eq("❄ agents 0 · inbox 0 · reviews 7+2?")
    end

    it "drops a hud that is not a count, and keeps the job free of shell variables" do
      File.write(reviews_path, JSON.generate("hud" => "reviews 1\e[31m#(id)", "stale" => false))

      expect(eval_status_job(job)).to eq("❄ agents 0 · inbox 0")
      expect(job).not_to include("$")
    end

    it "prints no segment for any hud that is not reviews, digits and an optional +digits" do
      ["reviews 7#[fg=red]", "reviews 7\n", "reviews +", "reviews 7++", "reviews 7+", "reviews", "rv 7",
       "reviews #{"9" * 100_000}a"].each do |text|
        File.write(reviews_path, JSON.generate("hud" => text, "stale" => false))

        expect(eval_status_job(job)).to eq("❄ agents 0 · inbox 0")
      end
    end

    it "marks a stale count whatever the key order" do
      File.write(reviews_path, '{"stale":true,"hud":"reviews 7+2"}')

      expect(eval_status_job(job)).to eq("❄ agents 0 · inbox 0 · reviews 7+2?")
    end

    it "still says there is no state when only the reviews file exists" do
      FileUtils.rm_f(File.join(@state_dir, "hud.txt"))
      File.write(reviews_path, JSON.generate("hud" => "reviews 7", "stale" => false))

      expect(eval_status_job(job)).to eq("lain: no state yet")
    end
  end

  describe "the cockpit's status line" do
    it "reads the review counts file beside the state, and creates no directory for it" do
      socket_tmpdir do |dir|
        calls = []
        spy = ->(*args) { calls << args and FakeShellOut.new(0, "") }
        paths = Lain::Paths.new(env: { "HOME" => dir, "XDG_STATE_HOME" => File.join(dir, "state") })

        described_class.new(state_path: File.join(dir, "state.json"), shell_out_factory: Tmux36[spy],
                            paths:, improve_notice: Lain::CLI::ImproveNotice::NONE).call

        expect(calls.find { |args| args.include?("status-right") }.last)
          .to include(File.join(dir, "state", "lain", "reviews.json"))
        expect(Dir.exist?(File.join(dir, "state"))).to be(false)
      end
    end
  end

  describe "degrading loudly" do
    let(:state_path) { "/tmp/irrelevant-for-these-examples/state.json" }

    it "fails with a named Lain::Error, not a backtrace, when there is no tmux binary" do
      no_tmux = ->(*_args) { raise Errno::ENOENT, "no such file or directory - tmux" }

      expect { described_class.new(state_path:, shell_out_factory: no_tmux).call }
        .to raise_error(Lain::CLI::Up::TmuxUnavailable, /tmux/)
    end

    it "fails with a named Lain::Error, not a backtrace, when tmux cannot spawn a server" do
      # has-session behaves exactly as it would for a genuinely absent
      # session (nonzero, no error) -- the failure has to come from
      # new-session itself actually failing, not from that expected miss.
      broken = lambda do |*args|
        case args[1]
        when "has-session" then FakeShellOut.new(1, "")
        when "new-session" then FakeShellOut.new(1, "error connecting to /no/such/socket")
        else FakeShellOut.new(0, "")
        end
      end

      expect { described_class.new(state_path:, shell_out_factory: Tmux36[broken]).call }
        .to raise_error(Lain::CLI::Up::TmuxUnavailable, %r{no/such/socket})
    end

    describe "the tmux version gate" do
      def versioned(banner, calls = [], failing: nil)
        lambda do |*args|
          calls << args
          next FakeShellOut.new(0, "", banner) if args.include?("-V")
          next FakeShellOut.new(0, "", "%1") if args.include?("show-options")
          next FakeShellOut.new(0, "", "%1") if args.include?("show-options")
          next FakeShellOut.new(1, "invalid option: #{failing}") if failing && args.include?(failing)

          FakeShellOut.new(args.include?("has-session") ? 1 : 0, "")
        end
      end

      it "refuses tmux 3.4 before building anything, naming the found and the required version" do
        calls = []

        expect { described_class.new(state_path:, shell_out_factory: versioned("tmux 3.4", calls)).call }
          .to raise_error(Lain::CLI::Up::TmuxUnavailable, /3\.4.*3\.5/m)

        expect(calls.flatten & %w[new-session set-option split-window]).to be_empty
      end

      where(:banner) do
        [
          ["tmux 3.5"],
          ["tmux 3.5a"],
          ["tmux 3.6"],
          ["tmux 3.10"],
          ["tmux 4.0"],
          ["tmux next-3.6"],
          ["tmux next-3.7"]
        ]
      end
      with_them do
        it "starts on that banner" do
          calls = []

          described_class.new(state_path:, shell_out_factory: versioned(banner, calls)).call

          expect(calls.flatten).to include("new-session")
        end
      end

      where(:banner) { [["tmux 3.4a"], ["tmux 2.9"], ["tmux next-3.4"], ["tmux next-3.5"]] }
      with_them do
        it "refuses that banner" do
          expect { described_class.new(state_path:, shell_out_factory: versioned(banner)).call }
            .to raise_error(Lain::CLI::Up::TmuxUnavailable, /needs tmux 3\.5/)
        end
      end

      where(:banner) { [[""], ["tmux"], ["tmux wibble"], ["tmux master"], ["tmux openbsd-7.4"]] }
      with_them do
        it "refuses that unreadable banner rather than assuming it is new enough" do
          expect { described_class.new(state_path:, shell_out_factory: versioned(banner)).call }
            .to raise_error(Lain::CLI::Up::TmuxUnavailable, /cannot read the tmux version/)
        end
      end

      it "says what it read when the banner is not one it knows" do
        expect { described_class.new(state_path:, shell_out_factory: versioned("tmux openbsd-7.4")).call }
          .to raise_error(Lain::CLI::Up::TmuxUnavailable, /"tmux openbsd-7\.4".*"tmux N\.M" or "tmux next-N\.M"/)
      end

      it "reports tmux's own words when the version probe exits nonzero" do
        failing = ->(*args) { args.include?("-V") ? FakeShellOut.new(1, "boom\n") : FakeShellOut.new(0, "") }

        expect { described_class.new(state_path:, shell_out_factory: failing).call }
          .to raise_error(Lain::CLI::Up::TmuxUnavailable, /-V failed: boom/)
      end

      it "reports a missing tmux when the version probe cannot start" do
        absent = ->(*) { raise Errno::ENOENT, "tmux" }

        expect { described_class.new(state_path:, shell_out_factory: absent).call }
          .to raise_error(Lain::CLI::Up::TmuxUnavailable, /tmux not found on PATH/)
      end

      it "gives the version probe a bound, and refuses with TmuxUnavailable when it hangs" do
        seen = []
        hung = lambda do |*args, **options|
          seen << options
          raise Lain::Shell::Out::Timeout, "timed out after 10s: tmux -V" if args.include?("-V")

          FakeShellOut.new(0, "")
        end

        expect { described_class.new(state_path:, shell_out_factory: hung).call }
          .to raise_error(Lain::CLI::Up::TmuxUnavailable, /timed out/)
        expect(seen.first).to include(timeout: 10)
      end

      it "still raises when allow-set-title cannot be set on a new enough tmux" do
        factory = versioned("tmux 3.6", failing: "allow-set-title")

        expect { described_class.new(state_path:, shell_out_factory: factory).call }
          .to raise_error(Lain::CLI::Up::TmuxUnavailable, /allow-set-title/)
      end

      it "still raises when allow-rename cannot be set on a new enough tmux" do
        factory = versioned("tmux 3.6", failing: "allow-rename")

        expect { described_class.new(state_path:, shell_out_factory: factory).call }
          .to raise_error(Lain::CLI::Up::TmuxUnavailable, /allow-rename/)
      end
    end

    # The jq probe is gone with the filter: the status job needs no optional
    # binary, so there is no degraded HUD left to warn about. What survives is
    # the claim that mattered -- the option value names the state file and no
    # program that could be missing from a box.
    it "writes a status-right that names the state file and depends on no optional binary" do
      calls = []
      spy = ->(*args) { calls << args and FakeShellOut.new(0, "") }

      jq_named_path = "/tmp/state-home-a8tnjq/state.json"
      report = described_class.new(state_path: jq_named_path, shell_out_factory: Tmux36[spy]).call

      expect(report.warnings).to be_empty
      expect(calls).not_to include(%w[jq --version])
      status_right_value = calls.find { |args| args.include?("status-right") }.last
      hud_named_path = "/tmp/state-home-a8tnjq/hud.txt"
      expect(status_right_value).to include(hud_named_path)
      expect(status_right_value.gsub(hud_named_path, "")).not_to match(/\bjq\b/)
    end
  end
end

# `lain up [PATH]` opens a project OTHER than the shell's own directory.
#
# The failure these examples exist for is a PARTIAL one, which is what makes it
# hard to see by inspection. `up` names a directory in three places -- both
# panes' tmux `-c`, the nvim socket's hash, and the HUD's `.lain/state.json` --
# and two of them read a value no PATH argument could change. A cockpit sitting
# in the project the user named, beside a status bar reading the shell's, looks
# like a stale HUD rather than like the wrong project.
#
# `.from_options` is the flag -> contract translator, not a constructor a
# caller parameterises, so it has no `shell_out_factory` seam. The spy goes on
# what {Lain::CLI::Up#initialize}'s default reaches for instead:
# `Lain::Shell::Out.public_method(:new)` is resolved per construction, so a
# stub installed here IS the factory the Up ends up holding. That keeps these
# examples driving the real translation rather than a hand-built Up, which
# would prove nothing about the argument that produced it.
RSpec.describe Lain::CLI::Up, "opening a PATH" do
  # The `up` flags at their exe defaults, so an example varies only its PATH.
  def up_options(**overrides) = { session: "lain", socket: nil, nvim: true, nvim_socket: nil }.merge(overrides)

  def tmux_calls(path:, **overrides)
    calls = []
    allow(Lain::Shell::Out).to receive(:new) do |*args|
      calls << args
      next FakeShellOut.new(0, "", "tmux 3.6") if args.include?("-V")

      FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
    end
    described_class.from_options(up_options(**overrides), chat_args: [], path:).call
    calls
  end

  def new_session_call(calls) = calls.find { |args| args.include?("new-session") }
  def split_calls(calls) = calls.select { |args| args.include?("split-window") }
  def split_call(calls) = split_calls(calls).first

  # The input pane is the LAST split in both shapes -- see the cockpit
  # composition group's own helper of this name.
  def input_split_call(calls) = split_calls(calls).last
  def status_right_call(calls) = calls.find { |args| args.include?("status-right") }

  # The first pane's COMMAND arrives on the respawn, not on the new-session
  # that opens the window bare -- see Up#create_session. Its `-c` is asserted
  # through #new_session_call above, which still carries the window's own.
  # The chat's arrives on the LAST respawn: every pane is split before any
  # pane is given a command, so the `-h` split carries only the `-c` pin.
  def first_pane_call(calls) = calls.find { |args| args.include?("respawn-pane") }
  def chat_pane_call(calls) = calls.reverse.find { |args| args.include?("respawn-pane") }

  # `-c DIR` reaches tmux as two ADJACENT argv elements, so the pair is what
  # gets asserted -- `include("-c").and include(dir)` would pass on an argv
  # that carried the directory somewhere else entirely.
  def pinned_dirs(call) = call.each_cons(2).filter_map { |flag, dir| dir if flag == "-c" }

  # A temp directory with its symlinks ALREADY resolved, so `File.expand_path`
  # (what the subject does, lexically) and `File.realpath` (what a fixture
  # would otherwise be spelled with) cannot disagree. They agree by accident on
  # a box where `/tmp` is a real directory and stop agreeing wherever `TMPDIR`
  # resolves through a link -- and every example here would then redden for a
  # reason that has nothing to do with the subject.
  def scratch_dir(&block) = socket_tmpdir { |dir| yield(File.realpath(dir)) }

  it "pins every cockpit pane to a relative PATH, expanded against the shell's directory" do
    scratch_dir do |dir|
      services = File.join(dir, "repo", "services")
      FileUtils.mkdir_p(services)

      calls = Dir.chdir(dir) { tmux_calls(path: "repo/services") }

      expect(pinned_dirs(new_session_call(calls))).to eq([services])
      expect(split_calls(calls).map { |call| pinned_dirs(call) }).to eq([[services], [services]])
    end
  end

  # The HUD half of the same value. The chat pane publishes its state file from
  # its OWN cwd (StatusFeed#default_path), so a status bar reading the shell's
  # project polls a path nothing writes -- and since the feed moved to
  # `$XDG_STATE_HOME/lain/status/<project>/state.json` there is no file at that
  # path at all, so it renders as a HUD that never leaves "no state yet".
  #
  # Asserted through the PROJECT HASH rather than through {Lain::ProjectDir}:
  # a fixture that asks the locator for the expected path would pass whatever
  # the locator answered, including the shell's.
  it "points the HUD at the PATH's own project, not the shell's" do
    scratch_dir do |dir|
      repo = File.join(dir, "repo")
      FileUtils.mkdir_p(repo)

      calls = Dir.chdir(dir) { tmux_calls(path: repo) }

      expect(status_right_call(calls).last).to include("#{Digest::SHA256.hexdigest(repo)[0, 12]}/hud.txt")
      expect(status_right_call(calls).last).not_to include(Digest::SHA256.hexdigest(dir)[0, 12])
    end
  end

  # --no-nvim opens its chat through a different tmux invocation, which is why
  # it needs its own example: the cockpit's `-c`s were already there and this
  # window's was not, so it would have inherited the tmux SERVER's directory
  # -- whatever project happened to start the server. The editor is what
  # `--no-nvim` drops; the input pane under the chat stays, and is pinned to
  # the same PATH.
  it "pins the plain --no-nvim window and its input pane to the PATH, not to tmux's default-path" do
    scratch_dir do |dir|
      calls = tmux_calls(path: dir, nvim: false)

      expect(split_calls(calls).size).to eq(1)
      expect(input_split_call(calls).last).to include("input --socket ")
      expect(pinned_dirs(new_session_call(calls))).to eq([dir])
      expect(pinned_dirs(input_split_call(calls))).to eq([dir])
    end
  end

  it "derives a different nvim socket per PATH, since the socket is keyed on the directory" do
    scratch_dir do |runtime|
      scratch_dir do |one|
        scratch_dir do |two|
          sockets = with_env("XDG_RUNTIME_DIR" => runtime) do
            [one, two].map { |dir| first_pane_call(tmux_calls(path: dir)).last[/--listen (\S+)/, 1] }
          end

          expect(sockets).to all(start_with(runtime))
          expect(sockets.uniq.size).to eq(2)
        end
      end
    end
  end

  # An explicit socket is used verbatim, whichever flag spelled it: Cockpit
  # takes a resolved `option`, so moving the socket off `--nvim` onto
  # `--nvim-socket` changed the exe and nothing below it.
  it "hands --nvim-socket to both panes verbatim, alongside a PATH" do
    scratch_dir do |dir|
      calls = tmux_calls(path: dir, nvim_socket: "/x/explicit.sock")

      expect(first_pane_call(calls).last).to include("--listen /x/explicit.sock")
      expect(chat_pane_call(calls).last).to include("chat --nvim /x/explicit.sock")
      expect(pinned_dirs(split_call(calls))).to eq([dir])
    end
  end

  it "keeps two --nvim-socket launches on the sockets they named, not on one derived pair" do
    scratch_dir do |dir|
      sockets = %w[/x/one.sock /x/two.sock].map do |sock|
        first_pane_call(tmux_calls(path: dir, nvim_socket: sock)).last[/--listen (\S+)/, 1]
      end

      expect(sockets).to eq(%w[/x/one.sock /x/two.sock])
    end
  end

  # An EMPTY --nvim-socket is Cockpit's derive sentinel, which was true by
  # accident and is now the stated rule: an empty shell variable expands to
  # nothing, and "an empty flag means no flag" is what `--root` already does.
  it "reads an empty --nvim-socket as no flag, deriving the per-project socket" do
    scratch_dir do |runtime|
      scratch_dir do |dir|
        socket = with_env("XDG_RUNTIME_DIR" => runtime) do
          first_pane_call(tmux_calls(path: dir, nvim_socket: ""))
        end.last[/--listen (\S+)/, 1]

        expect(socket).to start_with(runtime)
      end
    end
  end

  # Thor answers a BARE `--nvim-socket` with the flag's own name, so the socket
  # would be a relative file called `nvim_socket` in whichever pane read it
  # first -- and the editor and chat would never meet. Refused as "not
  # absolute", which is the rule the socket needs anyway rather than a
  # comparison against the flag's name.
  it "refuses a relative --nvim-socket, which is what a bare one degenerates into" do
    scratch_dir do |dir|
      expect { tmux_calls(path: dir, nvim_socket: "nvim_socket") }
        .to raise_error(Lain::CLI::Up::Cockpit::UnusableSocket, /nvim_socket.*absolute/m)
    end
  end

  it "takes the pre-flight runner from the exe, and none of Up's other collaborators" do
    expect { described_class.from_options(up_options, chat_args: [], shell_out_factory: ->(*) {}) }
      .to raise_error(ArgumentError, /shell_out_factory/)
  end

  it "refuses --nvim-socket together with --no-nvim, naming both rather than dropping one" do
    expect { described_class.from_options(up_options(nvim: false, nvim_socket: "/x.sock"), chat_args: []) }
      .to raise_error(Lain::CLI::Up::Flags::SocketWithoutCockpit, /--no-nvim.*--nvim-socket/m)
  end

  it "leaves the shell's own directory in charge when no PATH is given" do
    scratch_dir do |dir|
      calls = Dir.chdir(dir) { tmux_calls(path: nil) }

      expect(pinned_dirs(new_session_call(calls))).to eq([dir])
    end
  end

  # The refusal lands before an Up exists at all, which is the strongest form
  # of "no tmux session is created": there is nothing holding a shell_out
  # factory to make one with.
  it "refuses a PATH that is a regular file, by name, before it builds anything that could reach tmux" do
    Tempfile.create("lain-up-not-a-directory") do |file|
      expect(described_class).not_to receive(:new)

      expect { described_class.from_options(up_options, chat_args: [], path: file.path) }
        .to raise_error(Lain::CLI::Up::Workdir::NotADirectory, /#{Regexp.escape(file.path)}/)
    end
  end

  it "refuses a PATH that does not exist rather than creating it or falling back to the shell" do
    scratch_dir do |dir|
      missing = File.join(dir, "no-such-project")

      expect { described_class.from_options(up_options, chat_args: [], path: missing) }
        .to raise_error(Lain::CLI::Up::Workdir::NotADirectory, /#{Regexp.escape(missing)}/)
      expect(File.exist?(missing)).to be(false)
    end
  end

  it "names --create in the refusal of a missing PATH" do
    scratch_dir do |dir|
      expect { described_class.from_options(up_options, chat_args: [], path: File.join(dir, "nope")) }
        .to raise_error(Lain::CLI::Up::Workdir::NotADirectory, /--create/)
    end
  end

  it "creates a missing PATH with --create and opens the cockpit there" do
    scratch_dir do |dir|
      fresh = File.join(dir, "frugirl")
      calls = tmux_calls(path: fresh, create: true)

      expect(File.directory?(fresh)).to be(true)
      expect(pinned_dirs(new_session_call(calls))).to eq([fresh])
    end
  end

  it "leaves an existing PATH alone under --create" do
    scratch_dir do |dir|
      marker = File.join(dir, "keep")
      File.write(marker, "x")

      tmux_calls(path: dir, create: true)

      expect(File.read(marker)).to eq("x")
    end
  end

  it "refuses --create when the parent is missing, naming the parent, and creates nothing" do
    scratch_dir do |dir|
      parent = File.join(dir, "absent")
      target = File.join(parent, "b")

      expect { described_class.from_options(up_options(create: true), chat_args: [], path: target) }
        .to raise_error(Lain::CLI::Up::Workdir::MissingParent, /#{Regexp.escape(parent)}/)
      expect(File.exist?(parent)).to be(false)
    end
  end

  it "refuses a dangling symlink under --create as not a directory, not a raw EEXIST" do
    scratch_dir do |dir|
      link = File.join(dir, "dangling")
      File.symlink(File.join(dir, "gone"), link)

      expect { described_class.from_options(up_options(create: true), chat_args: [], path: link) }
        .to raise_error(Lain::CLI::Up::Workdir::NotADirectory, /dangling/)
    end
  end

  it "still refuses a regular file under --create" do
    Tempfile.create("lain-up-create-file") do |file|
      expect { described_class.from_options(up_options(create: true), chat_args: [], path: file.path) }
        .to raise_error(Lain::CLI::Up::Workdir::NotADirectory)
    end
  end
end

# The argv half, driven through LainCLI's REAL Thor parsing: what is under test
# IS the split, and Thor is what does the splitting -- calling #up with a
# hand-made list would assert the split against itself.
RSpec.describe LainCLI, "naming a project on the command line" do
  describe "lain up PATH" do
    # Driven for the argv split only: Up is replaced wholesale, so no tmux is
    # touched and #up's Kernel.exec never has a real argv to run.
    #
    # `debug: true` ALWAYS, not only where a refusal is expected. Thor's own
    # `start` rescues Thor::Error into `exit(1)`, and RSpec does not rescue
    # SystemExit inside an example -- so one unexpected refusal here does not
    # fail an example, it TRUNCATES the run and reports what had passed so far
    # as a clean pass. Measured while probing these examples: a mutant that
    # should have reddened one of them stopped the file at 78 of 113 examples
    # with a single failure. `debug: true` makes Thor re-raise instead.
    def run_up(argv, debug: true)
      seen = nil
      allow(Lain::CLI::Up).to receive(:from_options) do |options, chat_args:, path:, **wiring|
        seen = { path:, chat_args:, session: options[:session], nvim: options[:nvim],
                 nvim_socket: options[:nvim_socket], **wiring }
        instance_double(Lain::CLI::Up, launch_plan: Lain::CLI::Up::LaunchPlan.new(messages: [], argv: %w[tmux]))
      end
      allow(Kernel).to receive(:exec)

      described_class.start(argv, debug:)
      seen
    end

    it "hands Up the forking pre-flight, so chat is checked without a second boot" do
      skip "this host cannot fork" unless Process.respond_to?(:fork)

      expect(run_up(%w[up /tmp])[:preflight_run]).to be_a(LainCLI::ChatPreflightFork)
    end

    it "binds a lone positional to PATH" do
      expect(run_up(%w[up /tmp])).to include(path: "/tmp", chat_args: [])
    end

    it "leaves PATH unset when none is typed" do
      expect(run_up(%w[up])).to include(path: nil, chat_args: [])
    end

    # THE case that used to break. `--nvim` took an optional value, so Thor
    # handed it the next token: the cockpit listened on a socket called
    # "/tmp" and the session opened in the shell's directory instead. A
    # valueless boolean cannot consume anything.
    it "keeps the PATH after a bare --nvim, with the cockpit still on" do
      expect(run_up(%w[up --nvim /tmp])).to include(path: "/tmp", nvim: true, nvim_socket: nil)
    end

    it "reads --no-nvim as Thor's negation of the boolean, PATH intact" do
      expect(run_up(%w[up --no-nvim /tmp])).to include(path: "/tmp", nvim: false)
    end

    it "takes an explicit socket from --nvim-socket without touching PATH" do
      expect(run_up(%w[up --nvim-socket /x.sock /tmp]))
        .to include(path: "/tmp", nvim: true, nvim_socket: "/x.sock")
    end

    # The documented `--` form. Thor drops the separator before #up is entered
    # and leaves what followed it UNPARSED, so "--provider" arrives in PATH's
    # own slot; only the tokens argv really carried put it back.
    it "forwards every token after `--` as chat flags, with no PATH" do
      expect(run_up(["up", "--", "--provider", "ollama"]))
        .to include(path: nil, chat_args: %w[--provider ollama])
    end

    # ...and a flag `up` itself declares, written after `--`, belongs to CHAT.
    # `session` proves it: it is still up's own default, not "foo".
    it "takes a PATH before `--` and forwards even up's own flag names after it" do
      expect(run_up(["up", "/tmp", "--", "--session", "foo"]))
        .to include(path: "/tmp", chat_args: %w[--session foo], session: Lain::CLI::Up::DEFAULT_SESSION)
    end

    # The FIRST `--` is the separator and every later one is payload, because
    # `chat` may legitimately carry a `--` of its own. Both of these pass a
    # `--` through to the chat pane, and both are what tells `index` from
    # `rindex` -- with `rindex` the tail still reconciles (it is a suffix of
    # itself), so the split silently moves and `up` refuses a stray it invented.
    it "treats only the FIRST `--` as the separator, forwarding any later one as a chat argument" do
      expect(run_up(["up", "--", "--provider", "ollama", "--", "extra"]))
        .to include(path: nil, chat_args: ["--provider", "ollama", "--", "extra"])
    end

    it "forwards a chat value that is literally `--`" do
      expect(run_up(["up", "--", "--model", "--"])).to include(path: nil, chat_args: ["--model", "--"])
    end

    it "still refuses a second bare positional, naming the `--` the user meant" do
      expect { run_up(%w[up /tmp typo]) }
        .to raise_error(Thor::Error, /unexpected arguments.*typo.*pass chat flags after `--`/)
    end

    # ...and refuses it EVEN WHEN a `--` is present, which is the case that got
    # through: the old gate returned early on any separator anywhere, so "typo"
    # rode into the chat pane and died inside tmux after the session existed.
    it "refuses a stray positional that sits before a `--`, not only one without" do
      expect { run_up(["up", "/tmp", "typo", "--", "--provider", "x"]) }
        .to raise_error(Thor::Error, /unexpected arguments.*typo/)
    end

    # A VALUE-TAKING `up` flag written last before `--` skips the separator and
    # eats the first forwarded token, so Thor hands over a tail that is not the
    # tail argv wrote -- and the count still balances, which is why counting
    # alone silently forwarded the PATH to chat and opened the session in the
    # shell's directory. Both spellings of the trap, both refused by name.
    it "refuses a value-taking flag that took its value from past the `--`" do
      expect { run_up(["up", "/tmp", "--nvim-socket", "--", "--provider", "ollama"]) }
        .to raise_error(Lain::CLI::Exe::Argv::SwallowedFlag, /--nvim-socket=SOCKET/)
    end

    it "refuses it for a flag whose value would silently become the session name" do
      expect { run_up(["up", "/tmp", "--session", "--", "--provider", "ollama"]) }
        .to raise_error(Lain::CLI::Exe::Argv::SwallowedFlag, /--session=NAME/)
    end

    # The remedy the refusal teaches has to actually work, or the message sends
    # the user in a circle.
    it "accepts the `=` spelling the refusal names, keeping PATH and both forwarded tokens" do
      expect(run_up(["up", "/tmp", "--nvim-socket=/x.sock", "--", "--provider", "ollama"]))
        .to include(path: "/tmp", chat_args: %w[--provider ollama], nvim_socket: "/x.sock")
    end

    it "presents a PATH that is not a directory as a clean refusal naming it, never a backtrace" do
      Tempfile.create("lain-up-cli-not-a-directory") do |file|
        expect(Lain::CLI::Up).not_to receive(:new)

        expect { described_class.start(["up", file.path], debug: true) }
          .to raise_error(Thor::Error, /#{Regexp.escape(file.path)}/)
      end
    end
  end

  describe "lain chat --root / --cwd" do
    # These examples lodge in up_spec because the plan named it as the card's
    # one spec file, and both halves are the same translation: an argv answer
    # to "which project", instead of the shell's directory.
    #
    # `debug: true` for the reason {#run_up} records: Thor turns a refusal into
    # `exit(1)`, which RSpec does not rescue, so it would end the run rather
    # than the example.
    def run_chat(argv, debug: true)
      seen = nil
      allow(Lain::CLI::ChatLaunch).to receive(:new) do |_options, **overrides|
        seen = overrides
        instance_double(Lain::CLI::ChatLaunch, call: nil, exit_status: 0)
      end

      described_class.start(argv, debug:)
      seen
    end

    # A temp directory with its symlinks already resolved, for the reason
    # {Lain::CLI::Up "opening a PATH"}'s own helper records: the exe expands
    # lexically, and a fixture spelled with realpath would only agree with it
    # where TMPDIR happens not to be a link.
    def scratch_dir(&block) = socket_tmpdir { |dir| yield(File.realpath(dir)) }

    # EVERY example here CALLS the factory. The lambda is where resolution
    # actually happens, so an example that only inspects the returned Hash
    # asserts that a flag was noticed and nothing about what it does -- which
    # is exactly how `--root` alone shipped raising a bare ArgumentError.
    it "resolves the run's project from --root and --cwd instead of the shell's directory" do
      scratch_dir do |dir|
        services = File.join(dir, "services")
        FileUtils.mkdir_p(services)

        project = run_chat(["chat", "--root", dir, "--cwd", services]).fetch(:project_factory).call

        expect([project.root, project.cwd, project.detected_by]).to eq([dir, services, :flag])
      end
    end

    # `--root` ALONE is the common invocation -- "open that project" -- and the
    # shell is almost never standing inside the root it names. Left to
    # Resolver's own `cwd: Dir.pwd` it built a Project whose cwd lies outside
    # its root, which Project's guard refuses with an ArgumentError: not a
    # Lain::Error, so it reached the terminal as a fourteen-frame backtrace.
    it "defaults --cwd to the root, so naming a project alone opens it" do
      scratch_dir do |dir|
        project = run_chat(["chat", "--root", dir]).fetch(:project_factory).call

        expect([project.root, project.cwd, project.detected_by]).to eq([dir, dir, :flag])
      end
    end

    it "resolves --cwd alone by walking, leaving the root to detection" do
      scratch_dir do |dir|
        project = run_chat(["chat", "--cwd", dir]).fetch(:project_factory).call

        expect(project.cwd).to eq(dir)
      end
    end

    # The default covers the common case; this covers the rest. Any resolver
    # refusal reaching a typed flag has to arrive as a Thor::Error naming both
    # flags, because either one can be the wrong half -- and a cwd outside its
    # root raises an ArgumentError that no `rescue Lain::Error` between here
    # and Thor would have caught.
    it "presents a --cwd outside its --root as a refusal naming both flags, never a backtrace" do
      scratch_dir do |root|
        scratch_dir do |elsewhere|
          factory = run_chat(["chat", "--root", root, "--cwd", elsewhere]).fetch(:project_factory)

          expect { factory.call }
            .to raise_error(Thor::Error, /--root.*#{Regexp.escape(root)}.*--cwd.*#{Regexp.escape(elsewhere)}/m)
        end
      end
    end

    # The ordinary case must keep ChatLaunch's OWN default factory
    # (Project::Resolver.default_project), not a second construction of the
    # same resolver wearing the shell's directory as an explicit flag. The
    # run profile is the one keyword every chat launch carries.
    it "overrides nothing when neither flag is given" do
      expect(run_chat(%w[chat])).to match(profile: an_instance_of(Lain::CLI::RunProfile))
    end

    # `--root ""` is a truthy String, so it would reach rung 1 and die inside
    # realpath("") -- which is what an unset shell variable expands to.
    it "reads an empty --root as no flag at all" do
      expect(run_chat(["chat", "--root", ""])).to match(profile: an_instance_of(Lain::CLI::RunProfile))
    end

    it "refuses a --root that is a regular file, naming the flag and the path" do
      Tempfile.create("lain-chat-root") do |file|
        expect { run_chat(["chat", "--root", file.path]) }
          .to raise_error(Thor::Error, /--root.*#{Regexp.escape(file.path)}/)
      end
    end

    it "refuses a --cwd that is a regular file, naming that flag rather than --root" do
      Tempfile.create("lain-chat-cwd") do |file|
        expect { run_chat(["chat", "--cwd", file.path]) }
          .to raise_error(Thor::Error, /--cwd.*#{Regexp.escape(file.path)}/)
      end
    end
  end
end

# tmux sizes a session with no client attached from `default-size`, which is
# 80x24 out of the box -- and `lain up` builds its session DETACHED, splits it,
# and boots nvim in the left pane before anyone attaches, so the cockpit came up
# as two 40-column panes. That a 40-column editor pane is unusable is the whole
# of the case; it was NOT shown to be what hung nvim's RPC in QA round 6, and
# {Lain::CLI::Up::DETACHED_WIDTH}'s "What this is NOT a fix for" paragraph
# records what was tried and why that cause is still open. The geometry
# is stated on `new-session` itself, which tmux records as `default-size` on
# THAT SESSION (measured: the server's global stays 80x24, and a sibling
# session keeps its own) -- the same session-scoped rule the HUD options and
# `monitor-bell` already follow.
RSpec.describe Lain::CLI::Up, "the size of the session it creates" do
  # Nothing here opens it -- the HUD only composes a shell job around the path
  # -- but it is spelled through `Dir.tmpdir` rather than a literal `/tmp`
  # anyway, because in this repo TMPDIR is a decision (it has to share a
  # filesystem with the checkout) and a hardcoded `/tmp` is a bad pattern for
  # the next reader to copy.
  let(:state_path) { File.join(Dir.tmpdir, "irrelevant-for-these-examples", "state.json") }

  # tmux always answers; `session_exists` is what drives the create-vs-reattach
  # branch, and the pre-flight is a no-op because the real one spawns rspec.
  def tmux_calls(session_exists: false, **keywords)
    calls = []
    spy = lambda do |*args|
      calls << args
      FakeShellOut.new(args[1] == "has-session" && !session_exists ? 1 : 0, "")
    end
    described_class.new(session: "lain", state_path:, shell_out_factory: Tmux36[spy],
                        chat_preflight: ->(_args) { [] }, **keywords).call
    calls
  end

  # `-x 200` reaches tmux as two ADJACENT argv elements, so the pair is what
  # gets read -- for the reason {Lain::CLI::Up "opening a PATH"}'s own helper
  # records about `-c`: a flag and a value asserted separately both pass on an
  # argv that carried the number somewhere else entirely.
  def flag_value(call, flag) = call.each_cons(2).filter_map { |name, value| value if name == flag }.first

  it "asks for a session wide and tall enough for the cockpit, not tmux's 80x24 default" do
    new_session = tmux_calls.find { |args| args.include?("new-session") }

    expect(flag_value(new_session, "-x").to_i).to be >= 200
    expect(flag_value(new_session, "-y").to_i).to be >= 50
  end

  # A session `lain up` did not create may have a human attached to it, and
  # resizing THAT is a cockpit fixing its own layout by shrinking somebody's
  # terminal. Reattaching states no geometry at all, which leaves the size the
  # attached client's -- exactly where tmux already had it.
  it "resizes nothing when it reattaches to a session that already exists" do
    calls = tmux_calls(session_exists: true)

    expect(calls.flatten.grep(/\Aresize-/)).to be_empty
    expect(calls.flatten).not_to include("-x")
    expect(calls.flatten).not_to include("default-size")
  end

  # The geometry is only worth stating if tmux still holds it for what is
  # opened NEXT -- which is when the cockpit splits and nvim boots, with no
  # client attached to lend a size. So the check is a further pane rather than
  # the created window's own dimensions: those could read 200 wide while
  # everything opened after them fell back to 80.
  #
  # A VERTICAL split, deliberately: it leaves both panes the window's full
  # width, so the number read back is the stated geometry rather than half of
  # it, and an unsized session would answer 80.
  describe "against a real tmux server" do
    before { skip("tmux not found on PATH") unless system("tmux", "-V", out: File::NULL, err: File::NULL) }

    let(:socket) { "lain-spec-size-#{Process.pid}-#{object_id}" }

    after { system("tmux", "-L", socket, "kill-server", out: File::NULL, err: File::NULL) }

    def tmux(*args) = Open3.capture2("tmux", "-L", socket, *args).first.strip

    # A control session started FIRST, with `-f File::NULL`, for the reason the
    # "leaves the global theme untouched" example above records at length: a
    # scratch `-L` server sources the developer's own tmux.conf, whose
    # background tpm rewrites options at 300-500ms, and `-f` is only read when
    # the SERVER is created. Letting `Up` create the server hands those two the
    # chance to answer for us. It is also the honest baseline for the global
    # assertion below -- a session on the same server that `Up` never touches.
    def control_session
      system("tmux", "-L", socket, "-f", File::NULL,
             "new-session", "-d", "-s", "control", "-x", "80", "-y", "24")
    end

    it "sizes a pane opened later from the stated geometry, while nothing is attached" do
      socket_tmpdir do |dir|
        control_session

        described_class.new(session: "lain", socket:, state_path: File.join(dir, "state.json"), cwd: dir,
                            chat_command: "sleep 30", chat_preflight: ->(_args) { [] }).call

        system("tmux", "-L", socket, "split-window", "-v", "-t", "lain:chat")
        # `#{pane_width}` is tmux's own format syntax, not Ruby interpolation.
        # rubocop:disable-next Lint/InterpolationCheck
        widths = tmux("list-panes", "-t", "lain:chat", "-F", '#{pane_width}').lines.map { |l| l.strip.to_i }

        # Three now: `up` lays the chat over its input pane, and this one
        # splits a third off them.
        expect(widths.size).to eq(3)
        expect(widths).to all(be >= 200)
      end
    end

    # The card's first escalation trigger, as an assertion rather than as a
    # measurement in a hand-back. `-x`/`-y` on `new-session` writes
    # `default-size` on the new SESSION, and the whole reason this is safe to
    # do against the operator's own tmux server is that it stops there -- so
    # what the argv examples cannot see (a `set-option -g` written alongside
    # the perfectly correct `-x`/`-y`) is what this reads back from tmux.
    # Verified as a real guard: a mutant that keeps the argv and ALSO writes
    # the global passes all 139 other examples in this file and fails here.
    it "leaves the server's own default-size alone -- the geometry is the session's" do
      socket_tmpdir do |dir|
        control_session
        global_before = tmux("show-options", "-g", "default-size")

        described_class.new(session: "lain", socket:, state_path: File.join(dir, "state.json"), cwd: dir,
                            chat_command: "sleep 30", chat_preflight: ->(_args) { [] }).call

        expect(tmux("show-options", "-g", "default-size")).to eq(global_before)
        expect(tmux("show-options", "-v", "-t", "control", "default-size")).to eq("80x24")
        expect(tmux("show-options", "-v", "-t", "lain", "default-size"))
          .to eq("#{described_class::DETACHED_WIDTH}x#{described_class::DETACHED_HEIGHT}")
      end
    end
  end
end

RSpec.describe Lain::CLI::Up, ".respawn_chat" do
  include WaitUntil

  before { skip("tmux not found on PATH") unless system("tmux", "-V", out: File::NULL, err: File::NULL) }

  let(:socket) { "lain-spec-clear-#{Process.pid}-#{object_id}" }
  let(:dir) { socket_tmpdir("lain-clear") }
  let(:starts) { File.join(dir, "starts") }
  let(:chat_pane) { tmux("show-options", "-v", "-t", "lain", described_class::Panes::CHAT) }
  # The stand-in for the chat process: the respawn waits on its exit, as it waits on the real chat's.
  let!(:chat_process) { Process.spawn("sleep", "30") }

  def tmux(*args) = Open3.capture2("tmux", "-L", socket, *args).first.strip

  def start_cockpit
    described_class.new(session: "lain", socket:, state_path: File.join(dir, "state.json"), cwd: dir,
                        chat_command: "echo started >> #{starts}; sleep 30",
                        chat_preflight: ->(_args) { [] }).call
    wait_until(reason: "the first chat start") { File.exist?(starts) }
  end

  def reap(pid)
    Process.kill("KILL", pid) if pid && Process.waitpid(pid, Process::WNOHANG).nil?
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  def start_count = File.exist?(starts) ? File.readlines(starts).size : 0

  after do
    Process.kill("KILL", chat_process) if Process.waitpid(chat_process, Process::WNOHANG).nil?
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    system("tmux", "-L", socket, "kill-server", out: File::NULL, err: File::NULL)
    FileUtils.rm_rf(dir)
  end

  it "restarts the chat pane in place once the asking chat has exited, leaving the other panes" do
    start_cockpit
    before = tmux("list-panes", "-t", "lain:chat", "-F", "\#{pane_id}").lines.map(&:strip)

    expect(described_class.respawn_chat(pane: chat_pane, socket:, waiting_on: chat_process)).to be(true)
    sleep 0.3
    expect(start_count).to eq(1)

    Process.kill("TERM", chat_process)
    Process.wait(chat_process)
    wait_until(reason: "the second chat start") { start_count == 2 }

    expect(tmux("list-panes", "-t", "lain:chat", "-F", "\#{pane_id}").lines.map(&:strip)).to eq(before)
  end

  context "when the cockpit was launched resuming a session" do
    let(:argv_log) { File.join(dir, "argv") }
    let(:chat_args) { ["--resume", "old-session", "--fork=a@b", "--epic", "plans", "--prompt", "hi"] }

    # The input pane runs the same binary, so only the chat's own starts count.
    def chat_starts = (File.exist?(argv_log) ? File.readlines(argv_log) : []).grep(/\Achat /)

    # The pane execs $PROGRAM_NAME, so a script standing there records what each chat start was handed.
    around do |example|
      script = File.join(dir, "fake-lain")
      File.write(script, "#!/bin/sh\necho \"$@\" >> #{argv_log}\nsleep 30\n")
      File.chmod(0o755, script)
      original = $PROGRAM_NAME
      $PROGRAM_NAME = script
      example.run
    ensure
      $PROGRAM_NAME = original
    end

    it "respawns without the flags that pick an existing session and keeps every other flag" do
      described_class.new(session: "lain", socket:, state_path: File.join(dir, "state.json"), cwd: dir,
                          chat_args:, chat_preflight: ->(_args) { [] }).call
      wait_until(reason: "the first chat start") { chat_starts.size == 1 }

      described_class.respawn_chat(pane: chat_pane, socket:, waiting_on: chat_process)
      Process.kill("TERM", chat_process)
      Process.wait(chat_process)
      wait_until(reason: "the second chat start") { chat_starts.size == 2 }

      first, second = chat_starts
      expect(first).to include("--resume old-session", "--fork=a@b", "--epic plans", "--prompt hi")
      expect(second).to include("--epic plans")
      expect(second).not_to include("--resume", "old-session", "--fork", "--prompt", "hi")
    end
  end

  it "respawns on the fresh command plus the extra words, shell-escaped, and a later clear drops them",
     :seam do
    argv_log = File.join(dir, "argv")
    script = File.join(dir, "fake-lain")
    File.write(script, "#!/bin/sh\nfor a in \"$@\"; do printf '[%s]' \"$a\"; done >> #{Shellwords.escape(argv_log)}\n" \
                       "echo >> #{Shellwords.escape(argv_log)}\nsleep 30\n")
    File.chmod(0o755, script)
    original = $PROGRAM_NAME
    $PROGRAM_NAME = script
    chat_starts = -> { (File.exist?(argv_log) ? File.readlines(argv_log) : []).grep(/\A\[chat\]/) }
    hostile = "it's a \"q\" $HOME.ndjson"
    described_class.new(session: "lain", socket:, state_path: File.join(dir, "state.json"), cwd: dir,
                        chat_preflight: ->(_args) { [] }).call
    wait_until(reason: "the first chat start") { chat_starts.call.size == 1 }

    described_class.respawn_chat(pane: chat_pane, socket:, waiting_on: chat_process, extra: ["--resume", hostile])
    Process.kill("TERM", chat_process)
    Process.wait(chat_process)
    wait_until(reason: "the resumed chat start") { chat_starts.call.size == 2 }
    expect(chat_starts.call.last).to end_with("[--resume][#{hostile}]\n")

    second = Process.spawn("sleep", "30")
    wait_until(reason: "the restart disarmed") do
      tmux("show-options", "-p", "-v", "-t", chat_pane, described_class::ChatRestart::ARMED).empty?
    end
    described_class.respawn_chat(pane: chat_pane, socket:, waiting_on: second)
    Process.kill("TERM", second)
    Process.wait(second)
    wait_until(reason: "the fresh chat start") { chat_starts.call.size == 3 }
    expect(chat_starts.call.last).not_to include("[--resume]")
  ensure
    $PROGRAM_NAME = original
    reap(second)
  end

  it "hands the extra words to the chat through the pane client, not only its fallback", :seam do
    argv_log = File.join(dir, "argv")
    script = File.join(dir, "fake-lain")
    File.write(script, "#!/bin/sh\nfor a in \"$@\"; do printf '[%s]' \"$a\"; done >> #{Shellwords.escape(argv_log)}\n" \
                       "echo >> #{Shellwords.escape(argv_log)}\nsleep 30\n")
    File.chmod(0o755, script)
    original = $PROGRAM_NAME
    saved = ENV.to_h.slice("LAIN_DAEMON", "XDG_RUNTIME_DIR")
    $PROGRAM_NAME = script
    ENV.delete("LAIN_DAEMON")
    ENV["XDG_RUNTIME_DIR"] = dir
    chat_starts = -> { (File.exist?(argv_log) ? File.readlines(argv_log) : []).grep(/\A\[chat\]/) }
    described_class.new(session: "lain", socket:, state_path: File.join(dir, "state.json"), cwd: dir,
                        chat_preflight: ->(_args) { [] }).call
    wait_until(reason: "the first chat start") { chat_starts.call.size == 1 }
    expect(tmux("show-options", "-v", "-t", "lain", described_class::ChatRestart::FRESH)).to include("lain-pane")

    described_class.respawn_chat(pane: chat_pane, socket:, waiting_on: chat_process, extra: ["--resume", "S 1"])
    Process.kill("TERM", chat_process)
    Process.wait(chat_process)
    wait_until(reason: "the resumed chat start") { chat_starts.call.size == 2 }

    expect(chat_starts.call.last).to end_with("[--resume][S 1]\n")
  ensure
    $PROGRAM_NAME = original
    ENV.update(saved) if saved
    ENV.delete("LAIN_DAEMON") unless saved&.key?("LAIN_DAEMON")
  end

  it "declines a pane that is not the chat pane of a lain cockpit" do
    start_cockpit
    input = tmux("show-options", "-v", "-t", "lain", described_class::Panes::INPUT)

    expect(described_class.respawn_chat(pane: input, socket:, waiting_on: chat_process)).to be(false)
    expect(described_class.respawn_chat(pane: "%999", socket:, waiting_on: chat_process)).to be(false)
  end

  it "declines without asking tmux when the chat has no pane" do
    expect(described_class.respawn_chat(pane: nil, socket:)).to be(false)
  end
end

RSpec.describe Lain::CLI::Up::ChatRestart do
  # Answers the two reads a restart makes, and records every call so the arming is pinned
  # by what tmux was told, not by what a live server happened to do.
  let(:calls) { [] }
  let(:armed) { [] }
  let(:failing) { nil }
  let(:factory) do
    lambda do |*argv|
      calls << argv
      return FakeShellOut.new(1, "boom", "") if failing && argv.include?(failing) && argv.last != described_class::ARMED

      stdout = case argv.drop_while { |word| word != "show-options" }.last
               when Lain::CLI::Up::Panes::CHAT then "%3"
               when described_class::ARMED then armed.last.to_s
               else ""
               end
      FakeShellOut.new(0, "", stdout).tap { armed << "armed" if argv.include?("run-shell") }
    end
  end

  def restart = Lain::CLI::Up.respawn_chat(pane: "%3", waiting_on: 4242, shell_out_factory: factory)

  def tmux_calls(verb) = calls.select { |argv| argv.include?(verb) }

  it "holds the pane open past the exit and puts remain-on-exit back to failed after the respawn" do
    restart

    expect(calls).to include(["tmux", "set-option", "-p", "-t", "%3", "remain-on-exit", "on"])
    script = tmux_calls("run-shell").sole.last
    expect(script).to match(/kill -0 4242.*respawn-pane -k -t \\%3.*set-option -p -t \\%3 remain-on-exit failed/)
  end

  it "arms at most one waiter, however many times the chat asks before it exits" do
    expect([restart, restart]).to eq([true, true])

    expect(tmux_calls("run-shell").size).to eq(1)
  end

  %w[run-shell remain-on-exit].each do |step|
    context "when #{step} fails" do
      let(:failing) { step }

      it "raises, and leaves the pane unarmed so a later ask can arm it" do
        expect { restart }.to raise_error(Lain::CLI::Up::TmuxUnavailable)

        expect(calls).to include(["tmux", "set-option", "-p", "-u", "-t", "%3", described_class::ARMED])
        expect(calls).to include(["tmux", "set-option", "-p", "-t", "%3", "remain-on-exit", "failed"])
      end
    end
  end

  it "arms nothing for a pane that is not the chat pane" do
    expect(Lain::CLI::Up.respawn_chat(pane: "%9", waiting_on: 1, shell_out_factory: factory)).to be(false)
    expect(tmux_calls("run-shell")).to be_empty
    expect(tmux_calls("remain-on-exit")).to be_empty
  end
end

RSpec.describe Lain::CLI::Up, "the phone relay" do
  around do |example|
    socket_tmpdir("lain-up-relay") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  let(:root) { File.join(@dir, "project").tap { FileUtils.mkdir_p(_1) } }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @dir, "XDG_STATE_HOME" => File.join(@dir, "state"),
                           "XDG_RUNTIME_DIR" => File.join(@dir, "run") })
  end
  let(:calls) { [] }

  # The daemon runs the relay for every chat, so the cockpit has none of its own.
  it "opens no relay window and says nothing of a relay when the user's config sets one" do
    FileUtils.mkdir_p(File.dirname(paths.user_config))
    File.write(paths.user_config, "remote relay: \"127.0.0.1:7820\"\n")
    Lain::Project::Trust.for_user(paths:).grant!
    spy = lambda do |*args|
      calls << args
      next FakeShellOut.new(0, "", "tmux 3.6") if args.include?("-V")

      FakeShellOut.new(args[1] == "has-session" ? 1 : 0, "")
    end

    report = described_class.new(session: "lain", state_path: File.join(@dir, "state.json"), cwd: root, paths:,
                                 shell_out_factory: Tmux36[spy], chat_preflight: ->(_args) { [] },
                                 gc_schedule: Lain::CLI::GcSchedule::NONE).call

    expect(calls.select { |args| args.include?("new-window") }).to be_empty
    expect(report.warnings.grep(/relay/)).to be_empty
    expect(File.exist?(Lain::Remote::Devices.for(paths:).path)).to be(false)
  end
end

RSpec.describe Lain::CLI::Up, "the review count its HUD reads" do
  around do |example|
    socket_tmpdir("lain-up-counts") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  let(:project) { File.join(@dir, "project") }
  let(:paths) do
    Lain::Paths.new(env: SpecHome.env({ "HOME" => @dir, "XDG_STATE_HOME" => File.join(@dir, "state"),
                                        "XDG_CONFIG_HOME" => File.join(@dir, "config") }))
  end
  let(:state_path) { File.join(@dir, "state.json") }
  let(:socket) { "lain-spec-counts-#{Process.pid}-#{object_id}" }

  before do
    skip("tmux not found on PATH") unless system("tmux", "-V", out: File::NULL, err: File::NULL)
    FileUtils.mkdir_p(File.join(project, ".git"))
    File.write(File.join(@dir, "hud.txt"), "state ")
    write_counts(paths.review_counts, "reviews 5")
  end

  after { system("tmux", "-L", socket, "kill-server", out: File::NULL, err: File::NULL) }

  def write_counts(path, hud)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate("hud" => hud, "stale" => false))
  end

  def write_project_config(body)
    FileUtils.mkdir_p(File.join(project, ".lain"))
    File.write(File.join(project, ".lain", "config.rb"), body)
    Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root: project, paths:), paths:).grant!
  end

  def hud_line(cwd: project, chat_args: [])
    described_class.new(session: "lain", socket:, cwd:, state_path:, paths:, chat_args:,
                        chat_preflight: ->(_args) { [] }, gc_schedule: -> {}).call(env: { "HOME" => @dir })
    raw = Open3.capture2("tmux", "-L", socket, "show-options", "-v", "-t", "lain", "status-right").first
    Open3.capture3("sh", "-c", raw.strip.delete_prefix("#(").delete_suffix(")")).first.strip
  end

  it "is the project's when the project has a poll of its own" do
    write_project_config("github orgs: %w[acme]\n")
    write_counts(paths.review_counts(project), "reviews 3")

    expect(hud_line).to eq("state · reviews 3")
  end

  it "is the user's when the project has none" do
    expect(hud_line).to eq("state · reviews 5")
  end

  it "is the project's that --root names, whatever directory up was run from" do
    write_project_config("github orgs: %w[acme]\n")
    write_counts(paths.review_counts(project), "reviews 3")
    elsewhere = File.join(@dir, "elsewhere")
    FileUtils.mkdir_p(elsewhere)

    expect(hud_line(cwd: elsewhere, chat_args: ["--root", project])).to eq("state · reviews 3")
  end

  it "is the project's that --root names, with --cwd inside it" do
    write_project_config("github orgs: %w[acme]\n")
    write_counts(paths.review_counts(project), "reviews 3")
    inner = File.join(project, "lib")
    FileUtils.mkdir_p(inner)

    expect(hud_line(cwd: @dir, chat_args: ["--root=#{project}", "--cwd", inner])).to eq("state · reviews 3")
  end

  it "is the user's when the project's config will not run" do
    write_project_config("github orgs: %w[acme]\n")
    write_counts(paths.review_counts(project), "reviews 3")
    File.write(File.join(project, ".lain", "config.rb"), "raise 'broken'\n")

    expect(hud_line).to eq("state · reviews 5")
  end
end
