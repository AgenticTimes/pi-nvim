local config = require("pi.config")

local M = {}
local wins = { chat = nil, input = nil, todos = nil }
local bufs = { chat = nil, input = nil, todos = nil }
local TODO_W = 32
local todos_open = false
local fullscreen = true -- default: edge-to-edge chat
local editor_win ---@type integer|nil
local backdrop = { buf = nil, win = nil }
local tree_was_open = false
--- Nested vim.ui.select / telescope above pi; suppress apply_layout re-covering.
local picker_depth = 0

--- Opaque full-editor underlay so NvimTree/Oil cannot peek through float margins.
function M.ensure_backdrop()
  local cmd = math.max(0, vim.o.cmdheight or 0)
  local status = (vim.o.laststatus == 0) and 0 or 1
  local spare = (cmd == 0 and status > 0) and 1 or 0
  local chrome = cmd + status + spare
  local h = math.max(1, vim.o.lines - chrome)
  local w = math.max(1, vim.o.columns)
  if backdrop.win and vim.api.nvim_win_is_valid(backdrop.win) then
    pcall(vim.api.nvim_win_set_config, backdrop.win, {
      relative = "editor",
      row = 0,
      col = 0,
      width = w,
      height = h,
      zindex = 40,
    })
    return
  end
  if not backdrop.buf or not vim.api.nvim_buf_is_valid(backdrop.buf) then
    backdrop.buf = vim.api.nvim_create_buf(false, true)
    pcall(vim.api.nvim_buf_set_name, backdrop.buf, "pi://backdrop")
    vim.bo[backdrop.buf].bufhidden = "wipe"
    vim.bo[backdrop.buf].modifiable = false
  end
  backdrop.win = vim.api.nvim_open_win(backdrop.buf, false, {
    relative = "editor",
    row = 0,
    col = 0,
    width = w,
    height = h,
    style = "minimal",
    border = "none",
    focusable = false,
    zindex = 40,
  })
  pcall(function()
    vim.wo[backdrop.win].winblend = 0
    vim.wo[backdrop.win].winhl = "Normal:PiChatNormal,NormalFloat:PiChatNormal,EndOfBuffer:PiChatNormal"
    vim.wo[backdrop.win].cursorline = false
    vim.wo[backdrop.win].number = false
    vim.wo[backdrop.win].relativenumber = false
    vim.wo[backdrop.win].signcolumn = "no"
  end)
end

function M.close_backdrop()
  if backdrop.win and vim.api.nvim_win_is_valid(backdrop.win) then
    pcall(vim.api.nvim_win_close, backdrop.win, true)
  end
  backdrop.win = nil
  if backdrop.buf and vim.api.nvim_buf_is_valid(backdrop.buf) then
    pcall(vim.api.nvim_buf_delete, backdrop.buf, { force = true })
  end
  backdrop.buf = nil
end

--- Hide NvimTree while agent UI is up (optional; backdrop covers the rest).
-- Idempotent: repeated calls (ui.open + slots.show) must not clobber
-- tree_was_open, or restore_explorer would never reopen the tree.
function M.conceal_explorer()
  pcall(function()
    local api = require("nvim-tree.api")
    if api.tree.is_visible() then
      tree_was_open = true
      api.tree.close()
    end
  end)
end

function M.restore_explorer()
  if not tree_was_open then
    return
  end
  tree_was_open = false
  pcall(function()
    require("nvim-tree.api").tree.open()
  end)
end

local function remember_editor()
  local cur = vim.api.nvim_get_current_win()
  if cur == wins.chat or cur == wins.input then
    return
  end
  local cfg = vim.api.nvim_win_get_config(cur)
  if cfg.relative and cfg.relative ~= "" then
    return
  end
  editor_win = cur
end

function M.sidebar_width()
  if not todos_open then
    return 0
  end
  if vim.o.columns < TODO_W + 40 then
    return 0
  end
  return TODO_W
end

function M.todos_visible()
  return todos_open and M.sidebar_width() > 0
end

--- Leave room for cmdline + statusline so busy spinner stays visible.
--- cmdheight=0 still needs a statusline row; when cmdline briefly expands it
--- can steal a row, so always keep at least one spare under the chat float.
--- Height budget the floats may use: cmdline + statusline + one spare row so a
--- temporary cmdline message never covers the statusline under the float.
local function chrome_rows()
  local cmd = math.max(0, vim.o.cmdheight or 0)
  local status = (vim.o.laststatus == 0) and 0 or 1
  -- one spare when cmdline is hidden so a temporary message does not cover
  -- the statusline under the float
  local spare = (cmd == 0 and status > 0) and 1 or 0
  return cmd + status + spare
