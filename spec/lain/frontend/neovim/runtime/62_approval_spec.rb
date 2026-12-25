# frozen_string_literal: true

require "async"
require "timeout"
require "stringio"

# Support kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module ApprovalSeamSupport
  # The gated call this editor is asked about. A Struct rather than a real
  # {Lain::Effect} for {Lain::Approval::Parked::Queue::Pending}'s own reason: it reads a
  # name, an input and a tool_use_id, and nothing else.
  Effect = Struct.new(:name, :input, :tool_use_id)
end

# `runtime/62_approval.lua` -- the gated call put in front of the human, and the
# verdict getting back to the fiber parked on it.
#
# Both halves are here because they are the same claim from two sides. The first
# group binds the view the way {Lain::CLI::Repl} binds it and proves the round
# trip; the second drives the REAL repl and proves that anything in production
# performs that bind at all. Two earlier rounds each found a capability whose
# every collaborator had a green spec and which no code path ever constructed.
RSpec.describe Lain::Frontend::Neovim, :nvim do
  include NeovimRuntime

  around { |example| headless_editor("lain-nvim-approval-spec") { example.run } }

  def message_history
    inspector.exec_lua("return vim.api.nvim_exec2('messages', { output = true }).output", [])
  end

  # A thread that outlives its example would raise into the next one.
  after { Array(@owned_threads).each { |thread| thread.kill.join } }

  # The reason this block exists: the whole approval seam was built for
  # a Neovim surface -- {Lain::Frontend::ApprovalPolicy}'s own class comment
  # names it -- and nothing had ever written one, so a gated call parked the
  # agent with the question visible in the chat pane alone.
  #
  # It drives a REAL {Lain::Approval::Parked::Queue} with a REAL fiber parked in it,
  # the REAL consumer ({Lain::CLI::HumanReplies}, bound as `Repl#run` binds
  # it), and a REAL editor, because the verdict reaching the parked call is the
  # only claim worth making: a view that renders rows and wires nothing renders
  # identically.
  describe "answering a parked approval in the editor, end to end" do
    let(:journal_io) { StringIO.new }
    let(:journal) { Lain::Journal.new(io: journal_io) }

    it "approves the parked call when the human presses y on its row" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        settled = with_parked_approval(handle) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          press("lain://approval", "y", cursor: [1, 0])
        end

        expect(settled).to be(true)
        expect(decisions.last).to include("verdict" => "approve", "tool" => "bash",
                                          "surface" => Lain::Frontend::Neovim::ApprovalView::SURFACE)
      end
    end

    it "defines :LainAnswer and none of the three commands and the mode switch it replaced" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        names = inspector.exec_lua("return vim.tbl_keys(vim.api.nvim_get_commands({}))", [])

        expect(names).to include("LainAnswer")
        expect(names & %w[LainApprove LainDeny LainHold LainMode]).to be_empty
      end
    end

    # The counterfactual for the y example: the other key, and a DIFFERENT
    # verdict reaching the gated fiber. A view that answered `true` whatever was
    # pressed passes the approve example alone.
    it "denies it when the human presses n, so the two verdicts are not one gesture" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        settled = with_parked_approval(handle) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          press("lain://approval", "n", cursor: [1, 0])
        end

        expect(settled).to be(false)
        expect(decisions.last).to include("verdict" => "deny", "surface" => "nvim")
        expect(decisions.last).not_to have_key("reason")
      end
    end

    it "hands the model the words given after :LainAnswer n, in the refusal its tool result reads" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        told = with_parked_approval(handle, ask: method(:refusal_through_gate)) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          inspector.command("buffer lain://approval")
          inspector.command("LainAnswer n too broad")
        end

        expect(told).to eq(Lain::Tool::Result.error('approval denied for tool "bash": too broad'))
        expect(decisions.last).to include("verdict" => "deny", "reason" => "too broad", "surface" => "nvim")
      end
    end

    it "postpones the parked call on :LainAnswer hold with a note" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        with_parked_approval(handle) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          inspector.command("buffer lain://approval")
          inspector.command("LainAnswer hold back soon")
        end

        expect(decisions.last).to include("verdict" => "postpone", "reason" => "back soon", "surface" => "nvim")
      end
    end

    # The journal does not carry the scope yet, so what this proves is that the line reached the one parser as
    # given: read as the note of a plain y, "once" would approve with a note, and the journal would show one.
    it "approves on :LainAnswer y once, with no note" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        settled = with_parked_approval(handle) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          inspector.command("buffer lain://approval")
          inspector.command("LainAnswer y once")
        end

        expect(settled).to be(true)
        expect(decisions.last).to include("verdict" => "approve", "surface" => "nvim")
        expect(decisions.last).not_to have_key("note")
      end
    end

    it "approves with a note punctuated onto the y, as the terminal takes it" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        settled = with_parked_approval(handle) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          inspector.command("buffer lain://approval")
          inspector.command("LainAnswer y, looks fine")
        end

        expect(settled).to be(true)
        expect(decisions.last).to include("verdict" => "approve", "surface" => "nvim")
      end
    end

    # The editor takes what the terminal takes: a note after y needs the separator. The refusal names the valid
    # forms, and the call stays parked, which `:unsettled` is.
    it "refuses :LainAnswer y looks fine in words naming the valid forms, and leaves the call parked" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        settled = with_parked_approval(handle, grace: 1.5) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          inspector.command("buffer lain://approval")
          inspector.command("LainAnswer y looks fine")
          wait_until_editor { message_history.include?("is not a verdict") }
        end

        expect(settled).to eq(:unsettled)
        expect(message_history).to include('"y looks fine" is not a verdict', "y, y once, n or hold")
        expect(decisions.map { |record| record["surface"] }).not_to include("nvim")
      end
    end

    it "takes the unconfined grant on :LainAnswer y where the box cannot contain a call that reads secrets" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)
      secret = Lain::Approval::Disclosure.new(holdings: { ".env" => 1 })
      reading = ->(queue, effect) { queue.call(effect, Struct.new(:disclosure).new(secret)) }

      frontend.run do |handle|
        settled = with_parked_approval(handle, ask: reading,
                                               containment: Lain::Confine::Sandbox::Containment.unable("no bwrap")) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          inspector.command("buffer lain://approval")
          inspector.command("LainAnswer y")
        end

        expect(settled).to be(true)
        expect(decisions.last).to include("verdict" => "approve", "grant" => a_string_starting_with("unconfined:"),
                                          "surface" => "nvim")
      end
    end

    it "refuses :LainAnswer network and :LainAnswer secrets, which are no verdicts, and leaves the call parked" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)
      secret = Lain::Approval::Disclosure.new(holdings: { ".env" => 1 })
      reading = ->(queue, effect) { queue.call(effect, Struct.new(:disclosure).new(secret)) }

      frontend.run do |handle|
        settled = with_parked_approval(handle, ask: reading, grace: 1.5,
                                               containment: Lain::Confine::Sandbox::Containment::ABLE) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          inspector.command("buffer lain://approval")
          inspector.command("LainAnswer network")
          wait_until_editor { message_history.include?('"network" is not a verdict') }
          inspector.command("LainAnswer secrets")
          wait_until_editor { message_history.include?('"secrets" is not a verdict') }
        end

        expect(settled).to eq(:unsettled)
        expect(message_history).to include("y, y once, n or hold")
        expect(decisions.map { |record| record["surface"] }).not_to include("nvim")
      end
    end

    # The static footer says nothing about containment, so the buffer a human reads has to: here a real editor
    # holds the buffer, not a spy.
    it "shows in the live buffer what a plain y does to a call that reads secrets" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)
      secret = Lain::Approval::Disclosure.new(holdings: { ".env" => 1 })
      reading = ->(queue, effect) { queue.call(effect, Struct.new(:disclosure).new(secret)) }

      frontend.run do |handle|
        with_parked_approval(handle, ask: reading, grace: 1.5,
                                     containment: Lain::Confine::Sandbox::Containment::ABLE) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          shown = buffer_lines("lain://approval").map { _1.delete_prefix(Lain::Frontend::Neovim::ApprovalView::INDENT) }

          expect(shown.join).to include("y runs it contained, without network")
          expect(shown.join).not_to include("network runs it unconfined")
          expect(shown.last).to eq(Lain::Frontend::Neovim::ApprovalView::FOOTER)
        end
      end
    end

    # `y` is a GLOBAL command's keymap only inside this buffer, and the command
    # behind it reads the CURRENT window's cursor -- so typed elsewhere it must
    # answer nothing rather than whatever the list holds on that line. The
    # gated call is still parked when the block ends, which is what
    # `:unsettled` means.
    it "answers nothing from a buffer that is not the approval list" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        settled = with_parked_approval(handle, grace: 1.5) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          # The drain thread primes lain://journal, unordered against the row.
          wait_until_editor { live_buffer_names.include?("lain://journal") }
          press("lain://journal", "y", cursor: [1, 0])
          inspector.command("buffer lain://journal")
          inspector.command("LainAnswer y")
          wait_until_editor { message_history.include?(":LainAnswer needs the cursor on a call in lain://approval") }
        end

        expect(settled).to eq(:unsettled)
        # The abandon the harness's own teardown journals is not a decision this
        # surface made, which is the claim: nothing lain://approval owns
        # answered anything.
        expect(decisions.map { |record| record["surface"] })
          .not_to include(Lain::Frontend::Neovim::ApprovalView::SURFACE)
      end
    end

    # A row too long for one line folds, and at rest only the first call's fold is open: an answer on a
    # closed row would approve a command its human never saw, and a misclick is all that takes.
    describe "a row that is closed" do
      let(:long) { { "command" => "echo #{"x" * 300}" } }
      let(:release) do
        regions = Lain::Sensitivity::Regions.detect("API_KEY=sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE\n")
        Lain::Approval::Parked::Queue::Outstanding.new(path: "/repo/.env", regions:)
      end

      def listed(frontend, **options, &block)
        with_parked_approval(frontend, input: long, grace: 1.5, **options) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("xxxx") }
          expect(approval_state.fetch("rows")).to be > 1
          yield
        end
      end

      def close_row
        inspector.exec_lua(<<~LUA, [])
          vim.cmd("buffer lain://approval")
          vim.api.nvim_win_set_cursor(0, { 1, 0 })
          vim.cmd("silent! normal! zc")
        LUA
      end

      def row_closed?
        inspector.exec_lua("return vim.fn.foldclosed(1) ~= -1", [])
      end

      def refusal_shown(text) = wait_until_editor { message_history.include?(text) }

      it "is open at rest on the first call, so y answers it as it always did" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          settled = listed(frontend) do
            inspector.exec_lua('vim.cmd("buffer lain://approval")', [])
            expect(row_closed?).to be(false)
            press("lain://approval", "y", cursor: [1, 0])
          end

          expect(settled).to be(true)
        end
      end

      where(:key) { [["y"], ["n"]] }
      with_them do
        it "sends nothing on that key and says <CR> opens it, leaving the call parked" do
          frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

          frontend.run do
            settled = listed(frontend) do
              close_row
              press("lain://approval", key, cursor: [1, 0])
              refusal_shown("<CR>")
            end

            expect(settled).to eq(:unsettled)
            expect(decisions.map { _1["surface"] }).not_to include("nvim")
          end
        end
      end

      where(:words) { [["hold later"], ["y once"], ["y, fine"], ["n no"]] }
      with_them do
        it "sends nothing on :LainAnswer with those words" do
          frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

          frontend.run do
            settled = listed(frontend) do
              close_row
              inspector.command("LainAnswer #{words}")
              refusal_shown("<CR>")
            end

            expect(settled).to eq(:unsettled)
            expect(decisions.map { _1["surface"] }).not_to include("nvim")
          end
        end
      end

      it "is opened by <CR>, after which y approves it" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          settled = listed(frontend) do
            close_row
            press("lain://approval", "<CR>", cursor: [1, 0])
            expect(row_closed?).to be(false)
            press("lain://approval", "y", cursor: [1, 0])
          end

          expect(settled).to be(true)
          expect(decisions.last).to include("verdict" => "approve", "surface" => "nvim")
        end
      end

      it "names zo when <CR> is not free in the buffer, and leaves za as vim's" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          settled = listed(frontend) do
            inspector.exec_lua(<<~LUA, [])
              vim.keymap.set("n", "<CR>", "<Nop>", { buffer = vim.fn.bufnr("lain://approval") })
            LUA
            close_row
            press("lain://approval", "y", cursor: [1, 0])
            refusal_shown("zo")
            expect(inspector.exec_lua('return vim.fn.maparg("za", "n", false, true).buffer', [])).to be_nil.or eq(0)
          end

          expect(settled).to eq(:unsettled)
        end
      end

      it "is opened and approved in one step by Y, leaving it open on the screen" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          settled = listed(frontend) do
            close_row
            press("lain://approval", "Y", cursor: [1, 0])
          end

          expect(settled).to be(true)
          expect(row_closed?).to be(false)
          expect(decisions.last).to include("verdict" => "approve", "surface" => "nvim")
        end
      end

      it "is refused by Y where a release is outstanding, open by then, naming the key, and stays parked" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)
        held = release
        asking = ->(queue, effect) { queue.adjudicate(effect, nil, outstanding: held).approved? }

        frontend.run do
          settled = listed(frontend, ask: asking) do
            close_row
            press("lain://approval", "Y", cursor: [1, 0])
            refusal_shown("release outstanding: read the open row, then y")
            expect(row_closed?).to be(false)
          end

          expect(settled).to eq(:unsettled)
        end
      end

      it "is answered by Y as by y on an open row even where a release is outstanding" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)
        held = release
        asking = ->(queue, effect) { queue.adjudicate(effect, nil, outstanding: held).approved? }

        frontend.run do
          settled = listed(frontend, ask: asking) { press("lain://approval", "Y", cursor: [1, 0]) }

          expect(settled).to be(true)
        end
      end

      it "is answered by y when its fold is closed over one line, which hides nothing" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          seen = inspector.exec_lua(<<~LUA, [])
            _G.__lain.set_approval({ "agent bash pwd", "", "-- footer" }, 99, 1, { "pwd" }, { 1 })
            vim.cmd("buffer lain://approval")
            vim.api.nvim_win_set_cursor(0, { 1, 0 })
            vim.cmd("silent! normal! zc")
            local closed = vim.fn.foldclosed(1)
            local sent
            local rpc = vim.rpcrequest
            vim.rpcrequest = function(_, _, _, args) sent = args end
            vim.api.nvim_feedkeys("y", "x", false)
            vim.rpcrequest = rpc
            return { closed = closed, sent = sent }
          LUA

          expect(seen).to eq("closed" => 1, "sent" => [1, "y", 99])
        end
      end

      it "keeps an open row open on <CR>, which opens and never toggles" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          listed(frontend) do
            press("lain://approval", "<CR>", cursor: [1, 0])

            expect(row_closed?).to be(false)
          end
        end
      end

      it "flashes the refusal on the rail and never through vim.notify" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          listed(frontend) do
            close_row
            inspector.exec_lua("_G.__notified = 0; vim.notify = function() _G.__notified = _G.__notified + 1 end", [])
            press("lain://approval", "y", cursor: [1, 0])
            refusal_shown("lain: row is closed")

            expect(inspector.exec_lua("return _G.__notified", [])).to eq(0)
          end
        end
      end

      it "is answered by Y as by y when the row is already open" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          settled = listed(frontend) { press("lain://approval", "Y", cursor: [1, 0]) }

          expect(settled).to be(true)
        end
      end

      it "sends the generation it was read at when the list moves between Y's open and its answer" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          listed(frontend) do
            close_row
            sent = inspector.exec_lua(<<~LUA, [])
              local buf = vim.fn.bufnr("lain://approval")
              local read = vim.b[buf].lain_view_generation
              local sent, order = nil, {}
              local cmd, rpc = vim.cmd, vim.rpcrequest
              vim.cmd = function(arg)
                if arg == "redraw" then
                  order[#order + 1] = "redraw"
                  vim.b[buf].lain_view_generation = read + 1
                end
                return cmd(arg)
              end
              vim.rpcrequest = function(_, _, _, args) order[#order + 1] = "send"; sent = args end
              vim.api.nvim_win_set_cursor(0, { 1, 0 })
              vim.api.nvim_feedkeys("Y", "x", false)
              vim.cmd, vim.rpcrequest = cmd, rpc
              return { sent = sent, read = read, order = order }
            LUA

            expect(sent.fetch("sent")).to eq([1, "y", sent.fetch("read"), true])
            expect(sent.fetch("order")).to eq(%w[redraw send])
          end
        end
      end

      it "answers nothing on the footer, whatever it is pressed" do
        frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

        frontend.run do
          settled = listed(frontend) do
            footer = buffer_lines("lain://approval").size
            %w[y n Y].each { press("lain://approval", _1, cursor: [footer, 0]) }
          end

          expect(settled).to eq(:unsettled)
          expect(decisions.map { _1["surface"] }).not_to include("nvim")
        end
      end
    end

    it "draws the list as a read-only lain view, stamped with the rendering and its row count" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        with_parked_approval(handle, grace: 0.1) do
          wait_until_editor { buffer_lines("lain://approval").join.include?("pwd") }
          state = approval_state
          expect(state).to include("buftype" => "nofile", "modifiable" => false, "filetype" => "lain",
                                   "lain_view" => "lain://approval")
          expect(state["rows"]).to be_positive
          expect(state["generation"]).to be_a(Integer)
          # It took a window, which is the whole point: the defect was an
          # editor that showed nothing while the agent sat parked.
          expect(state["windows"]).to be >= 1
        end
      end
    end

    # The finding this pair answers: `approve_in_editor` (below) reads a call
    # back with `buffer_lines(...).join`, and a wrapped item's continuation
    # lines carry {ApprovalView::INDENT} -- so joining puts two spaces in the
    # middle of what was one contiguous run of bytes in the command, and a
    # substring match on the ORIGINAL command misses. The fix is not to stop
    # wrapping (`approval_view_spec.rb` pins the hard wrap, mid-token, on
    # purpose) -- it is to hand the reader a copy that was never cut.
    #
    # TWO variables, not one: `lain_approval_calls` is one entry per PARKED
    # CALL and `lain_approval_call_index` resolves a cursor line to its member
    # -- {Lain::Frontend::Neovim::ApprovalView::Rendering}'s own comment is
    # where that shape and the reason (a linear wire payload, not one
    # quadratic in a wrapped call's length) are derived. `call_for_row` below
    # is the lua consumer's own resolution, `calls[call_index[row]]`.
    it "carries the wrapped command unwrapped, with the rendered lines unchanged" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)
      long_command = "x" * 200
      full_call = "bash(#{{ "command" => long_command }.inspect})"

      frontend.run do |handle|
        with_parked_approval(handle, input: { "command" => long_command }, grace: 0.1) do
          wait_until_editor { approval_state&.dig("rows").to_i.positive? }
          lines = buffer_lines("lain://approval")

          # The rendered bytes are exactly what a hard, mid-token wrap always
          # produced here -- this card changes no rendered byte.
          expect(lines.first.length).to eq(Lain::Frontend::Neovim::ApprovalView::WIDTH)
          expect(lines[1]).to start_with(Lain::Frontend::Neovim::ApprovalView::INDENT)
          expect(lines.join).not_to include(long_command)

          # ONE parked call, so `calls` holds exactly one entry -- not one per
          # row it wraps into -- and every row's index resolves back to it.
          expect(approval_calls).to eq([full_call])
          expect(approval_call_index.uniq).to eq([1])
          expect(approval_call_index.size).to eq(approval_state["rows"])
          expect(call_for_row(1)).to eq(full_call)
          expect(call_for_row(approval_state["rows"])).to eq(full_call)
        end
      end
    end

    it "resolves one unwrapped call per answerable row, in queue order, for two parked approvals" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)
      settled = Thread::Queue.new
      pwd_call = "bash(#{{ "command" => "pwd" }.inspect})"
      whoami_call = "bash(#{{ "command" => "whoami" }.inspect})"

      frontend.run do |handle|
        worker = Thread.new { two_parked_approvals(handle, settled) }
        wait_until_editor { (approval_calls || []).size >= 2 }

        expect(approval_calls).to eq([pwd_call, whoami_call])
        expect(approval_call_index.size).to eq(approval_state["rows"])
        expect(call_for_row(1)).to eq(pwd_call)
        expect(call_for_row(approval_state["rows"])).to eq(whoami_call)

        Timeout.timeout(20) { settled.pop }
        raise "the approval consumer thread never stopped" unless worker.join(20)
      end
    end
  end

  describe "showing the list without taking the cursor" do
    let(:frontend) { described_class.new(forks: no_forks, channel:, socket_path: @socket) }

    def park(text, rows: 1) = park_lines([text], rows:)

    def park_lines(lines, rows: lines.size)
      inspector.exec_lua(<<~LUA, [lines, rows])
        local lines, rows = ...
        _G.__lain.set_approval(lines, 1, rows, { lines[1] }, { 1 })
        return true
      LUA
    end

    def empty = park("(no approvals pending)", rows: 0)

    def move_cursor(win, row)
      inspector.exec_lua("vim.api.nvim_win_set_cursor(..., { select(2, ...), 0 }); return true", [win, row])
    end

    def active_timers
      inspector.exec_lua(<<~LUA, [])
        local count = 0
        vim.uv.walk(function(handle)
          if handle:get_type() == "timer" and handle:is_active() then count = count + 1 end
        end)
        return count
      LUA
    end

    def shorten_grace(milliseconds)
      inspector.exec_lua("vim.g.lain_approval_close_grace_ms = ...; return true", [milliseconds])
    end

    def current_window = inspector.exec_lua("return vim.api.nvim_get_current_win()", [])

    def approval_windows = inspector.exec_lua("return vim.fn.win_findbuf(vim.fn.bufnr('lain://approval'))", [])

    def window_cursor(win) = inspector.exec_lua("return vim.api.nvim_win_get_cursor(...)", [win])

    def primed
      wait_until_editor { buffer_lines("lain://approval") == ["(no approvals pending)"] }
    end

    it "opens the split below with the call on line 1 and leaves the current window alone" do
      frontend.run do
        primed
        before = current_window
        park("pwd")

        windows = approval_windows
        expect(windows.size).to eq(1)
        expect(window_cursor(windows.first)).to eq([1, 0])
        expect(current_window).to eq(before)
      end
    end

    it "shows the next call in the same window when it parks within the grace" do
      frontend.run do
        primed
        park("pwd")
        shown = approval_windows
        shorten_grace(300)

        park("(no approvals pending)", rows: 0)
        park("ls")

        sleep 0.6
        expect(approval_windows).to eq(shown)
        expect(buffer_lines("lain://approval")).to eq(["ls"])
      end
    end

    it "closes the window lain opened once the grace passes with nothing parked" do
      frontend.run do
        primed
        park("pwd")
        shorten_grace(100)
        park("(no approvals pending)", rows: 0)

        wait_until_editor { approval_windows.empty? }
      end
    end

    it "puts the cursor on line 1 of a window it opens, though the buffer remembers another line" do
      frontend.run do
        primed
        park_lines(%w[one two three])
        move_cursor(approval_windows.first, 3)
        shorten_grace(100)
        empty
        wait_until_editor { approval_windows.empty? }

        park_lines(%w[one two three])

        expect(window_cursor(approval_windows.first)).to eq([1, 0])
      end
    end

    it "puts the cursor back on line 1 when a call parks into the window an empty list left, and only then" do
      frontend.run do
        primed
        park_lines(%w[one two three])
        win = approval_windows.first
        move_cursor(win, 3)
        park_lines(%w[one two three])
        expect(window_cursor(win)).to eq([3, 0])

        park_lines(%w[one two three], rows: 0)
        move_cursor(win, 2)
        park_lines(%w[one two three])

        expect(window_cursor(win)).to eq([1, 0])
      end
    end

    it "holds one clock at a time, restarts it on each empty and drops it when a call parks" do
      frontend.run do
        primed
        idle = active_timers
        park("pwd")
        empty
        empty
        expect(active_timers).to eq(idle + 1)

        park("ls")
        expect(active_timers).to eq(idle)
      end
    end

    it "does not let the first empty's clock close the window after a second empty restarted it" do
      frontend.run do
        primed
        park("pwd")
        shorten_grace(600)
        empty
        sleep 0.4
        empty
        sleep 0.4

        expect(approval_windows.size).to eq(1)
        wait_until_editor { approval_windows.empty? }
      end
    end

    # The timer has fired and its callback is queued but not yet run when the
    # list is touched again, which only a single exec_lua can order.
    def with_fired_clock(after_firing)
      park("pwd")
      inspector.exec_lua(<<~LUA, [after_firing])
        vim.g.lain_approval_close_grace_ms = 0
        _G.__lain.set_approval({ "(no approvals pending)" }, 2, 0, {}, {})
        vim.uv.sleep(20)
        vim.uv.run("nowait")
        load(...)()
        vim.wait(100)
        return true
      LUA
      approval_windows.size
    end

    it "keeps the window when a clock that already fired is re-armed before its callback runs" do
      frontend.run do
        primed
        kept = with_fired_clock(<<~LUA)
          vim.g.lain_approval_close_grace_ms = 600000
          _G.__lain.set_approval({ "(no approvals pending)" }, 3, 0, {}, {})
        LUA

        expect(kept).to eq(1)
      end
    end

    it "keeps the window when a call parks before the fired clock's callback runs" do
      frontend.run do
        primed
        kept = with_fired_clock(<<~LUA)
          _G.__lain.set_approval({ "ls" }, 3, 1, { "ls" }, { 1 })
        LUA

        expect(kept).to eq(1)
      end
    end

    it "counts the grace from the latest empty, not the first" do
      frontend.run do
        primed
        park("pwd")
        shorten_grace(600)
        park("(no approvals pending)", rows: 0)
        sleep 0.4
        park("ls")
        park("(no approvals pending)", rows: 0)
        sleep 0.4

        expect(approval_windows.size).to eq(1)
        wait_until_editor { approval_windows.empty? }
      end
    end
  end

  describe "the helpers that poll for lain://approval" do
    it "answers nil from every reader while the buffer does not exist yet" do
      expect([approval_state, approval_calls, approval_call_index, call_for_row(1)]).to all(be_nil)
    end

    it "fails the example with the helper thread's own error, at once, when it dies" do
      thread = thread_raising_into_owner { raise ArgumentError, "presser died" }

      expect { Timeout.timeout(5) { Thread::Queue.new.pop } }.to raise_error(ArgumentError, "presser died")
      thread.join
    end

    context "when the example that started the thread has ended", order: :defined do
      it "starts a thread that would outlive it" do
        expect(thread_raising_into_owner { sleep }).to be_alive
      end

      # Passes alone too, vacuously: it only bites when run after the example above.
      it "leaves no such thread running" do
        expect(Thread.list.select { |t| t.name == "raises_into_owner" }).to all(satisfy { |t| !t.alive? })
      end
    end
  end

  # THE REACHABILITY HALF, and the one this chunk keeps failing: every example
  # above binds the approval view the way {Lain::CLI::Repl} binds it, which
  # proves the round trip and NOT that anything in production performs that
  # bind. Two earlier rounds both found capabilities whose every collaborator
  # had a green spec and which no code path ever constructed.
  #
  # So this one drives the REAL {Lain::CLI::Repl} -- it builds the frontend, it
  # binds the view to both halves, and its conversation spawns the watch fiber
  # -- against a REAL editor, and gates a REAL call inside the ask. Nothing
  # here reaches into the repl to wire anything.
  describe "the repl's own wiring puts a parked approval in front of the human" do
    let(:journal_io) { StringIO.new }
    let(:journal) { Lain::Journal.new(io: journal_io) }
    let(:conductor) do
      instance_double(Lain::CLI::Conductor, closed?: false, counting_down?: false, prompting?: false, take_held: nil)
    end
    let(:agent) { instance_double(Lain::Agent, timeline: nil, preparing?: false) }
    # `dispatch` YIELDS: a registry that swallowed the line would skip the model
    # turn. `serves_replies?` is the second half of the command surface's duck.
    let(:commands) do
      Struct.new(:none) do
        def dispatch(_text) = yield
        def serves_replies?(_text) = false
      end.new(nil)
    end

    # The chat's command> reads, and nobody types there either.
    before { allow(conductor).to receive(:read_command) { Async::Task.current.sleep(60) } }

    it "renders it in lain://approval and answers it with y, with nobody having wired the view by hand" do
      queue = Lain::Approval::Parked::Queue.new(journal:, timeout: 60)
      settled = Thread::Queue.new
      allow(agent).to receive(:ask) do
        settled.push(queue.call(ApprovalSeamSupport::Effect.new("bash", { "command" => "pwd" }, "tu_1"), nil))
        nil
      end
      allow(conductor).to receive(:supervise) { |_task, _head, &turn| Struct.new(:response).new(turn.call) }
      allow(conductor).to receive(:read_prompt).and_return("go", "quit")
      # The human is not at the terminal, which is the whole situation the card
      # describes: whatever the chat reads, nobody types, so the ONLY thing that
      # can settle this call is the editor.
      allow(conductor).to receive(:read_reply) { Async::Task.current.sleep(60) }
      presser = thread_raising_into_owner { approve_in_editor("pwd", queue) }

      Timeout.timeout(30) { repl_over(queue).run(**repl_session) }

      expect(presser.join(5)).to be_truthy
      expect(Timeout.timeout(10) { settled.pop }).to be(true)
      expect(decisions.last).to include("surface" => Lain::Frontend::Neovim::ApprovalView::SURFACE,
                                        "verdict" => "approve")
    end

    # QA round 8's finding, and the REACHABILITY half of it. The terminal was
    # the casualty then: having taken the first arrival it stayed inside a read
    # no human would answer, so the second gated call of the turn was never put
    # in front of the human at all.
    #
    # In a cockpit the terminal asks NOTHING -- lain://approval is where the
    # human answers, and a `[y/N]` in the chat beside it is a reader for
    # typeahead to land in. What survives of the finding is its reachability
    # claim, through the real {Lain::CLI::Repl}: the chat still TELLS the human
    # about the second call once the editor has answered the first, and opens a
    # y/N read for neither. The reader records before it parks, so a y/N read
    # that opened is seen even though nobody answers it.
    it "announces the second gated call too, once the editor answered the first, and asks y/N about neither" do
      queue = Lain::Approval::Parked::Queue.new(journal:, timeout: 60)
      settled = Thread::Queue.new
      prompts = []
      chat = StringIO.new
      allow(agent).to receive(:ask) do
        %w[pwd whoami].each_with_index do |command, index|
          settled.push(queue.call(ApprovalSeamSupport::Effect.new("bash", { "command" => command },
                                                                  "tu_#{index + 1}"), nil))
        end
        nil
      end
      allow(conductor).to receive(:supervise) { |_task, _head, &turn| Struct.new(:response).new(turn.call) }
      allow(conductor).to receive(:read_prompt).and_return("go", "quit")
      allow(conductor).to receive(:read_reply) do |prompt|
        prompts << prompt
        Async::Task.current.sleep(60)
      end
      presser = thread_raising_into_owner do
        approve_in_editor("pwd", queue)
        approve_in_editor("whoami", queue, after: "pwd")
      end

      in_tmpdir do |dir|
        Timeout.timeout(45) { repl_over(queue, tty: chat_tty(chat, dir)).run(**repl_session) }
      end

      expect(presser.join(5)).to be_truthy
      expect(Timeout.timeout(10) { [settled.pop, settled.pop] }).to eq([true, true])
      expect(prompts.grep(%r{\[y/N\]})).to be_empty
      expect(chat.string).to match(%r{asks to run \(bash\):\n    pwd\n  -- answer in lain://approval})
      expect(chat.string).to match(%r{asks to run \(bash\):\n    whoami\n  -- answer in lain://approval})
    end

    def chat_tty(output, dir)
      Lain::Frontend::TTY.new(channel: Lain::Channel.new, output:, input: StringIO.new,
                              history_path: File.join(dir, "history"))
    end

    # Wait for the row to be the one on screen, then press y on it. `after:` is
    # the row the PREVIOUS press retired: pressing before it leaves the buffer
    # would land the keystroke on the call that was already approved, and the
    # example would hang rather than fail.
    def approve_in_editor(command, queue, after: nil)
      await_row(command, queue, after:)
      press("lain://approval", "y", cursor: [1, 0])
    end

    # A row that never shows fails naming what the editor drew beside what is
    # parked: a parked call with no row is the view's fault, and no parked call
    # is the agent's.
    def await_row(command, queue, after:)
      wait_until_editor(timeout: 20) do
        text = buffer_lines("lain://approval").join
        text.include?(command) && !(after && text.include?(after))
      end
    rescue RuntimeError => e
      raise e.exception("#{e.message}; lain://approval shows #{buffer_lines("lain://approval").inspect} " \
                        "while #{queue.reject(&:decided?).map(&:input).inspect} is parked")
    end

    # The REAL HumanReplies, undelegated: repl_spec wraps it in a double that
    # no-ops `bind_editor` precisely so its own examples keep the rail they set,
    # and that is the wiring under test here.
    def repl_over(approvals, tty: null_tty)
      replies = Lain::CLI::HumanReplies.new(tty:, conductor:, questions: Async::Queue.new,
                                            ask_human: Lain::Tools::AskHuman::Directory.new)
      Lain::CLI::Repl.new(agent:, tty:, replies:, commands:, approvals:, conductor:,
                          chronicle: Lain::CLI::Chronicle::Null.new)
    end

    def repl_session
      { nvim: { channel:, socket_path: @socket }, store: Lain::Dag::Factory.store, forks: no_forks,
        session: Lain::Session::Null.instance }
    end
  end

  # Raising into the owner fails the example with the real error instead of its Timeout.
  def thread_raising_into_owner(owner: Thread.current)
    thread = Thread.new do
      yield
    rescue StandardError => e
      owner.raise(e)
    end
    thread.name = "raises_into_owner"
    (@owned_threads ||= []) << thread
    thread
  end

  def decisions
    parks = journal_records(journal_io, "park").to_h { |record| [record["park_id"], record["subject"]] }
    journal_records(journal_io, "answer").map { |answer| answer.merge(parks.fetch(answer["park_id"]).except("type")) }
  end

  def approval_state
    inspector.exec_lua(<<~LUA, %w[buftype filetype modifiable])
      local buf, out = vim.fn.bufnr("lain://approval"), {}
      if buf == -1 then return nil end
      for _, option in ipairs({ ... }) do out[option] = vim.bo[buf][option] end
      out.lain_view = vim.b[buf].lain_view
      out.generation = vim.b[buf].lain_view_generation
      out.rows = vim.b[buf].lain_approval_rows
      out.windows = #vim.fn.win_findbuf(buf)
      return out
    LUA
  end

  # The unwrapped call per PARKED CALL, beside {#approval_state}'s row count
  # for the same reason 62_approval.lua's own comment gives: joining rendered
  # lines embeds INDENT mid-token, so a reader wanting the command back reads
  # this variable rather than the buffer's own text. One entry per call, not
  # per row -- {#approval_call_index} is what resolves a row to its member.
  def approval_calls = approval_variable("lain_approval_calls")

  def approval_call_index = approval_variable("lain_approval_call_index")

  # Nil until the buffer exists: a poll asks before the panel has drawn, and an
  # unguarded `bufnr` of -1 raises in Lua instead of answering.
  def approval_variable(name)
    inspector.exec_lua(<<~LUA, [name])
      local buf = vim.fn.bufnr("lain://approval")
      if buf == -1 then return nil end
      return vim.b[buf][...]
    LUA
  end

  # The lua consumer's OWN resolution, `calls[call_index[row]]`, both
  # 1-based as nvim stores them -- read this way rather than indexed by hand
  # on the Ruby side, so the example proves what a real reader does, not an
  # arithmetic restatement of it.
  def call_for_row(row)
    inspector.exec_lua(<<~LUA, [row])
      local buf = vim.fn.bufnr("lain://approval")
      if buf == -1 then return nil end
      local index = vim.b[buf].lain_approval_call_index[...]
      return vim.b[buf].lain_approval_calls[index]
    LUA
  end

  # The approval round trip's own consumer thread, and it is a THREAD for the
  # reason `with_consumer` records at length: a gem call issued from inside an
  # Async task takes the neovim gem's fiber-yielding branch and raises
  # FiberError, which is swallowed and retried forever. The inspector stays on
  # the main thread; everything reactor-shaped stays here.
  #
  # Bounded on BOTH ends and by a stop channel rather than by the queue's
  # clock: a fail-closed denial would answer `false`, which is also what a
  # working deny answers, so a hung run must be distinguishable from a decided
  # one. `:unsettled` is that third answer.
  def with_parked_approval(frontend, input: { "command" => "pwd" }, grace: 8,
                           ask: ->(queue, effect) { queue.call(effect, nil) },
                           containment: Lain::Confine::Sandbox::Containment::OFF)
    settled = Thread::Queue.new
    effect = ApprovalSeamSupport::Effect.new("bash", input, "tu_1")
    @containment = containment
    worker = Thread.new { serve_approval(frontend, effect, settled, grace, ask) }
    yield
    Timeout.timeout(20) { settled.pop }
  ensure
    raise "the approval consumer thread never stopped" unless worker&.join(20)
  end

  # `grace` is how long the gated fiber is given to settle before this answers
  # `:unsettled`, and the two directions want different numbers: a real gesture
  # crosses this in about fifty milliseconds, so 8s is slack against a loaded
  # box, while an example asserting that NOTHING answers would otherwise pay
  # that slack in full. The queue's own clock is set far beyond both, so a
  # fail-closed denial can never stand in for a deny the human pressed.
  def serve_approval(frontend, effect, settled, grace, ask)
    Sync do |task|
      queue = Lain::Approval::Parked::Queue.new(journal:, timeout: 60, containment: @containment)
      surfaces = approval_surfaces(task, frontend, queue)
      gated = task.async { ask.call(queue, effect) }
      settled.push(within(task, grace) { gated.finished? } ? gated.wait : :unsettled)
      (surfaces + [gated]).each(&:stop)
    end
  end

  # The queue as the chat's gate holds it, so the answer is the tool result the
  # model reads rather than the Boolean beneath it.
  def refusal_through_gate(queue, effect)
    call = Lain::Effect::ToolCall.new(tool_use_id: effect.tool_use_id, name: effect.name, input: effect.input)
    gate = Lain::Middleware::Gate.new(policy: asking_ladder(queue))
    env = gate.call({ effect: Lain::Effect::Approval.new(effect: call) }) do
      raise "a denied call reached the tool"
    end
    env.fetch(:result)
  end

  # {#serve_approval}'s shape, widened to the pair {#parked_pair} admits.
  def two_parked_approvals(frontend, settled)
    Sync do |task|
      queue = Lain::Approval::Parked::Queue.new(journal:, timeout: 60)
      surfaces = approval_surfaces(task, frontend, queue)
      gated = parked_pair(task, queue)
      settled.push(within(task, 0.1) { gated.all?(&:finished?) } ? gated.map(&:wait) : :unsettled)
      (surfaces + gated).each(&:stop)
    end
  end

  # Two independent gated fibers admitted to the SAME queue without either
  # awaiting the other -- what "two parked approvals" needs, and what the
  # sequential loop in the repl seam above deliberately does not give (only
  # one pending is ever parked there at a time).
  def parked_pair(task, queue)
    %w[pwd whoami].each_with_index.map do |command, index|
      effect = ApprovalSeamSupport::Effect.new("bash", { "command" => command }, "tu_#{index + 1}")
      task.async { queue.call(effect, nil) }
    end
  end

  # Whether the condition held before the window ran out. Deliberately NOT
  # `pumped_until`, which raises at its deadline: running out the clock is a
  # legitimate outcome here and it is the one `:unsettled` reports.
  def within(task, grace)
    deadline = Async::Clock.now + grace
    task.sleep(0.02) until yield || Async::Clock.now > deadline
    yield
  end

  # Exactly what `Repl#run` binds and what `Repl#respond` spawns: the editor's
  # gesture consumer over the frontend's rail and views, plus the approval
  # view's own watch fiber over the same queue the gated call parks in.
  def approval_surfaces(task, frontend, queue)
    replies = Lain::CLI::HumanReplies.new(tty: null_tty, conductor: instance_double(Lain::CLI::Conductor),
                                          ask_human: Lain::Tools::AskHuman::Directory.new,
                                          questions: Async::Queue.new)
    replies.bind_editor(frontend.command_inbox, views: frontend.buffers, approvals: frontend.approval_view)
    replies.session_surfaces(task) + [task.async { frontend.approval_view.watch(queue) }]
  end
end
