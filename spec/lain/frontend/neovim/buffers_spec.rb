# frozen_string_literal: true

require "neovim"
require "timeout"

# The lain:// buffer ERGONOMICS -- filetypes, syntax, motions -- on the same
# real headless-nvim harness as neovim_spec/neovim_buffers_spec/inbox_view_spec
# (a SECOND, independent connection, {#inspector}, observes what the editor
# actually did). Content is injected straight through the runtime's own
# `_G.__lain.set_view`/`render` entry points rather than through full
# Telemetry events: this card is about what runtime.lua does with rendered
# lines once they land, not about {Buffers}/{InboxView}/{JournalView}'s own
# rendering logic, which the other specs already cover.
RSpec.describe Lain::Frontend::Neovim, :nvim do
  around { |example| headless_editor("lain-nvim-buffer-ergonomics-spec") { example.run } }

  let(:channel) { Lain::Channel.new }

  def wait_until(timeout: 8)
    deadline = Time.now + timeout
    result = yield
    until result
      raise "timed out waiting for editor state" if Time.now > deadline

      sleep 0.02
      result = yield
    end
    result
  end

  def bufnr(name) = inspector.exec_lua("return vim.fn.bufnr(...)", [name])

  def filetype_of(name)
    wait_until { bufnr(name) != -1 }
    inspector.exec_lua("return vim.bo[vim.fn.bufnr(...)].filetype", [name])
  end

  # The runtime's own whole-buffer-replace / append entry points, called
  # directly from the inspector connection -- `_G.__lain` is nvim-process-wide
  # Lua state, reachable from any RPC connection, not just the one that
  # injected it (the same fact {RpcThread}'s own render queue relies on).
  # `generation` is the OPTIONAL rendering stamp, sent exactly as
  # {Lain::Frontend::Neovim::RenderQueue#post_view} sends it: present for the
  # one view whose gesture resolves through a rendering index (lain://inbox),
  # ABSENT -- not nil -- for every other, because a nil crosses msgpack as
  # `vim.NIL`, which is truthy in lua.
  def set_view(name, lines, generation = nil)
    inspector.exec_lua("local name, lines, gen = ...; _G.__lain.set_view(name, lines, gen)",
                       [name, lines, generation].compact)
  end

  def render(lines)
    inspector.exec_lua("_G.__lain.render(...)", [lines])
  end

  def syntax_name_at(bufname, line, col)
    inspector.exec_lua(<<~LUA, [bufname, line, col])
      local bufname, line, col = ...
      vim.cmd("buffer " .. bufname)
      return vim.fn.synIDattr(vim.fn.synID(line, col, 1), "name")
    LUA
  end

  # Switches to `bufname`, optionally seats the cursor, feeds `keys` through
  # nvim's own mapping resolution (feedkeys, NOT `:normal!`, which bypasses
  # mappings entirely -- this must exercise the actual buffer-local map), and
  # answers where the cursor landed. `cursor` rides as an empty array rather
  # than nil: msgpack round-trips a bare nil array element as `vim.NIL`
  # (TRUTHY in Lua), so `cursor[1]` -- nil on an empty table -- is the
  # reliable "no cursor given" test.
  # `t`, because nvim ends an undo block at a typed key: without it a tick can share one with the render before
  # it, and `u` then empties the buffer.
  def feed(bufname, keys, cursor: [])
    inspector.exec_lua(<<~LUA, [bufname, keys, cursor])
      local bufname, keys, cursor = ...
      vim.cmd("buffer " .. bufname)
      if cursor[1] then
        vim.api.nvim_win_set_cursor(0, cursor)
      end
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
      return vim.api.nvim_win_get_cursor(0)
    LUA
  end

  def buffer_local_map?(bufname, lhs)
    inspector.exec_lua(<<~LUA, [bufname, lhs])
      local bufname, lhs = ...
      vim.cmd("buffer " .. bufname)
      local m = vim.fn.maparg(lhs, "n", false, true)
      return m.buffer == 1
    LUA
  end

  # How many renders a named view has taken, counted off `User LainRender` --
  # the runtime's own post-render announcement (20_buffers' `announce_render`),
  # and the same surface a human's config hooks. Installed BEFORE any attach,
  # exactly as a dotfile's would be.
  #
  # It exists because the file's usual priming barrier cannot answer for a
  # SECOND attach. `wait_until { bufnr(name) != -1 }` waits for the buffer the
  # prime creates, which is a real barrier for the first lain and nothing at
  # all for the one after it: the buffer is already there (that IS what
  # re-attach idempotence means), so the wait returns before the newcomer has
  # posted a line, and its at-rest prime -- "(no turns yet)" over the whole
  # timeline -- then lands on top of whatever the example injected, at whatever
  # point in the example the drain thread gets there. Counting the announcement
  # names the thing actually being waited for: this attach's render, landed.
  def count_renders
    inspector.exec_lua(<<~LUA, [])
      _G.__lain_spec_renders = {}
      vim.api.nvim_create_autocmd("User", {
        pattern = "LainRender",
        callback = function(event)
          local seen, name = _G.__lain_spec_renders, event.data.name
          seen[name] = (seen[name] or 0) + 1
        end,
      })
    LUA
  end

  def renders_of(name) = inspector.exec_lua("return _G.__lain_spec_renders[...] or 0", [name])

  describe "existing highlighting attaches by filetype" do
    it "gives lain://diff the built-in diff filetype -- whatever a human's config attaches there just works" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        expect(filetype_of("lain://diff")).to eq("diff")
      end
    end

    it "gives lain://request the built-in markdown filetype" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        expect(filetype_of("lain://request")).to eq("markdown")
      end
    end

    # The markdown filetype is not what keeps a format-on-save plugin off this
    # EDITABLE buffer's bytes -- buftype=nofile is: BufWritePre (what every
    # such plugin rides) never fires there, because nvim refuses :write on a
    # nofile buffer before any autocommand runs. Pinned directly so a future
    # buftype relaxation on lain://request reopens the hazard LOUDLY, as a
    # failing spec, rather than silently.
    it "keeps lain://request unwritable (buftype=nofile), so :write can never trigger a save-hooked formatter" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://request") != -1 }

        buftype = inspector.exec_lua("return vim.bo[vim.fn.bufnr(...)].buftype", ["lain://request"])
        wrote = inspector.exec_lua(<<~LUA, [])
          vim.cmd("buffer lain://request")
          return pcall(vim.cmd, "write")
        LUA

        expect(buftype).to eq("nofile")
        expect(wrote).to be(false)
      end
    end
  end

  describe "the bespoke buffers get a small namespaced syntax (no treesitter grammar shipped)" do
    it "highlights a turn's role in lain://timeline as lainRole" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://timeline") != -1 }
        set_view("lain://timeline", ["user: hi there", "assistant: (tool_use)"])

        expect(syntax_name_at("lain://timeline", 1, 1)).to eq("lainRole")
        expect(syntax_name_at("lain://timeline", 2, 1)).to eq("lainRole")
      end
    end

    it "highlights a digest and an event/stream kind in lain://journal" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://journal") != -1 }
        render(["committed blake3:abcdef123 turn", "[t1 stdout] hello"])

        digest_col = "committed blake3:abcdef123 turn".index("blake3") + 1
        kind_col = "[t1 stdout] hello".index("stdout") + 1
        expect(syntax_name_at("lain://journal", 1, digest_col)).to eq("lainDigest")
        expect(syntax_name_at("lain://journal", 2, kind_col)).to eq("lainEventKind")
      end
    end

    it "highlights an item's age in lain://inbox as lainAge" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://inbox") != -1 }
        set_view("lain://inbox", ["researcher  12s  deploy now?"])

        age_col = "researcher  12s  deploy now?".index("12s") + 1
        expect(syntax_name_at("lain://inbox", 1, age_col)).to eq("lainAge")
      end
    end
  end

  # The ONE thing a spec injecting rendered lines through `set_view`
  # cannot see -- what happens when a view's own rendering reaches
  # `nvim_buf_set_lines`. Driven through real {Lain::Telemetry} events and a
  # real `Lain::Ext::Store` for that reason, and over TWO asks, because the freeze
  # this pins is permanent from the first offending render onward: a single-ask
  # assertion passes against the defect.
  #
  # `nvim_buf_set_lines` REFUSES an item containing a newline, and the render
  # rides `nvim_exec_lua` as a NOTIFY, so the refusal reaches nobody: the drain
  # thread stays alive, every sibling view keeps updating, and lain://timeline
  # holds whatever it had when the first multi-line turn arrived. Real model
  # prose is multi-line, which is why this was invisible to every spec whose
  # fixture said "hello".
  describe "lain://timeline keeps following the session once a turn is multi-line" do
    let(:store) { Lain::Dag::Factory.store }

    def timeline_lines
      inspector.exec_lua(<<~LUA, [])
        local buf = vim.fn.bufnr("lain://timeline")
        if buf == -1 then return {} end
        return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      LUA
    end

    def ask(chain, prompt, reply)
      chain.commit(role: :user, content: [{ "type" => "text", "text" => prompt }])
           .commit(role: :assistant, content: [{ "type" => "text", "text" => reply }])
    end

    def usage(digest)
      Lain::Telemetry::TurnUsage.new(digest:, model: "m", stop_reason: :end_turn, usage: {})
    end

    it "shows the second ask's turns after a first ask whose reply spans lines" do
      chain = ask(Lain::Dag::Factory.timeline(store:), "first", "one\ntwo\nthree")
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket, store:)

      frontend.run do
        channel.push(usage(chain.head_digest))
        wait_until { timeline_lines.grep(/^user: first/).any? }

        chain = ask(chain, "second", "done")
        channel.push(usage(chain.head_digest))

        expect(wait_until { timeline_lines.grep(/^user: second/).first }).to eq("user: second")
      end
    end

    # The two examples around this one drive the whole path, so they pass
    # whichever half of the repair is present -- and the contract they are named
    # for belongs to the VIEW: {TimelineView#render_chain} indexes digests by
    # POSITION, so a turn that renders as two lines desynchronizes the pin index
    # from what the human can see even in an editor that accepted the write.
    # Asserted with no {Surfaces} in the path for exactly that reason.
    it "flattens a multi-line turn in its own rendering, with no Surfaces in the path" do
      chain = ask(Lain::Dag::Factory.timeline(store:), "first", "one\ntwo\nthree")
      view = Lain::Frontend::Neovim::Buffers::TimelineView.new(store:, session: Lain::Session.new)

      expect(view.update(usage(chain.head_digest))).to eq(["user: first", "assistant: one two three"])
    end

    it "leaves the chain where it was for a judge's or a summary's payment, which names no turn" do
      chain = ask(Lain::Dag::Factory.timeline(store:), "first", "one")
      view = Lain::Frontend::Neovim::Buffers::TimelineView.new(store:, session: Lain::Session.new)
      view.update(usage(chain.head_digest))
      paid = Lain::Telemetry::TurnUsage.new(digest: "blake3:request", model: "m", stop_reason: :end_turn, usage: {},
                                            requester: :auto_approver)

      expect(view.update(paid)).to be_nil
    end

    it "renders one line per turn, so the pin index still names the turn under the cursor" do
      chain = ask(Lain::Dag::Factory.timeline(store:), "first", "one\ntwo\nthree")
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket, store:)

      frontend.run do
        channel.push(usage(chain.head_digest))
        wait_until { timeline_lines.size == 2 }

        expect(timeline_lines).to eq(["user: first", "assistant: one two three"])
        expect(frontend.buffers.digest_at(2)).to eq(chain.head_digest)
      end
    end

    it "renders a digest this store never held as one legible line, and keeps draining" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket, store:)

      frontend.run do
        channel.push(usage("blake3:absent"))
        expect(wait_until { timeline_lines.grep(/timeline unavailable/).first }).to include("blake3:absent")

        chain = ask(Lain::Dag::Factory.timeline(store:), "after", "still alive")
        channel.push(usage(chain.head_digest))
        expect(wait_until { timeline_lines.grep(/^user: after/).first }).to eq("user: after")
      end
    end
  end

  describe "motions navigate records" do
    it "]] / [[ step between turns in lain://timeline, buffer-locally" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://timeline") != -1 }
        set_view("lain://timeline", ["user: first", "assistant: second", "user: third"])

        expect(feed("lain://timeline", "]]", cursor: [1, 0])).to eq([2, 0])
        expect(feed("lain://timeline", "]]")).to eq([3, 0])
        expect(feed("lain://timeline", "]]")).to eq([3, 0]) # already the last record: no wraparound
        expect(feed("lain://timeline", "[[")).to eq([2, 0])
      end
    end

    it "]] / [[ step between items in lain://inbox, buffer-locally" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://inbox") != -1 }
        set_view("lain://inbox", ["researcher  12s  deploy now?", "orchestrator  3m  which db?"])

        expect(feed("lain://inbox", "]]", cursor: [1, 0])).to eq([2, 0])
        expect(feed("lain://inbox", "[[")).to eq([1, 0])
      end
    end

    it "does not treat the inbox's empty-state placeholder as a record" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://inbox") != -1 }
        set_view("lain://inbox", ["(no questions pending)"])

        expect(feed("lain://inbox", "]]", cursor: [1, 0])).to eq([1, 0])
      end
    end

    it "]] treats a wrapped multi-line tool-output run as ONE record in lain://journal" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://journal") != -1 }
        render(["[t2 stdout] line1", "[t2 stdout] line2", "[t3 stderr] oops"])
        lines = inspector.exec_lua(<<~LUA, [])
          return vim.api.nvim_buf_get_lines(vim.fn.bufnr("lain://journal"), 0, -1, false)
        LUA
        run_start = lines.index("[t2 stdout] line1") + 1

        landed = feed("lain://journal", "]]", cursor: [run_start, 0])

        expect(lines[landed.first - 1]).to eq("[t3 stderr] oops")
      end
    end

    # Question SETS repointed this key: <CR> used to raise a one-line answer
    # prompt and invoke :LainReply with it, and a set of N questions has no
    # single-line answer. What survives is the PROPERTY the old example pinned
    # -- the key invokes a COMMAND a human could type by hand, never a private
    # helper -- so both are provably one path.
    it "invokes :LainOpen when <CR> is pressed on an inbox item, carrying that line and the rendering it is in" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        wait_until { bufnr("lain://inbox") != -1 }
        set_view("lain://inbox", ["researcher  12s  deploy now?", "orchestrator  3m  which db?"], 41)

        feed("lain://inbox", "<CR>", cursor: [2, 0])

        expect(Timeout.timeout(5) { handle.command_inbox.pop }).to eq(["open", [2, 41]])
      end
    end

    # The stamp, not the line count. Two renderings are routinely the same
    # height -- the retire-then-arrive sequence produces exactly that -- so a
    # count cannot say which one the human is holding, and Ruby resolved the
    # gesture against the wrong one. What the editor sends back is what the
    # render that drew those lines stamped this buffer with.
    it "carries the stamp the rendering was posted with, not how many lines it holds" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do |handle|
        wait_until { bufnr("lain://inbox") != -1 }
        set_view("lain://inbox", ["researcher  12s  deploy now?", "orchestrator  3m  which db?"], 6)
        set_view("lain://inbox", ["planner  4s  ship it?", "orchestrator  3m  which db?"], 7)

        feed("lain://inbox", "<CR>", cursor: [1, 0])

        expect(Timeout.timeout(5) { handle.command_inbox.pop }).to eq(["open", [1, 7]])
      end
    end
  end

  describe "user mappings are respected" do
    it "keeps the motions and the inbox reply keys buffer-local, never global" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://timeline") != -1 }
        set_view("lain://timeline", ["user: hi"])

        expect(buffer_local_map?("lain://timeline", "]]")).to be(true)
        expect(buffer_local_map?("lain://timeline", "[[")).to be(true)
        expect(buffer_local_map?("lain://inbox", "r")).to be(true)
        expect(buffer_local_map?("lain://inbox", "<CR>")).to be(true)
      end
    end

    it "namespaces every syntax group under lain*, so a human's own syntax plugins never collide" do
      frontend = described_class.new(forks: no_forks, channel:, socket_path: @socket)

      frontend.run do
        wait_until { bufnr("lain://timeline") != -1 }
        set_view("lain://timeline", ["user: hi"])

        groups = inspector.exec_lua(<<~LUA, [])
          vim.cmd("buffer lain://timeline")
          return vim.fn.execute("syntax list")
        LUA
        defined = groups.scan(/^(\w+)\s+xxx\s+match/).flatten
        expect(defined).to all(start_with("lain"))
        expect(defined).to include("lainRole", "lainDigest", "lainEventKind", "lainAge")
      end
    end

    # SEQUENTIAL since the second-attach refusal landed, and it has to be: two
    # lains attached to one editor at once is refused by name now, so the only
    # re-attach there is is the one a human performs -- quit lain, start
    # another in the same nvim. What it pins is unchanged, because nothing is
    # torn down when a lain exits: the second arrives to buffers, commands and
    # maps its predecessor left standing, and the runtime's `define` deleting
    # before it creates (with every augroup `{ clear = true }`) is what keeps
    # one of each.
    #
    # It was written as one attach NESTED inside another, which is the shape
    # ticket 31 measured as silent data destruction. The spec certified the
    # defect as a feature for as long as it stood.
    it "re-attach is idempotent: no duplicate commands, and motions/syntax still work" do
      count_renders
      described_class.new(forks: no_forks, channel: Lain::Channel.new, socket_path: @socket)
                     .run { wait_until { bufnr("lain://timeline") != -1 } }
      primed = renders_of("lain://timeline")
      second = described_class.new(forks: no_forks, channel: Lain::Channel.new, socket_path: @socket)

      # No `expect { }.not_to raise_error` around the block: `aggregate_failures`
      # is on for every example, so a failing inner expect never rises into such
      # a wrapper -- it is collected and reported at its own line. The wrapper
      # only ever hid which check was guarding what, and a raise out of `run`
      # fails the example on its own.
      second.run do
        # The newcomer's OWN prime, waited for by the render it announces rather
        # than by the buffer its predecessor already created ({#count_renders}).
        # {#run} returns once the runtime is injected and the at-rest views go
        # out afterwards on the drain thread, so without this the second lain's
        # "(no turns yet)" replaces the lines injected below, at a different
        # point every run (7 failures in 20; every idempotence claim below held
        # on every one of them, which is what said the barrier was the defect
        # and not the runtime).
        #
        # That prime is the NEW OWNER's, and it is one legitimately: {#run}
        # tears down in an `ensure`, so the first lain's channel is CLOSED
        # before this attach -- `channel_alive(owner)` is false and runtime.lua
        # takes the re-attach path, not the `{ refused = "owned" }` one. This is
        # the sequential re-attach a human performs, never the live double
        # attach, which is refused precisely SO a newcomer's empty prime cannot
        # replace a running lain's rendered views (neovim_runtime_spec's "one
        # lain per editor" pins both halves). If a refactor ever left the first
        # lain alive across these two attaches, `second.run` would raise
        # {SocketOwned} out of `@rpc.start` before this block ran at all -- so
        # the regression is loud, and this barrier can never be what hangs.
        wait_until { renders_of("lain://timeline") > primed }
        commands = inspector.exec_lua("return vim.tbl_keys(vim.api.nvim_get_commands({}))", [])
        expect(commands.count("LainReply")).to eq(1)

        set_view("lain://timeline", ["user: a", "assistant: b"])
        expect(feed("lain://timeline", "]]", cursor: [1, 0])).to eq([2, 0])
        expect(syntax_name_at("lain://timeline", 1, 1)).to eq("lainRole")
      end
    end
  end

  # `x` in lain://question. Same harness and the same idiom as everything
  # above -- the document is injected straight through the runtime's own
  # `set_question` entry point, because the keymap is a fact about what
  # runtime.lua does with rendered lines, and the claim it has to earn is that
  # it does it from BUFFER TEXT ALONE. The arity rides in the heading
  # {Question::Document} writes ("## `id` (choose one)"), so a question's
  # boundary and how many ticks it may carry are both recoverable with no RPC;
  # spec/lain/question/document_spec.rb pins the same scan in ruby.
  #
  # Every expected document below is what the GRAMMAR would render for those
  # selections, never hand-written markdown -- so an example asserts the whole
  # buffer against bytes the parse would accept, not against a substitution.
  describe "`x` ticks an option in lain://question" do
    def option(id, label) = Lain::Question::Option.new(id:, label:)

    def question(id, body, options: [], arity: Lain::Question::SINGLE)
      Lain::Question.new(id:, body:, options:, arity:)
    end

    let(:storage) do
      question("storage", "Which storage engine?",
               options: [option("pg", "Postgres"), option("sqlite", "SQLite")])
    end
    let(:checks) do
      question("checks", "Which checks run?", arity: Lain::Question::MULTI,
                                              options: [option("lint", "RuboCop"), option("test", "RSpec")])
    end
    let(:notes) { question("notes", "Anything else?") }
    let(:asked) { Lain::Question::Set.new(questions: [storage, checks, notes]) }
    let(:digest) { "blake3:c0ffee" }
    let(:frontend) { described_class.new(forks: no_forks, channel:, socket_path: @socket) }

    def lines_of(markdown) = markdown.lines.map { |line| line.delete_suffix("\n") }

    def rendered(selected = {}, commented = {})
      answers = asked.questions.map do |asked_question|
        Lain::Question::Answer.new(question_id: asked_question.id, comment: commented[asked_question.id],
                                   option_ids: selected.fetch(asked_question.id, []))
      end
      lines_of(Lain::Question::Document.to_markdown(Lain::Question::AnswerSet.new(questions: asked, answers:)))
    end

    def row_of(lines, text) = lines.index(text) + 1

    # The document straight into the buffer, then zR. The at-rest fold state
    # leaves every question but the first CLOSED, and these examples are about
    # the keymap rather than the fold surface -- neovim_runtime_spec pins that
    # -- so opening them keeps a cursor seated inside a fold out of it.
    #
    # The priming wait is this file's own idiom and not decoration: {#run}
    # returns once the runtime is injected, but the drain thread is still
    # posting every projection's at-rest state, and those renders reach the
    # editor on the RPC thread while the inspector connection drives it from
    # here. Waiting for priming to land is what keeps a keymap example from
    # interleaving with one.
    def open_question(lines)
      wait_until { bufnr("lain://timeline") != -1 }
      inspector.exec_lua(<<~LUA, [lines, digest])
        local lines, digest = ...
        _G.__lain.set_question("lain://question", lines, digest)
        vim.api.nvim_set_current_win(vim.fn.win_findbuf(vim.fn.bufnr("lain://question"))[1])
        vim.cmd("normal! zR")
        return true
      LUA
    end

    def question_lines
      inspector.exec_lua('return vim.api.nvim_buf_get_lines(vim.fn.bufnr("lain://question"), 0, -1, false)', [])
    end

    def fold_closed_at?(row)
      inspector.exec_lua(<<~LUA, [row])
        local row = ...
        return vim.api.nvim_buf_call(vim.fn.bufnr("lain://question"), function()
          return vim.fn.foldclosed(row) ~= -1
        end)
      LUA
    end

    def shown_messages = inspector.exec_lua('return vim.api.nvim_exec2("messages", { output = true }).output', [])

    def write_question
      inspector.exec_lua(<<~LUA, [])
        local ok, err = pcall(function()
          vim.api.nvim_buf_call(vim.fn.bufnr("lain://question"), function() vim.cmd("write") end)
        end)
        return { ok = ok, err = tostring(err) }
      LUA
    end

    it "ticks the option under the cursor, sending nothing" do
      frontend.run do |handle|
        document = rendered
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `pg` Postgres"), 0])

        expect(question_lines).to eq(rendered("storage" => %w[pg]))
        expect { handle.command_inbox.pop(true) }.to raise_error(ThreadError)
      end
    end

    it "deletes nothing and says to open the fold when the cursor is on a closed fold" do
      frontend.run do
        document = rendered
        open_question(document)
        inspector.exec_lua('vim.cmd("normal! zM")', [])
        heading = row_of(document, "## `checks` (choose any)")
        expect(fold_closed_at?(heading)).to be(true)

        feed("lain://question", "x", cursor: [heading, 0])

        expect(question_lines).to eq(document)
        expect(shown_messages).to include("zo")
      end
    end

    it "clears a tick the cursor sits on" do
      frontend.run do
        document = rendered("storage" => %w[pg])
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "- [x] `pg` Postgres"), 0])

        expect(question_lines).to eq(rendered)
      end
    end

    it "keeps at most one tick on a single-select question, clearing the sibling" do
      frontend.run do
        document = rendered("storage" => %w[pg])
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `sqlite` SQLite"), 0])

        expect(question_lines).to eq(rendered("storage" => %w[sqlite]))
      end
    end

    it "accumulates ticks on a multi-select question" do
      frontend.run do
        document = rendered
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `lint` RuboCop"), 0])
        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `test` RSpec"), 0])

        expect(question_lines).to eq(rendered("checks" => %w[lint test]))
      end
    end

    # Ruling 11: lain://question is `acwrite` and the human types PROSE into it,
    # so an unconditional map would break deleting a character while writing a
    # comment. The whole buffer still renders as a document the grammar accepts,
    # one character shorter.
    it "is vim's own `x` on the prose line a human is writing" do
      frontend.run do
        document = rendered({ "storage" => %w[sqlite] }, "storage" => "because it is embedded")
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "  because it is embedded"), 2])

        expect(question_lines).to eq(rendered({ "storage" => %w[sqlite] }, "storage" => "ecause it is embedded"))
      end
    end

    # `.` is the most reflexive key a vim user reaches for after "do a thing to
    # a line", and the tick is the one line this card made special. A bare
    # buffer write leaves NO redo entry, so `.` silently replayed the previous
    # real change -- the raw `x` from the line before -- and ate the option's
    # "- ". The panel's sequence exactly, and the resulting document is still
    # one the grammar renders: a repeated toggle is an untick.
    it "repeats the tick with `.`, never a stale `x`, on the line the tick made special" do
      frontend.run do
        document = rendered
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "Which storage engine?"), 0])
        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `pg` Postgres"), 0])
        feed("lain://question", ".")

        expect(question_lines).to eq(rendered.map do |line|
          line.sub("Which storage engine?", "hich storage engine?")
        end)
      end
    end

    # The other half of the same mechanism, and the reason it is worth having
    # rather than merely worth not breaking: `.` is how a human ticks the next
    # option without moving their hand.
    it "carries the tick to the next option with `.`" do
      frontend.run do
        document = rendered
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `lint` RuboCop"), 0])
        feed("lain://question", ".", cursor: [row_of(document, "- [ ] `test` RSpec"), 0])

        expect(question_lines).to eq(rendered("checks" => %w[lint test]))
      end
    end

    # A single-select tick is TWO nvim_buf_set_text calls (the new tick, the
    # sibling it clears) and must still be ONE change to undo: a human who
    # mis-clicks and presses `u` expects the document back, not half of it.
    it "undoes a single-select tick and the sibling it cleared in one `u`" do
      frontend.run do
        document = rendered("storage" => %w[pg])
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `sqlite` SQLite"), 0])
        expect(question_lines).to eq(rendered("storage" => %w[sqlite]))
        feed("lain://question", "u")

        expect(question_lines).to eq(document)
      end
    end

    # `.` replays `g@l` DIRECTLY -- the map does not run again -- so the operator
    # function is the only guard a repeat passes through, and what it repeats is
    # "tick this", not "delete a character". A repeat that fell through to vim's
    # `x` would make the most reflexive key in vim destructive on the prose the
    # human is in the middle of writing.
    it "repeats to nothing when `.` lands where there is nothing to tick" do
      frontend.run do
        document = rendered({ "storage" => %w[sqlite] }, "storage" => "because it is embedded")
        open_question(document)

        feed("lain://question", "x", cursor: [row_of(document, "- [ ] `pg` Postgres"), 0])
        feed("lain://question", ".", cursor: [row_of(document, "  because it is embedded"), 2])

        expect(question_lines).to eq(rendered({ "storage" => %w[pg] }, "storage" => "because it is embedded"))
      end
    end

    # v:count and v:register are PENDING when a mapping fires, and an expr map's
    # returned keys are executed with both still pending -- so `3x` and `"ax`
    # off an option line are vim's own, byte for byte, with nothing
    # reconstructed. These two pin that the fall-through really is `x` and not
    # an imitation of it.
    it "carries a count through to vim's `x`" do
      frontend.run do
        document = rendered({ "storage" => %w[sqlite] }, "storage" => "because it is embedded")
        open_question(document)

        feed("lain://question", "3x", cursor: [row_of(document, "  because it is embedded"), 2])

        expect(question_lines).to eq(rendered({ "storage" => %w[sqlite] }, "storage" => "ause it is embedded"))
      end
    end

    it "carries a register through to vim's `x`" do
      frontend.run do
        document = rendered
        open_question(document)

        feed("lain://question", '"ax', cursor: [row_of(document, "Which storage engine?"), 0])

        expect(inspector.exec_lua('return vim.fn.getreg("a")', [])).to eq("W")
        expect(question_lines).to eq(rendered.map do |line|
          line.sub("Which storage engine?", "hich storage engine?")
        end)
      end
    end

    # `[x]` and `[ ]` are the only marks Question::Document writes, and a mark
    # it does not write is not an option line here either -- so `x` deletes the
    # offending character, which is exactly the edit the grammar's own refusal
    # ("[?] is not a checkbox mark this grammar writes") asks the human for.
    # Toggling it instead would be this keymap normalizing text the grammar
    # refuses, and a nil mark reaching the buffer write is an error in their face.
    #
    # The cursor is at column 0 and NOT on the mark, deliberately: widening the
    # pattern to any mark deletes the mark itself (a nil replacement is an empty
    # one), which from column 3 is byte-identical to vim's `x` -- the mutation
    # survived this example until the cursor moved off it. Vim's `x` deletes the
    # character under the CURSOR, and that is what is asserted.
    it "is vim's own `x` on a checkbox the grammar would refuse" do
      frontend.run do
        mangled = rendered.map { |line| line.sub("- [ ] `pg`", "- [?] `pg`") }
        open_question(mangled)

        feed("lain://question", "x", cursor: [row_of(mangled, "- [?] `pg` Postgres"), 0])

        expect(question_lines).to eq(mangled.map { |line| line.sub("- [?] `pg`", " [?] `pg`") })
      end
    end

    it "leaves the map buffer-local, so `x` is untouched in every other buffer" do
      frontend.run do
        wait_until { bufnr("lain://timeline") != -1 }
        open_question(rendered)

        expect(buffer_local_map?("lain://question", "x")).to be(true)
        expect(buffer_local_map?("lain://timeline", "x")).to be(false)
      end
    end

    # A tick is a real edit, so the untouched-write refusal is done with
    # and a PLAIN `:w` submits -- which is the path a human actually takes.
    # The real QuestionView here rather than the injected document: the write's
    # verdict is Ruby's, and it is the half a bare set_question cannot exercise.
    it "leaves a plain `:w` submitting the answer the tick made" do
      one = Lain::Question::Set.new(questions: [storage])

      frontend.run do |handle|
        expect(frontend.question_view.open(one, digest)).to be_nil
        wait_until { bufnr("lain://question") != -1 }

        feed("lain://question", "x", cursor: [row_of(lines_of(Lain::Question::Document.unanswered(one)),
                                                     "- [ ] `pg` Postgres"), 0])
        expect(write_question).to include("ok" => true)

        verb, args = Timeout.timeout(5) { handle.command_inbox.pop }
        expect(verb).to eq("question_answered")
        expect(args.last.fetch("storage").option_ids).to eq(%w[pg])
      end
    end

    # The heading shape is implemented TWICE -- Question::Document::HEADING and
    # KIND_LABELS in ruby, `question_heading` and QUESTION_ARITIES in lua -- and
    # the arity WORDS were the half nothing held to the other. lua patterns have
    # no alternation, so the three labels have to be spelled out as a set; add a
    # fourth kind in ruby and that question goes invisible to the folds, to
    # ]]/[[ AND to `x` at once, with a green suite, because all three read that
    # one predicate. The motion is the cheapest observable of it: `]]` walks
    # heading to heading, so a heading lua does not recognize is one `]]` skips.
    describe "every kind the grammar can write" do
      def question_for(kind, index)
        return question("q#{index}", "Body #{index}") if kind == Lain::Question::Document::FREE_TEXT

        question("q#{index}", "Body #{index}", arity: kind, options: [option("o#{index}", "Option #{index}")])
      end

      let(:kinds) { Lain::Question::Document::KIND_LABELS.keys }
      let(:asked) do
        Lain::Question::Set.new(questions: kinds.each_with_index.map { |kind, index| question_for(kind, index) })
      end

      it "is a heading the runtime recognizes, so folds, motions and `x` see every question" do
        frontend.run do
          document = rendered
          open_question(document)
          headings = document.each_index.select { |index| document[index].start_with?("## `") }
                             .map { |index| index + 1 }
          expect(headings.size).to eq(kinds.size)

          feed("lain://question", "", cursor: [1, 0])
          walked = Array.new(headings.size - 1) { feed("lain://question", "]]").first }

          expect([1, *walked]).to eq(headings)
        end
      end
    end

    # The caveat: a question BODY is rendered verbatim and may legally hold a
    # line matching OPTION -- a fenced diff showing `- [x] `no` No` is the
    # documented case, and here it is byte-identical to a real option line.
    # DECIDED: `x` falls through to vim's own there. The keymap takes only the
    # LAST run of option lines in a question (the renderer emits the options as
    # one unbroken run, always after a blank line, and the comment beneath them
    # is indented), so a body line is never in it. Ticking it would not corrupt
    # the document silently -- the next `:w` refuses it by name -- but it would
    # read as a broken keymap.
    describe "a question body that shows the grammar" do
      let(:fenced) do
        question("fenced", "Is this diff right?\n\n```\n- [x] `no` No\n```",
                 options: [option("yes", "Yes"), option("no", "No")])
      end
      let(:asked) { Lain::Question::Set.new(questions: [fenced]) }

      it "falls through to vim's `x` on an option-shaped line inside the body" do
        frontend.run do
          document = rendered
          open_question(document)
          body = row_of(document, "- [x] `no` No")

          feed("lain://question", "x", cursor: [body, 0])

          expect(question_lines).to eq(document.each_with_index.map do |line, index|
            index + 1 == body ? " [x] `no` No" : line
          end)
        end
      end
    end

    # The other half of the same caveat, and the one the last-run rule alone
    # cannot answer: this question has NO options, so its body's option-shaped
    # line IS the last run. The heading is what refuses it -- "write your answer
    # below" says there is nothing here to tick.
    describe "a free-text question whose body ends in an option-shaped line" do
      let(:asked) { Lain::Question::Set.new(questions: [question("notes", "Anything else?\n\n- [ ] `x` y")]) }

      it "falls through to vim's `x`, because the heading says the question offers no options" do
        frontend.run do
          document = rendered
          open_question(document)
          body = row_of(document, "- [ ] `x` y")

          feed("lain://question", "x", cursor: [body, 0])

          expect(question_lines).to eq(document.each_with_index.map do |line, index|
            index + 1 == body ? " [ ] `x` y" : line
          end)
        end
      end
    end
  end