end

--- Chat fills the editor to the right of the todo sidebar.
--- layout "float": slight inset + rounded border (translucent primary).
local function chat_geometry()
  local side = M.sidebar_width()
  local wopts = config.opts.window or {}
  local layout = wopts.layout or "float"
  local chrome = chrome_rows()
  if layout == "float" then
    local margin = 1
    local border = wopts.border or "rounded"
    return {
      width = math.max(20, vim.o.columns - side - 2 * margin),
      height = math.max(8, vim.o.lines - chrome - 2 * margin),
      row = margin,
      col = side + margin,
      border = border,
    }
  end
  return {
    width = math.max(20, vim.o.columns - side),
    height = math.max(8, vim.o.lines - chrome),
    row = 0,
    col = side,
    border = wopts.border or "none",
  }
end

local function todos_geometry()
  return {
    width = M.sidebar_width(),
    height = math.max(8, vim.o.lines - chrome_rows()),
    row = 0,
    col = 0,
  }
end

--- Centered search-style input popup
local function input_geometry()
  local w = math.min(vim.o.columns - 4, math.max(48, math.floor(vim.o.columns * 0.72)))
  local h = math.max(3, math.min(10, math.floor(vim.o.lines * 0.18)))
  return {
    width = w,
    height = h,
    row = math.max(1, math.floor((vim.o.lines - h) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - w) / 2)),
    border = "rounded",
  }
end

local function configure_chat_win(win)
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].breakindent = true
  -- Empty: hard-wrap owns line breaks. A visible showbreak ("↪ ") marks soft-wrap
  -- leftovers and makes thinking/answer boxes look inconsistently wrapped.
  vim.wo[win].showbreak = ""
  vim.wo[win].signcolumn = "no"
  pcall(function()
    vim.wo[win].winhl = "Normal:PiChatNormal,NormalFloat:PiChatNormal,EndOfBuffer:PiChatNormal,FloatBorder:PiChatBorder"
  end)
  local blend = 0
  local wopts = config.opts.window or {}
  if (wopts.layout or "float") == "float" then
    blend = tonumber(wopts.winblend) or 0
  end
  pcall(function()
    vim.wo[win].winblend = blend
  end)
  -- smoothscroll animates topline changes; stream follow calls winrestview
  -- many times per second and the animation fights those jumps (content
  -- briefly dips down, then catches up scrolling up). Keep it off for chat.
  pcall(function()
    vim.wo[win].smoothscroll = false
  end)
end

local function configure_todos_win(win)
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].signcolumn = "no"
  vim.wo[win].cursorline = false
  vim.wo[win].number = false
  vim.wo[win].foldcolumn = "0"
  pcall(function()
    vim.wo[win].winhl = "Normal:PiTodoNormal,NormalFloat:PiTodoNormal,EndOfBuffer:PiTodoNormal"
  end)
end

function M.todos_buf()
  if bufs.todos and vim.api.nvim_buf_is_valid(bufs.todos) then
    return bufs.todos
  end
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, b, "pi://todos")
  vim.bo[b].buftype = "nofile"
  vim.bo[b].bufhidden = "hide"
  vim.bo[b].swapfile = false
  vim.bo[b].modifiable = false
  vim.bo[b].filetype = ""
  vim.keymap.set("n", "<CR>", function()
    M.focus_chat()
    M.open_input()
  end, { buffer = b, nowait = true, silent = true, desc = "pi: ask" })
  vim.keymap.set("n", "q", function()
    M.close()
  end, { buffer = b, nowait = true, silent = true, desc = "pi: close" })
  bufs.todos = b
  return b
end

function M.refresh_todos()
  local b = M.todos_buf()
  local todos = require("pi.todos")
  local lines = todos.lines(todos.list())
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable = false
  if wins.todos and vim.api.nvim_win_is_valid(wins.todos) then
    configure_todos_win(wins.todos)
  end
end

