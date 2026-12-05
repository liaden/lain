# frozen_string_literal: true

require "fileutils"
require "open3"
require "pastel"
require "rbconfig"
require "shellwords"
require "stringio"
require "tmpdir"

RSpec.describe Lain::Frontend::TTY do
  # What a TERMINAL reads as a line break, which is the property the arrival
  # note and the inbox listing actually claim -- `"\n"` alone is the pin that
  # a lone `\r` walks straight through.
  def line_break = /[\r\n\v\f\u{0085}\u{2028}\u{2029}]/

  let(:channel) { Lain::Channel.new }
  let(:output) { StringIO.new }
  let(:input) { StringIO.new }
  let(:tty) { described_class.new(channel:, output:, input:) }

  def tool_output(tool_use_id: "tu_1", stream: :stdout, bytes: "hello\n")
    Lain::Telemetry::ToolOutput.new(tool_use_id:, stream:, bytes:)
  end

  # Reline::HISTORY is process-global (Reline::History < Array), so every example
  # that touches it must restore the pre-existing content -- otherwise a line
  # pushed by one example leaks into the next.
  #
  # Reline.core.config is process-global too, and the interactive prompt now
  # reads the human's inputrc to resolve the editing mode. Without the
  # INPUTRC override these examples run against whatever dotfile the developer
  # happens to own -- an inputrc saying `set editing-mode vi` puts Reline in a
  # different keymap for every example that follows, and reset_variables also
  # drops any key binding a sibling spec file registered. Nothing here fails
  # without it today; it is here so that "passes on my machine" and "passes"
  # stay the same sentence.
  around do |example|
    original = Reline::HISTORY.to_a
    original_inputrc = ENV.fetch("INPUTRC", nil)
    ENV["INPUTRC"] = File.join(Dir.tmpdir, "lain-spec-no-such-inputrc")
    Reline.core.config.reset_variables
    Reline::HISTORY.clear
    example.run
    Reline::HISTORY.clear
    Reline::HISTORY.concat(original)
    ENV["INPUTRC"] = original_inputrc
    Reline.core.config.reset_variables
  end

  describe "a tool call's lines" do
    let(:timers) { [] }
    let(:tty) do
      described_class.new(channel:, output:, input:, alternate_screen: false,
                          after: ->(delay, &fire) { timers << [delay, fire] })
    end

    def call_event(phase, **over)
      ended = phase == "end"
      Lain::Telemetry::ToolCalled.new(tool_use_id: "toolu_7ntz", tool: "bash", summary: "cargo test", phase:,
                                      outcome: ("ok" if ended), seconds: (0.4 if ended), **over)
    end

    def show(event)
      channel.push(event)
      tty.drain_and_render
    end

    def rows = output.string.lines.map { |row| row.sub(/\A\S+ /, "").chomp }

    it "prints only the finish line for a call that ends before the start delay" do
      show(call_event("start"))
      show(call_event("end"))
      timers.map(&:last).each(&:call)

      expect(rows).to eq(["▸ [7ntz] bash cargo test  ok 400ms"])
    end

    it "waits 2 seconds before saying a call is running" do
      show(call_event("start"))

      expect(timers.map(&:first)).to eq([2])
    end

    it "prints a running line for a call still open at the delay, then the finish line" do
      show(call_event("start"))
      timers.map(&:last).each(&:call)
      show(call_event("end"))

      expect(rows).to eq(["▸ [7ntz] bash cargo test … running", "▸ [7ntz] bash cargo test  ok 400ms"])
    end

    it "says nothing for a call still open when the chat has shut down" do
      tty.run { show(call_event("start")) }
      timers.map(&:last).each(&:call)

      expect(rows).to eq([])
    end
  end

  # What production actually announces and lists -- a whole Question::Set
  # wearing the one clamped line the inbox rows show
  # (Tools::AskHuman::Announcement). A bare String is still legal on both
  # seams, and the examples that pass one cover that arm.
  def announced(*ids, body: nil)
    questions = ids.map { |id| Lain::Question.new(id:, body: body || "which #{id}?") }
    Lain::Tools::AskHuman::Announcement.new(Lain::Question::Set.new(questions:))
  end

  # The OTHER value this seam carries: a human's own reply, measured and
  # handed back. Built exactly as `AskHuman#reopened` builds it, because what
  # is being pinned is how the surfaces render the production value.
  def handed_back(bytes)
    Lain::Tools::AskHuman::Ceiling.handback(Lain::Tools::AskHuman::Ceiling.overrun("L" * bytes))
  end

  def ceiling = Lain::Tools::AskHuman::Ceiling::BOUND.limit

  describe "#drain_and_render" do
    it "renders every currently-queued event and returns how many it rendered" do
      channel.push(tool_output(bytes: "first\n"))
      channel.push(tool_output(bytes: "second\n"))

      expect(tty.drain_and_render).to eq(2)
      expect(output.string).to include("first").and include("second")
    end

    it "attributes rendered output by tool_use_id and stream" do
      channel.push(tool_output(tool_use_id: "tu_abc", stream: :stderr, bytes: "boom\n"))

      tty.drain_and_render

      expect(output.string).to include("tu_abc").and include("stderr").and include("boom")
    end

    it "does not block and renders nothing when the channel is empty" do
      expect(tty.drain_and_render).to eq(0)
      expect(output.string).to eq("")
    end
  end

  describe "a files_written record" do
    it "prints 1 stamped line when drained from a real channel" do
      stamped = described_class.new(channel:, output:, pastel: Pastel.new(enabled: false),
                                    wall_clock: -> { Time.new(2026, 10, 8, 13, 14, 1) })
      channel.push(Lain::Telemetry::FilesWritten.new(role: "lain", paths: ["lib/a.rb"]))
      channel.push(tool_output(bytes: "raw\n"))

      stamped.drain_and_render

      expect(output.string).to start_with("13:14:01 wrote lib/a.rb\n").and include("[tu_1 stdout] raw")
    end
  end

  describe "an assistant_text record" do
    it "draws the text as a response line, above the tool output that follows it" do
      channel.push(Lain::Telemetry::AssistantText.new(text: "Here are the paragraphs"))
      channel.push(tool_output(bytes: "raw\n"))

      tty.drain_and_render

      expect(output.string).to match(/Here are the paragraphs.*\n.*\[tu_1 stdout\] raw/m)
    end
  end

  describe "a reply holding joined characters" do
    it "reaches the terminal with a joined emoji and a flag unchanged" do
      joined = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467} \u{1F1EB}\u{1F1F7}"
      channel.push(Lain::Telemetry::AssistantText.new(text: joined))

      tty.drain_and_render

      expect(output.string).to include(joined)
    end
  end

  describe "#run" do
    it "enters the alternate screen before yielding and restores it after" do
      tty.run { channel.close }

      expect(output.string).to start_with(described_class::ALTERNATE_SCREEN_ON)
      expect(output.string).to end_with(described_class::ALTERNATE_SCREEN_OFF)
    end

    it "leaves the screen alone when told not to draw an alternate one" do
      Dir.mktmpdir do |dir|
        described_class.new(channel:, output:, history_path: File.join(dir, "history"),
                            alternate_screen: false).run { channel.close }
      end

      expect(output.string).not_to include(described_class::ALTERNATE_SCREEN_ON, described_class::ALTERNATE_SCREEN_OFF)
    end

    it "restores the main screen even when the yielded block raises" do
      expect { tty.run { raise "boom" } }.to raise_error("boom")

      expect(output.string).to end_with(described_class::ALTERNATE_SCREEN_OFF)
    end

    it "drains and renders events pushed before the block closes the channel" do
      channel.push(tool_output(bytes: "streamed live\n"))

      tty.run { channel.close }

      expect(output.string).to include("streamed live")
    end

    it "renders its ToolOutput events, ignores unrelated events, and exits on close" do
      channel.push(tool_output(bytes: "mine\n"))
      channel.push(Lain::Telemetry::Dropped.new(count: 3))

      tty.run { channel.close }

      expect(output.string).to include("mine")
    end

    it "yields self, so a caller can drive #prompt / #render_response inside the block" do
      yielded = nil
      tty.run do |handle|
        yielded = handle
        channel.close
      end

      expect(yielded).to be(tty)
    end

    it "closes the channel on the way out even if the block does not" do
      tty.run { :noop }

      expect(channel).to be_closed
    end
  end

  describe "when its terminal hangs up" do
    let(:failure) { Errno::EIO }
    let(:hung) do
      kind = failure
      Class.new(StringIO) do
        attr_accessor :armed, :reached

        def tty? = true

        %i[print puts write flush].each do |name|
          define_method(name) do |*args|
            self.reached = reached.to_i + 1 if armed
            raise kind if armed

            super(*args)
          end
        end
      end.new
    end
    let(:console) { instance_double(IO, tty?: true, raw!: nil, console_mode: :before, :console_mode= => nil) }
    let(:coordinator) { instance_double(Lain::CLI::Shutdown, signal: nil) }
    let(:tty) { described_class.new(channel:, output: hung, input: console) }

    def open_countdown = tty.render_countdown(deadline: 100, options: { coordinator: })

    before { allow(console).to receive(:read_nonblock).and_raise(IO::EAGAINWaitReadable) }

    it "leaves a countdown window open at the hangup restored, with the channel closed" do
      tty.run do
        open_countdown
        hung.armed = true
      end

      expect(console).to have_received(:console_mode=).with(:before)
      expect(channel).to be_closed
    end

    it "restores the mode even when the terminal's ioctl fails with EIO" do
      allow(console).to receive(:console_mode=).and_raise(Errno::EIO)

      expect { tty.run { open_countdown } }.not_to raise_error
      expect(console).to have_received(:console_mode=).with(:before)
    end

    it "drains the events pushed after the hangup and stops drawing" do
      hung.armed = true
      3.times { channel.push(tool_output) }

      expect { tty.run { channel.close } }.not_to raise_error
      expect(hung.reached).to eq(1)
    end

    it "draws no more once it is gone, at a prompt or while closing" do
      hung.armed = true

      expect { tty.compose("you> ") }.not_to raise_error
      expect { tty.run { :noop } }.not_to raise_error
      expect(hung.reached).to eq(1)
    end

    it "attempts to leave the alternate screen when the terminal is still there" do
      tty.run { :noop }

      expect(hung.string).to end_with(Lain::Frontend::TTY::ALTERNATE_SCREEN_OFF)
    end

    it "lets a pipe's EPIPE surface as it does without the wrapper" do
      pipe = Class.new(StringIO) do
        def tty? = false
        def print(*) = raise(Errno::EPIPE)
      end.new

      piped = described_class.new(channel:, output: pipe, input:, alternate_screen: false)

      expect { piped.run { channel.push(tool_output) } }.to raise_error(Errno::EPIPE)
    end

    it "keeps an inbox note written after the hangup from raising" do
      hung.armed = true

      expect { tty.render_arrival("which one?") }.not_to raise_error
      expect(hung.reached).to eq(1)
    end

    context "when the erase of an open countdown fails for a full disk" do
      let(:failure) { Errno::ENOSPC }

      it "restores the mode and lets the failure surface" do
        expect do
          tty.run do
            open_countdown
            hung.armed = true
          end
        end.to raise_error(Errno::ENOSPC)
        expect(console).to have_received(:console_mode=).with(:before)
      end
    end

    describe "#run's ensure" do
      it "runs every restoring step though one raises, and surfaces the first failure" do
        calm = described_class.new(channel:, output:, input:)
        countdown = calm.instance_variable_get(:@countdown)
        allow(countdown).to receive(:stop).and_raise(Errno::ENOSPC)

        expect { calm.run { :noop } }.to raise_error(Errno::ENOSPC)
        expect(output.string).to end_with(Lain::Frontend::TTY::ALTERNATE_SCREEN_OFF)
      end

      it "runs the later steps past an Interrupt and lets it surface over an earlier failure" do
        calm = described_class.new(channel:, output:, input:)
        allow(calm.instance_variable_get(:@calls)).to receive(:clear).and_raise(Errno::ENOSPC)
        allow(calm.instance_variable_get(:@countdown)).to receive(:stop).and_raise(Interrupt)
        indicator = calm.instance_variable_get(:@indicator)
        allow(indicator).to receive(:stop)

        expect { calm.run { :noop } }.to raise_error(Interrupt)
        expect(indicator).to have_received(:stop)
        expect(output.string).to end_with(Lain::Frontend::TTY::ALTERNATE_SCREEN_OFF)
      end
    end
  end

  # The prompt reads {Lain::StatusFeed}'s published `.lain/state.json` and
  # shows a warmth glyph -- a snapshot taken once, as the prompt is composed for
  # the line editor (interface-integration.md's fixed-prompt limitation), never
  # mid-wait.
  describe "prompt warmth" do
    around do |example|
      Dir.mktmpdir { |dir| @state_dir = dir and example.run }
    end

    def state_path
      File.join(@state_dir, ".lain", "state.json")
    end

    def write_state(cache_deadline:)
      FileUtils.mkdir_p(File.dirname(state_path))
      File.write(state_path, JSON.generate({ "cache_deadline" => cache_deadline, "fleet" => [], "inbox_count" => 0 }))
    end

    def write_raw(bytes)
      FileUtils.mkdir_p(File.dirname(state_path))
      File.write(state_path, bytes)
    end

    # A fixed wall clock ("now" = epoch 1_000) so warm/cold is a plain
    # before/after comparison against a deadline written into the fixture
    # file -- no real time passes and no example races a real deadline.
    def tty_with_state(state_path: self.state_path, output_tty: true)
      allow(output).to receive(:tty?).and_return(output_tty)
      described_class.new(channel:, output:, state_path:, wall_clock: -> { Time.at(1_000) },
                          pastel: Pastel.new(enabled: false))
    end

    it "renders a warm glyph when the deadline is still ahead of now" do
      write_state(cache_deadline: Time.at(1_500).utc.iso8601)

      composed = tty_with_state.compose("> ")

      expect(composed).to include(Lain::StatusFeed::Reading::WARM)
      expect(composed).not_to include(Lain::StatusFeed::Reading::COLD)
    end

    # The same file {Lain::StatusFeed} and `lain up` default to, ASKED of
    # the one locator rather than composed a third time. The locator is stubbed
    # to answer a path it would never derive, and only that path holds a warm
    # deadline, so a default composed here reads nothing and renders the bare
    # prompt. The chdir keeps a regressed default inside the tmpdir rather than
    # letting it find the real repo's own `.lain/`.
    it "asks the ONE project locator for its state path rather than composing one" do
      elsewhere = File.join(@state_dir, "the-locator-said-here", "state.json")
      FileUtils.mkdir_p(File.dirname(elsewhere))
      File.write(elsewhere, JSON.generate({ "cache_deadline" => Time.at(1_500).utc.iso8601 }))
      allow(Lain::ProjectDir).to receive(:new).and_return(instance_double(Lain::ProjectDir, state_path: elsewhere))
      allow(output).to receive(:tty?).and_return(true)

      composed = Dir.chdir(@state_dir) do
        described_class.new(channel:, output:, wall_clock: -> { Time.at(1_000) },
                            pastel: Pastel.new(enabled: false)).compose("> ")
      end

      expect(composed).to include(Lain::StatusFeed::Reading::WARM)
    end

    it "renders a cold glyph when the deadline has already passed" do
      write_state(cache_deadline: Time.at(500).utc.iso8601)

      expect(tty_with_state.compose("> ")).to include(Lain::StatusFeed::Reading::COLD)
    end

    it "renders today's bare prompt when no state file has ever been published" do
      expect(tty_with_state(state_path: File.join(@state_dir, "never-written", "state.json")).compose("> "))
        .to eq("> ")
    end

    it "renders today's bare prompt when the feed exists but has no cache_deadline yet" do
      write_state(cache_deadline: nil)

      expect(tty_with_state.compose("> ")).to eq("> ")
    end

    # Review fix round: the reviewer reproduced a crash where a syntactically
    # valid state.json with a semantically bad cache_deadline reached
    # Time.iso8601 uncaught, taking down the whole prompt loop -- not just the
    # glyph. The contract is "never raise at the prompt, for any file
    # content", so every malformed shape below must degrade to the bare
    # prompt exactly like a missing file does.
    it "renders today's bare prompt when the state file is not valid JSON" do
      write_raw("not json at all {{{")

      expect(tty_with_state.compose("> ")).to eq("> ")
    end

    it "renders today's bare prompt when cache_deadline is not a parseable timestamp" do
      write_state(cache_deadline: "not-a-real-timestamp")

      expect(tty_with_state.compose("> ")).to eq("> ")
    end

    it "renders today's bare prompt when the published JSON's top level is not a Hash" do
      write_raw(JSON.generate([1, 2, 3]))

      expect(tty_with_state.compose("> ")).to eq("> ")
    end

    it "leaves non-tty output byte-identical to today: no glyph, no escapes" do
      write_state(cache_deadline: Time.at(1_500).utc.iso8601)

      expect(tty_with_state(output_tty: false).compose("> ")).to eq("> ")
      expect(output.string).to eq("")
    end
  end

  # The prompt string is composed through a {Lain::Frontend::PromptComposer} seam. The
  # default renderer is the null one, and the five `"> "` assertions above are
  # its contract: with nobody composing anything, the bytes the line editor
  # receives are exactly the ones it received before the seam existed. What
  # {#compose} answers is what the pump hands the line editor.
  describe "prompt composition" do
    around do |example|
      Dir.mktmpdir { |dir| @prompt_dir = dir and example.run }
    end

    def tty_with_renderer(renderer)
      described_class.new(channel:, output:, prompt_renderer: renderer,
                          history_path: File.join(@prompt_dir, "history"))
    end

    it "answers the composed line for the line editor" do
      expect(tty_with_renderer(->(text:, **) { "opus 42% #{text}" }).compose("> ")).to eq("opus 42% > ")
    end

    it "writes every line but the final one to the screen BEFORE the editor takes over" do
      tty_with_renderer(->(text:, **) { "model: opus\ncontext: 42%\n#{text}" }).compose("> ")

      expect(output.string).to eq("model: opus\ncontext: 42%\n")
    end

    # Reline escapes a newline in its prompt to a literal backslash-n
    # (line_editor.rb), so a multi-line rendering has to be split here or it
    # arrives mangled.
    it "never lets a newline reach the line editor" do
      expect(tty_with_renderer(->(text:, **) { "model: opus\ncontext: 42%\n#{text}" }).compose("> ")).to eq("> ")
    end

    it "shows today's prompt, and no header, when the renderer raises" do
      expect(tty_with_renderer(->(**) { raise Lain::ContextWindow::UnknownModel, "no model configured" }).compose("> "))
        .to eq("> ")
    end

    # A degraded renderer is reported through the same warning line an
    # unwritable history file uses -- once, above the prompt, never instead
    # of it.
    it "renders a warning line for a broken renderer rather than failing silently" do
      tty_with_renderer(->(**) { raise Lain::ContextWindow::UnknownModel, "no model configured" }).compose("> ")

      expect(output.string).to eq("warning: prompt renderer unavailable (no model configured)\n")
    end

    it "still prepends the warmth glyph the null renderer was handed" do
      allow(output).to receive(:tty?).and_return(true)
      state = File.join(@prompt_dir, "state.json")
      File.write(state, JSON.generate({ "cache_deadline" => Time.at(1_500).utc.iso8601 }))

      composed = described_class.new(channel:, output:, state_path: state, pastel: Pastel.new(enabled: false),
                                     wall_clock: -> { Time.at(1_000) }, history_path: File.join(@prompt_dir, "history"))
                                .compose("> ")

      expect(composed).to eq("#{Lain::StatusFeed::Reading::WARM} > ")
    end
  end

  describe "history (XDG state)" do
    around do |example|
      Dir.mktmpdir { |dir| @history_dir = dir and example.run }
    end

    def history_path
      File.join(@history_dir, "history")
    end

    def tty_with_history(history_path: self.history_path)
      described_class.new(channel:, output:, history_path:)
    end

    # Up-arrow walks THIS session's lines. The file is one undifferentiated pool
    # across every project and every concurrent `lain up` pane, so loading it
    # made recall a merge of other people's panes ordered by whoever flushed
    # first -- see {Lain::Frontend::TTY::History}'s comment.
    it "does not load the history file into Reline::HISTORY, so recall is this session's" do
      File.write(history_path, "first command\nsecond command\n")

      tty_with_history.run { channel.close }

      expect(Reline::HISTORY.to_a).to be_empty
    end

    # The other half of the same rule: the file is still WRITTEN, and appended to
    # rather than started fresh, so a project-scoped recall has something to read
    # later. A prior session's line is the fixture precisely because it is what
    # this class no longer hands to the prompt.
    it "appends past an earlier session's lines rather than replacing them" do
      File.write(history_path, "from an earlier session\n")

      tty_with_history.remember("this session's line")

      expect(File.read(history_path)).to eq("from an earlier session\nthis session's line\n")
    end

    it "writes an accepted line to disk before the next prompt" do
      tty_with_history.remember("remember me")

      expect(File.read(history_path)).to eq("remember me\n")
    end

    it "creates the history file owner-only (0600) at open(), with no chmod window" do
      expect(File).not_to receive(:chmod)

      tty_with_history.remember("secret-adjacent line")

      expect(File.stat(history_path).mode & 0o777).to eq(0o600)
    end

    it "appends rather than truncating across multiple accepted lines" do
      history_tty = tty_with_history
      %w[one two].each { |line| history_tty.remember(line) }

      expect(File.read(history_path)).to eq("one\ntwo\n")
    end

    describe "a history path left as a directory of pointer files" do
      let(:pointer_name) { "pointers-0123456789abcdef.json" }
      let(:key) { "0123456789ab" }

      def legacy_pointers
        FileUtils.mkdir_p(File.join(history_path, key))
        File.write(File.join(history_path, key, pointer_name), "{}")
      end

      it "moves the pointer files beside it and keeps the prompt history" do
        legacy_pointers

        tty_with_history.remember("kept line")

        expect(File.read(history_path)).to eq("kept line\n")
        expect(File.read(File.join(@history_dir, "history-pointers", key, pointer_name))).to eq("{}")
        expect(output.string.downcase).not_to include("warning")
      end

      it "keeps the copy already in history-pointers when both hold the same pointer file" do
        legacy_pointers
        FileUtils.mkdir_p(File.join(@history_dir, "history-pointers", key))
        File.write(File.join(@history_dir, "history-pointers", key, pointer_name), "newer")

        tty_with_history.remember("kept line")

        expect(File.read(history_path)).to eq("kept line\n")
        expect(File.read(File.join(@history_dir, "history-pointers", key, pointer_name))).to eq("newer")
        expect(output.string.downcase).not_to include("warning")
      end

      it "leaves a directory holding anything else alone and warns once" do
        legacy_pointers
        File.write(File.join(history_path, "notes.txt"), "mine")

        history_tty = tty_with_history
        %w[a b].each { |line| history_tty.remember(line) }

        expect(File.read(File.join(history_path, "notes.txt"))).to eq("mine")
        expect(File.exist?(File.join(history_path, key, pointer_name))).to be(true)
        expect(output.string.downcase.scan("warning").size).to eq(1)
      end

      it "leaves a link inside it alone and warns" do
        FileUtils.mkdir_p(File.join(history_path, key))
        File.symlink("/nonexistent-target", File.join(history_path, key, pointer_name))

        tty_with_history.remember("x")

        expect(File.symlink?(File.join(history_path, key, pointer_name))).to be(true)
        expect(File.exist?(File.join(@history_dir, "history-pointers"))).to be(false)
        expect(output.string.downcase).to include("warning")
      end

      it "leaves a symlinked key directory alone and warns" do
        elsewhere = File.join(@history_dir, "elsewhere")
        FileUtils.mkdir_p(elsewhere)
        File.write(File.join(elsewhere, pointer_name), "{}")
        FileUtils.mkdir_p(history_path)
        File.symlink(elsewhere, File.join(history_path, key))

        tty_with_history.remember("x")

        expect(File.symlink?(File.join(history_path, key))).to be(true)
        expect(File.exist?(File.join(elsewhere, pointer_name))).to be(true)
        expect(output.string.downcase).to include("warning")
      end

      it "appends through a link to a regular file without a warning" do
        real = File.join(@history_dir, "dotfiles-history")
        File.write(real, "old\n")
        File.symlink(real, history_path)

        tty_with_history.remember("new")

        expect(File.read(real)).to eq("old\nnew\n")
        expect(output.string.downcase).not_to include("warning")
      end

      it "appends through a dangling link without a warning" do
        real = File.join(@history_dir, "dotfiles-history")
        File.symlink(real, history_path)

        tty_with_history.remember("new")

        expect(File.read(real)).to eq("new\n")
        expect(output.string.downcase).not_to include("warning")
      end

      it "leaves a link at the path alone and warns" do
        elsewhere = File.join(@history_dir, "elsewhere")
        FileUtils.mkdir_p(File.join(elsewhere, key))
        File.write(File.join(elsewhere, key, pointer_name), "{}")
        File.symlink(elsewhere, history_path)

        tty_with_history.remember("x")

        expect(File.symlink?(history_path)).to be(true)
        expect(File.exist?(File.join(elsewhere, key, pointer_name))).to be(true)
        expect(output.string.downcase).to include("warning")
      end
    end

    it "degrades loudly-but-usable when the history location is unwritable" do
      blocking_file = File.join(@history_dir, "blocked")
      File.write(blocking_file, "not a directory")
      unwritable_path = File.join(blocking_file, "history")

      expect { tty_with_history(history_path: unwritable_path).remember("still works") }.not_to raise_error

      expect(output.string.downcase).to include("warning")
    end

    it "renders exactly one warning even after repeated failed writes" do
      blocking_file = File.join(@history_dir, "blocked")
      File.write(blocking_file, "not a directory")
      unwritable_path = File.join(blocking_file, "history")

      history_tty = tty_with_history(history_path: unwritable_path)
      %w[a b].each { |line| history_tty.remember(line) }

      expect(output.string.downcase.scan("warning").size).to eq(1)
    end
  end

  describe "#render_response markdown" do
    let(:colored) { Pastel.new(enabled: true) }
    let(:styling_tty) do
      described_class.new(channel:, output:, input:, pastel: colored,
                          theme: Lain::Frontend::Theme.new(pastel: colored, detect: -> { 256 }))
    end

    def respond(frontend, text)
      frontend.render_response(Lain::Response.new(content: [{ "type" => "text", "text" => text }],
                                                  stop_reason: :end_turn))
    end

    it "paints bold and code and drops their markers" do
      respond(styling_tty, "Use **bold** and `code`")

      expected = [colored.cyan("Use "), colored.bold("bold"), colored.cyan(" and "), colored.yellow("code")].join

      expect(output.string).to start_with("#{expected}\n")
    end

    it "paints a heading without hashes and bullets with the glyph" do
      respond(styling_tty, "## Plan\n- one")

      expect(output.string.split("\n").first(2)).to eq([colored.bold("Plan"),
                                                        "#{colored.dim("•")}#{colored.cyan(" one")}"])
    end
  end

  describe "#render_response" do
    it "prints the response's text" do
      response = Lain::Response.new(
        content: [{ "type" => "text", "text" => "the answer is 4" }],
        stop_reason: :end_turn
      )

      tty.render_response(response)

      expect(output.string).to include("the answer is 4")
    end
  end

  # A command's structured answer. Each segment is painted under the token
  # IT named, so the frontend never has to know what a command's parts mean.
  describe "#render_renderable" do
    let(:colored) { Pastel.new(enabled: true) }
    let(:styling_tty) do
      described_class.new(channel:, output:, input:, pastel: colored,
                          theme: Lain::Frontend::Theme.new(pastel: colored, detect: -> { 256 }))
    end

    it "prints the renderable's words" do
      tty.render_renderable(Lain::Renderable.new.plain("cache ").with(:warm, "warm"))

      expect(output.string).to include("cache warm")
    end

    it "paints each segment under its own token, never one style over them all" do
      styling_tty.render_renderable(Lain::Renderable.new.plain("cache ").with(:warm, "warm"))

      expect(output.string).to include("cache #{colored.green("warm")}")
    end

    it "closes a command's answer exactly as it closes a model's turn" do
      response = Lain::Response.new(content: [{ "type" => "text", "text" => "same words" }],
                                    stop_reason: :end_turn)
      turn = StringIO.new
      described_class.new(channel:, output: turn, input:).render_response(response)

      tty.render_renderable(Lain::Renderable.new.with(:response, "same words"))

      expect(output.string).to eq(turn.string)
    end
  end

  describe "soft wrapping at the terminal width" do
    let(:colored) { Pastel.new(enabled: true) }
    let(:terminal) { Class.new(StringIO) { def tty? = true }.new }
    let(:output) { terminal }
    let(:tty) do
      pastel = Pastel.new(enabled: false)
      described_class.new(channel:, output:, input:, pastel:)
    end
    let(:wide_text) { "the quick brown fox jumps over the lazy dog" }

    def respond(frontend, text)
      frontend.render_response(Lain::Response.new(content: [{ "type" => "text", "text" => text }],
                                                  stop_reason: :end_turn))
    end

    def body_lines = output.string.split("\n")[0..-2]

    before { allow(TTY::Screen).to receive(:width).and_return(20) }

    it "breaks a response between words" do
      respond(tty, wide_text)

      expect(body_lines).to eq(["the quick brown fox", "jumps over the lazy", "dog"])
    end

    it "breaks a status line between words, with the time on the first line only" do
      stamped = described_class.new(channel:, output:, pastel: Pastel.new(enabled: false),
                                    wall_clock: -> { Time.new(2026, 10, 8, 13, 14, 1) })

      stamped.render_held("next please and then another")

      expect(output.string.split("\n").first).to eq("13:14:01 held as")
    end

    it "keeps a coloured line of 18 visible characters on one line" do
      styled = described_class.new(channel:, output:, input:, pastel: colored,
                                   theme: Lain::Frontend::Theme.new(pastel: colored, detect: -> { 256 }))

      styled.render_renderable(Lain::Renderable.new.with(:warm, "a" * 8).plain(" ").with(:warm, "b" * 9))

      expect(body_lines.size).to eq(1)
    end

    it "wraps a command's answer too" do
      tty.render_renderable(Lain::Renderable.new.plain(wide_text))

      expect(body_lines).to eq(["the quick brown fox", "jumps over the lazy", "dog"])
    end

    it "keeps the indentation of a code block that fits, without its fence lines" do
      respond(tty, "```ruby\n  def run\n    work( now)\n  end\n```")

      expect(body_lines).to eq(["  def run", "    work( now)", "  end"])
    end

    it "does not wrap a fenced block's lines, which have no fence left to say so" do
      code = "#{"a" * 15} #{"b" * 15}"

      respond(tty, "some words that wrap\n```\n#{code}\n```")

      expect(body_lines).to eq(["some words that wrap", code])
    end

    it "renders a decorated assistant text's block the same way" do
      code = "#{"a" * 15} #{"b" * 15}"
      text = Lain::Telemetry::AssistantText.new(text: "```\n#{code}\n```")

      tty.send(:render, text)

      expect(output.string.split("\n")).to include(code)
    end

    it "draws the rule with a box glyph, the width of the screen, under UTF-8" do
      allow(Encoding).to receive(:default_external).and_return(Encoding::UTF_8)
      respond(tty, "ok")

      expect(output.string.split("\n").last).to eq("\u2500" * 20)
    end

    it "keeps the ASCII rule, the width of the screen, when the locale is not UTF-8" do
      allow(Encoding).to receive(:default_external).and_return(Encoding::US_ASCII)
      respond(tty, "ok")

      expect(output.string.split("\n").last).to eq("-" * 20)
    end

    it "keeps the ASCII rule on a pipe even under UTF-8" do
      allow(Encoding).to receive(:default_external).and_return(Encoding::UTF_8)
      allow(output).to receive(:tty?).and_return(false)
      respond(tty, "ok")

      expect(output.string.split("\n").last).to eq("-" * 20)
    end

    it "wraps the body of a question the agent asks" do
      tty.render_question(wide_text)

      expect(output.string.split("\n").drop(1)).to eq(["the quick brown fox", "jumps over the lazy", "dog"])
    end

    it "wraps the document a plain chat prints for a question" do
      tty.render_asked(announced("db", body: wide_text), from: "researcher")

      expect(output.string.split("\n").map { |line| Lain::Ext::Prompt.width(line) }).to all(be <= 20)
    end

    it "wraps the inbox listing" do
      row = Struct.new(:question, :from, :asked_at).new(announced("db", body: wide_text), "orchestrator", Time.at(880))

      tty.drain_inbox([row], reader: ->(_prompt) { "" }) { |_answer| nil }

      expect(output.string.split("\n").map { |line| Lain::Ext::Prompt.width(line) }).to all(be <= 20)
    end

    it "joins the rows of a note printed over a raw terminal with a carriage return" do
      Sync do
        tty.drawing(-> { false }) { tty.render_warning(wide_text) }
      end

      expect(output.string).to start_with("the quick brown fox\r\njumps over the lazy\r\ndog\n")
    end

    it "joins the rows of a closing line with a carriage return" do
      closing = Class.new(String) { def closed = yield(("word " * 8).strip) }.new("[y/N] ")

      Sync do |task|
        released = Async::Notification.new
        drawn = task.async { tty.drawing(-> { false }) { output.print("[y/N] ").then { released.wait } } }
        tty.close_prompt(closing)
        released.signal
        drawn.wait
      end

      expect(output.string.gsub("\r\n", "")).not_to include("\n")
    end

    it "does not wrap a tool's streamed chunk, which is not a line" do
      channel.push(tool_output(bytes: "x" * 50))
      tty.drain_and_render

      expect(output.string).to eq("[tu_1 stdout] #{"x" * 50}")
    end

    it "wraps every row of a stamped status line without stamping the continuations" do
      stamped = described_class.new(channel:, output:, pastel: Pastel.new(enabled: false),
                                    wall_clock: -> { Time.new(2026, 10, 8, 13, 14, 1) })

      stamped.render_held("next please and then another")

      expect(output.string.split("\n")).to eq(["13:14:01 held as", "your next prompt:", "next please and then",
                                               "another"])
    end

    it "passes the lines of a fenced code block through whole" do
      code = "x = [#{(1..12).to_a.join(", ")}]"
      respond(tty, "intro words that are long enough\n```\n#{code}\n```")

      expect(body_lines).to eq(["intro words that are", "long enough", code])
    end

    it "leaves output that is not a terminal alone" do
      piped = StringIO.new
      described_class.new(channel:, output: piped, input:).render_response(
        Lain::Response.new(content: [{ "type" => "text", "text" => wide_text }], stop_reason: :end_turn)
      )

      expect(piped.string).to start_with("#{wide_text}\n")
    end

    it "wraps a line-shaped channel event" do
      channel.push(Lain::Telemetry::ProviderRetry.new(attempt: 1, will_retry_in: 2.0, status: 529, reason: wide_text))
      tty.drain_and_render

      expect(output.string.split("\n").map { |line| Lain::Ext::Prompt.width(line) }).to all(be <= 20)
    end
  end

  describe "the time on a status line" do
    let(:now) { Time.new(2026, 10, 8, 13, 14, 1) }
    let(:stamped) do
      described_class.new(channel:, output:, pastel: Pastel.new(enabled: false), wall_clock: -> { now })
    end
    let(:speaking) do
      Class.new(String) do
        def queued = yield("! agent asks to run bash(\"ls\")")
        def closed = yield("-- denied after 5:00 with no answer")
        def dropped = yield("! agent asks to run bash(\"ls\")  -- decided by timeout: denied")
      end.new("[y/N] ")
    end

    it "formats the injected wall clock as HH:MM:SS ahead of the text" do
      expect(stamped.stamp("hello")).to eq("13:14:01 hello")
    end

    it "echoes a typed prompt after the time, as you>" do
      stamped.render_prompt_echo("say hi")

      expect(output.string).to eq("13:14:01 you> say hi\n")
    end

    it "indents the continuation lines of a pasted paragraph under the first" do
      stamped.render_prompt_echo("one\ntwo\nthree")

      expect(output.string.lines).to eq(["13:14:01 you> one\n", "              two\n", "              three\n"])
    end

    it "echoes an answered set as a stamped heading over one line per question" do
      stamped.render_answer_echo(["device-sync: Haven't decided", "out-of-scope: Barcode scanning, Pantry inventory"])

      expect(output.string.lines).to eq(["13:14:01 answered the agent's questions\n",
                                         "  device-sync: Haven't decided\n",
                                         "  out-of-scope: Barcode scanning, Pantry inventory\n"])
    end

    it "cuts an answer line too long to be a reminder" do
      stamped.render_answer_echo(["why: #{"x" * 5_000}"])

      expect(output.string.bytesize).to be < 300
    end

    it "shows a control character in an answer echo rather than sending it to the screen" do
      stamped.render_answer_echo(["why: a\e[201~b"])

      expect(output.string).not_to include("\e")
    end

    it "shows a control character the human typed rather than sending it to the screen" do
      stamped.render_prompt_echo("a\e[201~b")

      expect(output.string).not_to include("\e")
    end

    it "says a line typed mid-run went to the agent as a note, after the time" do
      stamped.render_human_note("prefer Syncthing")

      expect(output.string).to eq("13:14:01 note for the agent: prefer Syncthing\n")
    end

    it "indents a pasted note's continuation lines under its first" do
      stamped.render_human_note("one\ntwo")

      expect(output.string.lines).to eq(["13:14:01 note for the agent: one\n", "#{" " * 29}two\n"])
    end

    it "shows a control character in a note rather than sending it to the screen" do
      stamped.render_human_note("a\e[201~b")

      expect(output.string).not_to include("\e")
    end

    it "says a note still pending as a run ends joins the next prompt" do
      stamped.render_note_waiting

      expect(output.string).to eq("13:14:01 your note joins your next prompt\n")
    end

    it "starts a held-line notice with the time" do
      stamped.render_held("next please")

      expect(output.string).to start_with("13:14:01 held as your next prompt: next please")
    end

    it "starts a queued approval's arrival with the time" do
      stamped.queue_prompt(speaking)

      expect(output.string).to start_with("13:14:01 ! agent asks to run")
    end

    it "starts a dropped approval's line with the time" do
      stamped.drop_prompt(speaking)

      expect(output.string).to start_with("13:14:01 ! agent asks to run")
    end

    it "gives a timeout its own time, read when it lapses" do
      times = [Time.new(2026, 10, 8, 13, 14, 1), Time.new(2026, 10, 8, 13, 19, 1)].each
      clocked = described_class.new(channel:, output:, pastel: Pastel.new(enabled: false),
                                    layers: -> { Lain::Mode::LayerSet.new([:quiet]) },
                                    wall_clock: -> { times.next })

      clocked.queue_prompt(speaking)
      clocked.close_prompt(speaking)

      expect(output.string.lines.map { |line| line[/\A\d\d:\d\d:\d\d/] }).to eq(%w[13:14:01 13:19:01])
    end

    it "starts the line saying a held line did not answer with the time" do
      stamped.render_held_not_an_answer(question: false)

      expect(output.string).to start_with("13:14:01 ")
    end

    it "starts a question's arrival line with the time" do
      stamped.render_arrival("which one?")

      expect(output.string).to start_with("13:14:01 ? ")
    end

    it "rings the bell with the stamped summons" do
      rung = []
      belled = described_class.new(channel:, output:, pastel: Pastel.new(enabled: false),
                                   wall_clock: -> { now }, tmux: ->(note) { rung << note },
                                   layers: -> { Lain::Mode::LayerSet.new([:notify]) })

      belled.queue_prompt(speaking)

      expect(rung.first).to start_with("13:14:01 ")
    end

    it "stamps from the real clock when none is injected" do
      described_class.new(channel:, output:, pastel: Pastel.new(enabled: false)).render_held("x")

      expect(output.string).to match(/\A\d\d:\d\d:\d\d held as your next prompt/)
    end

    it "writes the model's reply without a time" do
      stamped.render_response(Lain::Response.new(content: [{ "type" => "text", "text" => "plain prose" }],
                                                 stop_reason: :end_turn))

      expect(output.string).to start_with("plain prose")
    end
  end

  describe "#render_held_not_an_answer" do
    it "says the held line did not answer the question and names /inbox and :LainReply" do
      tty.render_held_not_an_answer(question: true)

      expect(output.string).to include("does not answer the question", "/inbox", ":LainReply")
    end

    it "says the held line did not answer the approval and names /approve" do
      tty.render_held_not_an_answer(question: false)

      expect(output.string).to include("does not answer the approval", "/approve")
    end
  end

  describe "#render_error" do
    it "prints the message" do
      tty.render_error("something broke")

      expect(output.string).to include("something broke")
    end
  end

  # A pending ask_human question is surfaced synchronously so the human
  # sees what they are answering before #prompt reads the reply -- like
  # #render_response, it bypasses the Channel (a finished exchange, not a
  # concurrently-arriving stream).
  describe "#render_question" do
    it "prints the question the agent put to the human" do
      tty.render_question("which config file should I edit?")

      expect(output.string).to include("which config file should I edit?")
    end
  end

  describe "#mask_with" do
    let(:masking) { ->(text) { text.gsub("hunter2-shapeless", "[redacted]") } }
    let(:question) { "is hunter2-shapeless the password?" }

    it "masks the question block" do
      tty.mask_with(masking)
      tty.render_question(question)

      expect(output.string).to include("[redacted]")
      expect(output.string).not_to include("hunter2-shapeless")
    end

    it "masks the arrival line" do
      tty.mask_with(masking)
      tty.render_arrival(question)

      expect(output.string).to include("[redacted]")
      expect(output.string).not_to include("hunter2-shapeless")
    end

    it "masks the headlines listed under a multi-question arrival" do
      tty.mask_with(masking)
      tty.render_arrival(announced("db", "region", body: "is hunter2-shapeless ok?"))

      expect(output.string).to include("[redacted]")
      expect(output.string).not_to include("hunter2-shapeless")
    end

    it "masks the question a plain chat answers at its prompt" do
      tty.mask_with(masking)
      tty.render_asked(announced("hunter2-shapeless"))

      expect(output.string).to include("[redacted]")
      expect(output.string).not_to include("hunter2-shapeless")
    end

    it "prints byte for byte with no mask" do
      tty.render_question(question)
      tty.render_arrival(question)

      expect(output.string).to include(question)
    end
  end

  # A question ARRIVES as a one-line note -- never the modal inline block
  # render_question prints -- so the human keeps their prompt and drains at
  # their own pace (/inbox, or the nvim buffer).
  describe "#render_arrival" do
    let(:tty) { described_class.new(channel:, output:, input:, layers: -> { Lain::Mode::LayerSet.new([:quiet]) }) }

    it "renders exactly one line naming the question and pointing at /inbox" do
      tty.render_arrival("which database should staging use?")

      expect(output.string).to include("which database should staging use?")
      expect(output.string).to include("/inbox")
      expect(output.string.chomp).not_to include("\n")
    end

    # Production announces a whole Question::Set wearing a one-line
    # summary (Tools::AskHuman::Announcement), and the note now names who is
    # stuck as well as both surfaces that can answer it.
    it "names the asker and points at the editor's inbox as well as /inbox" do
      tty.render_arrival(announced("db"), from: "researcher")

      expect(output.string).to include("researcher").and include("which db?")
      expect(output.string).to include("-- answer in lain://inbox, or /inbox")
      expect(output.string.chomp).not_to match(line_break)
    end

    it "lists each question's headline under the note, capped at 6 lines" do
      tty.render_arrival(announced("db", "region", "budget", "deploy", "owner"), from: "orchestrator")

      expect(output.string.lines.first).to include("5 questions").and include("orchestrator")
      expect(output.string).not_to include("more)")
      expect(output.string.lines.drop(1).map(&:strip)).to eq(["db. which db?", "region. which region?",
                                                              "budget. which budget?", "deploy. which deploy?",
                                                              "owner. which owner?"])
    end

    it "caps the listed headlines at 6 lines for a larger set" do
      tty.render_arrival(announced(*%w[a b c d e f g h]), from: "orchestrator")

      expect(output.string.lines.drop(1).first(6).map(&:strip)).to eq(%w[a b c d e f].map { |id|
        "#{id}. which #{id}?"
      })
      expect(output.string.lines.last).to include("2 more in /inbox")
      expect(output.string.lines.size).to eq(8)
    end

    it "prints all 7 headlines rather than 6 plus a line saying 1 more" do
      tty.render_arrival(announced(*%w[a b c d e f g]), from: "orchestrator")

      expect(output.string.lines.drop(1).map(&:strip)).to eq(%w[a b c d e f g].map { |id| "#{id}. which #{id}?" })
    end

    it "scrubs terminal escapes and carriage returns out of each listed headline" do
      tty.render_arrival(announced("db", "region", body: "pick one\e[2J\rATTACKER"), from: "orchestrator")

      listed = output.string.lines.drop(1).join
      expect(listed).to include("db. pick one").and include("ATTACKER")
      expect(listed).not_to match(/\e\[2J|\r/)
    end

    it "stays one note line, with no listing, for a lone question" do
      tty.render_arrival(announced("db"), from: "researcher")

      expect(output.string.lines.size).to eq(1)
    end

    it "shows every line of a lone multi-line question under the note, not one joined line" do
      body = "approve, alt-path, or skip?\ncontext one\ncontext two\ncontext three"
      tty.render_arrival(announced("db", body:), from: "researcher")

      note, *rest = output.string.lines
      expect(note).to include("? researcher")
      expect(rest.map(&:strip)).to eq(["approve, alt-path, or skip?", "context one", "context two", "context three"])
    end

    it "keeps the control strip on each line of a lone multi-line question" do
      body = "first\e[2J line\a\0\e]0;title\a\u009b\nsecond\e[1A line"
      tty.render_arrival(announced("db", body:), from: "researcher")

      shown = output.string.lines.drop(1).map(&:strip)
      expect(shown).to eq(["first line", "second line"])
      expect(shown.join).not_to match(/[[:cntrl:]]/)
    end

    it "stays one note line for a five-question set of multi-line bodies" do
      tty.render_arrival(announced("db", "region", "budget", "deploy", "owner",
                                   body: "which database?\n\n| a | b |\n| - | - |"),
                         from: "orchestrator")

      expect(output.string).to include("which database?").and include("5 questions")
      expect(output.string.lines).to all(satisfy { |line| !line.chomp.match?(line_break) })
    end

    # A lone \r holds no "\n" and still redraws the line from column 0, so the
    # note's own line must hold none, whatever the body after it carries.
    it "keeps the note line free of terminal line breaks" do
      tty.render_arrival(announced("db", body: "harmless question\rATTACKER OWNS THIS LINE"),
                         from: "researcher")

      expect(output.string.lines.first.chomp).not_to match(line_break)
      expect(output.string).to include("researcher").and include("lain://inbox, or /inbox")
    end

    # A handback's BYTES are the measurement followed by every byte of the
    # reply -- the payload has to reach the notifier and the document below --
    # so the note reads its `#summary` like an Announcement's. Read as a bare
    # String it printed the whole reply as one unwrapped terminal line: 64 KiB
    # for the smallest overrun there is, and megabytes for a pasted log.
    it "states a handback's measurement in a note far smaller than the reply it measured" do
      handback = handed_back(ceiling + 1)

      tty.render_arrival(handback, from: "chat")

      expect(output.string).to include("over the ceiling of #{ceiling}").and include("type `send`")
      expect(output.string.bytesize).to be < (handback.bytesize / 50)
      expect(output.string.chomp).not_to match(line_break)
    end

    # The width is bounded by the digits in a byte count rather than by the
    # payload, so five megabytes costs the same line as sixty-four kilobytes.
    it "stays the same bounded line for a five-megabyte reply" do
      tty.render_arrival(handed_back(5 * 1024 * 1024), from: "chat")

      expect(output.string.bytesize).to be < 400
      expect(output.string.chomp).not_to match(line_break)
    end

    it "clamps a long asker name to the width the sender column already uses" do
      tty.render_arrival(announced("db"), from: "an-agent-with-a-very-long-name-indeed")

      expect(output.string).to include("an-agent-with-a-ver ")
      expect(output.string).not_to include("long-name-indeed")
    end
  end

  # A plain chat's question is answered at the very next prompt, so the note
  # says so, and the questions themselves are printed above it -- a set cut to
  # its first line is one a human cannot answer.
  describe "#render_asked" do
    let(:plain) { described_class.new(channel:, output:, pastel: Pastel.new(enabled: false), layers: -> { Lain::Mode::LayerSet.new([:quiet]) }) }

    it "points below rather than at a buffer this chat has no editor for, and prints the document" do
      plain.render_asked(announced("db", "region", body: "which one?\n\n| a | b |"), from: "researcher")

      arrival, *document = output.string.lines
      expect(arrival).to include("researcher", "-- answer below, or /inbox")
      expect(arrival).not_to include("lain://inbox")
      expect(document.join).to include("| a | b |").and include("type a reply")
      expect(document.join).not_to match(/nvim/i)
    end

    # A handback's document is the whole oversized reply, which the drain shows
    # when asked and an arrival must not put in the scrollback.
    it "prints no document for a reply handed back" do
      plain.render_asked(handed_back(ceiling + 1), from: "chat")

      expect(output.string.lines.size).to eq(1)
    end

    it "keeps the arrival itself one terminal line" do
      plain.render_asked(announced("db", body: "harmless question\rATTACKER OWNS THIS LINE"), from: "researcher")

      expect(output.string.lines.first.chomp).not_to match(line_break)
    end
  end

  describe "a gate's question in the chat pane" do
    let(:plain) { described_class.new(channel:, output:, pastel: Pastel.new(enabled: false), layers: -> { Lain::Mode::LayerSet.new([:quiet]) }) }
    let(:grammar) { Lain::Epic::GateReply::INSTRUCTION }
    let(:wave_grammar) { Lain::Epic::GateReply::WAVE_INSTRUCTION }

    def gate(lines: 3, kind: :gate)
      reply = kind == :wave ? wave_grammar : grammar
      body = ["Approve the stage? (fact 1)", *(2..lines).map { |n| "gate fact #{n}" }, reply]
      Lain::Epic::GateQuestion.new(body.join("\n"), kind:, reply:)
    end

    def printed_since(mark) = output.string[mark..].lines.reject { _1.strip.empty? }

    it "prints the full reply grammar with the first gate only" do
      plain.render_asked(gate, from: "epic")
      plain.render_asked(gate, from: "epic")

      expect(output.string.scan(grammar).size).to eq(1)
    end

    it "ends a later gate with the short reply line" do
      plain.render_asked(gate, from: "epic")
      mark = output.string.size
      plain.render_asked(gate, from: "epic")

      expect(printed_since(mark).last).to eq("reply y or n, or a reason\n")
    end

    it "does the same for the lines under an arrival" do
      plain.render_arrival(gate, from: "epic")
      plain.render_arrival(gate, from: "epic")

      expect(output.string.scan(grammar).size).to eq(1)
      expect(output.string).to include("reply y or n, or a reason")
    end

    it "shows the first 8 lines of a long gate and points at the inbox for the rest" do
      plain.render_asked(gate(lines: 20), from: "epic")

      expect(output.string).to include("gate fact 9").and include("full text in /inbox")
      expect(output.string).not_to include("gate fact 10")
      expect(printed_since(0).last).to include("Reply approved")
    end

    it "does not count a told grammar until it is printed" do
      plain.render_asked(gate, from: "epic")
      plain.render_asked(gate(kind: :wave), from: "epic")
      mark = output.string.size
      plain.render_asked(gate, from: "epic")

      expect(output.string[mark..]).to include("reply y or n, or a reason")
      expect(output.string.scan(grammar).size).to eq(1)
    end

    it "caps a wave the same way and keeps its per-issue reply whole every time" do
      2.times { plain.render_asked(gate(lines: 20, kind: :wave), from: "epic") }

      expect(output.string.scan(wave_grammar).size).to eq(2)
      expect(output.string.scan("full text in /inbox").size).to eq(2)
      expect(output.string).not_to include("reply y or n")
    end

    it "keeps a wave's reply whole after a gate told its grammar" do
      plain.render_asked(gate, from: "epic")
      mark = output.string.size
      plain.render_asked(gate(kind: :wave), from: "epic")

      expect(output.string[mark..]).to include(wave_grammar)
      expect(output.string[mark..]).not_to include("reply y or n")
    end

    it "leaves a question that merely quotes the grammar whole, and does not tell it" do
      lines = (1..12).map { "plain line #{_1}" }.tap { _1[3] = "the doc said: #{grammar}" }
      quoting = announced("db", body: lines.join("\n"))
      plain.render_asked(quoting, from: "researcher")
      mark = output.string.size
      plain.render_asked(gate, from: "epic")

      expect(output.string).to include("plain line 12").and include("the doc said: #{grammar}")
      expect(output.string).not_to include("full text in /inbox")
      expect(output.string[mark..]).to include(grammar)
    end

    it "leaves a plain string quoting the grammar whole too" do
      plain.render_asked("see #{grammar}\n#{(1..12).map { "line #{_1}" }.join("\n")}", from: "r")

      expect(output.string).to include(grammar)
      expect(output.string).not_to include("full text in /inbox")
    end

    it "still lists the gate in the inbox after it was printed, with its whole text" do
      question = gate(lines: 20)
      item = Struct.new(:question, :from, :asked_at).new(question, "epic", Time.now)
      plain.render_asked(question, from: "epic")
      mark = output.string.size
      plain.drain_inbox([item], reader: ->(_prompt) { "" })

      expect(output.string[mark..]).to include("Approve the stage? (fact 1)").and include("gate fact 20")
    end
  end

  # What the input rail says about a prompt that cannot draw at once, or leaves
  # without having drawn: the prompt supplies the words, when it has any.
  describe "the rail's queued and dropped prompts" do
    let(:raised) { [] }
    let(:at_one) { Time.new(2026, 10, 8, 13, 14, 1) }
    let(:plain) do
      described_class.new(channel:, output:, pastel: Pastel.new(enabled: false), wall_clock: -> { at_one },
                          layers: -> { Lain::Mode::LayerSet.new(raised) }, tmux: ->(_note) {})
    end
    let(:speaking) do
      Class.new(String) do
        def queued = yield("! agent asks to run bash(\"ls\")")
        def dropped = yield("! agent asks to run bash(\"ls\")  -- decided by timeout: denied")
      end.new("[y/N] ")
    end

    it "announces a queued prompt as a summons, ringing unless the human asked for quiet" do
      plain.queue_prompt(speaking)

      expect(output.string).to include("! agent asks to run bash(\"ls\")").and include("\a")
    end

    it "prints a dropped prompt's line whole" do
      plain.drop_prompt(speaking)

      expect(output.string).to eq("13:14:01 ! agent asks to run bash(\"ls\")  -- decided by timeout: denied\n")
    end

    it "says nothing for a prompt with nothing to say" do
      plain.queue_prompt("you> ")
      plain.drop_prompt("you> ")

      expect(output.string).to be_empty
    end
  end

  # The prompt's read is still unwinding when the call's closing line prints,
  # so the row it drew is open: the verdict must start its own row and end it
  # before whatever the chat streams next.
  describe "#close_prompt on a drawn prompt" do
    let(:closing) do
      Class.new(String) do
        def closed = yield("! agent asks to run bash(\"ls\")  -- decided by timeout: denied")
      end.new("[y/N] ")
    end
    let(:plain) do
      described_class.new(channel:, output:, pastel: Pastel.new(enabled: false),
                          wall_clock: -> { Time.new(2026, 10, 8, 13, 14, 1) })
    end

    def close_then_stream
      Sync do |task|
        released = Async::Notification.new
        drawn = task.async { plain.drawing(-> { false }) { output.print("[y/N] ").then { released.wait } } }
        plain.close_prompt(closing)
        output.print("I apologize")
        released.signal
        drawn.wait
      end
    end

    it "puts the verdict on its own row, ended before the next output" do
      close_then_stream

      expect(output.string).to include("13:14:01 ! agent asks to run bash(\"ls\")  -- decided by timeout: denied\r\n" \
                                       "I apologize")
    end

    it "leaves the drawn row in the scrollback" do
      close_then_stream

      expect(output.string).to start_with("[y/N] \r\n13:14:01 ! agent asks")
    end
  end

  # The closing line is written as a read is being stopped, so a raise there
  # must not replace the stop; but a note that vanished in silence is how a
  # missing verdict line went unexplained, so the failure is said on the channel.
  describe "#close_prompt on a stream that refuses the write" do
    let(:refusing) do
      Class.new(StringIO) do
        def write(*) = raise(Errno::ENOSPC, "the stream refused the write")
        alias_method :print, :write
        alias_method :puts, :write
      end.new
    end
    let(:plain) { described_class.new(channel:, output: refusing, pastel: Pastel.new(enabled: false)) }
    let(:rail) { Lain::Frontend::Intake.new(screen: plain) }
    let(:closing) do
      Class.new(String) do
        def closed = yield("-- decided by timeout: denied")
      end.new("[y/N] ")
    end

    def read_stopped_under_the_prompt
      Sync do |task|
        reading = task.async { rail.read(:approval, closing) }
        task.yield
        reading.stop
        reading
      end
    end

    it "puts the failure on the channel, naming the error" do
      read_stopped_under_the_prompt

      expect(channel.drain).to contain_exactly(
        have_attributes(error_class: "Errno::ENOSPC", message: a_string_including("the stream refused the write"))
      )
    end

    it "still lets the read end as stopped, with its prompt withdrawn" do
      reading = read_stopped_under_the_prompt

      expect(reading).to be_cancelled
      expect(rail.published.kind).to be_nil
    end

    # The consumer of a full channel may be the render thread the dead
    # terminal just killed, so waiting for room would hang the unwinding read.
    describe "when the channel is full and nobody drains it" do
      let(:channel) { Lain::Channel.new(capacity: 1).push(:unrendered) }
      let(:dropping) do
        Class.new(String) do
          def dropped = yield("! agent asks to run bash(\"ls\")  -- decided by timeout: denied")
        end.new("[y/N] ")
      end

      def returns_promptly(&)
        caller = Thread.new(&)
        caller.join(1).nil? ? :blocked : :returned
      ensure
        caller&.kill
      end

      it "closes the prompt without waiting for room" do
        expect(returns_promptly { plain.close_prompt(closing) }).to eq(:returned)
      end

      it "drops the prompt without waiting for room" do
        expect(returns_promptly { plain.drop_prompt(dropping) }).to eq(:returned)
      end
    end

    it "says on the channel why a prompt that never drew could not say how it was decided" do
      dropping = Class.new(String) do
        def dropped = yield("! agent asks to run bash(\"ls\")  -- decided by timeout: denied")
      end

      plain.drop_prompt(dropping.new("[y/N] "))

      expect(channel.drain).to contain_exactly(have_attributes(error_class: "Errno::ENOSPC"))
    end
  end

  # The countdown waits for the line editor to leave the terminal before it
  # draws and reads keys, so it asks whether a prompt is drawn right now.
  describe "#prompt_drawn?" do
    it "is true only while a prompt's drawing is open" do
      readings = Sync do |task|
        released = Async::Notification.new
        drawn = task.async { tty.drawing(-> { true }) { released.wait } }
        during = tty.prompt_drawn?
        released.signal
        drawn.wait
        [during, tty.prompt_drawn?]
      end

      expect(readings).to eq([true, false])
    end
  end

  # A read stopped over typed words leaves them on the screen with no line end,
  # so whatever the next prompt draws first -- its status line -- would join them.
  describe "a prompt drawn after a read stopped over typed words" do
    def stopped_then_drawn(plain)
      Sync do |task|
        stopped = task.async { plain.drawing(-> { false }) { output.print("you> half").then { task.sleep } } }
        task.yield
        stopped.stop
        plain.drawing(-> { false }) { output.print("STATUS\r\nyou> ") }
      end
      output.string
    end

    it "starts on a row of its own" do
      allow(Lain::Frontend::LineEditor).to receive(:typed?).and_return(true)

      expect(stopped_then_drawn(described_class.new(channel:, output:))).to eq("you> half\r\nSTATUS\r\nyou> ")
    end

    it "draws over the stopped prompt's row when nothing was typed there" do
      allow(Lain::Frontend::LineEditor).to receive(:typed?).and_return(false)

      expect(stopped_then_drawn(described_class.new(channel:, output:))).to eq("you> halfSTATUS\r\nyou> ")
    end
  end

  # The TTY-only drain surface. Lists what is pending (sender and age) and
  # reads ONE answer; the resolution itself stays with the caller's block --
  # AskHuman#reply is the Repl's seam, never the TTY's.
  # A prompt a human leaves drawn while a fleet keeps arriving must not hold an
  # unbounded backlog: the newest notes are kept, and one line says how many
  # older ones went.
  describe "notes held behind a drawn prompt" do
    it "keeps the newest and says how many earlier ones were dropped" do
      limit = 200
      plain = described_class.new(channel:, output:, pastel: Pastel.new(enabled: false))

      Sync do |task|
        released = Async::Notification.new
        drawn = task.async { plain.drawing(-> { true }) { released.wait } }
        task.async { (limit + 50).times { |index| plain.render_warning("note #{index}") } }.wait
        released.signal
        drawn.wait
      end

      printed = output.string.lines
      expect(printed.first).to include("50 earlier notes were dropped")
      expect(printed.drop(1).map { |row| row[/note (\d+)/, 1].to_i }).to eq((50...(limit + 50)).to_a)
    end
  end

  describe "#drain_inbox" do
    let(:drain_tty) do
      described_class.new(channel:, output:, input:, pastel: Pastel.new(enabled: false),
                          wall_clock: -> { Time.at(1_000) })
    end

    it "keeps the nvim buffer in the drain listing's gesture" do
      row = Struct.new(:question, :from, :asked_at).new(announced("db", body: "which one?"), "orchestrator",
                                                        Time.at(880))

      drain_tty.drain_inbox([row], reader: ->(_prompt) { "" }) { |_answer| nil }

      expect(output.string).to include(described_class::Inbox::GESTURE)
    end

    it "names the typed gesture when the caller says there is no editor" do
      row = Struct.new(:question, :from, :asked_at).new(announced("db", body: "which one?"), "orchestrator",
                                                        Time.at(880))

      drain_tty.drain_inbox([row], reader: ->(_prompt) { "" }, gesture: described_class::Inbox::TYPED_GESTURE) { nil }

      expect(output.string).to include(described_class::Inbox::TYPED_GESTURE)
      expect(output.string).not_to include("ticking boxes")
    end

    # What the human types at the drain's prompt, a line per read.
    def typed = ->(_prompt) { input.gets&.chomp }

    def item(question:, from: "orchestrator", asked_at: Time.at(880))
      Struct.new(:question, :from, :asked_at).new(question, from, asked_at)
    end

    # The arrival's twin, and it had the same defect: an Announcement's bytes
    # are a LONE question's body verbatim, so a question carrying a table was
    # a five-line "row" that buried the item beneath it -- and then repeated
    # itself, verbatim, in the document below.
    it "lists one line per item however long the question's body is" do
      input.string = "postgres\n"
      wordy = announced("db", body: "Which database?\n\n| option | cost |\n| --- | --- |\n| pg | low |")

      drain_tty.drain_inbox([item(question: wordy), item(question: announced("region"))],
                            reader: typed) { |_answer| nil }

      listed = output.string.lines.take(2)
      expect(listed.first).to include("Which database?").and(satisfy { |line| !line.include?("| pg |") })
      expect(listed.last).to include("which region?")
    end

    it "lists every pending item with sender and age before prompting" do
      input.string = "postgres\n"
      items = [item(question: "which db?", from: "orchestrator", asked_at: Time.at(880)),
               item(question: "deploy now?", from: "researcher", asked_at: Time.at(997))]

      drain_tty.drain_inbox(items, reader: typed) { |_answer| nil }

      expect(output.string).to include("orchestrator").and include("which db?").and include("2m")
      expect(output.string).to include("researcher").and include("deploy now?").and include("3s")
    end

    # THE SHARED ROW, on this surface. Pinned as a whole LINE rather than three
    # `include`s, because what one row buys is the layout as much as the age --
    # and the editor's lain://inbox draws this same string.
    it "lists a pending question as the row the editor's inbox also draws" do
      input.string = "\n"

      drain_tty.drain_inbox([item(question: "which db?")], reader: typed) { |_answer| nil }

      expect(output.string.lines.first.chomp).to eq("orchestrator  2m  which db?")
    end

    it "yields a non-empty answer to the block -- the resolution seam" do
      input.string = "postgres\n"
      resolved = []

      drain_tty.drain_inbox([item(question: "which db?")], reader: typed) { |answer| resolved << answer }

      expect(resolved).to eq(["postgres"])
    end

    it "renders the empty note and never prompts or yields when nothing is pending" do
      drain_tty.drain_inbox([], reader: typed) { |_answer| raise "must not yield" }

      expect(output.string).to include("(no questions pending)")
      expect(output.string).not_to include("human>")
    end

    it "does not yield for an empty line or EOF" do
      input.string = "\n"

      expect { |probe| drain_tty.drain_inbox([item(question: "which db?")], reader: typed, &probe) }
        .not_to yield_control
    end

    # A set made this worse than a lost keystroke: a whitespace-only line was
    # yielded, its prose was dropped as blank by the AnswerSet, and what came
    # back was a document asserting the human answered nothing -- a claim they
    # never made, delivered to the model as their reply. `Blankness` rather
    # than `strip` so the drain's idea of "nothing at all" is the same one the
    # value object uses to drop it (U+00A0 and the zero-width set included).
    it "does not yield for a whitespace-only line, and never fabricates a record from one" do
      input.string = "    \n"

      expect { |probe| drain_tty.drain_inbox([item(question: announced("db"))], reader: typed, &probe) }
        .not_to yield_control
    end

    it "names who the prompt answers and what it asked, the question clipped" do
      prompts = []
      reader = ->(prompt) { (prompts << prompt) && "" }
      wordy = "The sandbox's workspace tier refuses writes outside the declared roots and says nothing useful"

      drain_tty.drain_inbox([item(question: wordy, from: "test_engineer"), item(question: "later?")], reader:) { nil }

      expect(prompts).to eq(["human> (answering test_engineer: The sandbox's workspace tier refuses ...) "])
    end

    it "keeps a short question whole in the prompt" do
      prompts = []
      reader = ->(prompt) { (prompts << prompt) && "" }

      drain_tty.drain_inbox([item(question: "which db?")], reader:) { nil }

      expect(prompts).to eq(["human> (answering orchestrator: which db?) "])
    end

    it "lists a held gate with the command that answers it, and reads nothing for it" do
      held = Struct.new(:epic_slug, :stage, :artifact_digest).new("m0-spike", "implementation", "sha256:ab12")

      drain_tty.drain_inbox([], held: [held], reader: ->(_prompt) { raise "must not read" }) { raise "must not yield" }

      expect(output.string).to include("held gate m0-spike implementation: lain epic approve|deny sha256:ab12")
      expect(output.string).not_to include("no questions pending")
    end

    it "lists held gates beside the questions and still reads for the oldest question" do
      held = Struct.new(:epic_slug, :stage, :artifact_digest).new("m0-spike", "implementation", "sha256:ab12")
      resolved = []

      drain_tty.drain_inbox([item(question: "which db?")], held: [held], reader: ->(_prompt) { "pg" }) do |answer|
        resolved << answer
      end

      expect(output.string).to include("which db?", "held gate m0-spike implementation")
      expect(resolved).to eq(["pg"])
    end

    it "reads the answer through an injected reader (the conductor's read_reply seam)" do
      prompts = []
      reader = lambda do |prompt|
        prompts << prompt
        "from-conductor"
      end
      resolved = []

      drain_tty.drain_inbox([item(question: "which db?")], reader:) { |answer| resolved << answer }

      expect(resolved).to eq(["from-conductor"])
      expect(prompts).to eq(["human> (answering orchestrator: which db?) "])
    end

    # Where "shown their own text again" is served, and the split that makes
    # it safe: the ROW stays one bounded line, and the block below it carries
    # every byte, because a human typed `/inbox` to see exactly what they are
    # about to confirm. Type-tested for an Announcement, the block was empty
    # and the drain offered a confirmation with nothing to confirm.
    it "lists a handback in one line and prints the whole reply in the document below" do
      input.string = "send\n"
      handback = handed_back(ceiling + 1)

      drain_tty.drain_inbox([item(question: handback)], reader: typed) { |_answer| nil }

      expect(output.string.lines.first.bytesize).to be < 400
      expect(output.string.lines.first).to include("over the ceiling of #{ceiling}")
      expect(output.string.bytesize).to be > ceiling
    end

    # A set carries more than a line, so the drain prints the same
    # markdown document the editor opens -- for the item a typed answer will
    # actually answer, which is the oldest one listed.
    it "prints the markdown of the set a typed answer will answer" do
      input.string = "postgres\n"

      drain_tty.drain_inbox([item(question: announced("db", "region"))], reader: typed) { |_answer| nil }

      expect(output.string).to include("## `db` (write your answer below)").and include("which db?")
      expect(output.string).to include("## `region` (write your answer below)")
    end

    it "prints the document only for the oldest item -- the one an answer reaches" do
      input.string = "postgres\n"
      items = [item(question: announced("db")), item(question: announced("region"))]

      drain_tty.drain_inbox(items, reader: typed) { |_answer| nil }

      expect(output.string).to include("## `db`")
      expect(output.string).not_to include("## `region`")
    end

    it "yields a typed reply as the whole set answered in prose" do
      input.string = "use postgres everywhere\n"
      resolved = []

      drain_tty.drain_inbox([item(question: announced("db", "region"))], reader: typed) do |answer|
        resolved << answer
      end

      expect(resolved.first).to include("answered the whole set in prose rather than by selection")
      expect(resolved.first).to include("> use postgres everywhere")
    end

    # A validating constructor now stands between the human's keystrokes and
    # the resolve, and a refusal there is NOT a dead question: the set is
    # still pending, so the reason is rendered where they typed it and the
    # prompt comes round again. Raising instead unwound into the caller's
    # `ensure`, which retired the only line the question could be answered
    # through -- an agent parked forever on a paste.
    it "refuses an answer the record cannot carry and reads again rather than raising" do
      reads = 0
      reader = lambda do |_prompt|
        reads += 1
        reads == 1 ? "x" * (70 * 1024) : "postgres"
      end
      resolved = []

      drain_tty.drain_inbox([item(question: announced("db"))], reader:) { |answer| resolved << answer }

      expect(output.string).to include("beyond the 65536-byte maximum")
      expect(resolved.first).to include("> postgres")
      expect(reads).to eq(2)
    end

    # The encoding arm, which raised from the event write long before this
    # card and reached the human as the same dead line. Refused at the read,
    # where a human can retype it, and on the bare-String arm too -- that one
    # builds no AnswerSet, so nothing else would have looked.
    it "refuses a reply that is not valid UTF-8, on a bare String as on a set" do
      reads = 0
      reader = lambda do |_prompt|
        reads += 1
        reads == 1 ? (+"caf\xE9 please").force_encoding(Encoding::UTF_8) : "postgres"
      end
      resolved = []

      drain_tty.drain_inbox([item(question: "which db?")], reader:) { |answer| resolved << answer }

      expect(output.string).to include("not valid UTF-8")
      expect(resolved).to eq(["postgres"])
    end

    it "renders that answer as unstructured -- never as a selection" do
      input.string = "use postgres\n"
      set = announced("db")
      resolved = []

      drain_tty.drain_inbox([item(question: set)], reader: typed) { |answer| resolved << answer }

      expect(resolved.first).to eq(Lain::Question::AnswerSet.new(questions: set.set, text: "use postgres").render)
      expect(resolved.first).not_to include("Chose:")
      expect(resolved.first).not_to include("The human answered 1 of 1 question")
    end
  end

  # The countdown status line, ticked externally (a real caller is a
  # timer thread; these specs drive it directly with an injected clock so no
  # example needs a real sleep).
  describe "#render_countdown" do
    let(:coordinator) { instance_double(Lain::CLI::Shutdown, signal: nil) }

    # A plain incrementing lambda stands in for the monotonic clock -- one
    # call per tick, exactly what #render_countdown makes, so N calls to
    # render_countdown advance "now" by N steps with no real time passing.
    def counting_clock(start:, step: 1)
      now = start
      lambda do
        value = now
        now += step
        value
      end
    end

    # Both output and input must present as a real terminal for the
    # interactive (escape-drawing, key-reading) path -- StringIO's #tty? is
    # always false, so these examples stub it on rather than swap the double
    # type, matching the existing `allow(input).to receive(:tty?)` idiom
    # above.
    def interactive_tty(clock: counting_clock(start: 100))
      allow(output).to receive(:tty?).and_return(true)
      allow(input).to receive(:tty?).and_return(true)
      described_class.new(channel:, output:, input:, pastel: Pastel.new(enabled: false), clock:)
    end

    def seconds_rendered
      output.string.scan(/closing in (\d+)s/).flatten.map(&:to_i)
    end

    it "renders three successive ticks with decreasing seconds and the offered keys" do
      tty = interactive_tty

      3.times { tty.render_countdown(deadline: 103, options: { coordinator: }) }

      expect(seconds_rendered).to eq([3, 2, 1])
      expect(output.string).to include("[c] cancel")
      expect(output.string).to include("[w] wait longer")
      expect(output.string).to include("[r] respond then exit")
      expect(output.string).to include("[s] stop this ask")
    end

    it "forwards a pressed offered key to the coordinator as a signal" do
      input.string = "w"
      tty = interactive_tty

      tty.render_countdown(deadline: 103, options: { coordinator: })

      expect(coordinator).to have_received(:signal).with(:extend)
    end

    # The key that keeps the session: everything else the window offers either
    # closes it or waits, and this one ends only the ask.
    it "forwards the stop key as the stop input" do
      input.string = "s"
      tty = interactive_tty

      tty.render_countdown(deadline: 103, options: { coordinator: })

      expect(coordinator).to have_received(:signal).with(:stop)
    end

    it "ignores a key that is not one of the offered bindings" do
      input.string = "z"
      tty = interactive_tty

      tty.render_countdown(deadline: 103, options: { coordinator: })

      expect(coordinator).not_to have_received(:signal)
    end

    it "renders a grown deadline on the tick after the coordinator re-arms the window" do
      tty = interactive_tty

      tty.render_countdown(deadline: 103, options: { coordinator: })
      tty.render_countdown(deadline: 163, options: { coordinator: })

      expect(seconds_rendered.last).to be > seconds_rendered.first
    end

    it "clears and redraws the countdown line around a channel event so the two never interleave" do
      tty = interactive_tty
      tty.render_countdown(deadline: 103, options: { coordinator: })
      before_event = output.string.length

      channel.push(tool_output(bytes: "live output\n"))
      tty.drain_and_render

      full = output.string
      event_index = full.index("live output")
      clear_index = full.index(TTY::Cursor.clear_line, before_event)

      expect(event_index).not_to be_nil
      expect(clear_index).to be < event_index
      expect(full.index("closing in", event_index)).not_to be_nil, "expected the countdown to redraw after the event"
    end

    # The line-ending fix touches ONLY the inactive branch, so these two hold the active
    # branch still for BOTH decorators: the status line steps aside, the event
    # prints, and the status line redraws on a row of its own -- true of a
    # mid-line tool chunk too, because the fresh row is the STATUS LINE's need,
    # not the content's. (The byte-identity half of the claim is demonstrated
    # outside RSpec, in a manual before/after capture.)
    it "prints a provider-retry event above the status line and redraws the line beneath it" do
      tty = interactive_tty
      tty.render_countdown(deadline: 103, options: { coordinator: })
      before_event = output.string.length

      channel.push(Lain::Telemetry::ProviderRetry.new(attempt: 1, will_retry_in: 0.11))
      tty.drain_and_render

      tail = output.string[before_event..]
      expect(tail).to start_with(TTY::Cursor.clear_line)
      expect(tail).to match(/\[retry\] attempt 1[^\n]*\n/)
      expect(tail.index("closing in")).to be > tail.index("\n")
    end

    it "still gives the redrawn status line a fresh row after a tool-output chunk with no newline" do
      tty = interactive_tty
      tty.render_countdown(deadline: 103, options: { coordinator: })
      before_event = output.string.length

      channel.push(tool_output(bytes: "no trailing newline"))
      tty.drain_and_render

      tail = output.string[before_event..]
      expect(tail).to include("no trailing newline\n")
      expect(tail.index("closing in")).to be > tail.index("no trailing newline")
    end

    it "degrades to a plain line with no key reading and no escapes when output is not a tty" do
      allow(input).to receive(:tty?).and_return(true)
      input.string = "w"
      plain_tty = described_class.new(channel:, output:, input:, clock: counting_clock(start: 100))

      plain_tty.render_countdown(deadline: 103, options: { coordinator: })

      expect(output.string).not_to match(/\e\[/)
      expect(output.string).to include("closing in 3s")
      expect(coordinator).not_to have_received(:signal)
    end

    it "degrades the same way when input is not a tty, even on a tty output" do
      allow(output).to receive(:tty?).and_return(true)
      input.string = "w"
      plain_tty = described_class.new(channel:, output:, input:, clock: counting_clock(start: 100))

      plain_tty.render_countdown(deadline: 103, options: { coordinator: })

      expect(output.string).not_to match(/\e\[/)
      expect(output.string).to include("closing in 3s")
      expect(coordinator).not_to have_received(:signal)
    end
  end

  # The window-scoped lifecycle: a countdown that has ended must leave no
  # trace -- later channel events take the plain no-countdown path,
  # and the terminal mode entered at window start is restored exactly once.
  describe "#stop_countdown" do
    let(:coordinator) { instance_double(Lain::CLI::Shutdown, signal: nil) }

    def counting_clock(start:, step: 1)
      now = start
      lambda do
        value = now
        now += step
        value
      end
    end

    def interactive_tty(input: self.input, clock: counting_clock(start: 100))
      allow(output).to receive(:tty?).and_return(true)
      allow(input).to receive(:tty?).and_return(true) if input.equal?(self.input)
      described_class.new(channel:, output:, input:, pastel: Pastel.new(enabled: false), clock:)
    end

    # The Evans-blocker seam: a console-capable input the spec can spy on.
    # StringIO cannot see termios, so the raw-once/restore-once contract is
    # pinned against the io/console duck (`raw!`/`console_mode`); the PTY
    # probe in the handback is the evidence for the real-terminal half.
    def console_input(saved_mode: :cooked_mode)
      instance_double(IO, tty?: true, raw!: nil, console_mode: saved_mode, :console_mode= => nil).tap do |console|
        allow(console).to receive(:read_nonblock).and_raise(IO::EAGAINWaitReadable)
      end
    end

    it "returns later channel events to the plain path, with no stale status line redrawn" do
      tty = interactive_tty
      2.times { tty.render_countdown(deadline: 103, options: { coordinator: }) }

      tty.stop_countdown
      after_stop = output.string.length
      channel.push(tool_output(bytes: "long after the window\n"))
      tty.drain_and_render

      tail = output.string[after_stop..]
      expect(tail).not_to include("closing in")
      expect(tail).not_to match(/\e\[/)
      expect(tail).to include("long after the window\n")
    end

    it "erases the bottom status line rather than leaving it on screen" do
      tty = interactive_tty
      tty.render_countdown(deadline: 103, options: { coordinator: })
      before_stop = output.string.length

      tty.stop_countdown

      expect(output.string[before_stop..]).to include(TTY::Cursor.clear_line)
    end

    it "is idempotent: a second stop writes nothing and restores nothing again" do
      console = console_input
      tty = interactive_tty(input: console)
      tty.render_countdown(deadline: 103, options: { coordinator: })
      tty.stop_countdown
      after_first = output.string.length

      tty.stop_countdown

      expect(output.string.length).to eq(after_first)
      expect(console).to have_received(:console_mode=).once
    end

    it "enters raw mode once for the whole window, not once per tick" do
      console = console_input
      tty = interactive_tty(input: console)

      3.times { tty.render_countdown(deadline: 103, options: { coordinator: }) }

      expect(console).to have_received(:raw!).once
    end

    it "restores the console mode it saved at window start" do
      console = console_input(saved_mode: :the_mode_before)
      tty = interactive_tty(input: console)
      tty.render_countdown(deadline: 103, options: { coordinator: })

      tty.stop_countdown

      expect(console).to have_received(:console_mode=).with(:the_mode_before).once
    end

    it "never leaves the terminal raw when the run block raises mid-window" do
      console = console_input
      tty = interactive_tty(input: console)

      expect do
        tty.run do
          tty.render_countdown(deadline: 103, options: { coordinator: })
          raise "boom"
        end
      end.to raise_error("boom")

      expect(console).to have_received(:console_mode=).once
    end

    it "does not enter raw mode at all for a plain (non-interactive) countdown" do
      console = console_input
      allow(console).to receive(:tty?).and_return(false)
      tty = interactive_tty(input: console)

      tty.render_countdown(deadline: 103, options: { coordinator: })
      tty.stop_countdown

      expect(console).not_to have_received(:raw!)
      expect(console).not_to have_received(:console_mode=)
    end
  end

  # With no countdown running there is no status line to protect, and the
  # plain path printed every decorator's bytes bare. A line-shaped decorator's
  # output then ran together -- four retry lines plus the error that followed
  # them arrived as one screen row. Here the line ending is the DECORATOR's
  # question, not the status line's, which is why only this branch changes.
  describe "line endings with no countdown active" do
    def provider_retry(attempt:)
      Lain::Telemetry::ProviderRetry.new(attempt:, will_retry_in: 0.11, status: 503,
                                         reason: "Faraday::ConnectionFailed")
    end

    it "gives four retry lines and the error that follows them five line endings, not one" do
      4.times { |index| channel.push(provider_retry(attempt: index + 1)) }

      tty.drain_and_render
      tty.render_error("provider gave up")

      lines = output.string.lines
      expect(lines.size).to eq(5)
      expect(lines).to all(end_with("\n"))
      expect(lines.grep(/\[retry\]/).size).to eq(4)
    end

    it "leaves a streaming tool-output chunk unterminated, since a chunk is not a line" do
      channel.push(tool_output(bytes: "half a li"))

      tty.drain_and_render

      expect(output.string).to end_with("half a li")
    end
  end

  # The `vi` and `notify` mode layers, read off the chat's live layer set at
  # the moment each one matters: `vi` at every read, `notify` at every arrival.
  describe "the vi and notify mode layers" do
    let(:raised) { [] }
    let(:displayed) { [] }
    let(:layered) do
      described_class.new(channel:, output:, input:, layers: -> { Lain::Mode::LayerSet.new(raised) },
                          tmux: ->(note) { displayed << note })
    end

    describe "vi" do
      it "answers vi while the layer is raised, and not once it is lowered" do
        raised << :vi
        in_vi = layered.vi?
        raised.clear

        expect([in_vi, layered.vi?]).to eq([true, false])
      end
    end

    describe "notify, on a settled ask" do
      let(:settled) { Lain::Telemetry::AskSettled.new(head: "ab", stop_reason: :end_turn, turns: 2, seconds: 1.5) }
      let(:fed) { [] }
      let(:real) do
        notifier = Lain::Frontend::TTY::Notifier.for(env: { "TERM_PROGRAM" => "iTerm.app" },
                                                     feed: ->(*args) { fed << args }, project: "demo")
        described_class.new(channel:, output:, input:, layers: -> { Lain::Mode::LayerSet.new(raised) },
                            tmux: notifier)
      end

      it "draws the line and rings the terminal and the feed while the layer is up" do
        raised << :notify
        channel.push(settled)

        real.drain_and_render

        expect(output.string).to include("ask settled: end_turn after 2 turns").and include("\e]9;")
        expect(fed).to eq([["lain", "demo", "ask settled: end_turn after 2 turns in 1.5s"]])
      end

      it "writes the sequence through the terminal's own writer, not a stream of its own" do
        raised << :notify
        stray = StringIO.new
        notifier = Lain::Frontend::TTY::Notifier.for(env: {}, feed: ->(*) {}, output: stray)
        described_class.new(channel:, output:, input:, layers: -> { Lain::Mode::LayerSet.new(raised) },
                            tmux: notifier).render_summons("epic.md is open")

        expect(output.string).to include("\e]777;notify;")
        expect(stray.string).to be_empty
      end

      it "rings the bell at once and leaves the sequence and the feed to the notices when deferred" do
        raised << :notify
        deferred = Lain::Frontend::TTY::Notifier.for(env: { "TERM_PROGRAM" => "iTerm.app" },
                                                     feed: ->(*args) { fed << args }, project: "demo",
                                                     deferred: true)
        described_class.new(channel:, output:, input:, layers: -> { Lain::Mode::LayerSet.new(raised) },
                            tmux: deferred).tap { channel.push(settled) }.drain_and_render

        expect(output.string).to include("\a")
        expect(output.string).not_to include("\e]9;")
        expect(fed).to be_empty
      end

      it "draws the line and rings nothing while the layer is down" do
        channel.push(settled)

        real.drain_and_render

        expect(output.string).to include("ask settled: end_turn after 2 turns")
        expect(output.string).not_to match(/\a|\e\]9;/)
        expect(fed).to be_empty
      end
    end

    describe "notify, on a question's arrival" do
      it "rings the terminal and asks tmux to display a message naming the asker" do
        raised << :notify

        layered.render_arrival(announced("db"), from: "explorer")

        expect(output.string).to include("\a")
        expect(displayed).to contain_exactly(a_string_including("explorer"))
      end

      it "rings after the note is on the screen, not before it" do
        raised << :notify

        layered.render_arrival(announced("db"), from: "explorer")

        expect(output.string.index("\a")).to be > output.string.index("explorer")
      end

      it "rings once and names the asker with no layer set, because the ask is a wait on the human" do
        layered.render_arrival(announced("db"), from: "explorer")

        expect(output.string.count("\a")).to eq(1)
        expect(displayed).to contain_exactly(a_string_including("explorer"))
      end

      it "writes no bell and runs no tmux command once the human has asked for quiet" do
        raised << :quiet
        layered.render_arrival(announced("db"), from: "explorer")

        expect(output.string).not_to include("\a")
        expect(displayed).to be_empty
      end

      it "reads the layer at the arrival, so raising quiet silences the next one" do
        layered.render_arrival(announced("db"), from: "explorer")
        raised << :quiet

        layered.render_arrival(announced("region"), from: "explorer")

        expect(output.string.count("\a")).to eq(1)
        expect(displayed.size).to eq(1)
      end
    end

    describe "#render_wait" do
      it "rings once and names the gate with no layer set" do
        layered.render_wait("! agent asks to run bash(\"ls\")")

        expect(output.string).to include("agent asks to run").and include("\a")
        expect(output.string.count("\a")).to eq(1)
        expect(displayed).to eq(["! agent asks to run bash(\"ls\")"])
      end

      it "renders the line and rings nothing under quiet" do
        raised << :quiet

        layered.render_wait("! agent asks to run bash(\"ls\")")

        expect(output.string).to include("agent asks to run")
        expect(output.string).not_to include("\a")
        expect(displayed).to be_empty
      end
    end

    # A parked approval's note and a review's "a file is waiting" line are the
    # other two things a human is summoned by.
    describe "#render_summons" do
      it "renders the line as a note and rings with it while the layer is up" do
        raised << :notify

        layered.render_summons("epic.md is open for review")

        expect(output.string).to include("epic.md is open for review").and include("\a")
        expect(displayed).to eq(["epic.md is open for review"])
      end

      it "renders the line and nothing else while the layer is down" do
        layered.render_summons("epic.md is open for review")

        expect(output.string).to include("epic.md is open for review")
        expect(output.string).not_to include("\a")
        expect(displayed).to be_empty
      end
    end

    # `request_review` marks a hand-over done only once its line to the human
    # returns, so a raise from here -- after the note is printed and the bell
    # has rung -- would report a review the human was shown as one never handed
    # over. A file name is bytes, and nothing upstream promises they are UTF-8.
    it "rings once and raises nothing for a summons whose line is not valid UTF-8" do
      shelled = []
      tmux = Lain::Frontend::TTY::TmuxMessage.new(env: { "TMUX" => "/tmp/tmux-1000/default,1,0" },
                                                  shell_out: lambda { |*argv, **|
                                                    shelled << argv
                                                    instance_double(Lain::Shell::Out, run_command: nil)
                                                  },
                                                  background: ->(&work) { work.call })
      summoning = described_class.new(channel:, output:, input:, layers: -> { Lain::Mode::LayerSet.new([:notify]) },
                                      tmux:)

      expect(summoning.render_summons("review \xFF\xFE.md is waiting")).to be_nil
      expect(output.string.b.count("\a")).to eq(1)
      expect(shelled.size).to eq(1)
    end

    it "rings for an ask but not for an informational summons when built with no layers at all" do
      tty = described_class.new(channel:, output:, input:)
      tty.render_summons("epic.md is open for review")
      expect(output.string).not_to include("\a")

      tty.render_arrival(announced("db"), from: "explorer")
      expect(output.string.count("\a")).to eq(1)
    end
  end

  # The one thing the notify layer runs outside this process. It runs off the
  # arrival's own stack, bounded by a timeout, against the chat's own tmux.
  describe "TTY::TmuxMessage" do
    let(:shelled) { [] }
    let(:shell_out) do
      lambda do |*argv, **options|
        shelled << [argv, options]
        instance_double(Lain::Shell::Out, run_command: nil)
      end
    end
    let(:inline) { ->(&work) { work.call } }
    let(:chat_env) { { "TMUX" => "/tmp/tmux-1000/default,4242,0", "TMUX_PANE" => "%3", "HOME" => "/home/x" } }

    def message(env: chat_env, background: inline, shell: shell_out)
      Lain::Frontend::TTY::TmuxMessage.new(env:, shell_out: shell, background:)
    end

    # The one shell-out a call made, failing when it made none or several.
    def shelled_once
      expect(shelled.size).to eq(1)
      shelled.first
    end

    it "asks the chat's own tmux server to display the note" do
      message.call("? explorer which db?")

      argv, options = shelled_once
      expect(argv).to eq(["tmux", "display-message", "? explorer which db?"])
      expect(options[:environment]).to eq("TMUX" => chat_env["TMUX"], "TMUX_PANE" => "%3")
    end

    it "bounds the tmux call with a timeout" do
      message.call("a note")

      expect(shelled_once.last[:timeout]).to be_a(Numeric).and be_positive
    end

    it "runs nothing outside tmux" do
      message(env: { "HOME" => "/home/x" }).call("a note")
      message(env: { "TMUX" => "" }).call("a note")

      expect(shelled).to be_empty
    end

    it "returns before the tmux call runs, so the arrival render never waits on it" do
      deferred = []

      message(background: ->(&work) { deferred << work }).call("a note")

      expect(shelled).to be_empty
      expect(deferred.size).to eq(1)
    end

    # tmux expands `#(...)` in a display-message by running it as a shell
    # command, and `%` as strftime -- so a note carrying model-written text is
    # escaped into a literal before tmux sees it.
    it "escapes tmux's format and time expansions, so model text cannot run a command" do
      message.call("run #(touch /tmp/owned) at 100% -- \e[31m")

      expect(shelled_once.first.last).to eq("run ##(touch /tmp/owned) at 100%% -- \\e[31m")
    end

    it "hands tmux a scrubbed note when the note is not valid UTF-8, and raises nothing" do
      expect(message.call("? \xFF #(x)")).to be_nil

      expect(shelled_once.first.last).to eq("? \uFFFD ##(x)").and be_valid_encoding
    end

    it "does the escaping off the caller's stack, where a failure is swallowed" do
      deferred = []

      expect(message(background: ->(&work) { deferred << work }).call("\xFF #(x)")).to be_nil
      expect(shelled).to be_empty

      deferred.each(&:call)
      expect(shelled_once.first.last).to eq("\uFFFD ##(x)")
    end

    it "clamps a long note to one status-line's worth" do
      message.call("x" * 5_000)

      expect(shelled_once.first.last.length).to be <= Lain::Frontend::TTY::TmuxMessage::LIMIT
    end

    it "swallows a tmux that is missing, failing or too slow" do
      failing = ->(*, **) { raise Lain::Shell::Out::Timeout, "tmux took too long" }

      expect(message(shell: failing).call("a note")).to be_nil
    end

    it "spawns through Shell::Out by default" do
      Dir.mktmpdir do |dir|
        record = File.join(dir, "argv")
        bin = File.join(dir, "tmux")
        File.write(bin, "#!/bin/sh\nprintf '%s' \"$1\" > '#{record}'\n")
        File.chmod(0o755, bin)
        allow(Lain::Shell::Out).to receive(:new).and_wrap_original do |original, *argv, environment:, **options|
          original.call(*argv, environment: environment.merge("PATH" => "#{dir}:#{ENV.fetch("PATH")}"), **options)
        end
        before = ENV.fetch("PATH")

        Lain::Frontend::TTY::TmuxMessage.new(env: chat_env, background: inline).call("a note")

        expect(ENV.fetch("PATH")).to eq(before)
        expect(File.read(record)).to eq("display-message")
      end
    end
  end

  shared_context "with a submitted-lines file" do
    def submitted
      path = File.join(@dir, "lines")
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
      # The file exists before its first line does.
      sleep(0.02) until File.size?(path) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      File.readlines(path, chomp: true).first
    end
  end

  describe "reading a submitted line" do
    include_context "with a submitted-lines file"

    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      end
    end

    it "waits for a line to be written, not merely for the file to be created empty" do
      path = File.join(@dir, "lines")
      FileUtils.touch(path)
      writer = Thread.new do
        sleep(0.2)
        File.write(path, "\"late\"\n")
      end

      expect(submitted).to eq('"late"')
    ensure
      writer&.join
    end
  end

  # A note that arrives while a prompt is drawn is HELD, and printed, in arrival
  # order, the moment that prompt closes and before the next one draws. It never
  # interrupts the line editor's read, so what the human has typed -- its text,
  # its cursor, its editing mode -- is never touched, and the prompt is never
  # torn. That is the restatement of "a note does not tear a drawn prompt": the
  # typed text is intact, the prompt untorn, and the note appears as the prompt
  # closes. The live surface for an arrival is the input pane.
  #
  # Driven in a child on a private tmux server, because what is asserted is what
  # a terminal SHOWS -- rows, a wrapped line, vi's cursor -- and only a terminal
  # emulator can say that. The child runs the real TTY, Intake and StdinPump.
  describe "a note rendered while a prompt is drawn", :seam do
    include_context "with a submitted-lines file"

    before { skip("tmux not found on PATH") unless system("tmux", "-V", out: File::NULL, err: File::NULL) }

    child = <<~'RUBY'
      require "lain"

      dir = ARGV.fetch(0)
      layers = ENV.fetch("LAYERS", "").split(",").map(&:to_sym)
      # The shipped default.toml, over a run state that has something to say, so
      # the prompt is the two rows a production chat draws.
      shipped = Struct.new(:readings) { def to_h = readings }.new({ model: "opus", occupancy: "12%" })
      renderer = ENV["HUD"] ? { prompt_renderer: Lain::Frontend::PromptComposer.renderer(state: shipped) } : {}
      tty = Lain::Frontend::TTY.new(channel: Lain::Channel.new, history_path: File.join(dir, "history"),
                                    state_path: File.join(dir, "state.json"), pastel: Pastel.new(enabled: false),
                                    layers: -> { Lain::Mode::LayerSet.new(layers) }, **renderer)
      rail = Lain::Frontend::Intake.new(screen: tty)
      Sync do |task|
        pumping = Lain::Frontend::StdinPump.new(rail:, screen: tty).start(task)
        task.async do
          task.sleep(0.02) until File.exist?(File.join(dir, "notes"))
          count, gap = File.read(File.join(dir, "notes")).split.map { |word| Float(word) }
          Integer(count).times do |index|
            tty.render_arrival("note #{index} of the fleet", from: "researcher")
            task.sleep(gap)
          end
          File.write(File.join(dir, "noted"), "")
        end
        if ENV["WITHDRAW"]
          question = task.async { rail.read(:human, "human> ") }
          task.sleep(0.02) until File.exist?(File.join(dir, "arm"))
          tty.render_warning("HELD-NOTE")
          task.sleep(0.2)
          question.stop
        end
        2.times { File.write(File.join(dir, "lines"), "#{rail.read(:you, "you> ").inspect}\n", mode: "a") }
        pumping.stop
      end
    RUBY

    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        @socket = "lain-spec-note-#{Process.pid}-#{rand(1 << 30)}"
        File.write(File.join(dir, "child.rb"), child)
        example.run
      ensure
        stop_server
      end
    end

    def tmux(*args) = Open3.capture2("tmux", "-L", @socket, *args).first

    # kill-server only signals the child; it can still be writing into the dir when mktmpdir removes it.
    def stop_server
      pids = tmux("list-panes", "-a", "-F", "\#{pane_pid}").split.map(&:to_i)
      tmux("kill-server")
      wait_until(timeout: 10, reason: "the tmux server and its child exiting") do
        pids.none? { |pid| alive?(pid) } && !Open3.capture2("tmux", "-L", @socket, "has-session").last.success?
      end
    end

    def alive?(pid)
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    end

    def start(columns: 100, env: {}, ready: /you>/)
      command = [*env.map { |name, value| "#{name}=#{value}" }, "TERM=xterm-256color", "INPUTRC=/nonexistent",
                 RbConfig.ruby, "-W0", "-I", File.expand_path("../../../lib", __dir__),
                 File.join(@dir, "child.rb"), @dir].shelljoin
      tmux("-f", File::NULL, "new-session", "-d", "-x", columns.to_s, "-y", "40", "-s", "note", "env #{command}")
      tmux("set", "-g", "remain-on-exit", "on")
      shows(ready)
    end

    def type(text) = tmux("send-keys", "-t", "note", "-l", text)

    def press(*keys) = tmux("send-keys", "-t", "note", *keys)

    def screen = tmux("capture-pane", "-t", "note", "-p")

    # capture-pane drops a row's trailing blanks, so a bare prompt reads "you>".
    def rows(pattern) = screen.lines.grep(pattern)

    def shows(pattern, timeout: 20)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      current = screen
      until current.match?(pattern) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep(0.01)
        current = screen
      end
      raise "#{pattern.inspect} never showed; the screen was:\n#{current}" unless current.match?(pattern)
    end

    def notes(count, gap: 0.0)
      # The child polls for the file and reads it at once, so it must never see it half written.
      File.write(File.join(@dir, "notes.part"), "#{count} #{gap}")
      File.rename(File.join(@dir, "notes.part"), File.join(@dir, "notes"))
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      noted = File.join(@dir, "noted")
      sleep(0.02) until File.exist?(noted) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      raise "the notes were never sent; the screen was:\n#{screen}" unless File.exist?(noted)

      settled
    end

    # 100ms outlasts the late draw that a 30ms beat missed.
    def settled(quiet: 0.1, limit: 2)
      now = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      deadline = now.call + limit
      current = screen
      changed_at = now.call
      while now.call - changed_at < quiet && now.call < deadline
        sleep(0.01)
        latest = screen
        changed_at = now.call unless latest == current
        current = latest
      end
      raise "the screen never stopped changing; it was:\n#{current}" if now.call - changed_at < quiet

      current
    end

    describe "the helpers that wait on the terminal" do
      it "settles on a draw that lands 50ms after the last change" do
        start_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        allow(self).to receive(:screen) do
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_at < 0.05 ? "typed\n" : "typed\nnote drawn\n"
        end

        expect(settled).to include("note drawn")
      end

      it "names the screen when a pattern never shows" do
        allow(self).to receive(:screen).and_return("you> half\n")

        expect { shows(/never/, timeout: 0.05) }.to raise_error(RuntimeError, /never.*never showed.*you> half/m)
      end
    end

    it "holds the note while the prompt is drawn, keeps the typed words, and prints the note as the prompt closes" do
      start
      type("half a sent")
      shows(/half a sent/)
      notes(1)

      expect(rows(/note 0/)).to be_empty
      expect(rows(/you> /)).to eq(["you> half a sent\n"])

      type("ence")
      press("Enter")

      expect(submitted).to eq('"half a sentence"')
      shows(/note 0 of the fleet.*you>/m)
      after_submit = screen.split("you> half a sentence", 2).last
      expect(after_submit.index("note 0 of the fleet")).to be < after_submit.index("you>")
    end

    # Answered on another surface, a `human>` has no closing words to end its
    # row, so the notes held behind it start a row of their own.
    it "prints a note held behind a prompt withdrawn without closing words on a row of its own" do
      start(env: { "WITHDRAW" => "1" }, ready: /human>/)
      type("half")
      shows(/human> half/)
      FileUtils.touch(File.join(@dir, "arm"))
      shows(/HELD-NOTE/)

      expect(rows(/HELD-NOTE/)).to eq(["HELD-NOTE\n"])
      expect(rows(/human> half/)).to eq(["human> half\n"])
    end

    it "tears nothing of the shipped two-row prompt" do
      start(env: { "HUD" => "1" })
      type("half a sent")
      shows(/half a sent/)
      notes(1)

      expect(rows(/opus/).size).to eq(1)
      expect(rows(/you> /)).to eq(["you> half a sent\n"])
    end

    it "leaves a typed line wider than the terminal one line, and submits it whole" do
      wide = "#{"x" * 130}TAIL"
      start(columns: 60)
      type(wide)
      shows(/TAIL/)
      notes(1)

      expect(rows(/^you>/).size).to eq(1)
      press("Enter")
      expect(submitted).to eq(wide.inspect)
    end

    it "keeps vi's mode and cursor, so a command typed after the note does what it says" do
      start(env: { "LAYERS" => "vi" })
      type("hello world")
      shows(/hello world/)
      press("Escape")
      type("0")
      notes(1)
      type("iX")
      settled
      press("Enter")

      expect(submitted).to eq('"Xhello world"')
    end

    it "loses and repeats nothing typed while notes keep arriving, and prints them all as the prompt closes" do
      typed = "abcdefghijklmnopqrstuvwxyz0123456789"
      start
      typist = Thread.new do
        typed.each_char do |char|
          type(char)
          sleep(0.013)
        end
      end
      notes(15, gap: 0.02)
      typist.join
      settled

      expect(rows(/note \d+ of the fleet/)).to be_empty
      press("Enter")
      expect(submitted).to eq(typed.inspect)
      shows(/note 14 of the fleet/)
      expect(rows(/note \d+ of the fleet/).map { |row| row[/note (\d+)/, 1].to_i }).to eq((0..14).to_a)
      expect(rows(/of the fleet/)).to all(match(/\A\d\d:\d\d:\d\d \? researcher note/))
    end
  end

  describe "the working indicator" do
    let(:terminal) { Class.new(StringIO) { def tty? = true }.new }
    let(:now) { [0.0] }
    let(:erase) { "\r#{TTY::Cursor.clear_line}" }
    let(:indicators) { [] }
    let(:tty) do
      allow(described_class::Indicator).to receive(:new).and_wrap_original do |original, *args, **kwargs|
        original.call(*args, **kwargs).tap { |made| indicators << made }
      end
      described_class.new(channel:, output: terminal, input:, pastel: Pastel.new(enabled: false),
                          clock: -> { now.first }, alternate_screen: false)
    end
    let(:indicator) { tty && indicators.first }
    let!(:threads_before) { Thread.list.size }
    let(:request) do
      Lain::Telemetry::RequestSent.new(digest: "d", payload: {}, stream: true, extra: {})
    end
    let(:settled) do
      Lain::Telemetry::AskSettled.new(head: "blake3:x", stop_reason: :end_turn, turns: 1, seconds: 0.5)
    end

    after { indicators.each(&:stop) }

    def drawn_at(seconds)
      channel << request
      tty.drain_and_render
      now[0] = seconds
      indicator.tick
    end

    def stranded = terminal.string.scan(/working… \d+s(?!#{Regexp.escape(erase)})/)

    def tickers = Thread.list.size - threads_before

    it "erases the line before the next event prints, so it never reaches the scrollback" do
      drawn_at(2.0)
      channel << tool_output(bytes: "hi\n")

      tty.drain_and_render

      expect(terminal.string).to match(/working… 2s#{Regexp.escape(erase)}.*hi/m)
    end

    it "erases the line before an arrival prints" do
      drawn_at(3.0)

      tty.render_arrival("what colour?", from: "researcher")

      expect(terminal.string).to match(/working… 3s#{Regexp.escape(erase)}.*researcher/m)
      expect(stranded).to be_empty
    end

    it "erases the line before a question prints" do
      drawn_at(3.0)

      tty.render_question("what colour?")

      expect(terminal.string).to match(/working… 3s#{Regexp.escape(erase)}.*what colour/m)
    end

    it "erases the line before a warning prints" do
      drawn_at(3.0)

      tty.render_warning("careful")

      expect(terminal.string).to match(/working… 3s#{Regexp.escape(erase)}.*careful/m)
    end

    it "erases the line before the reply prints" do
      drawn_at(3.0)

      tty.render_response(Lain::Response.new(content: [{ "type" => "text", "text" => "done" }], stop_reason: :end_turn))

      expect(terminal.string).to match(/working… 3s#{Regexp.escape(erase)}.*done/m)
    end

    it "erases the line before a command's answer prints" do
      drawn_at(3.0)
      answer = Struct.new(:text) { def paint(_theme) = text }.new("all well")

      tty.render_renderable(answer)

      expect(terminal.string).to match(/working… 3s#{Regexp.escape(erase)}.*all well/m)
    end

    it "shows again after a further quiet second, once a line has cleared it" do
      drawn_at(2.0)
      channel << tool_output(bytes: "hi\n")
      tty.drain_and_render
      now[0] = 2.5
      indicator.tick
      expect(terminal.string.split("hi").last).not_to include("working")

      now[0] = 3.0
      indicator.tick

      expect(terminal.string.split("hi").last).to include("working… 1s")
    end

    it "stops for good when the ask settles" do
      drawn_at(2.0)
      channel << settled
      tty.drain_and_render
      before = terminal.string.dup

      now[0] = 9.0
      indicator.tick

      expect(terminal.string).to eq(before)
      expect(tickers).to eq(0)
    end

    it "stops for good when the reply prints" do
      drawn_at(2.0)
      tty.render_response(Lain::Response.new(content: [{ "type" => "text", "text" => "done" }], stop_reason: :end_turn))
      before = terminal.string.dup

      now[0] = 9.0
      indicator.tick

      expect(terminal.string).to eq(before)
      expect(tickers).to eq(0)
    end

    it "leaves no ticker running after run raises" do
      indicator.start

      expect { tty.run { raise "boom" } }.to raise_error("boom")

      expect(tickers).to eq(0)
    end

    it "draws nothing for a request when the output is a pipe" do
      quiet = described_class.new(channel:, output:, input:, clock: -> { now.first })
      channel << request
      now[0] = 5.0

      quiet.drain_and_render

      expect(output.string).to eq("")
      expect(tickers).to eq(0)
    end
  end

  describe "#announce" do
    let(:rung) { [] }
    let(:belled) do
      described_class.new(channel:, output:, pastel: Pastel.new(enabled: false), tmux: ->(note) { rung << note },
                          layers: -> { Lain::Mode::LayerSet.new([:notify]) })
    end

    def announced(record)
      belled.announce(record)
      belled.drain_and_render
    end

    def interrupted(reason) = Lain::Telemetry::RunInterrupted.new(head: "ab", reason:)

    it "rings once for a settled ask, through the render loop" do
      announced(Lain::Telemetry::AskSettled.new(head: "ab", stop_reason: :end_turn, turns: 2, seconds: 1.5))

      expect(rung).to eq(["ask settled: end_turn after 2 turns in 1.5s"])
    end

    it "rings once for a failed ask and prints nothing of its own" do
      announced(interrupted(:max_tokens))

      expect([rung, output.string]).to eq([["ask failed: max_tokens"], described_class::Bell::BEL])
    end

    it "stays silent for a stop the human made" do
      %i[interrupted grace_expired stopped].each { announced(interrupted(_1)) }

      expect(rung).to be_empty
    end

    it "drops the record on a closed channel rather than raising into the ask" do
      channel.close

      expect(belled.announce(interrupted(:max_tokens))).to be_nil
    end
  end
end
