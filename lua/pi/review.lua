-- Multi-file review: pending list + BEFORE/AFTER preview (accept/reject via cmds)
local config = require("pi.config")
local session = require("pi.session")

local M = {}
local file_idx = 0
local list_buf, list_win, before_win, code_win
--- Buffer that was in code_win before preview swapped in the AFTER file.
--- `<C-r>` often runs from the pi chat float — without restore, `q` leaves
--- that float showing the edited file instead of the agent transcript.
local code_win_restore_buf ---@type integer|nil
local show_list = true
local hint_ns = vim.api.nvim_create_namespace("pi_review_hint")
local hint_buf ---@type integer|nil
local PREVIEW_HINT = " ]f/[f file · ]h/[h hunk · q close "

local function clear_hint()
  if hint_buf and vim.api.nvim_buf_is_valid(hint_buf) then
    pcall(vim.api.nvim_buf_clear_namespace, hint_buf, hint_ns, 0, -1)
  end
  hint_buf = nil
end

--- First differing 1-based row between AFTER buffer lines and BEFORE snapshot.
local function first_hunk_row(after, before)
  local n = math.max(#after, #before)
  for i = 1, n do
    if (after[i] or "") ~= (before[i] or "") then
      return i
    end
  end
  return nil
end

--- One boxed hint above the first changed hunk (not every hunk).
local function paint_hint(buf, before_lines)
  clear_hint()
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local row = first_hunk_row(after, before_lines or {})
  if not row then
    return
  end
  -- Distinct bg so amber text does not melt into DiffAdd / Normal
  if vim.fn.hlexists("PiReviewHint") == 0 then
    vim.api.nvim_set_hl(0, "PiReviewHint", { fg = 0xe0af68, bg = 0x2a2418, bold = true })
    vim.api.nvim_set_hl(0, "PiReviewHintBorder", { fg = 0xe0af68, bg = 0x2a2418 })
  end
  if vim.fn.hlexists("PiReview") == 0 then
    vim.api.nvim_set_hl(0, "PiReview", { fg = 0xe0af68, bold = true })
  end
  local label = PREVIEW_HINT
  local w = vim.fn.strdisplaywidth(label)
  local bar = string.rep("─", w)
  local top = "╭" .. bar .. "╮"
  local mid = "│" .. label .. "│"
  local bot = "╰" .. bar .. "╯"
  pcall(vim.api.nvim_buf_set_extmark, buf, hint_ns, row - 1, 0, {
    virt_lines = {
      { { top, "PiReviewHintBorder" } },
      { { mid, "PiReviewHint" } },
      { { bot, "PiReviewHintBorder" } },
    },
    virt_lines_above = true,
    priority = 200,
  })
  hint_buf = buf
end

local function close_diff()
  clear_hint()
  pcall(vim.cmd, "diffoff!")
  if before_win and vim.api.nvim_win_is_valid(before_win) then
    pcall(vim.api.nvim_win_close, before_win, true)
  end
  before_win = nil
end

--- Tear down review chrome (before split + pending list).
--- Restores code_win to prefer_buf, else the buffer captured when preview opened.
function M.close(prefer_buf)
  close_diff()
  if list_win and vim.api.nvim_win_is_valid(list_win) then
    pcall(vim.api.nvim_win_close, list_win, true)
  end
  list_win = nil
  file_idx = 0
  local restore = prefer_buf
  if (not restore or not vim.api.nvim_buf_is_valid(restore)) and code_win_restore_buf then
    restore = code_win_restore_buf
  end
  if code_win and vim.api.nvim_win_is_valid(code_win) then
    pcall(vim.api.nvim_set_option_value, "winbar", "", { win = code_win })
    if restore and vim.api.nvim_buf_is_valid(restore) then
      pcall(vim.api.nvim_win_set_buf, code_win, restore)
      pcall(vim.api.nvim_set_current_win, code_win)
    end
  end
  code_win_restore_buf = nil
end

--- User pressed `q`: leave preview and return focus to the pi chat UI.
function M.quit()
  M.close()
  pcall(function()
    local ui = require("pi.ui")
    if not ui.is_open() then
      ui.open()
    end
    ui.focus_chat()
  end)
end

--- Queue empty: close review chrome and return to pi chat.
--- Busy → notify wait; idle → preview done (touched cleared via :PiAccept etc).
local function finish_empty(prefer_buf, reason)
  M.close(prefer_buf)
  local busy = session.is_busy()
  pcall(function()
    local ui = require("pi.ui")
    if not ui.is_open() then
      ui.open()
    end
    ui.focus_chat()
  end)
  if reason == "none" then
    vim.notify("pi: no pending diffs", vim.log.levels.INFO)
  elseif busy then
    vim.notify("pi: no more diffs · waiting for agent…", vim.log.levels.INFO)
  else
    vim.notify("pi: preview done", vim.log.levels.INFO)
  end
end

local function redraw_list()
  if not list_buf or not vim.api.nvim_buf_is_valid(list_buf) then
    return
  end
  local touched = session.touched()
  local lines = {
    "pending (" .. #touched .. ")",
    "]f/[f next/prev · ]h/[h hunk · q close",
    ":PiAccept / :PiReject if needed",
    "",
  }
  for i, t in ipairs(touched) do
    local mark = (i == file_idx) and ">" or " "
    table.insert(lines, string.format("%s %d. %s", mark, i, t.rel))
  end
  if #touched == 0 then
    table.insert(lines, "(empty)")
  end
  vim.api.nvim_buf_set_lines(list_buf, 0, -1, false, lines)
end

local function ensure_list()
  if list_buf and vim.api.nvim_buf_is_valid(list_buf) then
    return
  end
  local existing = vim.fn.bufnr("pi://touched")
  if existing > 0 then
    if vim.api.nvim_buf_is_valid(existing) then
      list_buf = existing
      return
    end
    -- wiped but name reserved → force delete so we can recreate
    pcall(vim.api.nvim_buf_delete, existing, { force = true })
  end
  list_buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, list_buf, "pi://touched")
  vim.bo[list_buf].bufhidden = "hide"
