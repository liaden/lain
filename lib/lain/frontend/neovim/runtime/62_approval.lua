-- lain://approval, the parked-approval list: the buffer Ruby's
-- {Lain::Frontend::Neovim::ApprovalView} renders into, and the one command, with
-- its two keys, that answers the call under the cursor.
--
-- WHY THIS IS NOT A COMPOSE BUFFER, when 60_question just above it is. A
-- question is free text with no clock on it, so `:w` is the right gesture and
-- the parse can refuse. An approval is a SMALL CLOSED SET OF ANSWERS UNDER A
-- TIMEOUT: the agent is parked on it, the queue's fail-closed window is running
-- down, there is nothing to compose beyond a short note, and a buffer whose
-- write could expire mid-typing would owe the human an apology rather than an
-- answer. So this buffer is `nofile` and nomodifiable like every other
-- projection, and the common answers are one keystroke.
--
-- ONE new top-level name, 41_layout's economy: the binding cap is 60 upvalues
-- per function prototype, so every top-level local is a name each later module
-- pays for.
local lain_approval = {
  NAME = "lain://approval",
  OPEN_DESC = "lain: open the row under the cursor",

  -- The key and the line it sends, both of them `:LainAnswer`. An ARRAY rather
  -- than a map, so the keymaps below run in one fixed order.
  --
  -- A KEY PER ANSWER, NEVER ONE TOGGLE (46_sidebar's MARK_KEYS rule): the line
  -- RIDES THE WIRE, because a decision computed here from the rendering on
  -- screen answers the neighbouring call the moment the list has moved -- in
  -- SILENCE, since both values are legal.
  --
  -- `y` and `n` because they are the letters this same decision already wears at
  -- the terminal prompt. WHAT THE TWO KEYS COST: in this buffer `y` is not vim's
  -- yank and `n` is not repeat-search. Both are non-destructive keys shadowed in
  -- one nomodifiable, transient buffer -- the cheapest pair available, since
  -- every useful alternative (`a`, `d`, `x`) is an operator whose absence a
  -- human WOULD feel.
  --
  -- AN ANSWER NEEDS AN OPEN ROW. A closed row shows a digest cut at
  -- ApprovalView::WIDTH, and a `y` on it would release a command its human has
  -- not read, from a keypress a misclick can make. So every answer here, `y` and
  -- `n` and `:LainAnswer` with any word, is refused on a closed row, and an
  -- explicit key opens it. `Y` is the one-step form: it opens the row and
  -- approves, and Ruby refuses it where a release is outstanding.
  KEYS = {
    { key = "y", line = "y", desc = "approve" },
    { key = "n", line = "n", desc = "deny" },
  },
}

-- The fold and motion boundary for this buffer, registered from HERE rather than
-- written into 05_records' table literal: the key is this module's NAME, which
-- 00_constants deliberately does not carry, so a capability stays deletable with
-- its file.
--
-- `spanning_record` UNWRAPPED, taking no region bound: a line NOT carrying
-- ApprovalView::INDENT starts an item, and Ruby indents nothing outside the
-- list, so the blank and the footer below it answer true on the pattern alone.
--
-- WHAT THE ENTRY BUYS is everything 10_folds installs for a view that has one.
-- An approval's command is unbounded and renders over several lines, so without
-- a fold surface three parked calls are a wall of text; with one, the list at
-- rest is one summary line per call and the human OPENS the one they are about
-- to answer -- the standing rule that a human must read what they approve.
RECORD_START[lain_approval.NAME] = spanning_record

-- A FORM, NOT A LOG, which is 10_folds' other per-view answer and the one this
-- buffer was on the wrong side of. Its live record is its FIRST -- the call the
-- clock is running on -- exactly as lain://question's is. Left as a log, the
-- at-rest re-open landed on the LAST line, which here is the footer: the
-- pending call stayed folded behind a summary cut at ApprovalView::WIDTH, so a
-- command longer than that was in the buffer and on no screen, on the one
-- surface whose premise is that a human reads what they approve.
FORM_VIEWS[lain_approval.NAME] = true

-- `named_buf` attaches a filetype from READONLY_FILETYPES, which this module
-- does not edit, so the lookup misses and the option lands unset; 46_sidebar
-- records the fix. Guarded on the CURRENT value, because setting 'filetype'
-- fires FileType synchronously and this renders on a poll.
function lain_approval.buf()
  local buf = named_buf(lain_approval.NAME)
  if vim.bo[buf].filetype == "" then
    vim.bo[buf].filetype = "lain"
  end
  return buf
end

-- How many of `after`'s calls were not parked in `before`, counted as a
-- multiset: the same command parked twice is two calls.
function lain_approval.arrivals(before, after)
  local held = {}
  for _, call in ipairs(type(before) == "table" and before or {}) do
    held[call] = (held[call] or 0) + 1
  end
  local arrived = 0
  for _, call in ipairs(type(after) == "table" and after or {}) do
    if (held[call] or 0) > 0 then
      held[call] = held[call] - 1
    else
      arrived = arrived + 1
    end
  end
  return arrived
end

function lain_approval.stop_grace()
  if lain_approval.timer then
    lain_approval.timer:stop()
    lain_approval.timer:close()
    lain_approval.timer = nil
  end
end

function lain_approval.start_grace(buf)
  lain_approval.stop_grace()
  local timer = vim.uv.new_timer()
  lain_approval.timer = timer
  timer:start(vim.g.lain_approval_close_grace_ms or 5000, 0, vim.schedule_wrap(function()
    if lain_approval.timer == timer then
      lain_approval.stop_grace()
      -- Only the window lain opened, the one still marked "approval". The buffer
      -- survives the close (`bufhidden = "hide"`), so `:buffer lain://approval`
      -- is still the way back to a list with nothing in it.
      if vim.api.nvim_buf_is_valid(buf) then
        tab_layout.give_back(buf, "approval")
      end
    end
  end))
end

-- Whole-buffer replace for the parked list, stamped twice and carrying two
-- more variables beside them.
--
-- b:lain_view_generation is the RENDERING STAMP, and it is REQUIRED here where
-- set_view's is optional: this buffer's rows move the instant ANY call is
-- answered -- at the terminal, on the desktop, or by the clock -- and two
-- renderings are routinely the same height. Ruby resolves a keypress only
-- against the rendering the stamp names. What the stamp does NOT protect is a
-- cursor that did not move while the list did -- it says which rendering a line
-- belongs to, never whether that is still the call the human aimed at; see
-- ApprovalView#decide's note, which is where that analysis lives.
--
-- b:lain_approval_rows is how many of the LEADING LINES are answerable, and it
-- is what makes the keys inert on the footer and on the empty state without
-- this module pattern-matching text Ruby drew. 70_inbox states the rule it
-- serves: a line holding no record sends NOTHING, because an rpcrequest whose
-- only possible answer is "that line names no call" is worse than silence.
--
-- LINES, NEVER CALLS. An item whose command did not fit contributes all of its
-- lines here, so a cursor on a continuation line is INSIDE the list and answers
-- the item it continues -- ApprovalView::Rendering holds the line -> call map
-- that says which. Counting CALLS gives a keypress that does nothing on every
-- line but the first, which here would be a lie: the line does hold a record.
--
-- b:lain_approval_calls and b:lain_approval_call_index are for a reader
-- rather than a keymap -- ApprovalView::Rendering's own comment derives why
-- joining rendered lines cannot recover a wrapped command and what the two
-- variables carry instead; this is that shape crossing into lua. `calls` is
-- one entry per PARKED CALL, `call_index` is b:lain_approval_rows-shaped
-- (1-based), and `calls[call_index[N]]` is row N's command in full.
--
-- IT SHOWS THE WINDOW AND NEVER ENTERS IT. A parked call has a clock running and
-- an editor showing nothing was the defect, but the window `place` opens in the
-- session tab keeps the call visible, and the input pane answers the same call,
-- which is where focus usually is. The keys stay buffer-local, so answering
-- inside nvim means moving into that window like any other. A window it opens
-- starts on line 1; one reused after an empty list is put back there without
-- entering it. A window the human closed stays closed until a new call parks.
--
-- AND IT GIVES THE WINDOW BACK, AFTER A GRACE (vim.g.lain_approval_close_grace_ms,
-- default 5000): a window opened BECAUSE rows appeared has no claim on the
-- screen once they are gone, but a stream of short calls would flap the split,
-- so an empty list arms ONE timer per buffer, rows arriving stop it and each
-- empty restarts it. A callback already queued
-- when its clock was replaced does nothing.
--
-- Written BEFORE the placement (46_sidebar's ordering), so the window never
-- shows a half-drawn buffer.
function _G.__lain.set_approval(lines, gen, rows, calls, call_index)
  local buf = lain_approval.buf()
  local was_empty = (vim.b[buf].lain_approval_rows or 0) == 0
  local arrived = lain_approval.arrivals(vim.b[buf].lain_approval_calls, calls)
  vim.b[buf].lain_view_generation = gen
  vim.b[buf].lain_approval_rows = rows
  vim.b[buf].lain_approval_calls = calls
  vim.b[buf].lain_approval_call_index = call_index
  local shown = vim.fn.win_findbuf(buf)[1]
  set_lines(buf, 0, -1, lines)
  if rows > 0 then
    lain_approval.stop_grace()
    if shown == nil then
      _G.__lain.place("approval", buf, arrived > 0)
    elseif was_empty then
      vim.api.nvim_win_set_cursor(shown, { 1, 0 })
    end
    if arrived > 0 then
      tab_layout.session.tell(arrived == 1 and "1 approval" or arrived .. " approvals")
    end
  elseif shown ~= nil then
    lain_approval.start_grace(buf)
  end
  announce_render(lain_approval.NAME, buf)
end

-- A row is closed when a fold over it is shut AND hides more than itself: a
-- one-line row has no body to hide, so it is open however 'foldminlines' lets
-- it close. Judged from the fold under the cursor at the moment of the key,
-- never from what Ruby drew.
local function row_closed(line)
  local first = vim.fn.foldclosed(line)
  return first ~= -1 and vim.fn.foldclosedend(line) > first
end

-- `<CR>` where nothing but this module's own mapping is on it in this buffer,
-- `zo` (vim's own) where something else is. `za` is left as vim's either way.
-- Read at the keypress, so a mapping the human adds later is the one it names.
local function open_key()
  local mapped = vim.fn.maparg("<CR>", "n", false, true)
  local ours = mapped.desc == lain_approval.OPEN_DESC
  return (next(mapped) ~= nil and not ours) and "zo" or "<CR>"
end

-- The cursor's row, or nothing: a refusal outside this buffer, silence on a line
-- that holds no call.
local function answerable_row()
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) ~= lain_approval.NAME then
    -- ON THE RAIL, NOT ON `vim.notify`: a plain notify blocks at roughly
    -- `#sentence + 12 > columns`, the hit-enter prompt an answer must never sit
    -- behind. The rail prepends the `lain: ` this string therefore does not.
    --
    -- `spec/refusal_delivery_discipline_spec.rb` does NOT reach this line: it
    -- bounds itself to what is written inside a `define(...)` call, and this is
    -- one call further down, in the helper `:LainAnswer` calls. A reviewer is the
    -- only thing that catches the next refusal placed in a helper.
    _G.__lain.review_refused(":LainAnswer needs the cursor on a call in " .. lain_approval.NAME)
    return nil
  end
  local line = vim.api.nvim_win_get_cursor(0)[1]
  if line <= (vim.b[buf].lain_approval_rows or 0) then
    return buf, line
  end
  return nil
end

-- The cursor-on-a-row ANSWER gesture, :LainReviewMark's shape: the same buffer
-- guard for the same reason (`define` makes every :Lain* command GLOBAL and this
-- one reads the CURRENT window's cursor), the LINE and the buffer's STAMP riding
-- together, and ONE array after the verb, because every verb on this rail is
-- destructured Ruby-side as `verb, args`.
--
-- ACKED, and that is a design constraint. Answering a parked approval RESOLVES A
-- PROMISE, which must happen on Ruby's reactor; serving it on the RPC thread the
-- way a question's `:w` is served would block that thread on the reactor. So the
-- gesture rides the command inbox to the consumer fiber, and a refusal comes
-- back on the rail `__lain.review_refused` renders.
--
-- WHAT THE CURSOR CANNOT SAY, recorded here because this is where the cursor is
-- read: the line is where the human is LOOKING, not what they AIMED at. A
-- re-render between their last motion and their keypress moves the items under
-- a cursor that stays put, and the stamp this sends is the fresh one, so
-- nothing refuses. Ruby's ApprovalView#decide carries the full note and why
-- neither side can close it alone.
--
-- The words are the line a terminal prompt takes, sent as given: Ruby reads
-- them with the one parser the prompt reads with, so a note rides inside them.
local function submit_approval(verdict)
  local buf, line = answerable_row()
  if buf == nil then
    return
  end
  if row_closed(line) then
    _G.__lain.review_refused("row is closed: " .. open_key() .. " opens it, then answer")
    return
  end
  vim.rpcrequest(chan, "lain_command", "approval", { line, verdict, vim.b[buf].lain_view_generation })
end

-- `Y`: open the row and approve it in one step. The generation is read BEFORE
-- the open, so a list that moves between the open and the answer is answered
-- against the rendering the human aimed at, as `y` is. The redraw is what puts
-- the open row on the screen before the answer can resolve the call. That it
-- opened the row rides along so Ruby can refuse a release the human has not
-- had a chance to read.
function lain_approval.approve_opening()
  local buf, line = answerable_row()
  if buf == nil then
    return
  end
  local generation = vim.b[buf].lain_view_generation
  local opened
  if row_closed(line) then
    vim.cmd("silent! normal! zo")
    vim.cmd("redraw")
    opened = true
  end
  vim.rpcrequest(chan, "lain_command", "approval", { line, "y", generation, opened })
end

-- ONE COMMAND, whose words are the ones the terminal prompt takes (`y`, `y once`,
-- `n [note]`, `hold [note]`, and `network` or `secrets` where a park offers them),
-- because what a human types under a running clock is the word itself.
--
-- `spec/plugin/nvim_plugin_spec.rb` reads the runtime's command list by scanning
-- this source for a `define` call whose first argument is a STRING LITERAL, so a
-- name assembled from a variable is a command the doc sweep cannot see -- in
-- EITHER direction, which means a command nothing documents would pass and a help
-- file naming one nothing defines would pass too. (The same scanner is why this
-- paragraph describes that call rather than showing it.)
define("LainAnswer", function(opts)
  submit_approval(vim.trim(opts.args))
end, { nargs = "+" })

-- Bound from a BufEnter autocmd (cleared augroup, so re-attach redefines rather
-- than stacks) rather than at load: the buffer is created by a render, which is
-- later than this file runs. <Cmd> rather than ":", so the command runs without
-- leaving normal mode and the cursor it is about does not move out from under
-- it.
local approval_group = vim.api.nvim_create_augroup("lain_approval", { clear = true })

-- The mark lain puts on its window expires when the human sends that window to
-- another buffer; 41_layout's BufWinEnter owns that for every placed kind.
vim.api.nvim_create_autocmd("BufEnter", {
  group = approval_group,
  pattern = lain_approval.NAME,
  callback = function(ev)
    for _, answer in ipairs(lain_approval.KEYS) do
      vim.keymap.set("n", answer.key, "<Cmd>LainAnswer " .. answer.line .. "<CR>",
        { buffer = ev.buf, desc = "lain: " .. answer.desc .. " the call under the cursor" })
    end
    vim.keymap.set("n", "Y", lain_approval.approve_opening,
      { buffer = ev.buf, desc = "lain: open the row and approve it" })
    if open_key() == "<CR>" then
      vim.keymap.set("n", "<CR>", "<Cmd>silent! normal! zo<CR>",
        { buffer = ev.buf, desc = lain_approval.OPEN_DESC })
    end
  end,
})
