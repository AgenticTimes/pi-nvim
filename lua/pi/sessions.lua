-- Discover + switch pi sessions on disk (~/.pi/agent/sessions/--cwd--/)
local M = {}

--- Normalize a path for native FS APIs: fnamemodify(":p") on Windows can
--- emit `C:\` (single backslash after the drive colon); native APIs
--- (uv.fs_stat, isdirectory, vim.fn.glob) reject such paths until the
--- slashes are uniform.
local function normalize(p)
  p = p:gsub("\\", "/")
  p = p:gsub("/+$", "")
  return p
end

--- Match pi getDefaultSessionDirPath encoding
function M.session_dir_for(cwd)
  cwd = normalize(vim.fn.fnamemodify(cwd or vim.fn.getcwd(), ":p"))
  local safe = cwd:gsub("^[/\\]+", ""):gsub("[/\\:]", "-")
  local dir = normalize(vim.fn.expand("~/.pi/agent")):gsub("/*$", "")
  return dir .. "/sessions/--" .. safe .. "--"
end

local function next_capped_line(f, cap)
  local parts = {}
  local size = 0
  local overflow = false
  while true do
    local block = f:read(8192)
    if not block then
      if overflow or (size == 0 and #parts == 0) then
        return overflow and false or nil
      end
      return table.concat(parts)
    end
    local nl = block:find("\n", 1, true)
    if nl then
      local take = nl - 1
      if take > 0 and block:sub(take, take) == "\r" then
        take = take - 1
      end
      local rest = block:sub(nl + 1)
      if #rest > 0 then
        f:seek("cur", -#rest)
      end
      if overflow or size + take > cap then
        return false
      end
      if take > 0 then
        parts[#parts + 1] = block:sub(1, take)
      end
      return table.concat(parts)
    end
    size = size + #block
    if not overflow and size <= cap then
      parts[#parts + 1] = block
    else
      overflow = true
      parts = {}
    end
  end
end

--- 从尾部反查最新 session_info：pi 的改名（--name / RPC set_session_name）
--- 是 append 到文件末尾的，头部 40 行扫描会 miss。块大小 64KB 足够。
---@return string|nil|false  nil=尾部无条目，false=显式清除(空名)，string=名字
local function tail_session_info(path)
  local ok, size = pcall(function()
    local f = io.open(path, "r")
    if not f then
      return nil
    end
    local s = f:seek("end")
    f:close()
    return s
  end)
  if not ok or type(size) ~= "number" or size <= 0 then
    return nil
  end
  local start = math.max(0, size - 65536)
  local chunk_ok, chunk = pcall(function()
    local f = io.open(path, "r")
    f:seek("set", start)
    local c = f:read(size - start)
    f:close()
    return c
  end)
  if not chunk_ok or not chunk or chunk == "" then
    return nil
  end
  local lines = {}
  for l in chunk:gmatch("[^\n]+") do
    lines[#lines + 1] = l
  end
  for i = #lines, 1, -1 do
    local dec_ok, obj = pcall(vim.json.decode, lines[i])
    if dec_ok and type(obj) == "table" and obj.type == "session_info" then
      local n = type(obj.name) == "string" and obj.name:match("^%s*(.-)%s*$") or ""
      return n ~= "" and n or false
    end
  end
  return nil
end

local function peek_meta(path)
  local name, first_user
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local n = 0
  while n < 40 do
    local line = next_capped_line(f, 4096)
    if line == nil then
      break
    end
    if line ~= false and line ~= "" then
      n = n + 1
      local ok, obj = pcall(vim.json.decode, line)
      if ok and type(obj) == "table" then
        if obj.type == "session" and obj.name then
          name = obj.name
        elseif obj.type == "session_info" then
          -- pi 的命名条目（--name / set_session_name）：头部可见的也认，
          -- 最新为准；空名 = 显式清除
          local n = type(obj.name) == "string" and obj.name:match("^%s*(.-)%s*$") or ""
          name = n ~= "" and n or nil
        elseif obj.type == "message" and obj.message and obj.message.role == "user" then
          local c = obj.message.content
          if type(c) == "string" then
            first_user = c
          elseif type(c) == "table" then
            for _, part in ipairs(c) do
              if type(part) == "table" and part.type == "text" and part.text then
                first_user = part.text
                break
              elseif type(part) == "string" then
                first_user = part
                break
              end
            end
          end
          if first_user then
            break
          end
        end
      end
    end
  end
  f:close()
  if first_user then
    first_user = first_user:gsub("%s+", " "):sub(1, 60)
  end
  -- 尾部的 session_info 是最新的（重命名 append 到末尾）：权威，含显式清除
  local tail = tail_session_info(path)
  if tail ~= nil then
    name = tail ~= false and tail or nil
  end
  return { name = name, preview = first_user }
end

---@return { path: string, label: string, mtime: number }[]
function M.list(cwd)
  local dir = M.session_dir_for(cwd)
  if vim.fn.isdirectory(dir) == 0 then
    return {}
  end
  local files = vim.fn.glob(dir .. "/*.jsonl", false, true)
  local items = {}
  for _, path in ipairs(files) do
    local st = vim.uv.fs_stat(path)
    local mtime = st and st.mtime.sec or 0
    local meta = peek_meta(path) or {}
    local base = vim.fn.fnamemodify(path, ":t")
    local label
    if meta.name and meta.name ~= "" then
      label = meta.name
    elseif meta.preview then
      label = meta.preview
    else
      label = base
    end
    local when = os.date("%Y-%m-%d %H:%M", mtime)
    table.insert(items, {
      path = path,
      mtime = mtime,
      name = meta.name,
      preview = meta.preview,
      label = string.format("%s  ·  %s", when, label),
    })
  end
  table.sort(items, function(a, b)
    return a.mtime > b.mtime
  end)
  return items
end

--- Newest session for cwd, or nil
---@return { path: string, label: string, mtime: number }|nil
function M.latest(cwd)
  local items = M.list(cwd)
  return items[1]
end

local function sanitize_name(name)
  name = tostring(name or ""):gsub("[\r\n]+", " ")
  return (name:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- 读文件末尾最后一条带 id 的 entry(即当前 leaf),用作 session_info 的 parentId。
---@param path string
---@return string|nil
local function last_entry_id(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local size = f:seek("end")
  local start = math.max(0, size - 65536)
  f:seek("set", start)
  local chunk = f:read("*a") or ""
  f:close()
  local lines = {}
  for line in chunk:gmatch("[^\n]+") do
    lines[#lines + 1] = line
  end
  for i = #lines, 1, -1 do
    local ok, obj = pcall(vim.json.decode, lines[i])
    if ok and type(obj) == "table" and obj.type and obj.id then
      return obj.id
    end
  end
  return nil
end

--- 给会话改名。空名字 = 显式清除。
--- 当前正在跑的会话走 RPC(set_session_name),让 pi 自己推进 leaf;
--- 其它会话按 pi 的持久化格式在文件末尾追加一条 session_info。
---@param path string
---@param name string
---@return boolean ok, string|nil err
function M.rename_session(path, name)
  if type(path) ~= "string" or path == "" then
    return false, "no session path"
  end
  name = sanitize_name(name)

  local current
  pcall(function()
    current = require("pi.session").get().session_file
  end)
  local client = require("pi.client")
  if current == path and client.is_running() then
    if name == "" then
      return false, "pi RPC 不支持清空当前会话名(可对非活动会话清空)"
    end
    client.send({ type = "set_session_name", name = name, id = "session-rename" })
    return true
  end

  if vim.fn.filereadable(path) ~= 1 then
    return false, "session file not found"
  end
  math.randomseed(os.time() + (vim.uv.hrtime() % 100000))
  local entry = {
    type = "session_info",
    id = string.format("%08x", math.random(0, 0x7fffffff)),
    parentId = last_entry_id(path),
    timestamp = os.date("!%Y-%m-%dT%H:%M:%S.000Z"),
    name = name,
  }
  local ok, err = pcall(function()
    local f = assert(io.open(path, "a"))
    f:write(vim.json.encode(entry), "\n")
    f:close()
  end)
  if not ok then
    return false, tostring(err)
  end
  return true
end

--- 删除会话文件。当前正在跑的会话拒绝删除(pi 仍持有它)。
---@param path string
---@return boolean ok, string|nil err
function M.delete_session(path)
  if type(path) ~= "string" or path == "" then
    return false, "no session path"
  end
  local current
  pcall(function()
    current = require("pi.session").get().session_file
  end)
  if current == path and require("pi.client").is_running() then
    return false, "当前会话正在运行,先切换或关闭再删除"
  end
  if vim.fn.filereadable(path) ~= 1 then
    return false, "session file not found"
  end
  if vim.fn.delete(path) ~= 0 then
    return false, "delete failed"
  end
  return true
end

--- Load recent user/assistant messages. Giant JSONL lines are skipped so a
--- multi‑MB session cannot freeze the editor. Returns messages, truncated.
function M.load_messages(path)
  local out = {}
  local truncated = false
  if not path or path == "" then
    return out, truncated
  end
  local f = io.open(path, "r")
  if not f then
    return out, truncated
  end
  local cap = 80
  while true do
    local line = next_capped_line(f, 16384)
    if line == nil then
      break
    end
    if line == false then
      truncated = true
    elseif line ~= "" then
      local ok, obj = pcall(vim.json.decode, line)
      if ok and type(obj) == "table" and obj.type == "message" and type(obj.message) == "table" then
        local role = obj.message.role
        if role == "user" or role == "assistant" then
          table.insert(out, { role = role, content = obj.message.content })
          if #out > cap then
            table.remove(out, 1)
            truncated = true
          end
        end
      end
    end
  end
  f:close()
  return out, truncated
end

local HISTORY_CHUNK = 65536
local HISTORY_LINE_CAP = 16384
--- Stop a single page before it walks the whole file. The next scroll continues.
local HISTORY_SCAN_BUDGET = 1024 * 1024

local function decode_message_line(line)
  if type(line) ~= "string" or line == "" or #line > HISTORY_LINE_CAP then
    return nil
  end
  if not line:find('^{%s*"type"%s*:%s*"message"', 1) then
    return nil
  end
  local ok, obj = pcall(vim.json.decode, line)
  if not ok or type(obj) ~= "table" or obj.type ~= "message" or type(obj.message) ~= "table" then
    return nil
  end
  local role = obj.message.role
  if role == "toolResult" then
    -- 历史工具输出: 不单独渲染, 由 render 挂到对应 tool box 的 <C-r> payload
    return {
      role = role,
      toolCallId = obj.message.toolCallId or obj.message.tool_call_id,
      content = obj.message.content,
    }
  end
  if role ~= "user" and role ~= "assistant" then
    return nil
  end
  return { role = role, content = obj.message.content }
end

--- Tail cursor only. Does not read the file.
function M.open_history(path)
  local size = 0
  if path and path ~= "" then
    local f = io.open(path, "rb")
    if f then
      size = f:seek("end") or 0
      f:close()
    end
  end
  return { path = path, cursor = size }
end

--- Read the next older page from the end of the file. Returns messages
--- (oldest→newest) and whether nothing earlier remains.
--- `state.cursor` is the byte offset where the next older page should stop.
function M.history_page(state, n)
  n = n or 6
  if not state or not state.path or (state.cursor or 0) <= 0 then
    return {}, true
  end
  local f = io.open(state.path, "rb")
  if not f then
    state.cursor = 0
    return {}, true
  end
  local found = {}
  local partial = ""
  local pos = state.cursor
  local scanned = 0
  local filled = false
  while #found < n and pos > 0 and scanned < HISTORY_SCAN_BUDGET do
    local start = math.max(0, pos - HISTORY_CHUNK)
    f:seek("set", start)
    local data = f:read(pos - start) or ""
    scanned = scanned + #data
    if partial ~= "" then
      if #data + #partial > HISTORY_LINE_CAP then
        partial = ""
      else
        data = data .. partial
        partial = ""
      end
    end
    local blob_off = start
    local skip = false
    if start > 0 then
      local nl = data:find("\n", 1, true)
      if not nl then
        if #data <= HISTORY_LINE_CAP then
          partial = data
        end
        pos = start
        skip = true
      else
        if nl - 1 <= HISTORY_LINE_CAP then
          partial = data:sub(1, nl - 1)
          if partial:sub(-1) == "\r" then
            partial = partial:sub(1, -2)
          end
        end
        blob_off = start + nl
        data = data:sub(nl + 1)
      end
    end
    if not skip then
      local lines = {}
      local i = 1
      local off = blob_off
      while i <= #data do
        local nl = data:find("\n", i, true)
        local text, next_i, next_off
        if not nl then
          text = data:sub(i)
          next_i = #data + 1
          next_off = blob_off + #data
        else
          text = data:sub(i, nl - 1)
          next_i = nl + 1
          next_off = blob_off + nl
        end
        if text:sub(-1) == "\r" then
          text = text:sub(1, -2)
        end
        if text ~= "" then
          lines[#lines + 1] = { off = off, text = text }
        end
        i = next_i
        off = next_off
      end
      for li = #lines, 1, -1 do
        local msg = decode_message_line(lines[li].text)
        if msg then
          found[#found + 1] = { off = lines[li].off, msg = msg }
          if #found >= n then
            state.cursor = lines[li].off
            filled = true
            break
          end
        end
      end
      if not filled then
        pos = start
      end
    end
  end
  f:close()
  if not filled then
    if pos <= 0 and partial ~= "" and #found < n then
      local msg = decode_message_line(partial)
      if msg then
        found[#found + 1] = { off = 0, msg = msg }
      end
    end
    state.cursor = pos > 0 and pos or 0
  end
  local msgs = {}
  for i = #found, 1, -1 do
    msgs[#msgs + 1] = found[i].msg
  end
  return msgs, state.cursor <= 0
end

--- Open one session: paint from disk first (don't wait on RPC), then switch
--- the agent context.
---@param choice { path: string }
function M.open(choice)
  if not choice or type(choice.path) ~= "string" then
    return
  end
  local hist = M.open_history(choice.path)
  local msgs, exhausted = M.history_page(hist)
  require("pi.ui").open()
  local footer = exhausted and "· resumed session" or "· 往上滚查看更早"
  require("pi.render").hydrate(require("pi.ui").chat_buf(), msgs, {
    footer = footer,
    history = exhausted and nil or hist,
  })
  vim.notify(string.format("pi: loaded %d message(s)", #msgs), vim.log.levels.INFO)
  require("pi.runtime").switch_session(choice.path, { skip_hydrate = true })
  require("pi.ui").focus_chat()
  pcall(vim.cmd, "stopinsert")
end

function M.pick(opts)
  opts = opts or {}
  local cwd = opts.cwd or vim.fn.getcwd()
  local items = M.list(cwd)
  local dir = M.session_dir_for(cwd)

  -- Pi floats sit above telescope/ui.select — close first or picker looks like "nothing"
  pcall(function()
    require("pi.ui").close()
  end)

  if #items == 0 then
    vim.notify(
      string.format("pi: no sessions for cwd\n%s\nlooked in:\n%s", cwd, dir),
      vim.log.levels.WARN
    )
    return
  end

  vim.notify(string.format("pi: %d session(s) · %s", #items, vim.fn.fnamemodify(cwd, ":~")), vim.log.levels.INFO)

  -- schedule so float close paints before select opens
  vim.schedule(function()
    vim.ui.select(items, {
      prompt = "pi sessions · " .. vim.fn.fnamemodify(cwd, ":~"),
      format_item = function(it)
        return it.label
      end,
    }, function(choice)
      M.open(choice)
    end)
  end)
end

--- 改名入口:输入新名字 → 落地 → on_done。
---@param item table
---@param on_done fun()|nil
local function rename_prompt(item, on_done)
  vim.ui.input({ prompt = "rename session: ", default = item.name or "" }, function(new)
    if new == nil then
      return
    end
    local ok, err = M.rename_session(item.path, new)
    if not ok then
      vim.notify("pi: rename failed: " .. tostring(err), vim.log.levels.WARN)
      return
    end
    vim.notify("pi: renamed session", vim.log.levels.INFO)
    if on_done then
      on_done()
    end
  end)
end

local function no_sessions(cwd)
  vim.notify(
    string.format("pi: no sessions for cwd\n%s\nlooked in:\n%s", cwd, M.session_dir_for(cwd)),
    vim.log.levels.WARN
  )
end

--- 删除入口:确认 → 删文件 → on_done。
---@param item table
---@param on_done fun()|nil
local function delete_prompt(item, on_done)
  local ok = vim.fn.confirm(
    "Delete session?\n" .. tostring(item.label),
    "&Yes\n&No",
    2
  )
  if ok ~= 1 then
    return
  end
  local dok, derr = M.delete_session(item.path)
  if not dok then
    vim.notify("pi: delete failed: " .. tostring(derr), vim.log.levels.WARN)
    return
  end
  vim.notify("pi: session deleted", vim.log.levels.INFO)
  if on_done then
    on_done()
  end
end

--- telescope picker:模糊搜索 + <CR> 打开 + 普通模式 r 改名(先 Esc 退出输入)。
---@return boolean handled
local function browse_telescope(cwd, items)
  local ok_p, pickers = pcall(require, "telescope.pickers")
  if not ok_p then
    return false
  end
  local ok_f, finders = pcall(require, "telescope.finders")
  local ok_a, actions = pcall(require, "telescope.actions")
  local ok_s, action_state = pcall(require, "telescope.actions.state")
  local ok_c, conf = pcall(require, "telescope.config")
  if not (ok_f and ok_a and ok_s and ok_c) then
    return false
  end

  local topts = {}
  pcall(function()
    topts = require("telescope.themes").get_dropdown({})
  end)

  local function open_picker(list)
    pickers
      .new(topts, {
        prompt_title = "pi sessions · <C-r> rename · <C-d> delete · <CR> open",
        finder = finders.new_table({
          results = list,
          entry_maker = function(it)
            return {
              value = it,
              display = it.label,
              ordinal = (it.name or "") .. "  " .. (it.preview or "") .. "  " .. it.label,
            }
          end,
        }),
        sorter = conf.values.generic_sorter({}),
        attach_mappings = function(prompt_bufnr, map)
          local function selected()
            local sel = action_state.get_selected_entry()
            return sel and sel.value or nil
          end
          -- 改名/删除成功后刷新:关掉当前 picker,用新数据重开(取消时不关,保持列表)。
          local function refresh_list(delay)
            vim.defer_fn(function()
              local fresh = M.list(cwd)
              pcall(actions.close, prompt_bufnr)
              if #fresh > 0 then
                vim.defer_fn(function()
                  open_picker(fresh)
                end, 30)
              else
                no_sessions(cwd)
              end
            end, delay or 100)
          end
          local function do_rename()
            local it = selected()
            if not it then
              return
            end
            -- 不关闭 picker:浮窗保持打开,输入提示显示在底部;取消则列表仍在。
            vim.schedule(function()
              rename_prompt(it, function()
                refresh_list(220) -- 活动会话改名经 RPC,落盘稍有延迟
              end)
            end)
          end
          local function do_delete()
            local it = selected()
            if not it then
              return
            end
            vim.schedule(function()
              delete_prompt(it, function()
                refresh_list(50)
              end)
            end)
          end

          actions.select_default:replace(function()
            local sel = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if sel then
              M.open(sel.value)
            end
          end)
          -- rename: 普通 r / 插入 <C-r>(会覆盖 telescope 的 <C-r><C-w> 前缀) / <M-r>
          map("n", "r", do_rename)
          map("i", "<C-r>", do_rename)
          map("i", "<M-r>", do_rename)
          -- delete: 普通 d / 插入 <C-d>(本 picker 无 preview,不冲突) / <M-d>
          map("n", "d", do_delete)
          map("i", "<C-d>", do_delete)
          map("i", "<M-d>", do_delete)
          return true
        end,
      })
      :find()
  end

  open_picker(items)
  return true
end

--- 自带浮窗兜底(无 telescope):<CR> 打开、r 改名、R 刷新、q 关闭。
local function browse_float(cwd, items)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "pi-sessions"
  vim.bo[buf].modifiable = false
  local win

  local function render()
    local lines = {}
    for i, it in ipairs(items) do
      lines[i] = string.format("%2d  %s", i, it.label)
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
  end

  local function close()
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end

  local function cursor_line()
    if not (win and vim.api.nvim_win_is_valid(win)) then
      return 1
    end
    return vim.api.nvim_win_get_cursor(win)[1]
  end

  local function current()
    return items[cursor_line()]
  end

  local function refresh(line)
    items = M.list(cwd)
    if #items == 0 then
      close()
      vim.notify("pi: no sessions", vim.log.levels.WARN)
      return
    end
    render()
    line = math.max(1, math.min(line or cursor_line(), #items))
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_set_cursor, win, { line, 0 })
    end
  end

  render()
  local w = math.max(40, math.min(110, vim.o.columns - 16))
  local h = math.max(3, math.min(#items, vim.o.lines - 8))
  win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = "rounded",
    title = " pi sessions · <CR> open · r rename · d delete · R refresh · q close ",
    title_pos = "center",
  })

  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end

  map("<CR>", function()
    local it = current()
    if not it then
      return
    end
    close()
    M.open(it)
  end, "pi: open session")

  map("r", function()
    local it = current()
    if not it then
      return
    end
    local line = cursor_line()
    rename_prompt(it, function()
      -- Live session rename goes through RPC → the append lands slightly later.
      vim.defer_fn(function()
        if win and vim.api.nvim_win_is_valid(win) then
          refresh(line)
        end
      end, 200)
    end)
  end, "pi: rename session")

  map("d", function()
    local it = current()
    if not it then
      return
    end
    local line = cursor_line()
    delete_prompt(it, function()
      if win and vim.api.nvim_win_is_valid(win) then
        refresh(line)
      end
    end)
  end, "pi: delete session")

  map("R", function()
    refresh(cursor_line())
  end, "pi: refresh sessions")

  map("q", close, "pi: close sessions")
  map("<Esc>", close, "pi: close sessions")
end

--- 打开会话列表。有 telescope 优先用 telescope(模糊搜索 + r 改名),
--- 没有则用自带浮窗。
---@param opts { cwd?: string }|nil
function M.browse(opts)
  opts = opts or {}
  local cwd = opts.cwd or vim.fn.getcwd()
  local items = M.list(cwd)

  pcall(function()
    require("pi.ui").close()
  end)

  if #items == 0 then
    no_sessions(cwd)
    return
  end

  if not browse_telescope(cwd, items) then
    browse_float(cwd, items)
  end
end

return M