end

local function map_keys(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local k = config.opts.keys
  local opts = { buffer = bufnr, nowait = true, silent = true, noremap = true }
  -- Always rebind: a one-shot `mapped[]` cache skipped reinstall after other
  -- plugins (or diffoff) cleared buffer maps, so ]f fell through to gf/find
  -- and tried to open the current line as a path (E447).
  for _, lhs in ipairs({
    k.next_file or "]f",
    k.prev_file or "[f",
    "]h",
    "[h",
    "]",
    "[",
    "a",
    "A",
    "r",
    "R",
    "q",
  }) do
    pcall(vim.keymap.del, "n", lhs, { buffer = bufnr })
  end
  -- Preview-first gallery + inline a/r (a/r accept/reject current, A/R all).
  vim.keymap.set("n", k.next_file or "]f", function()
    M.next(1)
  end, vim.tbl_extend("force", opts, { desc = "pi: next pending file" }))
  vim.keymap.set("n", k.prev_file or "[f", function()
    M.next(-1)
  end, vim.tbl_extend("force", opts, { desc = "pi: prev pending file" }))
  vim.keymap.set("n", "]h", function()
    M.next_hunk(1)
  end, vim.tbl_extend("force", opts, { desc = "pi: next hunk" }))
  vim.keymap.set("n", "[h", function()
    M.next_hunk(-1)
  end, vim.tbl_extend("force", opts, { desc = "pi: prev hunk" }))
  -- Bare [ / ] jump hunks (alias of [h / ]h).
  vim.keymap.set("n", "]", function()
    M.next_hunk(1)
  end, vim.tbl_extend("force", opts, { desc = "pi: next hunk" }))
  vim.keymap.set("n", "[", function()
    M.next_hunk(-1)
  end, vim.tbl_extend("force", opts, { desc = "pi: prev hunk" }))
  -- Accept/reject current file (write_on_accept writes on accept) + all.
  vim.keymap.set("n", "a", function()
    M.accept()
  end, vim.tbl_extend("force", opts, { desc = "pi: accept current file + save" }))
  vim.keymap.set("n", "R", function()
    M.reject_all()
  end, vim.tbl_extend("force", opts, { desc = "pi: reject all" }))
  vim.keymap.set("n", "r", function()
    M.reject()
  end, vim.tbl_extend("force", opts, { desc = "pi: reject current file" }))
  vim.keymap.set("n", "A", function()
    M.accept_all()
  end, vim.tbl_extend("force", opts, { desc = "pi: accept all" }))
  vim.keymap.set("n", "q", function()
    M.quit()
  end, vim.tbl_extend("force", opts, { desc = "pi: close preview" }))