local function apply_todos_layout()
  local g = todos_geometry()
  if g.width < 8 then
    if wins.todos and vim.api.nvim_win_is_valid(wins.todos) then
      pcall(vim.api.nvim_win_close, wins.todos, true)
    end
    wins.todos = nil
    return
  end
  if wins.todos and vim.api.nvim_win_is_valid(wins.todos) then
    pcall(vim.api.nvim_win_set_config, wins.todos, {
      relative = "editor",
      width = g.width,
      height = g.height,
      row = g.row,
      col = g.col,
      style = "minimal",
      border = "none",
      zindex = 55,
    })
    configure_todos_win(wins.todos)
    return
  end
  if not M.is_open() then
    return
  end
  wins.todos = vim.api.nvim_open_win(M.todos_buf(), false, {
    relative = "editor",
    width = g.width,
    height = g.height,
    row = g.row,
    col = g.col,
    style = "minimal",
    border = "none",
    focusable = true,
    zindex = 55,
  })
  configure_todos_win(wins.todos)
end

local function configure_ask_win(win)
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  pcall(function()
    vim.wo[win].winhl = "Normal:PiAskNormal,NormalFloat:PiAskNormal,FloatBorder:PiAskBorder"
  end)
end

local function adj_bg(c, delta)
  if type(c) ~= "number" then
    return nil
  end
  local r = math.floor(c / 65536) % 256
  local g = math.floor(c / 256) % 256
  local b = c % 256
  local function clamp(x)
    return math.max(0, math.min(255, x + delta))
  end
  return clamp(r) * 65536 + clamp(g) * 256 + clamp(b)
end

local function muted_fg(fg)
  -- Secondary text: ~70% of Normal fg, floored so it stays readable on dark themes
  if type(fg) ~= "number" then
    return 0xa9b1d6
  end
  local r = math.floor(fg / 65536) % 256
  local g = math.floor(fg / 256) % 256
  local b = fg % 256
  local function tone(c)
    return math.max(0x88, math.min(255, math.floor(c * 0.72 + 0x28)))
  end
  return tone(r) * 65536 + tone(g) * 256 + tone(b)
end

local hl_autocmd ---@type integer|nil
local function ensure_hl()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local bg = normal.bg or 0x1e1e1e
  local fg = normal.fg or 0xffffff
  local ask_bg = adj_bg(bg, 12) or bg
  local think_fg = muted_fg(fg)
  local comment = vim.api.nvim_get_hl(0, { name = "Comment", link = false })
  if type(comment.fg) == "number" then
    -- prefer Comment if it is already brighter than our floor
    local cr = math.floor(comment.fg / 65536) % 256
    local cg = math.floor(comment.fg / 256) % 256
    local cb = comment.fg % 256
    if (cr + cg + cb) / 3 >= 0x88 then
      think_fg = comment.fg
    end
  end
  vim.api.nvim_set_hl(0, "PiChatNormal", { bg = bg, fg = fg })
  vim.api.nvim_set_hl(0, "PiChatBorder", { bg = bg, fg = muted_fg(fg) })
  vim.api.nvim_set_hl(0, "PiTodoNormal", { bg = adj_bg(bg, -14) or bg, fg = muted_fg(fg) })
  vim.api.nvim_set_hl(0, "PiAskNormal", { bg = ask_bg, fg = fg })
  vim.api.nvim_set_hl(0, "PiAskBorder", { bg = ask_bg, fg = 0x7aa2f7, bold = true })
  local bubble_bg = adj_bg(bg, 18) or bg
  vim.api.nvim_set_hl(0, "PiYou", { fg = 0x7aa2f7, bold = true, bg = bg })
  vim.api.nvim_set_hl(0, "PiYouBar", { fg = 0x7aa2f7, bg = bg })
  vim.api.nvim_set_hl(0, "PiYouBubble", { bg = bubble_bg, fg = fg })
  vim.api.nvim_set_hl(0, "PiYouBorder", { fg = 0x7aa2f7, bg = bubble_bg })
  -- tool calls: violet, squarer box than user turns
  local tool_bg = adj_bg(bg, 12) or bg
  vim.api.nvim_set_hl(0, "PiToolBar", { fg = 0xbb9af7, bg = bg })
  vim.api.nvim_set_hl(0, "PiToolBubble", { bg = tool_bg })
  vim.api.nvim_set_hl(0, "PiToolBorder", { fg = 0xbb9af7, bg = tool_bg })
  -- thinking: muted, dashed box, bg only so the PiThinking italic text hl wins
  local think_bg = adj_bg(bg, 5) or bg
  vim.api.nvim_set_hl(0, "PiThinkBar", { fg = think_fg, bg = bg })
  vim.api.nvim_set_hl(0, "PiThinkBubble", { bg = think_bg })
  vim.api.nvim_set_hl(0, "PiThinkBorder", { fg = think_fg, bg = think_bg })
  vim.api.nvim_set_hl(0, "PiAssistant", { fg = 0x9ece6a, bold = true, bg = bg })
  vim.api.nvim_set_hl(0, "PiThinking", { fg = think_fg, italic = true, bg = bg })
  vim.api.nvim_set_hl(0, "PiAgent", { fg = 0xbb9af7, bold = true, bg = bg })
  vim.api.nvim_set_hl(0, "PiError", { fg = 0xf7768e, bold = true, bg = bg })
  if not hl_autocmd then
    hl_autocmd = vim.api.nvim_create_autocmd("ColorScheme", {
      callback = function()
        ensure_hl()
      end,
    })
  end
