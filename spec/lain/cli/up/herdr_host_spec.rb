# frozen_string_literal: true

require "json"
require "socket"
require "tmpdir"

load File.expand_path("../../../../exe/lain", __dir__) unless defined?(LainCLI)

# One tmux answer, already finished.
HerdrHostSpecAnswer = Struct.new(:exitstatus, :stderr, :stdout) do
  def run_command = self
end

# The `filesystem:` duck Shell::Path.find asks: only nvim is installed.
class HerdrHostSpecNvimOnly
  def file?(path) = path == "/fake/bin/nvim"
  def executable?(path) = file?(path)
end

# The herdr behind the spec's socket: `layout.apply` numbers the leaves it is given the way herdr
# does and starts a terminal in each, `tab.get` answers a tab's label and `pane.get` a pane's tab
# and terminal. A chat or nvim leaf whose command matches one still running exits at once, as a
# second `lain chat` on one input socket or a second nvim on one listen socket does. The spec can
# close, relabel or move what herdr holds the way a human would, restore a session the way a herdr
# restart does (same ids, bare shells on fresh terminals), forget every id, answer `pane.get` with
# no pane in it, or make a method vanish the whole session as it is asked.
class HerdrHostSpecHerdr
  attr_accessor :protocol, :vanishing, :dying, :odd_panes

  def initialize(path)
    @protocol = 22
    @tabs = {}
    @panes = {}
    @made = 1
    @generation = 1
    @vanishing = nil
    @dying = false
    @server = HerdrApiStandIn.new(path) { |request| answer(request) }
  end

  def path = @server.path
  def requests = @server.requests
  def methods_asked = @server.methods_asked
  def applied = requests.select { |request| request["method"] == "layout.apply" }.map { |request| request["params"] }
  def tab_ids = @tabs.keys
  def panes_in(tab) = @panes.select { |_, pane| pane[:tab] == tab }.keys
  def close_pane(pane) = @panes.delete(pane)
  def relabel(tab, label) = @tabs[tab] = label

  def close_tabs
    @tabs.clear
    @panes.clear
  end

  def move_pane(pane, to:)
    @tabs[to] ||= "user work"
    @panes.fetch(pane)[:tab] = to
  end

  def restore
    @generation += 1
    @panes.each { |id, pane| pane.update(terminal: terminal(id), command: nil) }
  end

  def forget
    close_tabs
    @made = 1
    @generation += 1
  end

  def close = @server.close

  private

  def answer(request)
    params = request["params"]
    return vanish(request["method"]) if request["method"] == vanishing

    case request["method"]
    when "ping" then { "result" => { "type" => "pong", "version" => "0.9.5", "protocol" => protocol } }
    when "layout.apply" then { "result" => { "type" => "layout_apply", "layout" => built(params) } }
    when "tab.get" then tab(params["tab_id"])
    when "pane.get" then odd_panes ? { "result" => "not a pane" } : pane(params["pane_id"])
    else { "result" => { "type" => "ok" } }
    end
  end

  def vanish(method)
    close_tabs
    missing(method, "gone")
  end

  def tab(id)
    return missing("tab", id) unless @tabs.key?(id)

    { "result" => { "type" => "tab_info", "tab" => { "tab_id" => id, "label" => @tabs[id] } } }
  end

  def pane(id)
    found = @panes[id]
    return missing("pane", id) unless found

    { "result" => { "type" => "pane_info",
                    "pane" => { "pane_id" => id, "tab_id" => found[:tab], "terminal_id" => found[:terminal] } } }
  end

  def missing(noun, id) = { "error" => { "code" => "#{noun}_not_found", "message" => "no #{noun} #{id}" } }
  def terminal(pane) = "term_#{@generation}_#{pane}"

  def built(params)
    tab_id = "w1:t#{@made += 1}"
    @tabs[tab_id] = params["tab_label"]
    count = 0
    numbered = lambda do |node|
      if node["type"] == "pane"
        id = "w1:p#{count + (@made * 10)}"
        count += 1
        start(id, tab_id, node)
        next node.merge("pane_id" => id)
      end

      node.merge("first" => numbered.call(node["first"]), "second" => numbered.call(node["second"]))
    end
    { "workspace_id" => params.fetch("workspace_id", "w1"), "tab_id" => tab_id,
      "root" => numbered.call(params["root"]) }
  end

  def start(id, tab, leaf)
    command = leaf["command"].last
    return if leaf["label"] == "chat" && dying
    return if %w[chat nvim].include?(leaf["label"]) && @panes.values.any? { |pane| pane[:command] == command }

    @panes[id] = { tab:, terminal: terminal(id), command: }
  end