end

---@param idx integer|nil
---@param opts { list?: boolean }|nil
function M.open(idx, opts)
  opts = opts or {}
  if opts.list ~= nil then
    show_list = opts.list and true or false
  end
  ensure_list()
  local touched = session.touched()
  if #touched == 0 then
    finish_empty(nil, "none")
    return
  end
  idx = idx or file_idx
  if idx < 1 then
    idx = 1
  end
  if idx > #touched then
    idx = #touched
  end
  file_idx = idx
  local t = touched[idx]
  close_diff()

  -- ensure we have a code window: use current (often the pi chat float)
  if not code_win or not vim.api.nvim_win_is_valid(code_win) then
    code_win = vim.api.nvim_get_current_win()
    code_win_restore_buf = vim.api.nvim_win_get_buf(code_win)
  elseif not code_win_restore_buf then
    -- Re-entered while chrome still up: keep whatever was there before AFTER.
    local cur = vim.api.nvim_win_get_buf(code_win)
    if cur ~= t.buf then
      code_win_restore_buf = cur
    end
  end
  vim.api.nvim_set_current_win(code_win)
  vim.api.nvim_win_set_buf(code_win, t.buf)
  pcall(vim.api.nvim_set_option_value, "winbar", " AFTER " .. t.rel .. "  [q] close ", { win = code_win })

  if show_list then
    if not list_win or not vim.api.nvim_win_is_valid(list_win) then
      vim.cmd("topleft 28vsplit")
      list_win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_buf(list_win, list_buf)
      vim.api.nvim_set_current_win(code_win)
    else
      vim.api.nvim_win_set_buf(list_win, list_buf)
    end
  elseif list_win and vim.api.nvim_win_is_valid(list_win) then
    pcall(vim.api.nvim_win_close, list_win, true)
    list_win = nil
  end

  local bname = "pi://before/" .. t.rel
  local before_buf = vim.fn.bufnr(bname)
  if before_buf > 0 and vim.api.nvim_buf_is_valid(before_buf) then
    vim.bo[before_buf].modifiable = true
    vim.api.nvim_buf_set_lines(before_buf, 0, -1, false, t.before)
  else
    if before_buf > 0 then
      pcall(vim.api.nvim_buf_delete, before_buf, { force = true })
    end
    before_buf = vim.api.nvim_create_buf(false, true)
    pcall(vim.api.nvim_buf_set_name, before_buf, bname)
    vim.api.nvim_buf_set_lines(before_buf, 0, -1, false, t.before)
  end
  vim.bo[before_buf].buftype = "nofile"
  vim.bo[before_buf].bufhidden = "hide"
  vim.bo[before_buf].modifiable = false

  vim.cmd("leftabove vsplit")
  before_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(before_win, before_buf)
  pcall(vim.api.nvim_set_option_value, "winbar", " BEFORE ", { win = before_win })
  vim.cmd("diffthis")
  vim.api.nvim_set_current_win(code_win)
  vim.cmd("diffthis")
  pcall(vim.api.nvim_win_set_cursor, code_win, { t.changed_row or 1, 0 })

  if show_list then
    map_keys(list_buf)
  end
  map_keys(t.buf)
  map_keys(before_buf)
  paint_hint(t.buf, t.before)
  if show_list then
    redraw_list()
  end
end