end

function M.chat_buf()
  if bufs.chat and vim.api.nvim_buf_is_valid(bufs.chat) then
    return bufs.chat
  end
  local render = require("pi.render")
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, b, "pi://chat")
  render.setup(b)
  render.reset(b)
  bufs.chat = b
  return b
end

--- Multi-slot: point UI at another chat buffer/window (primary).
function M.adopt_chat_buf(buf)
  if buf and vim.api.nvim_buf_is_valid(buf) then
    bufs.chat = buf
  end
end

function M.adopt_chat_win(win, buf)
  if buf then
    M.adopt_chat_buf(buf)
  end
  wins.chat = win
end

function M.input_buf()
  if bufs.input and vim.api.nvim_buf_is_valid(bufs.input) then
    -- re-bind keys each open so Enter/Shift no longer submit after config updates
    require("pi.input").setup(bufs.input, function()
      M.close_input()
    end)
    return bufs.input
  end
  local input = require("pi.input")
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, b, "pi://input")
  input.setup(b, function()
    M.close_input()
  end)
  bufs.input = b
  return b
end

function M.is_open()
  return wins.chat ~= nil and vim.api.nvim_win_is_valid(wins.chat)
end

function M.is_input_open()
  return wins.input ~= nil and vim.api.nvim_win_is_valid(wins.input)
end

--- Absolute path of the editor buffer remembered before pi floats opened
function M.editor_path()
  if editor_win and vim.api.nvim_win_is_valid(editor_win) then
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(editor_win))
    if name ~= "" and not name:match("^pi://") then
      return vim.fn.fnamemodify(name, ":p")
    end
  end
  return nil
end

--- Drop/raise ask float so pickers (telescope zindex≈100) can sit above
function M.set_input_zindex(z)
  if not M.is_input_open() then
    return
  end
  local cfg = vim.api.nvim_win_get_config(wins.input)
  cfg.zindex = z
  pcall(vim.api.nvim_win_set_config, wins.input, cfg)
end

local PICKER_BEHIND_Z = 42 -- chat/slots under picker; above backdrop (40)
local ASK_DEFAULT_Z = 60
local PICKER_Z = 200 -- must sit above ask (60)

--- Focus existing ask win only (no open_input / inject_yank)
local function refocus_input_win()
  if not M.is_input_open() then
    return
  end
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w))
    if name:match("pi://input") then
      vim.api.nvim_set_current_win(w)
      return
    end
  end
end

local function is_ask_win(win)
  if wins.input and win == wins.input then
    return true
  end
  local ok, name = pcall(function()
    return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
  end)
  return ok and type(name) == "string" and name:match("pi://input") ~= nil
end

--- Place Telescope floats just above the ask popup (spatial + zindex).
local function place_telescope_above_ask()
  if not wins.input or not vim.api.nvim_win_is_valid(wins.input) then
    return
  end
  local ac = vim.api.nvim_win_get_config(wins.input)
  local ask_row = ac.row or 0
  local ask_col = ac.col or 0
  local ask_w = ac.width or math.floor(vim.o.columns * 0.6)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local ok_ft, ft = pcall(function()
      return vim.bo[vim.api.nvim_win_get_buf(w)].filetype
    end)
    if ok_ft and type(ft) == "string" and ft:match("^Telescope") then
      local cfg = vim.api.nvim_win_get_config(w)
      if cfg.relative and cfg.relative ~= "" then
        local h = cfg.height or 10
        cfg.row = math.max(0, ask_row - h - 1)
        cfg.col = ask_col
        cfg.width = ask_w
        cfg.zindex = PICKER_Z
        pcall(vim.api.nvim_win_set_config, w, cfg)
      end
    end
  end
end

