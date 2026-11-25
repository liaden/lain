# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Frontend::InputPane::Reseat do
  let(:client_height) { 30 }
  let(:pane_height) { 11 }
  let(:editor) { true }
  let(:refusals) { 0 }
  let(:herdr_env) do
    { "LAIN_UP_HOST" => "herdr", "HERDR_SOCKET_PATH" => stand_in.path, "HERDR_PANE_ID" => "w1:p2" }
  end

  around do |example|
    Dir.mktmpdir("reseat") do |dir|
      @dir = dir
      @layouts_asked = 0
      example.run
    ensure
      @stand_in&.close
    end
  end

  def leaf(id) = { "type" => "pane", "pane_id" => id }

  def split(direction, first, second)
    { "type" => "split", "direction" => direction, "first" => first, "second" => second }
  end

  # The cockpit's tree as herdr exports it: the chat above the input pane, with the editor beside them or not.
  def tree
    stack = split("down", leaf("w1:p3"), leaf("w1:p2"))
    editor ? split("right", leaf("w1:p1"), stack) : stack
  end

  def rect(left, top, height) = { "x" => left, "y" => top, "width" => 80, "height" => height }

  # The geometry the same tree has at `client_height`, the input pane being `pane_height` tall.
  def layout
    chat = client_height - pane_height
    stack = rect(editor ? 80 : 0, 0, client_height)
    splits = [{ "id" => "split_0_root", "direction" => editor ? "right" : "down", "rect" => rect(0, 0, client_height) }]
    splits << { "id" => "split_1_1", "direction" => "down", "rect" => stack } if editor
    panes = [{ "pane_id" => "w1:p3", "rect" => rect(stack["x"], 0, chat) },
             { "pane_id" => "w1:p2", "rect" => rect(stack["x"], chat, pane_height) }]
    panes << { "pane_id" => "w1:p1", "rect" => rect(0, 0, client_height) } if editor
    { "tab_id" => "w1:t1", "area" => { "height" => client_height }, "panes" => panes, "splits" => splits }
  end

  def refusal = { "error" => { "code" => "pane_not_found", "message" => "no such pane" } }

  def requested = @requested ||= Thread::Queue.new

  def answer(request)
    requested << request
    return :silent if @unanswered

    case request["method"]
    when "pane.layout" then (@layouts_asked += 1) <= refusals ? refusal : { "result" => { "layout" => layout } }
    when "layout.export" then { "result" => { "layout" => { "tab_id" => "w1:t1", "root" => tree } } }
    else { "result" => {} }
    end
  end

  def stand_in = @stand_in ||= HerdrApiStandIn.new(File.join(@dir, "herdr.sock")) { |request| answer(request) }

  def ratios = stand_in.requests.select { |request| request["method"] == "layout.set_split_ratio" }

  # The signal is delivered to this process, as herdr's resize would deliver it to the pane.
  def resized(task, times: 1)
    times.times do
      asked = stand_in.methods_asked.count("pane.layout")
      Process.kill("WINCH", Process.pid)
      pumped_until(task, reason: "the round asked herdr") { stand_in.methods_asked.count("pane.layout") > asked }
      settle_for(task, 0.1)
    end
  end

  def resized_while_watching(reseat, times: 1)
    Sync { |task| reseat.watching(task) { resized(task, times:) } }
  end

  describe "on the herdr host" do
    subject(:reseat) { described_class.from_env(herdr_env) }

    context "with the editor beside the chat and the input pane" do
      it "sends 1 layout.set_split_ratio for the stack's split, leaving the input pane 6 rows at a 30 row client" do
        resized_while_watching(reseat)

        expect(ratios.size).to eq(1)
        expect(ratios.first["params"]).to include("pane_id" => "w1:p2", "path" => [true])
        expect(ratios.first["params"]["ratio"] * client_height).to be_within(0.1).of(client_height - 6 - 2)
      end
    end

    context "without the editor, where the stack is the root" do
      let(:editor) { false }

      it "sends the root's own path" do
        resized_while_watching(reseat)

        expect(ratios.map { |request| request["params"]["path"] }).to eq([[]])
      end
    end

    it "asks the layout of the pane herdr named, and the tree of its tab" do
      resized_while_watching(reseat)

      expect(stand_in.requests.first(2)).to match(
        [a_hash_including("method" => "pane.layout", "params" => { "pane_id" => "w1:p2" }),
         a_hash_including("method" => "layout.export", "params" => { "tab_id" => "w1:t1" })]
      )
    end

    context "when the pane already has 6 rows" do
      let(:pane_height) { 8 }

      it "sends no ratio" do
        resized_while_watching(reseat)

        expect(ratios).to be_empty
      end
    end

    context "when the client is too short to hold the pane's rows" do
      let(:client_height) { 8 }
      let(:pane_height) { 3 }

      it "sends no ratio rather than a negative one" do
        resized_while_watching(reseat)

        expect(ratios).to be_empty
      end
    end

    context "when herdr refuses the first round" do
      let(:refusals) { 1 }

      it "re-seats on the next one" do
        resized_while_watching(reseat, times: 2)

        expect(ratios.size).to eq(1)
      end
    end

    context "when herdr answers a layout of another shape" do
      it "re-seats on the next round, once the shape is right" do
        broken = true
        allow(self).to receive(:layout).and_wrap_original do |original|
          shape = original.call
          broken ? shape.except("area", "splits") : shape
        end
        Sync do |task|
          reseat.watching(task) do
            resized(task)
            broken = false
            resized(task)
          end
        end

        expect(ratios.size).to eq(1)
      end
    end

    it "asks once for a burst of signals" do
      Sync do |task|
        reseat.watching(task) do
          5.times { Process.kill("WINCH", Process.pid) }
          pumped_until(task, reason: "a round") { stand_in.methods_asked.include?("layout.set_split_ratio") }
          settle_for(task, 0.2)
        end
      end

      expect(stand_in.methods_asked.count("pane.layout")).to be < 5
    end

    it "leaves the handler it found in place when the watch ends" do
      before = SignalTrapHygiene.handler("WINCH")
      resized_while_watching(reseat)

      expect(SignalTrapHygiene.handler("WINCH")).to eq(before)
    end

    it "can watch again after a watch ended" do
      2.times { resized_while_watching(reseat) }

      expect(ratios.size).to eq(2)
    end
  end

  describe "when the herdr host's environment is incomplete" do
    it "falls back to doing nothing without a pane id" do
      expect(described_class.from_env(herdr_env.except("HERDR_PANE_ID"))).to be(described_class::Idle)
    end

    it "falls back to doing nothing without a socket" do
      expect(described_class.from_env(herdr_env.except("HERDR_SOCKET_PATH"))).to be(described_class::Idle)
    end
  end

  describe "on the tmux host" do
    subject(:reseat) { described_class.from_env({}) }

    it "installs no SIGWINCH handler" do
      before = SignalTrapHygiene.handler("WINCH")
      inside = Sync { |task| reseat.watching(task) { SignalTrapHygiene.handler("WINCH") } }

      expect(inside).to eq(before)
    end

    it "yields its block's value" do
      expect(Sync { |task| reseat.watching(task) { :ran } }).to eq(:ran)
    end
  end

  describe "inside the pane" do
    let(:keyboard) { IO.pipe }
    let(:tty) do
      Lain::Frontend::TTY.new(channel: Lain::Channel.new, output: StringIO.new, pastel: Pastel.new(enabled: false),
                              history_path: File.join(@dir, "history"), state_path: File.join(@dir, "state.json"))
    end

    after do
      raise("pane thread outlived its example") unless @running.nil? || @running.kill.join(5)

      keyboard.each(&:close)
    end

    # Its own end, so the handler is put back by the pane and not by a thread kill.
    def ended_by_term
      Process.kill("TERM", Process.pid)
      expect(@running.join(5)).not_to be_nil
    end

    it "re-seats on SIGWINCH while it waits for a chat, from the environment it was started in" do
      # Never answered, so the pane's end cannot land on a reply being written to it.
      @unanswered = true
      stub_const("ENV", ENV.to_h.merge(herdr_env))
      pane = Lain::Frontend::InputPane.new(path: File.join(@dir, "input.sock"), tty:, input: keyboard.first, tick: 0.01)
      @running = Thread.new { pane.run }

      request = nil
      wait_until(reason: "the pane asked herdr for its layout") do
        Process.kill("WINCH", Process.pid)
        request = requested.pop(timeout: WaitUntil::POLL)
      end
      expect(request["method"]).to eq("pane.layout")
      ended_by_term
    end
  end
end