--- Preview latest (or indexed) touched file — no pending list sidebar.
function M.preview(idx)
  local n = #session.touched()
  if n == 0 then
    finish_empty(nil, "none")
    return
  end
  M.open(idx or n, { list = false })
end

--- Preview all: pending list + first file; cycle with ]f/[f.
function M.preview_all()
  M.open(1, { list = true })
end

--- Silent-write all touched buffers (keep queue for preview).
function M.write_pending()
  if not config.opts.write_on_accept then
    return
  end
  for _, t in ipairs(session.touched()) do
    if t.buf and vim.api.nvim_buf_is_valid(t.buf) and vim.bo[t.buf].buftype == "" then
      pcall(vim.api.nvim_buf_call, t.buf, function()
        vim.cmd("silent! write")
      end)
    end
  end
end

function M.next(delta)
  local n = #session.touched()
  if n == 0 then
    vim.notify("pi: no pending files", vim.log.levels.INFO)
    return
  end
  if n == 1 then
    vim.notify("pi: only 1 pending file", vim.log.levels.INFO)
    return
  end
  local i = file_idx + (delta or 1)
  if i < 1 then
    i = n
  elseif i > n then
    i = 1
  end
  M.open(i, { list = show_list })
end

function M.accept()
  local touched = session.touched()
  if file_idx < 1 or file_idx > #touched then
    return false
  end
  local t = touched[file_idx]
  if config.opts.write_on_accept then
    pcall(vim.api.nvim_buf_call, t.buf, function()
      vim.cmd("silent! write")
    end)
  end
  session.remove_touched(file_idx)
  vim.notify("Accepted " .. t.rel, vim.log.levels.INFO)
  if #session.touched() == 0 then
    finish_empty(t.buf)
  else
    M.open(math.min(file_idx, #session.touched()))
  end
  return true
end

function M.reject()
  local touched = session.touched()
  if file_idx < 1 or file_idx > #touched then
    return false
  end
  local t = touched[file_idx]
  vim.api.nvim_buf_set_lines(t.buf, 0, -1, false, t.before)
  vim.bo[t.buf].modified = false
  session.remove_touched(file_idx)
  vim.notify("Rejected " .. t.rel, vim.log.levels.WARN)
  if #session.touched() == 0 then
    finish_empty(t.buf)
  else
    M.open(math.min(file_idx, #session.touched()))
  end
  return true
end

function M.accept_all()
  while #session.touched() > 0 do
    file_idx = 1
    if not M.accept() then
      break
    end
  end
end

function M.reject_all()
  while #session.touched() > 0 do
    file_idx = 1
    if not M.reject() then
      break
    end
  end
end

--- Find contiguous changed region around cursor in AFTER buffer vs BEFORE snapshot
local function hunk_range(after_lines, before_lines, cursor_row)
  local n = math.max(#after_lines, #before_lines)
  local row = math.min(math.max(1, cursor_row), n)
  local function differs(i)
    return (after_lines[i] or "") ~= (before_lines[i] or "")
  end
  if not differs(row) then
    -- scan nearby
    local found
    for d = 0, n do
      if differs(row + d) then
        found = row + d
        break
      end
      if d > 0 and differs(row - d) then
        found = row - d
        break
      end
    end
    if not found then
      return nil
    end
    row = found
  end
  local s, e = row, row
  while s > 1 and differs(s - 1) do
    s = s - 1
  end
  while e < n and differs(e + 1) do
    e = e + 1
  end
  return s, e
end

--- Accept current hunk: fold AFTER into BEFORE snapshot so later reject keeps it
function M.accept_hunk()
  local touched = session.touched()
  if file_idx < 1 or file_idx > #touched then
    return false
  end
  local t = touched[file_idx]
  local after = vim.api.nvim_buf_get_lines(t.buf, 0, -1, false)
  local cur = 1
  if code_win and vim.api.nvim_win_is_valid(code_win) then
    cur = vim.api.nvim_win_get_cursor(code_win)[1]
  end
  local s, e = hunk_range(after, t.before, cur)
  if not s then
    vim.notify("pi: no hunk under cursor", vim.log.levels.INFO)
    return false
  end
  local before = vim.deepcopy(t.before)
  for i = s, e do
    before[i] = after[i]
  end
  -- grow before if after longer
  for i = #before + 1, #after do
    before[i] = after[i]
  end
  t.before = before
  vim.notify(string.format("Accepted hunk %d-%d in %s", s, e, t.rel), vim.log.levels.INFO)
  M.open(file_idx)
  return true
end

--- Reject current hunk: restore BEFORE lines into AFTER buffer
function M.reject_hunk()
  local touched = session.touched()
  if file_idx < 1 or file_idx > #touched then
    return false
  end
  local t = touched[file_idx]
  local after = vim.api.nvim_buf_get_lines(t.buf, 0, -1, false)
  local cur = 1
  if code_win and vim.api.nvim_win_is_valid(code_win) then
    cur = vim.api.nvim_win_get_cursor(code_win)[1]
  end
  local s, e = hunk_range(after, t.before, cur)
  if not s then
    vim.notify("pi: no hunk under cursor", vim.log.levels.INFO)
    return false
  end
  local new_after = vim.deepcopy(after)
  for i = s, e do
    new_after[i] = t.before[i]
  end
  -- trim if before shorter in trailing hunk
  if e == #after and #t.before < #after then
    while #new_after > #t.before do
      table.remove(new_after)
    end
  end
  vim.api.nvim_buf_set_lines(t.buf, 0, -1, false, new_after)
  -- if file matches before entirely, drop from pending
  local same = true
  local final = vim.api.nvim_buf_get_lines(t.buf, 0, -1, false)
  if #final ~= #t.before then
    same = false
  else
    for i = 1, #final do
      if final[i] ~= t.before[i] then
        same = false
        break
      end
    end
  end
  if same then
    session.remove_touched(file_idx)
    vim.notify("Rejected last hunk; removed " .. t.rel, vim.log.levels.WARN)
    if #session.touched() == 0 then
      finish_empty(t.buf)
    else
      M.open(math.min(file_idx, #session.touched()))
    end
  else
    vim.notify(string.format("Rejected hunk %d-%d in %s", s, e, t.rel), vim.log.levels.WARN)
    M.open(file_idx)
  end
  return true
end

--- Jump to next/prev differing hunk in current pending file
function M.next_hunk(dir)
  dir = dir or 1
  local touched = session.touched()
  if file_idx < 1 or file_idx > #touched then
    return false
  end
  local t = touched[file_idx]
  local after = vim.api.nvim_buf_get_lines(t.buf, 0, -1, false)
  local before = t.before
  local n = math.max(#after, #before)
  local function differs(i)
    return (after[i] or "") ~= (before[i] or "")
  end
  -- collect hunk starts
  local starts = {}
  local i = 1
  while i <= n do
    if differs(i) then
      table.insert(starts, i)
      while i <= n and differs(i) do
        i = i + 1
      end
    else
      i = i + 1
    end
  end
  if #starts == 0 then
    vim.notify("pi: no hunks", vim.log.levels.INFO)
    return false
  end
  local cur = 1
  if code_win and vim.api.nvim_win_is_valid(code_win) then
    cur = vim.api.nvim_win_get_cursor(code_win)[1]
  end
  local target
  if dir > 0 then
    for _, s in ipairs(starts) do
      if s > cur then
        target = s
        break
      end
    end
    target = target or starts[1]
  else
    for j = #starts, 1, -1 do
      if starts[j] < cur then
        target = starts[j]
        break
      end
    end
    target = target or starts[#starts]
  end
  if code_win and vim.api.nvim_win_is_valid(code_win) then
    pcall(vim.api.nvim_win_set_cursor, code_win, { target, 0 })
    vim.api.nvim_set_current_win(code_win)
  end
  return true
end

function M.auto_show()
  -- Preview-only UX: do not auto-open the review chrome after host edits.
  -- Chat hint + <C-r>/<C-o> open on demand.
end

function M.current_index()
  return file_idx
end

return M