end

RSpec.describe Lain::Frontend::Neovim::Buffers, "#question_settled" do
  let(:rpc) do
    Class.new do
      attr_reader :settled

      def initialize = @settled = []
      def question_settled(digest, at) = @settled << [digest, at]
    end.new
  end
  let(:question_view) { Lain::Frontend::Neovim::QuestionView.new(rpc:) }

  it "hands the submitted digest and time to the question surface" do
    described_class.new(questions: question_view, forks: -> { {} })
                   .question_settled("blake3:abc", at: Time.new(2026, 10, 14, 17, 30, 0))

    expect(rpc.settled).to eq([["blake3:abc", "17:30"]])
  end

  it "does nothing when no question surface is wired" do
    expect(described_class.new(forks: -> { {} }).question_settled("blake3:abc", at: Time.now)).to be_nil
  end
end

RSpec.describe Lain::Frontend::Neovim::Buffers, "#updates over a timeline the store cannot resolve" do
  let(:missing) { Lain::Telemetry::TurnUsage.new(digest: "blake3:absent", model: nil, stop_reason: :end_turn, usage: {}) }

  it "renders a digest its store never held as unavailable" do
    lines = described_class.new(store: Lain::Dag::Factory.store, forks: -> { {} }).updates(missing)

    expect(lines.fetch("lain://timeline")).to eq(["[timeline unavailable: blake3:absent not in store]"])
  end

  it "renders the unavailable state when no store was injected" do
    expect(described_class.new(forks: -> { {} }).updates(missing).fetch("lain://timeline"))
      .to eq(["[timeline unavailable: blake3:absent not in store]"])
  end
end

RSpec.describe Lain::Frontend::Neovim::Buffers, "lain://todos" do
  let(:session) { Lain::Session.new }
  let(:buffers) { described_class.new(session:, forks: -> { {} }) }
  let(:turn) { Lain::Telemetry::TurnUsage.new(digest: "blake3:t", model: "m", stop_reason: :end_turn, usage: {}) }

  it "starts empty" do
    expect(buffers.initial.fetch("lain://todos")).to eq(["(no todos)"])
  end

  it "shows the list after a todo_write once the next turn_usage arrives" do
    session.write_todos([Struct.new(:content, :status).new("write", "pending")])

    expect(buffers.updates(turn).fetch("lain://todos")).to eq(["[ ] write"])
  end
end