--- Lower chat/slots only — never sink ask; picker must sit on top of the input.
---@return { win: integer, zindex: integer|nil }[]
local function lower_pi_floats_for_picker()
  local saved = {}
  local seen = {}
  local function lower_win(win, z)
    if not win or seen[win] or not vim.api.nvim_win_is_valid(win) then
      return
    end
    if is_ask_win(win) then
      return
    end
    local cfg = vim.api.nvim_win_get_config(win)
    if not cfg.relative or cfg.relative == "" then
      return
    end
    seen[win] = true
    saved[#saved + 1] = { win = win, zindex = cfg.zindex }
    cfg.zindex = z
    pcall(vim.api.nvim_win_set_config, win, cfg)
  end
  lower_win(wins.chat, PICKER_BEHIND_Z)
  lower_win(wins.todos, PICKER_BEHIND_Z)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local ok, name = pcall(function()
      return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w))
    end)
    if ok and type(name) == "string" and name:match("^pi://") then
      lower_win(w, PICKER_BEHIND_Z)
    end
  end
  return saved
end

local function restore_pi_floats(saved)
  for _, s in ipairs(saved or {}) do
    if s.win and vim.api.nvim_win_is_valid(s.win) then
      local cfg = vim.api.nvim_win_get_config(s.win)
      cfg.zindex = s.zindex or ASK_DEFAULT_Z
      pcall(vim.api.nvim_win_set_config, s.win, cfg)
    end
  end
  -- Slot titles / focus borders expect apply_layout zindexes (only when no picker left)
  if picker_depth > 0 then
    return
  end
  pcall(function()
    local slots = require("pi.slots")
    if slots.is_visible() and slots.count() > 0 then
      slots.apply_layout()
    end
  end)
end

--- Run a picker while chat/slots sit behind it; ask stays put.
--- Telescope is repositioned just above the ask float.
--- `open_fn(done)` must call `done()` when the picker closes (select or cancel).
---@param open_fn fun(done: fun())
function M.with_picker(open_fn)
  local had_input = M.is_input_open()
  local saved = lower_pi_floats_for_picker()
  -- ask 浮窗降到底层（40, 与 backdrop 同层）让任何 picker（zindex≈100+）
  -- 都能盖住它；done 时恢复原 zindex
  local saved_input_z
  if had_input then
    local cfg = vim.api.nvim_win_get_config(wins.input)
    saved_input_z = cfg.zindex or ASK_DEFAULT_Z
    M.set_input_zindex(40)
  end
  local finished = false
  picker_depth = picker_depth + 1
  local aug = vim.api.nvim_create_augroup("PiPickerAboveAsk", { clear = true })
  vim.api.nvim_create_autocmd("WinNew", {
    group = aug,
    callback = function()
      vim.schedule(place_telescope_above_ask)
    end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = aug,
    pattern = "TelescopePrompt",
    callback = function()
      vim.schedule(place_telescope_above_ask)
    end,
  })
  local function done()
    if finished then
      return
    end
    finished = true
    picker_depth = math.max(0, picker_depth - 1)
    pcall(vim.api.nvim_del_augroup_by_id, aug)
    restore_pi_floats(saved)
    if had_input then
      if saved_input_z then
        M.set_input_zindex(saved_input_z)
      end
      refocus_input_win()
    end
  end
  vim.schedule(function()
    open_fn(done)
    vim.schedule(place_telescope_above_ask)
  end)
end

--- True while a vim.ui.select / telescope picker is open above pi.
function M.picker_active()
  return picker_depth > 0
end

function M.is_fullscreen()
  return fullscreen
end

--- True when multi-slot owns chat geometry/titles (do not expand primary full-screen).
local function multi_slot_owns_layout()
  local ok, slots = pcall(require, "pi.slots")
  return ok and slots.count() > 1 and slots.is_visible()
end

--- (Re)place the chat float: full editor minus the todo sidebar; reconfigures
--- the window and re-applies window options (wrap, signcolumn) on every call.
local function apply_chat_layout()
  if not M.is_open() then
    return
  end
  if M.picker_active() then
    return
  end
  -- Multi-slot: slots.apply_layout owns geometry + ○ #N titles. Expanding the
  -- adopted primary here would cover satellites and wipe their titles.
  if multi_slot_owns_layout() then
    pcall(function()
      require("pi.slots").apply_layout()
    end)
    apply_todos_layout()
    return
  end
  local g = chat_geometry()
  local title = ""
  if g.border ~= "none" then
    title = " pi chat "
    pcall(function()
      local bits = require("pi.session").title_bits()
      if bits ~= "" then
        title = " pi · " .. bits .. " "
      end
    end)
  end
  pcall(vim.api.nvim_win_set_config, wins.chat, {
    relative = "editor",
    width = g.width,
    height = g.height,
    row = g.row,
    col = g.col,
    style = "minimal",
    border = g.border,
    title = title,
    title_pos = "center",
    zindex = 50,
  })
  configure_chat_win(wins.chat)
  apply_todos_layout()
