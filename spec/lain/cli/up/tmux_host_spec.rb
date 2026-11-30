# frozen_string_literal: true

require "tmpdir"

# One tmux answer, already finished: the duck Shell::Out's callers read.
TmuxHostSpecAnswer = Struct.new(:exitstatus, :stderr, :stdout) do
  def run_command = self
end

# The `filesystem:` duck Shell::Path.find asks: only nvim is installed.
class TmuxHostSpecNvimOnly
  def file?(path) = path == "/fake/bin/nvim"
  def executable?(path) = file?(path)
end

RSpec.describe Lain::CLI::Up::TmuxHost do
  around do |example|
    held = ENV.to_h.select { |name, _| name.start_with?("HERDR_") || name == "OLLAMA_API_KEY" }
    held.each_key { |name| ENV.delete(name) }
    ENV["HERDR_PANE_ID"] = "w1:p3"
    ENV["OLLAMA_API_KEY"] = "spec-key"
    Dir.mktmpdir("lain-tmux-host") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  ensure
    %w[HERDR_PANE_ID OLLAMA_API_KEY].each { |name| ENV.delete(name) }
    ENV.update(held)
  end

  let(:cwd) { File.join(@dir, "project").tap { |path| FileUtils.mkdir_p(path) } }
  let(:plugin_root) { File.join(@dir, "no-plugin-here") }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @dir, "XDG_STATE_HOME" => File.join(@dir, "state"),
                           "XDG_RUNTIME_DIR" => File.join(@dir, "run") },
                    nvim_plugin_root: plugin_root)
  end
  let(:state_path) { File.join(@dir, "state.json") }
  let(:socket) { "lain-h1" }
  let(:chat_args) { %w[--resume old --provider ollama-cloud] }
  let(:calls) { [] }
  let(:session_exists) { false }
  let(:pane_status) { "0 " }

  # Nonzero for a session that is not there, and for a provider key the server's environment lacks.
  def answer(words)
    missing = words.first == "has-session" ? !session_exists : words[0, 2] == %w[show-environment -g] && words.size == 3
    TmuxHostSpecAnswer.new(missing ? 1 : 0, "", "#{stdout_for(words)}\n")
  end

  def stdout_for(words)
    case words
    in ["split-window", "-h", *] then "%2"
    in ["split-window", "-v", *] then "%3"
    in ["show-environment", "-g"] then "HERDR_PANE_ID=w1:p3\nPATH=/bin"
    in ["show-options", "-v", "-t", _, name] then recorded_panes.fetch(name, "")
    in ["show-options", "-sv", "extended-keys"] then "off"
    in ["display-message", *] then pane_status
    else { "-V" => "tmux 3.6", "new-session" => "%1", "list-panes" => "%1\n%2\n%3", "capture-pane" => "it said why" }
      .fetch(words.first, "")
    end
  end

  def recorded_panes = { "@lain_chat_pane" => "%2", "@lain_input_pane" => "%3", "@lain_editor_pane" => "%1" }

  def factory
    lambda do |*argv, **options|
      calls << [argv, options]
      answer(argv.drop(3))
    end
  end

  def tmux(*words, **options) = [["tmux", "-L", socket, *words], options]

  # A pane the corpse check finds alive is asked again until its grace runs out, so a run of
  # one repeated call is one step of the sequence.
  def steps = calls.chunk_while { |a, b| a == b }.map(&:first)

  def nvim_present
    Lain::CLI::Up::Binaries.new(path: "/fake/bin", filesystem: TmuxHostSpecNvimOnly.new)
  end

  def up(nvim: "")
    Lain::CLI::Up.new(session: "lain", socket:, cwd:, paths:, state_path:, nvim:, chat_args:,
                      shell_out_factory: factory, chat_preflight: ->(_args) { ["preflight said so"] },
                      binaries: nvim_present, gc_schedule: -> {})
  end

  def editor_command = Lain::CLI::Up::Cockpit.new(option: "", cwd:, paths:).nvim_pane_command
  def nvim_socket = File.join(paths.runtime_dir, "nvim-#{paths.project_hash(cwd)}.sock")
  def chat_command(*args) = Lain::CLI::PaneCommand.call("chat", *args)

  def input_command
    Lain::CLI::PaneCommand.call("input", "--socket", Lain::CLI::InputSocket.path(cwd:, name: "lain", paths:))
  end

  def chat_flags = ["--nvim", nvim_socket, "--input", "#{Lain::CLI::InputSocket::PREFIX}lain"]
  def hud = a_string_starting_with("#(").and(including(File.join(File.dirname(state_path), "hud.txt")))
  def pane_id = Lain::CLI::Up::PANE_ID

  def hud_steps
    [tmux("set-option", "-t", "=lain:", "status-right", hud),
     tmux("set-option", "-t", "=lain:", "status-right-length", "120"),
     tmux("set-option", "-t", "=lain:", "status-interval", "5"),
     tmux("set-window-option", "-t", "=lain:chat", "monitor-bell", "on"),
     tmux("set-option", "-t", "=lain:", "mouse", "on"),
     tmux("set-window-option", "-t", "=lain:chat", "pane-border-status", "top"),
     *{ "@lain_chat_pane" => ["%2", "chat"], "@lain_input_pane" => ["%3", "input"],
        "@lain_editor_pane" => ["%1", "editor"] }.flat_map do |option, (pane, title)|
       [tmux("show-options", "-v", "-t", "=lain:", option),
        tmux("set-option", "-p", "-t", pane, "allow-set-title", "off"),
        tmux("set-option", "-p", "-t", pane, "allow-rename", "off"),
        tmux("select-pane", "-t", pane, "-T", title)]
     end,
     tmux("show-options", "-sv", "extended-keys"),
     tmux("set-option", "-s", "extended-keys", "on")]
  end

  def seat_hooks
    [tmux("set-hook", "-t", "=lain:", "window-layout-changed",
          format(Lain::CLI::Up::Panes::SEAT_INPUT, input: "%3", too_short: 12, rows: 6)),
     tmux("set-hook", "-t", "=lain:", "client-attached", "set-option -p -t %2 remain-on-exit failed")]
  end

  def create_steps = [*opening_steps, *pane_steps, *command_steps, *hud_steps]

  def opening_steps
    [tmux("-V", timeout: 10),
     tmux("has-session", "-t", "=lain:"),
     tmux("new-session", "-d", "-s", "lain", "-n", "chat", "-c", cwd, "-x", "200", "-y", "50", "-P", "-F", pane_id,
          environment: { "HERDR_PANE_ID" => nil }),
     tmux("show-environment", "-g"),
     tmux("set-environment", "-t", "=lain:", "-r", "HERDR_PANE_ID"),
     tmux("set-window-option", "-t", "=lain:chat", "remain-on-exit", "failed"),
     tmux("set-option", "-t", "=lain:", "@lain_up_command",
          JSON.generate(["up", cwd, "--session", "lain", "--socket", socket, "--", "--provider", "ollama-cloud"])),
     tmux("show-environment", "-g", "OLLAMA_API_KEY")]
  end

  def pane_steps
    [tmux("split-window", "-h", "-t", "%1", "-c", cwd, "-P", "-F", pane_id),
     tmux("split-window", "-v", "-l", "6", "-t", "%2", "-c", cwd, "-P", "-F", pane_id, input_command),
     *recorded_panes.map { |option, pane| tmux("set-option", "-t", "=lain:", option, pane) },
     *seat_hooks]
  end

  def command_steps
    [tmux("respawn-pane", "-k", "-t", "%1", "-c", cwd, editor_command),
     tmux("set-option", "-p", "-t", "%2", "remain-on-exit", "on"),
     tmux("set-option", "-t", "=lain:", "@lain_chat_fresh_command",
          Lain::CLI::PaneCommand.call("chat", *chat_flags, "--provider", "ollama-cloud", forwarding: true)),
     tmux("respawn-pane", "-k", "-t", "%2", "-c", cwd, chat_command(*chat_flags, *chat_args)),
     tmux("select-pane", "-t", "%3")]
  end

  # Pinned through Up's own construction before the tmux steps moved behind the host, and
  # held unchanged after: what `lain up` asks tmux, in order, is the whole of the contract.
  describe "the tmux a launch asks, through Up" do
    it "creates the cockpit with the same calls in the same order" do
      plan = up.launch_plan(nested: false, env: {})

      expect(steps).to match(
        [*create_steps,
         tmux("set-option", "-u", "-t", "=lain:", "@lain_herdr"),
         tmux("display-message", "-p", "-t", "%2", Lain::CLI::Up::PaneCorpse::FORMAT),
         tmux("display-message", "-p", "-t", "%3", Lain::CLI::Up::PaneCorpse::FORMAT)]
      )
      expect(plan.argv).to eq(["tmux", "-L", socket, "attach", "-t", "=lain:"])
    end

    it "says the create path's warnings in the order they were found" do
      messages = up.launch_plan(nested: false, env: {}).messages

      expect(messages).to match(
        ["preflight said so",
         a_string_starting_with("the chat pane will not see OLLAMA_API_KEY"),
         a_string_starting_with("lain's nvim plugin directory not found at #{plugin_root}"),
         a_string_starting_with("set the tmux server option extended-keys on"),
         "HUD state: #{state_path}",
         "created tmux session 'lain'"]
      )
    end

    context "when the chat and input panes died at launch" do
      let(:pane_status) { "1 1" }

      it "reads both corpses before refusing, chat first" do
        expect { up.launch_plan(nested: false, env: {}) }
          .to raise_error(Lain::CLI::Up::ChatDied, /\Athe chat pane exited 1 .*the input pane exited 1/m)
        expect(steps.last(4)).to eq(
          [tmux("display-message", "-p", "-t", "%2", Lain::CLI::Up::PaneCorpse::FORMAT),
           tmux("capture-pane", "-p", "-S", "-", "-t", "%2"),
           tmux("display-message", "-p", "-t", "%3", Lain::CLI::Up::PaneCorpse::FORMAT),
           tmux("capture-pane", "-p", "-S", "-", "-t", "%3")]
        )
      end
    end

    context "when the session is already there" do
      let(:session_exists) { true }

      it "reattaches with the same calls in the same order, and a nested launch records no herdr pane" do
        plan = up.launch_plan(nested: true, env: {})

        expect(steps).to match(
          [tmux("-V", timeout: 10),
           tmux("has-session", "-t", "=lain:"),
           tmux("list-panes", "-t", "=lain:chat", "-F", pane_id),
           tmux("show-options", "-v", "-t", "=lain:", "@lain_editor_pane"),
           tmux("show-options", "-v", "-t", "=lain:", "@lain_chat_pane"),
           tmux("list-panes", "-t", "=lain:chat", "-F", pane_id),
           tmux("set-window-option", "-t", "=lain:chat", "remain-on-exit", "failed"),
           tmux("show-options", "-v", "-t", "=lain:", "@lain_chat_pane"),
           tmux("show-options", "-v", "-t", "=lain:", "@lain_input_pane"),
           *seat_hooks,
           *hud_steps]
        )
        expect(plan.argv).to eq(["tmux", "-L", socket, "switch-client", "-t", "=lain:"])
      end
    end

    it "clears the herdr pane record when the launching shell is in no herdr pane" do
      up.call(env: {}, nested: false)

      expect(steps.last).to eq(tmux("set-option", "-u", "-t", "=lain:", "@lain_herdr"))
    end
  end

  describe "choosing the host" do
    it "builds the tmux host in Up.new without reading the environment, even inside herdr" do
      ENV["HERDR_ENV"] = "1"
      allow(Lain::CLI::Up::Host).to receive(:for).and_call_original

      expect(up.attach_command(nested: false)).to eq(["tmux", "-L", socket, "attach", "-t", "=lain:"])
      expect(Lain::CLI::Up::Host).not_to have_received(:for)
    end

    it "launches on the host it is handed" do
      host = instance_double(described_class, attach_argv: %w[elsewhere])

      expect(Lain::CLI::Up.new(session: "lain", cwd:, paths:, state_path:, host:).attach_command(nested: false))
        .to eq(%w[elsewhere])
    end

    it "asks Host.for from the exe's path, with the launch's environment" do
      allow(Lain::CLI::Up::Host).to receive(:for).and_call_original

      Lain::CLI::Up.from_options({ session: "lain", socket:, nvim: false }, chat_args: [], path: cwd)

      expect(Lain::CLI::Up::Host).to have_received(:for)
        .with(ENV, hash_including(session: "lain", socket:, cwd:))
    end
  end

  describe "as the host Up builds on" do
    def host = described_class.new(session: "lain", socket:, cwd:, shell_out_factory: factory)

    it "is the host chosen for a launch" do
      expect(Lain::CLI::Up::Host.for({}, session: "lain", socket:, cwd:, shell_out_factory: factory))
        .to be_a(described_class)
    end

    it "composes the attach on its own socket, switching clients from inside tmux" do
      expect([host.attach_argv(nested: false), host.attach_argv(nested: true)])
        .to eq([["tmux", "-L", socket, "attach", "-t", "=lain:"],
                ["tmux", "-L", socket, "switch-client", "-t", "=lain:"]])
    end

    it "names its socket among the words that rebuild the cockpit" do
      expect(host.up_words).to eq(["--socket", socket])
    end

    context "when the session exists" do
      let(:session_exists) { true }

      it "answers that a launch reattaches" do
        expect(host.reattach?).to be(true)
      end
    end

    it "answers that a launch creates when tmux has no such session" do
      expect(host.reattach?).to be(false)
    end

    it "refuses a tmux too old to stop a pane retitling itself" do
      old = lambda do |*argv, **|
        argv.include?("-V") ? TmuxHostSpecAnswer.new(0, "", "tmux 3.4\n") : TmuxHostSpecAnswer.new(0, "", "")
      end

      expect { described_class.new(session: "lain", socket:, cwd:, shell_out_factory: old).require_usable }
        .to raise_error(Lain::CLI::Up::TmuxUnavailable, /3\.4 is too old/)
    end

    it "composes a pane's command only when that pane is given it, and clears the session when one refuses" do
      refusing = Lain::CLI::Up::Host::Layout.new(
        editor: -> { raise Lain::Error, "no editor command" }, chat: -> { "chat" }, fresh_chat: -> { "chat" },
        input: -> { "input" }, resume_words: ["up"], provider_keys: [], editor_socket: nil
      )

      expect { host.build(refusing) }.to raise_error(Lain::Error, "no editor command")
      expect(steps.last(2)).to eq(
        [tmux("set-hook", "-t", "=lain:", "client-attached", "set-option -p -t %2 remain-on-exit failed"),
         tmux("kill-session", "-t", "=lain:")]
      )
    end
  end
end