end

RSpec.describe Lain::CLI::Up::HerdrHost do
  around do |example|
    held = ENV.to_h.slice("XDG_RUNTIME_DIR", "OLLAMA_API_KEY")
    Dir.mktmpdir("herdr-host") do |dir|
      @dir = File.realpath(dir)
      @stand_in = HerdrHostSpecHerdr.new(File.join(@dir, "herdr.sock"))
      ENV.update("HERDR_ENV" => "1", "HERDR_SOCKET_PATH" => @stand_in.path, "HERDR_PANE_ID" => "w1:p1",
                 "XDG_RUNTIME_DIR" => File.join(@dir, "run"), "OLLAMA_API_KEY" => "spec-key")
      example.run
      # lain never closes a herdr tab or pane, whatever the example drove.
      closing = @stand_in.methods_asked & %w[tab.close pane.close]
      raise "lain asked herdr to close: #{closing}" if closing.any?
    ensure
      @stand_in&.close
    end
  ensure
    %w[HERDR_ENV HERDR_SOCKET_PATH HERDR_PANE_ID XDG_RUNTIME_DIR OLLAMA_API_KEY].each { |name| ENV.delete(name) }
    ENV.update(held)
  end

  let(:cwd) { File.join(@dir, "project").tap { |path| FileUtils.mkdir_p(path) } }
  let(:tmux_calls) { [] }
  let(:paths) { Lain::Paths.new(env: ENV) }
  let(:accepted) { ->(*, **) { HerdrHostSpecAnswer.new(0, "", "") } }

  before do
    allow(Lain::Shell::Out).to receive(:new) do |*argv, **|
      tmux_calls << argv
      answer = { "-V" => "tmux 3.6", "split-window" => "%2", "new-session" => "%1",
                 "display-message" => "0 " }.find { |word, _| argv.include?(word) }&.last
      HerdrHostSpecAnswer.new(argv.include?("has-session") ? 1 : 0, "", "#{answer}\n")
    end
  end

  def options(**overrides) = { session: "lain", socket: nil, nvim: false, nvim_socket: nil }.merge(overrides)

  def launch(**)
    Lain::CLI::Up.from_options(options(**), chat_args: %w[--provider ollama-cloud], path: cwd, preflight_run: accepted)
  end

  def leaves(node)
    node["type"] == "pane" ? [node] : [*leaves(node["first"]), *leaves(node["second"])]
  end

  def record_path = Dir.glob(File.join(@dir, "run", "lain", "up", "#{paths.project_hash(cwd)}-lain-*.json")).sole
  def built = %w[ping layout.apply pane.get pane.get pane.focus]

  describe "when lain up runs inside herdr" do
    it "builds the chat over its input pane in a new tab, with 1 layout.apply" do
      plan = launch.launch_plan(nested: false, env: ENV)

      expect(@stand_in.methods_asked).to eq(built)
      apply = @stand_in.applied.sole
      expect(apply).to include("tab_label" => "lain: project", "focus" => true)
      expect(apply["root"]).to include("type" => "split", "direction" => "down", "ratio" => 0.84)
      expect(leaves(apply["root"]).map { |leaf| leaf["label"] }).to eq(["chat", "lain input"])
      expect(plan.argv).to be_nil
      expect(plan.messages.last).to eq("created herdr tab 'lain: project'")
    end

    it "runs each leaf as argv in the project, the pane commands under sh -c" do
      launch.call(env: ENV)

      chat, input = leaves(@stand_in.applied.sole["root"])
      expect([chat, input].map { |leaf| [leaf["cwd"], leaf["command"].first(2)] }).to all(eq([cwd, ["sh", "-c"]]))
      expect(chat["command"].last).to include("chat", "--input", "--provider ollama-cloud")
      expect(input["command"].last).to include("input", "--socket")
    end

    it "hands the chat the provider key it needs, and no leaf the launching pane's HERDR_PANE_ID" do
      launch.call(env: ENV)

      chat, input = leaves(@stand_in.applied.sole["root"])
      expect(chat["env"]).to eq("OLLAMA_API_KEY" => "spec-key", "TMUX" => "")
      expect(input["env"]).to eq("TMUX" => "")
    end

    it "opens the tab in the launching pane's workspace when herdr names it" do
      ENV["HERDR_WORKSPACE_ID"] = "w7"

      launch.call(env: ENV)

      expect(@stand_in.applied.sole).to include("workspace_id" => "w7")
    ensure
      ENV.delete("HERDR_WORKSPACE_ID")
    end

    it "leaves the workspace to herdr when the launching pane names none" do
      launch.call(env: ENV)

      expect(@stand_in.applied.sole).not_to have_key("workspace_id")
    end

    it "names the session in the tab's label when it is not the default" do
      launch(session: "work").call(env: ENV)

      expect(@stand_in.applied.sole).to include("tab_label" => "lain: project (work)")
    end

    it "records the tab, its label and each pane's id and terminal, keyed by project, session and server" do
      launch.call(env: ENV)

      expect(JSON.parse(File.read(record_path)))
        .to eq("tab" => "w1:t2", "label" => "lain: project",
               "panes" => { "chat" => { "id" => "w1:p20", "terminal" => "term_1_w1:p20" },
                            "input" => { "id" => "w1:p21", "terminal" => "term_1_w1:p21" } })
    end

    it "refuses a directory herdr's API cannot name, pointing at the tmux cockpit" do
      odd = File.join(@dir, "caf\xE9".b).tap { |path| FileUtils.mkdir_p(path) }

      expect { Lain::CLI::Up.from_options(options, chat_args: [], path: odd, preflight_run: accepted).call(env: ENV) }
        .to raise_error(described_class::Unnamable, /--host tmux/)
      expect(@stand_in.requests).to be_empty
    end

    it "names a directory whose bytes are UTF-8 though the locale tagged them otherwise" do
      cafe = File.join(@dir, "café").b.tap { |path| FileUtils.mkdir_p(path) }

      Lain::CLI::Up.from_options(options, chat_args: [], path: cafe, preflight_run: accepted).call(env: ENV)

      expect(@stand_in.applied.sole).to include("tab_label" => "lain: café")
    end

    # Shellwords escapes a binary string byte by byte, so the composed command is no longer UTF-8
    # whatever the bytes were; the API's own check refuses it before herdr is asked.
    it "refuses chat flags the locale left untagged, before herdr builds anything" do
      cafe = File.join(@dir, "café").b

      expect do
        Lain::CLI::Up.from_options(options, chat_args: ["--root", cafe], path: cwd, preflight_run: accepted)
                     .call(env: ENV)
      end.to raise_error(Lain::Herdr::Api::Refused, /--host tmux/)
      expect(@stand_in.applied).to be_empty
    end

    it "keeps the record readable by its owner alone" do
      launch.call(env: ENV)

      expect(File.stat(record_path).mode & 0o777).to eq(0o600)
    end

    it "focuses the input pane" do
      launch.call(env: ENV)

      expect(@stand_in.requests.last).to include("method" => "pane.focus", "params" => { "pane_id" => "w1:p21" })
    end

    it "never asks tmux anything, its version included" do
      launch.launch_plan(nested: false, env: ENV)

      expect(tmux_calls.select { |argv| argv.first == "tmux" }).to be_empty
    end

    it "leaves the tmux cockpit in place when HERDR_ENV is anything but 1" do
      ENV["HERDR_ENV"] = "0"

      expect(launch.attach_command(nested: false)).to eq(["tmux", "attach", "-t", "=lain:"])
      expect(@stand_in.requests).to be_empty
    end

    it "is the host chosen by --host herdr" do
      ENV.delete("HERDR_ENV")

      launch(host: "herdr").call(env: ENV)

      expect(@stand_in.applied.size).to eq(1)
    end
  end

  describe "with the editor pane" do
    def nvim_present = Lain::CLI::Up::Binaries.new(path: "/fake/bin", filesystem: HerdrHostSpecNvimOnly.new)

    def cockpit_launch
      Lain::CLI::Up.new(session: "lain", cwd:, nvim: "", chat_args: [], chat_preflight: ->(_) { [] },
                        binaries: nvim_present, gc_schedule: -> {},
                        host: described_class.from_env(ENV, session: "lain", cwd:))
    end

    it "puts nvim left of the chat and its input pane" do
      host = described_class.from_env(ENV, session: "lain", cwd:)
      Lain::CLI::Up.new(session: "lain", cwd:, nvim: "", chat_args: [], chat_preflight: ->(_) { [] },
                        binaries: nvim_present, gc_schedule: -> {}, host:).call(env: ENV)

      root = @stand_in.applied.sole["root"]
      expect(root).to include("direction" => "right")
      expect(leaves(root).map { |leaf| leaf["label"] }).to eq(["nvim", "chat", "lain input"])
      expect(leaves(root).first["command"].last).to include("nvim")
      expect(leaves(root).map { |leaf| leaf["env"]["TMUX"] }).to all(eq(""))
      expect(JSON.parse(File.read(record_path))["panes"].transform_values { |pane| pane["id"] })
        .to eq("editor" => "w1:p20", "chat" => "w1:p21", "input" => "w1:p22")
    end

    it "reattaches to a full cockpit without a word about the editor" do
      cockpit_launch.call(env: ENV)

      report = cockpit_launch.call(env: ENV)

      expect(report.created).to be(false)
      expect(report.warnings).to be_empty
    end

    it "warns on a reattach that the nvim pane it recorded has closed" do
      cockpit_launch.call(env: ENV)
      @stand_in.close_pane("w1:p20")

      report = cockpit_launch.call(env: ENV)

      expect(report.created).to be(false)
      expect(report.warnings).to include(a_string_including("without the nvim pane"))
    end

    it "warns on a reattach that the open tab has no nvim pane" do
      launch.call(env: ENV)
      host = described_class.from_env(ENV, session: "lain", cwd:)

      report = Lain::CLI::Up.new(session: "lain", cwd:, nvim: "", chat_args: [], chat_preflight: ->(_) { [] },
                                 binaries: nvim_present, gc_schedule: -> {}, host:).call(env: ENV)

      expect(report.created).to be(false)
      expect(report.warnings).to include(a_string_including("already open without the nvim pane"))
    end
  end

  describe "a second launch" do
    def relaunch = launch.launch_plan(nested: false, env: ENV)
    def nvim_present = Lain::CLI::Up::Binaries.new(path: "/fake/bin", filesystem: HerdrHostSpecNvimOnly.new)

    def nvim_socket
      FileUtils.mkdir_p(paths.runtime_dir)
      File.join(paths.runtime_dir, "nvim-#{paths.project_hash(cwd)}.sock")
    end

    def record_path_for_write
      launch.call(env: ENV)
      @stand_in.close_tabs
      record_path
    end

    def cockpit_launch
      Lain::CLI::Up.new(session: "lain", cwd:, nvim: "", chat_args: [], chat_preflight: ->(_) { [] },
                        binaries: nvim_present, gc_schedule: -> {},
                        host: described_class.from_env(ENV, session: "lain", cwd:))
    end

    it "reattaches to the tab it built, focusing its input pane rather than building another" do
      launch.call(env: ENV)
      asked_before = @stand_in.requests.size
      plan = relaunch

      expect(@stand_in.applied.size).to eq(1)
      expect(@stand_in.methods_asked.drop(asked_before)).to eq(%w[ping pane.get pane.get tab.focus pane.focus])
      expect(@stand_in.requests.last["params"]).to eq("pane_id" => "w1:p21")
      expect(plan.messages.last).to eq("reattaching to 'lain: project'")
    end

    it "builds afresh, saying nothing, when the recorded tab is gone" do
      launch.call(env: ENV)
      @stand_in.close_tabs

      plan = relaunch

      expect(@stand_in.applied.size).to eq(2)
      expect(plan.messages.grep(/w1:t/)).to be_empty
    end

    { "w1:p21" => "input pane", "w1:p20" => "chat" }.each do |gone, role|
      it "refuses, building nothing, while the cockpit runs on after its #{role} went" do
        launch.call(env: ENV)
        @stand_in.close_pane(gone)

        expect { relaunch }.to raise_error(described_class::StillRunning,
                                           /tab 'lain: project' \(w1:t2\).*close that tab, then run lain up again/)
        expect(@stand_in.tab_ids).to eq(%w[w1:t2])
        expect(@stand_in.applied.size).to eq(1)
      end
    end

    it "names the tab by the cockpit's own label when herdr will not say what it is called now" do
      launch.call(env: ENV)
      @stand_in.relabel("w1:t2", "my notes")
      @stand_in.close_pane("w1:p21")
      @stand_in.vanishing = "tab.get"

      expect { relaunch }.to raise_error(described_class::StillRunning, /tab 'lain: project' \(w1:t2\)/)
    end

    it "names the tab by the label a human gave it since" do
      launch.call(env: ENV)
      @stand_in.relabel("w1:t2", "my notes")
      @stand_in.close_pane("w1:p21")

      expect { relaunch }.to raise_error(described_class::StillRunning, /tab 'my notes' \(w1:t2\)/)
    end

    it "refuses, building nothing, while the editor runs on in a tab whose chat has gone" do
      cockpit_launch.call(env: ENV)
      %w[w1:p21 w1:p22].each { |pane| @stand_in.close_pane(pane) }

      expect { cockpit_launch.call(env: ENV) }.to raise_error(described_class::StillRunning, /editor.*w1:t2/)
      expect(@stand_in.applied.size).to eq(1)
    end

    it "names the tab of the first recorded pane still running when they run in different tabs" do
      cockpit_launch.call(env: ENV)
      @stand_in.close_pane("w1:p21")
      @stand_in.move_pane("w1:p22", to: "w1:t9")

      expect { cockpit_launch.call(env: ENV) }
        .to raise_error(described_class::StillRunning,
                        /\Athe editor of this cockpit still runs in tab 'lain: project' \(w1:t2\)/)
    end

    it "builds silently over recorded panes that are not objects" do
      File.write(record_path_for_write, JSON.generate({ "tab" => "w1:t2", "panes" => { "chat" => nil, "input" => 7 } }))

      relaunch

      expect(@stand_in.applied.size).to eq(2)
    end

    it "builds silently when no recorded pane is left" do
      launch.call(env: ENV)
      %w[w1:p20 w1:p21].each { |pane| @stand_in.close_pane(pane) }

      plan = relaunch

      expect(@stand_in.applied.size).to eq(2)
      expect(plan.messages.grep(/w1:t/)).to be_empty
    end

    it "reattaches to its live chat and input whatever the human renamed the tab" do
      launch.call(env: ENV)
      @stand_in.relabel("w1:t2", "my cockpit")

      relaunch

      expect(@stand_in.applied.size).to eq(1)
      expect(@stand_in.methods_asked.last(2)).to eq(%w[tab.focus pane.focus])
    end

    it "reattaches to its input pane in the tab it was moved to" do
      launch.call(env: ENV)
      @stand_in.move_pane("w1:p21", to: "w1:t9")

      relaunch

      expect(@stand_in.applied.size).to eq(1)
      expect(@stand_in.requests.last(2).map { |request| request["params"] })
        .to eq([{ "tab_id" => "w1:t9" }, { "pane_id" => "w1:p21" }])
    end

    it "ignores a record another herdr server wrote" do
      launch.call(env: ENV)
      other = HerdrHostSpecHerdr.new(File.join(@dir, "other.sock"))
      ENV["HERDR_SOCKET_PATH"] = other.path

      launch.call(env: ENV)

      expect(other.methods_asked).to eq(built)
    ensure
      other&.close
    end

    it "builds silently when a herdr restart kept the ids but started fresh terminals" do
      launch.call(env: ENV)
      @stand_in.restore

      plan = relaunch

      expect(@stand_in.applied.size).to eq(2)
      expect(@stand_in.methods_asked).not_to include("tab.focus")
      expect(plan.messages.grep(/w1:t/)).to be_empty
    end

    it "neither reattaches to nor names another project's live cockpit that reuses the recorded ids" do
      elsewhere = File.join(@dir, "b", "project").tap { |path| FileUtils.mkdir_p(path) }
      launch.call(env: ENV)
      @stand_in.forget
      Lain::CLI::Up.from_options(options, chat_args: [], path: elsewhere, preflight_run: accepted).call(env: ENV)

      plan = relaunch

      expect(@stand_in.tab_ids).to eq(%w[w1:t2 w1:t3])
      expect(@stand_in.methods_asked).not_to include("tab.focus")
      expect(plan.messages.grep(/w1:t/)).to be_empty
    end

    it "reads a pane herdr answers with no pane in it as gone" do
      launch.call(env: ENV)
      @stand_in.close_tabs
      @stand_in.odd_panes = true

      expect { relaunch }.to raise_error(described_class::PaneDied)
      expect(@stand_in.methods_asked).not_to include("tab.focus")
    end

    it "builds afresh, saying nothing, when the tab vanishes between the question and the focus" do
      launch.call(env: ENV)
      @stand_in.vanishing = "tab.focus"

      report = launch.call(env: ENV)

      expect(report.created).to be(true)
      expect(report.warnings).to be_empty
      expect(@stand_in.applied.size).to eq(2)
    end

    it "builds silently over a record that is not a JSON object" do
      launch.call(env: ENV)
      @stand_in.close_tabs
      File.write(record_path, "[1]")

      plan = relaunch

      expect(@stand_in.applied.size).to eq(2)
      expect(plan.messages.grep(/w1:t/)).to be_empty
    end

    it "refuses, naming the tab left behind, when the fresh chat exits as it starts" do
      @stand_in.dying = true

      expect { relaunch }.to raise_error(described_class::PaneDied,
                                         /chat pane exited as it started.*tab 'lain: project' \(w1:t2\) still holds/)
    end

    it "records the panes that survived a chat dying at once, so the next launch refuses beside them" do
      @stand_in.dying = true
      expect { relaunch }.to raise_error(described_class::PaneDied)
      @stand_in.dying = false

      expect { relaunch }.to raise_error(described_class::StillRunning,
                                         /\Athe input pane of this cockpit still runs in tab 'lain: project' \(w1:t2\)/)
      expect(@stand_in.tab_ids).to eq(%w[w1:t2])
    end

    it "passes any refusal but a missing pane through as herdr's own" do
      @stand_in.vanishing = "pane.get"

      expect { relaunch }.to raise_error(Lain::Herdr::Api::Refused, /pane\.get_not_found/)
    end

    it "refuses rather than leave a fresh tab without a chat when an old record misses a running chat" do
      launch.call(env: ENV)
      File.write(record_path, JSON.generate({ "tab" => "w1:t2", "label" => "lain: project",
                                              "panes" => { "chat" => "w1:p20", "input" => "w1:p21" } }))

      expect { relaunch }.to raise_error(described_class::PaneDied, /w1:t3/)
    end

    it "refuses, building nothing, while a chat it has no record of listens on this cockpit's input socket" do
      chat = UNIXServer.new(Lain::CLI::InputSocket.path(cwd:, name: "lain", paths:))

      expect { relaunch }
        .to raise_error(described_class::StillRunning, /already listens.*tab or tmux session.*--session NAME for/)
      expect(@stand_in.applied).to be_empty
    ensure
      chat&.close
    end

    it "suggests a second cockpit without the editor when the chat's socket is taken and the editor is wanted" do
      chat = UNIXServer.new(Lain::CLI::InputSocket.path(cwd:, name: "lain", paths:))

      expect { cockpit_launch.call(env: ENV) }.to raise_error(described_class::StillRunning, /--session NAME --no-nvim/)
    ensure
      chat&.close
    end

    it "refuses, building nothing, while an nvim it has no record of listens on the editor socket" do
      nvim = UNIXServer.new(nvim_socket)

      expect { cockpit_launch.call(env: ENV) }
        .to raise_error(described_class::StillRunning,
                        /something already listens on .*most likely the nvim of another lain cockpit.*--no-nvim/)
      expect(@stand_in.applied).to be_empty
    ensure
      nvim&.close
    end

    it "lets a cockpit without the editor build beside an nvim it has no record of" do
      nvim = UNIXServer.new(nvim_socket)

      relaunch

      expect(@stand_in.applied.size).to eq(1)
    ensure
      nvim&.close
    end
  end

  describe "with a tmux-only flag" do
    it "refuses --socket, naming the flag and --host tmux" do
      expect { launch(socket: "mine") }
        .to raise_error(Lain::CLI::Up::Host::TmuxOnlyFlag, /--socket.*--host tmux/)
      expect(@stand_in.requests).to be_empty
    end

    it "reads an empty --nvim-socket as the derived socket, not a tmux-only flag" do
      launch(nvim: true, nvim_socket: "").call(env: ENV)

      expect(@stand_in.applied.size).to eq(1)
    end

    it "refuses --nvim-socket, naming the flag and --host tmux" do
      expect { launch(nvim: true, nvim_socket: File.join(@dir, "nvim.sock")) }
        .to raise_error(Lain::CLI::Up::Host::TmuxOnlyFlag, /--nvim-socket.*--host tmux/)
      expect(@stand_in.requests).to be_empty
    end
  end

  describe "with --host tmux inside herdr" do
    it "asks herdr nothing and attaches to tmux as before" do
      up = launch(host: "tmux")
      up.call(env: {})

      expect(@stand_in.requests).to be_empty
      expect(up.attach_command(nested: false)).to eq(["tmux", "attach", "-t", "=lain:"])
    end
  end

  describe "through the exe" do
    def run_up(argv)
      allow(Kernel).to receive(:exec)
      allow(LainCLI::ChatPreflightFork).to receive(:wiring).and_return(preflight_run: accepted)
      out = StringIO.new
      $stdout = out
      LainCLI.start(argv, debug: true)
      out.string
    ensure
      $stdout = STDOUT
    end

    it "prints the tab's label and execs nothing" do
      said = run_up(["up", cwd, "--no-nvim"])

      expect(said).to include("created herdr tab 'lain: project'")
      expect(Kernel).not_to have_received(:exec)
    end

    it "takes --host" do
      allow(Lain::CLI::Up).to receive(:from_options).and_call_original

      run_up(["up", cwd, "--no-nvim", "--host", "herdr"])

      expect(Lain::CLI::Up).to have_received(:from_options).with(hash_including("host" => "herdr"), anything)
    end

    context "when herdr speaks another protocol" do
      before { @stand_in.protocol = 23 }

      it "refuses, naming both versions, and builds nothing" do
        expect { run_up(["up", cwd, "--no-nvim"]) }.to raise_error(Thor::Error, /protocol 23.*protocol 22/)
        expect(@stand_in.methods_asked).to eq(["ping"])
      end
    end
  end
end