end

function M.toggle_todos()
  if not M.is_open() then
    M.open()
  end
  local next_open = not todos_open
  if next_open and vim.o.columns < TODO_W + 40 then
    vim.notify("pi: window is too narrow for the todo sidebar", vim.log.levels.WARN)
    return
  end
  todos_open = next_open
  if not todos_open and wins.todos and vim.api.nvim_win_is_valid(wins.todos) then
    pcall(vim.api.nvim_win_close, wins.todos, true)
    wins.todos = nil
  end
  if todos_open then
    local ok, err = pcall(M.refresh_todos)
    if not ok then
      vim.notify("pi: todos: " .. tostring(err), vim.log.levels.WARN)
    end
  end
  apply_chat_layout()
  M.focus_chat()
end

local function apply_input_layout()
  if not M.is_input_open() then
    return
  end
  local g = input_geometry()
  local cur = vim.api.nvim_win_get_config(wins.input)
  pcall(vim.api.nvim_win_set_config, wins.input, {
    relative = "editor",
    width = g.width,
    height = g.height,
    row = g.row,
    col = g.col,
    style = "minimal",
    border = g.border,
    title = " pi · ask ",
    title_pos = "center",
    zindex = cur.zindex or 60,
  })
  configure_ask_win(wins.input)
end

function M.close_input()
  if wins.input and vim.api.nvim_win_is_valid(wins.input) then
    pcall(vim.api.nvim_win_close, wins.input, true)
  end
  wins.input = nil
  -- drop stale draft (e.g. leftover CLIPBOARD_YANK) so next open starts clean
  if bufs.input and vim.api.nvim_buf_is_valid(bufs.input) then
    pcall(vim.api.nvim_buf_set_lines, bufs.input, 0, -1, false, { "" })
  end
  -- Ask is always insert; without stopinsert, insert sticks to chat after submit.
  pcall(vim.cmd, "stopinsert")
  if M.is_open() then
    vim.api.nvim_set_current_win(wins.chat)
  end
end

--- Only inject yanks from this Neovim session (TextYankPost), never raw `+`
--- clipboard — that picks up OS junk / test sentinels like CLIPBOARD_YANK.
local pending_yank ---@type string|nil

local yank_autocmd ---@type integer|nil
local function ensure_yank_watch()
  if yank_autocmd then
    return
  end
  yank_autocmd = vim.api.nvim_create_autocmd("TextYankPost", {
    callback = function()
      local ev = vim.v.event
      if type(ev) ~= "table" or type(ev.regcontents) ~= "table" then
        return
      end
      local text = table.concat(ev.regcontents, "\n")
      if text:match("%S") then
        pending_yank = text:gsub("\n$", "")
      end
    end,
  })
end

--- 光标落到输入内容末尾（多行 yank 预填后应停在全部内容尾部）
local function focus_input_end(win)
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local b = vim.api.nvim_win_get_buf(win)
  local n = vim.api.nvim_buf_line_count(b)
  local last = vim.api.nvim_buf_get_lines(b, n - 1, n, false)[1] or ""
  -- 字节列停在最后一个字符之后，startinsert! 便在此续写
  pcall(vim.api.nvim_win_set_cursor, win, { n, #last })
end

--- Prefill ask buffer with last in-session yank (`,y` / `vy`); consume once
local function inject_yank()
  ensure_yank_watch()
  local b = M.input_buf()
  if not b or not vim.api.nvim_buf_is_valid(b) then
    return false
  end
  local yank = pending_yank
  pending_yank = nil
  if not yank or not yank:match("%S") then
    -- clear stale draft / leftover CLIPBOARD_YANK so empty open stays empty
    vim.api.nvim_buf_set_lines(b, 0, -1, false, { "" })
    return false
  end
  vim.api.nvim_buf_set_lines(b, 0, -1, false, vim.split(yank, "\n", { plain = true }))
  return true
end

--- Test helper: queue a yank without touching the OS clipboard
function M._set_pending_yank_for_test(text)
  pending_yank = text
end

--- Open centered input popup (search-style)
---@param opts? { no_yank?: boolean }
function M.open_input(opts)
  opts = opts or {}
  if not M.is_open() then
    M.open()
  end
  ensure_hl()
  ensure_yank_watch()
  -- ensure keymaps rebound (long-lived pi://input keeps old <CR>=submit otherwise)
  M.input_buf()
  -- inject at most once (pending yank is consumed); empty → wipe stale draft
  local injected = false
  if not opts.no_yank then
    injected = inject_yank()
  end
  if M.is_input_open() then
    configure_ask_win(wins.input)
    vim.api.nvim_set_current_win(wins.input)
    if injected then
      focus_input_end(wins.input)
    end
    vim.cmd("startinsert!")
    return
  end
  local g = input_geometry()
  wins.input = vim.api.nvim_open_win(M.input_buf(), true, {
    relative = "editor",
    width = g.width,
    height = g.height,
    row = g.row,
    col = g.col,
    style = "minimal",
    border = g.border,
    title = " pi · ask ",
    title_pos = "center",
    zindex = 60,
  })
  configure_ask_win(wins.input)
  if injected then
    focus_input_end(wins.input)
  end
  vim.cmd("startinsert!")
end

function M.open()
  remember_editor()
  if M.is_open() then
    vim.api.nvim_set_current_win(wins.chat)
    return
  end
  ensure_hl()
  M.conceal_explorer()
  M.ensure_backdrop()
  require("pi.runtime").ensure_started()
  local g = chat_geometry()
  local title = ""
  if g.border ~= "none" then
    title = " pi chat "
    pcall(function()
      local bits = require("pi.session").title_bits()
      if bits ~= "" then
        title = " pi · " .. bits .. " "
      end
    end)
  end
  wins.chat = vim.api.nvim_open_win(M.chat_buf(), true, {
    relative = "editor",
    width = g.width,
    height = g.height,
    row = g.row,
    col = g.col,
    style = "minimal",
    border = g.border,
    title = title,
    title_pos = "center",
    zindex = 50,
  })
  configure_chat_win(wins.chat)
  require("pi.render").attach_scroll(wins.chat, M.chat_buf())
  require("pi.render").stick()
  require("pi.render").follow(M.chat_buf(), true)
  pcall(function()
    require("pi.statusline").repaint()
  end)
  if todos_open then
    M.refresh_todos()
    apply_todos_layout()
  end
  -- no auto-insert: user presses Enter to open ask popup
end

function M.close()
  M.close_input()
  if wins.todos and vim.api.nvim_win_is_valid(wins.todos) then
    pcall(vim.api.nvim_win_close, wins.todos, true)
  end
  if wins.chat and vim.api.nvim_win_is_valid(wins.chat) then
    pcall(vim.api.nvim_win_close, wins.chat, true)
  end
  wins = { chat = nil, input = nil, todos = nil }
  M.close_backdrop()
  M.restore_explorer()
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

function M.toggle_fullscreen()
  fullscreen = not fullscreen
  if M.is_open() then
    apply_chat_layout()
    apply_input_layout()
  else
    M.open()
  end
end

function M.focus_chat()
  M.close_input()
  if wins.chat and vim.api.nvim_win_is_valid(wins.chat) then
    vim.api.nvim_set_current_win(wins.chat)
  end
end

function M.focus_input()
  M.open_input()
end

function M.focus_editor()
  M.close_input()
  if editor_win and vim.api.nvim_win_is_valid(editor_win) then
    vim.api.nvim_set_current_win(editor_win)
    return true
  end
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if w ~= wins.chat and w ~= wins.input and w ~= wins.todos then
      local cfg = vim.api.nvim_win_get_config(w)
      if not cfg.relative or cfg.relative == "" then
        vim.api.nvim_set_current_win(w)
        return true
      end
    end
  end
  return false
end

function M.focus_toggle()
  local cur = vim.api.nvim_get_current_win()
  if cur == wins.chat or cur == wins.input then
    M.focus_editor()
  else
    remember_editor()
    if M.is_open() then
      M.focus_chat()
    else
      M.open()
    end
  end
end

function M.cycle_focus()
  if not M.is_open() then
    return
  end
  if M.is_input_open() then
    M.focus_chat()
  else
    M.open_input()
  end
end

function M.refresh_title()
  if multi_slot_owns_layout() then
    -- Keep slot ○ #N titles; don't replace with singleton "pi chat".
    pcall(function()
      require("pi.slots").sync_primary_status()
      require("pi.slots").refresh_titles()
    end)
    return
  end
  apply_chat_layout()
end

function M.chat_win()
  return wins.chat
end

function M.input_win()
  return wins.input
end

function M.on_event(ev)
  local buf = M.chat_buf()
  require("pi.render").on_event(buf, ev)
  -- follow is coalesced inside render (schedule_follow). Do not force
  -- winrestview on every tool/agent event — that fought the 30ms timer.
  if ev and ev.type == "tool_execution_end" then
    local name = ev.toolName
    if name == "todo" and todos_open then
      M.refresh_todos()
    end
  end
end

local function map_ui_keys()
  local k = config.opts.keys
  local chat = M.chat_buf()
  local input = M.input_buf()
  local opts_c = { buffer = chat, nowait = true, silent = true }
  local opts_i = { buffer = input, nowait = true, silent = true }

  -- Enter on chat → expand/collapse tool under cursor, else open ask popup
  vim.keymap.set("n", "<CR>", function()
    if require("pi.render").toggle_tool_at_cursor(chat, wins.chat) then
      return
    end
    M.open_input()
  end, vim.tbl_extend("force", opts_c, { desc = "pi: expand tool / open ask" }))
  vim.keymap.set("n", "za", function()
    require("pi.render").toggle_tool_at_cursor(chat, wins.chat)
  end, vim.tbl_extend("force", opts_c, { desc = "pi: toggle tool expand" }))
  local function fold_tools()
    require("pi.render").toggle_fold_kind(M.chat_buf(), "tool")
  end
  local function fold_think()
    require("pi.render").toggle_fold_kind(M.chat_buf(), "thinking")
  end
  vim.keymap.set("n", "<localleader>tc", fold_tools, vim.tbl_extend("force", opts_c, { desc = "pi: fold/unfold toolcalls" }))
  vim.keymap.set("n", "<localleader>tk", fold_think, vim.tbl_extend("force", opts_c, { desc = "pi: fold/unfold thinking" }))

  local preview = k.preview or "<C-r>"
  local preview_all = k.preview_all or "<C-o>"
  if preview and preview ~= "" then
    vim.keymap.set("n", preview, function()
      local R = require("pi.render")
      local cur = vim.api.nvim_get_current_buf()
      local row0 = vim.api.nvim_win_get_cursor(0)[1] - 1
      local full = R.tool_full_at and R.tool_full_at(cur, row0)
      if full then
        local result = R.tool_result_at and R.tool_result_at(cur, row0)
        require("pi.review").preview_tool(full, result, " tool · full payload ")
        return
      end
      local think = R.think_full_at and R.think_full_at(cur, row0)
      if think then
        require("pi.review").preview_tool(think, nil, " thinking · full ")
        return
      end
      require("pi.review").preview()
    end, vim.tbl_extend("force", opts_c, { desc = "pi: preview latest edit" }))
  end
  if preview_all and preview_all ~= "" then
    vim.keymap.set("n", preview_all, function()
      require("pi.review").preview_all()
    end, vim.tbl_extend("force", opts_c, { desc = "pi: preview all edits" }))
  end

  local tab = k.focus_cycle or "<Tab>"
  vim.keymap.set("n", tab, function()
    M.cycle_focus()
  end, opts_c)
  vim.keymap.set({ "n", "i" }, tab, function()
    M.cycle_focus()
  end, opts_i)

  -- Esc 两步走: 插入态按 Esc 退回普通态（可用 p/motions 等 vim 命令编辑输入，
  -- 粘贴系统剪贴板直接 p），普通态再按 Esc 才关闭弹窗（search-style）。
  pcall(vim.keymap.del, "i", "<Esc>", { buffer = input })
  vim.keymap.set("n", "<Esc>", function()
    vim.cmd("stopinsert")
    M.close_input()
  end, opts_i)

  local next_m = k.next_message or "]]"
  local prev_m = k.prev_message or "[["
  vim.keymap.set("n", next_m, function()
    require("pi.render").jump_message(chat, wins.chat, 1)
  end, opts_c)
  vim.keymap.set("n", prev_m, function()
    require("pi.render").jump_message(chat, wins.chat, -1)
  end, opts_c)

  vim.keymap.set("n", "q", function()
    M.close()
  end, opts_c)
end

local _open = M.open
function M.open()
  _open()
  pcall(map_ui_keys)
end

return M
