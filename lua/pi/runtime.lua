local M = {}

local function extension_path()
  return require("pi.config").root() .. "/extensions/nvim_host_tools.ts"
end

local function subagent_bridge_path()
  return require("pi.config").root() .. "/extensions/nvim_subagent_bridge.ts"
end

--- Soft preference only: pi has no tool-priority API. Excluding disk edit/write
--- steers mutations through nvim_* so Accept/Reject still works.
local DEFAULT_EXCLUDE = "edit,write"

local resume_scheduled = false
local hydrate_opts ---@type table|nil
local pending_hydrate_path ---@type string|nil
local skip_switch_hydrate = false
local HYDRATE_ID = "hydrate-msgs"
local ready_notified = false
local bootstrap_done = false
--- After interrupt: re-send abort if turn starts in this window (ns, vim.uv.hrtime).
local abort_guard_until = 0
local abort_seq = 0
local hard_kill_armed = false
local ABORT_CHECK_ID = "abort-check"

--- 看门狗:上次收到 RPC 事件的时间(ns) + 当前在跑的工具数。
--- 用于识别"进程还活着但 turn 永远不结束"的卡死(例如缺失 agent_end)。
local last_event_at = 0
local pending_tools = 0
local watchdog_timer ---@type uv.uv_timer_t|nil

--- Active RPC client (primary slot when multi-slot; else singleton).
function M.rpc_client()
  local ok, slots = pcall(require, "pi.slots")
  if ok and slots.primary_client then
    local c = slots.primary_client()
    if c then
      return c
    end
  end
  return require("pi.client")
end

local function send_abort_rpc()
  local client = M.rpc_client()
  if not client.is_running() then
    return false
  end
  client.send({ type = "abort" })
  pcall(function()
    client.send({ type = "abort_bash" })
  end)
  return true
end

local function force_stop_rpc(reason)
  hard_kill_armed = false
  abort_guard_until = 0
  local client = M.rpc_client()
  if client.is_running() then
    client.stop()
  end
  require("pi.session").set_status("idle")
  pcall(function()
    require("pi.statusline").stop()
  end)
  vim.notify("pi: force-stopped RPC (" .. (reason or "interrupt") .. ")", vim.log.levels.WARN)
end

local function watchdog_close()
  if not watchdog_timer then
    return
  end
  if not watchdog_timer:is_closing() then
    watchdog_timer:stop()
    watchdog_timer:close()
  end
  watchdog_timer = nil
end

--- 无 RPC 事件超时 → 判定卡死:停 spinner、置 idle、提示(不自动杀进程)。
local function watchdog_mark_stale(idle_sec)
  watchdog_close()
  pending_tools = 0
  pcall(function()
    require("pi.session").set_status("idle")
  end)
  pcall(function()
    require("pi.statusline").stop()
  end)
  pcall(function()
    require("pi.slots").sync_primary_status()
  end)
  vim.schedule(function()
    vim.notify(
      string.format("pi: %ds 无 agent 活动,判定已卡住(已停止 Working;:PiStop 可重启)", idle_sec),
      vim.log.levels.WARN
    )
  end)
end

--- Arm/reset the inactivity watchdog. Call on turn start; every event refreshes
--- last_event_at so a live stream never trips it.
local function watchdog_arm()
  last_event_at = vim.uv.hrtime()
  local seconds = tonumber(require("pi.config").opts.watchdog_seconds) or 120
  if seconds <= 0 then
    watchdog_close()
    return
  end
  if watchdog_timer then
    return
  end
  watchdog_timer = vim.uv.new_timer()
  watchdog_timer:start(5000, 5000, vim.schedule_wrap(function()
    local status
    pcall(function()
      status = require("pi.session").get().status
    end)
    if status ~= "streaming" and status ~= "compacting" then
      watchdog_close()
      return
    end
    -- 工具在跑(bash 等可能长时间静默):不判卡死,避免误报。
    if pending_tools > 0 then
      return
    end
    local idle_ns = vim.uv.hrtime() - last_event_at
    if idle_ns >= seconds * 1e9 then
      watchdog_mark_stale(math.floor(idle_ns / 1e9))
    end
  end))
end

--- RPC 进程退出(正常或被杀)时的兜底清理,避免 Working 永远不停。
---@param client table 退出的 client 实例
---@param code integer|nil 退出码
---@param intentional boolean|nil 是否为主动 stop()
function M._on_client_exit(client, code, intentional)
  local is_primary = false
  pcall(function()
    is_primary = (M.rpc_client() == client)
  end)
  if not is_primary then
    if not intentional then
      vim.schedule(function()
        vim.notify("pi: slot agent exited (code " .. tostring(code) .. ")", vim.log.levels.WARN)
      end)
    end
    return
  end
  watchdog_close()
  pending_tools = 0
  pcall(function()
    local session = require("pi.session")
    if session.get().status ~= "idle" then
      session.set_status("idle")
    end
  end)
  pcall(function()
    require("pi.statusline").stop()
  end)
  pcall(function()
    require("pi.slots").sync_primary_status()
  end)
  if not intentional then
    vim.schedule(function()
      vim.notify(
        "pi: agent 进程已退出 (code " .. tostring(code) .. "),已停止 Working",
        vim.log.levels.WARN
      )
    end)
  end
end

local function apply_hydrate(data, opts)
  opts = opts or {}
  local render = require("pi.render")
  local messages = render.normalize_messages(data or {})
  local chat = require("pi.ui").chat_buf()
  local n = render.hydrate(chat, messages, opts)
  pcall(function()
    require("pi.ui").refresh_title()
  end)
  if n > 0 then
    vim.notify(string.format("pi: loaded %d message(s)", n), vim.log.levels.INFO)
  else
    vim.notify("pi: session switched but no messages to show", vim.log.levels.WARN)
  end
  return n
end

--- Prefer disk jsonl (reliable); RPC get_messages is fallback for huge/partial cases
local function hydrate_from_path(path, opts)
  if not path or path == "" then
    return false
  end
  local sessions = require("pi.sessions")
  local hist = sessions.open_history(path)
  local msgs, exhausted = sessions.history_page(hist)
  if #msgs == 0 then
    return false
  end
  local footer
  if exhausted then
    footer = (opts and opts.footer) or "· resumed session"
  else
    footer = "· 往上滚查看更早"
  end
  opts = vim.tbl_extend("force", opts or {}, {
    history = exhausted and nil or hist,
    footer = footer,
  })
  apply_hydrate({ messages = msgs }, opts)
  return true
end

local log = require("pi.log")

local function trunc(s, n)
  s = tostring(s)
  if #s > n then
    return s:sub(1, n) .. "…"
  end
  return s
end

--- Method-shaped fallback for an extension_ui_request we cannot answer.
local function fallback_value(method, message)
  message = tostring(message):gsub("[\r\n]+", " ")
  if #message > 300 then
    message = message:sub(1, 300)
  end
  if method == "confirm" then
    return { confirmed = false }
  end
  if method == "select" then
    return { cancelled = true }
  end
  return { value = "error:pi.nvim: " .. message }
end

--- 把所选模型写入 pi 全局默认 settings.json，供后续新起的 pi 进程使用
--- （annotate、pi.nvim 新会话等）。路径遵循 $PI_CODING_AGENT_DIR，默认 ~/.pi/agent。
local function persist_default_model(provider, id)
  if not (provider and id) then
    return false
  end
  local dir = vim.env.PI_CODING_AGENT_DIR
  if not dir or dir == "" then
    dir = vim.fn.expand("~/.pi/agent")
  end
  local path = dir .. "/settings.json"
  local settings = {}
  if vim.fn.filereadable(path) == 1 then
    local ok, decoded = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"))
    if ok and type(decoded) == "table" then
      settings = decoded
    end
  end
  settings.defaultProvider = provider
  settings.defaultModel = id
  return (pcall(vim.fn.writefile, { vim.json.encode(settings) }, path))
end

local function on_event(ev)
  -- 看门狗:任何事件都刷新"最近活动",并跟踪在跑的工具数。
  last_event_at = vim.uv.hrtime()
  if ev.type == "tool_execution_start" then
    pending_tools = pending_tools + 1
  elseif ev.type == "tool_execution_end" then
    pending_tools = math.max(0, pending_tools - 1)
  elseif ev.type == "agent_start" or ev.type == "turn_start" then
    watchdog_arm()
  elseif ev.type == "agent_end" or ev.type == "agent_settled" then
    pending_tools = 0
    watchdog_close()
  end

  -- Cover pi race: abort before Agent.activeRun exists returns success, then
  -- the turn still starts. Re-abort immediately if activity resumes in the
  -- guard window after interrupt. If tokens still stream, hard-kill the job.
  if hard_kill_armed or (abort_guard_until > 0 and vim.uv.hrtime() < abort_guard_until) then
    if ev.type == "agent_start" or ev.type == "turn_start" then
      send_abort_rpc()
    elseif ev.type == "message_update" and hard_kill_armed then
      force_stop_rpc("still streaming")
      return
    elseif ev.type == "agent_end" or ev.type == "agent_settled" then
      hard_kill_armed = false
    end
  elseif abort_guard_until > 0 then
    abort_guard_until = 0
  end

  if ev.type == "response" and ev.id == ABORT_CHECK_ID then
    local streaming = ev.success and ev.data and ev.data.isStreaming
    if hard_kill_armed and streaming then
      force_stop_rpc("still busy")
    elseif hard_kill_armed and not streaming then
      hard_kill_armed = false
    end
    return
  end

  pcall(function()
    require("pi.session").on_event(ev)
  end)
  pcall(function()
    require("pi.events").fire(ev)
  end)
  pcall(function()
    require("pi.ui").on_event(ev)
  end)

  if ev.type == "extension_ui_request" then
    log.write("extension_ui_request id=%s method=%s title=%s placeholder=%s",
      ev.id, ev.method, ev.title, trunc(ev.placeholder, 200))
    local ok, handled = pcall(function()
      if require("pi.approve").handle(ev) then
        return "approve"
      end
      return require("pi.host_tools").handle_ui_request(ev)
    end)
    if ok then
      if handled == "approve" then
        -- approve already answered the request (sync or scheduled); never double-send
        log.write("respond id=%s by=approve", ev.id)
        return
      end
      if not handled then
        local fields = fallback_value(ev.method, "unhandled request")
        handled = { type = "extension_ui_response", id = ev.id }
        for k, v in pairs(fields) do
          handled[k] = v
        end
      end
    else
      log.write("extension_ui_request FAILED id=%s: %s", ev.id, handled)
      local fields = fallback_value(ev.method, tostring(handled))
      handled = { type = "extension_ui_response", id = ev.id }
      for k, v in pairs(fields) do
        handled[k] = v
      end
    end
    local sok, serr = pcall(function()
      M.rpc_client().send(handled)
      require("pi.review").auto_show()
    end)
    if not sok then
      log.write("respond FAILED id=%s: %s", ev.id, serr)
      return
    end
    log.write("respond id=%s value_len=%d", ev.id,
      #(tostring(handled.value or vim.inspect(handled))))
    return
  end

  if ev.type == "response" and ev.success and (ev.command == "cycle_model" or ev.command == "cycle_thinking_level") then
    pcall(function()
      local render = require("pi.render")
      local chat = require("pi.ui").chat_buf()
      render.append(chat, string.format("· %s → %s", ev.command, vim.inspect(ev.data):gsub("%s+", " "):sub(1, 120)))
      require("pi.ui").refresh_title()
    end)
  end

  if ev.type == "response" and ev.command == "set_model" then
    if ev.success then
      local dm = ev.data or {}
      local mm = dm.model or dm
      local provider = mm.provider or dm.provider
      local id = mm.id or dm.id
      local m = mm
      local label = (m.provider and m.id) and (m.provider .. "/" .. m.id) or vim.inspect(m):sub(1, 80)
      -- 选中即设为 pi 全局默认（只在 set_model 真正成功后落盘，避免存了没授权的模型）
      local persisted = false
      if provider and id and require("pi.config").opts.persist_model_default ~= false then
        persisted = persist_default_model(provider, id)
      end
      vim.schedule(function()
        vim.notify("pi: model → " .. label .. (persisted and "（已设为默认）" or ""), vim.log.levels.INFO)
        pcall(function()
          require("pi.ui").refresh_title()
        end)
      end)
    else
      vim.schedule(function()
        vim.notify("pi: set_model failed: " .. tostring(ev.error or "?"), vim.log.levels.ERROR)
      end)
    end
  end

  if ev.type == "response" and ev.command == "set_thinking_level" then
    if ev.success then
      local level = ev.data and (ev.data.level or ev.data) or "?"
      vim.schedule(function()
        vim.notify("pi: thinking → " .. tostring(level), vim.log.levels.INFO)
        pcall(function()
          require("pi.ui").refresh_title()
        end)
      end)
    else
      vim.schedule(function()
        vim.notify("pi: set_thinking_level failed: " .. tostring(ev.error or "?"), vim.log.levels.ERROR)
      end)
    end
  end

  -- Async hydrate via RPC (fallback only)
  if ev.type == "response" and ev.id == HYDRATE_ID then
    local opts = hydrate_opts or { footer = "· resumed session" }
    hydrate_opts = nil
    if ev.success then
      vim.schedule(function()
        apply_hydrate(ev.data, opts)
      end)
    else
      vim.schedule(function()
        vim.notify("pi: hydrate failed: " .. tostring(ev.error or "unknown"), vim.log.levels.WARN)
      end)
    end
    return
  end

  if ev.type == "response" and ev.command == "switch_session" then
    local path = pending_hydrate_path
    local skip = skip_switch_hydrate
    pending_hydrate_path = nil
    skip_switch_hydrate = false
    if not ev.success or (ev.data and ev.data.cancelled) then
      vim.schedule(function()
        vim.notify("pi: switch_session failed: " .. tostring(ev.error or "cancelled"), vim.log.levels.WARN)
      end)
      return
    end
    vim.schedule(function()
      require("pi.slash").invalidate()
      -- Disk paint already happened; get_messages would decode the whole
      -- session on the main thread and lock input.
      if skip then
        M.refresh_state()
        pcall(function()
          require("pi.ui").focus_chat()
        end)
        return
      end
      local opts = { footer = "· resumed session" }
      if path then
        hydrate_from_path(path, opts)
        M.refresh_state()
        return
      end
      M.hydrate_chat(opts)
      M.refresh_state()
    end)
  end

  if ev.type == "response" and ev.command == "get_state" and ev.success and ev.data then
    require("pi.session").apply_state(ev.data)
    pcall(function()
      require("pi.ui").refresh_title()
    end)
    if not ready_notified then
      ready_notified = true
      local key = require("pi.config").opts.summon_key or "<C-Space>"
      vim.schedule(function()
        vim.notify(string.format("pi ready · %s", key), vim.log.levels.INFO)
      end)
    end
  end

  if ev.type == "response" and ev.command == "set_session_name" and ev.success then
    pcall(function()
      M.refresh_state()
    end)
  end

  if ev.type == "response" and ev.command == "export_html" and ev.success then
    local path = ev.data and ev.data.path
    vim.notify("pi: exported HTML" .. (path and (": " .. path) or ""), vim.log.levels.INFO)
  end

  if ev.type == "response" and ev.command == "compact" then
    vim.schedule(function()
      if not ev.success then
        vim.notify("pi: compact failed: " .. tostring(ev.error or "?"), vim.log.levels.ERROR)
        return
      end
      local d = ev.data or {}
      local before = d.tokensBefore
      local after = d.estimatedTokensAfter
      local msg
      if before and after then
        msg = string.format("pi: compacted %s → %s tokens", tostring(before), tostring(after))
      else
        msg = "pi: compacted"
      end
      vim.notify(msg, vim.log.levels.INFO)
    end)
  end

  if ev.type == "response" and ev.command == "set_auto_compaction" then
    vim.schedule(function()
      if ev.success then
        vim.notify(
          "pi: auto-compaction → " .. (require("pi.session").get().auto_compaction and "on" or "off"),
          vim.log.levels.INFO
        )
        pcall(function()
          require("pi.ui").refresh_title()
        end)
      else
        vim.notify("pi: set_auto_compaction failed: " .. tostring(ev.error or "?"), vim.log.levels.ERROR)
      end
    end)
  end

  if ev.type == "compaction_end" then
    vim.schedule(function()
      local chat = require("pi.ui").chat_buf()
      local render = require("pi.render")
      if ev.aborted then
        vim.notify("pi: compaction aborted", vim.log.levels.WARN)
        render.append(chat, "· compaction aborted")
        return
      end
      if not ev.result then
        local err = ev.errorMessage or "compaction failed"
        vim.notify("pi: " .. tostring(err), vim.log.levels.WARN)
        render.append(chat, "· compaction failed")
        return
      end
      local r = ev.result
      local before = r.tokensBefore
      local after = r.estimatedTokensAfter
      local line
      if before and after then
        local function fmt(n)
          if type(n) ~= "number" then
            return "?"
          end
          if n >= 1000 then
            return string.format("%.0fk", n / 1000)
          end
          return tostring(n)
        end
        line = string.format("· compacted %s → %s", fmt(before), fmt(after))
      else
        line = "· compacted"
      end
      if ev.reason and ev.reason ~= "manual" then
        line = line .. " (" .. tostring(ev.reason) .. ")"
      end
      render.append(chat, line)
    end)
  end
end

--- Append user-configured `-e` sources (whitelist; discovery still off).
local function append_extra_extensions(cmd)
  local list = require("pi.config").opts.extensions
  if type(list) ~= "table" then
    return
  end
  for _, src in ipairs(list) do
    if type(src) == "string" and src ~= "" then
      -- Paths get ~ expanded; npm:/git: specs pass through unchanged.
      local resolved = src
      if not src:match("^[%w_+-]+@") and not src:match("^npm:") and not src:match("^git:") then
        resolved = vim.fn.expand(src)
      end
      vim.list_extend(cmd, { "-e", resolved })
    end
  end
end

local function build_cmd(opts)
  opts = opts or {}
  local config = require("pi.config")
  local exe = config.opts.executable or "pi"
  local ext = extension_path()
  local mode = opts.mode or config.opts.mode or "auto"
  local cmd = {
    exe,
    "--mode",
    "rpc",
    "--no-extensions",
  }
  if mode == "chat" then
    table.insert(cmd, "--no-tools")
  else
    -- Builtins (bash/read/grep/…) on; host extension registers nvim_*.
    -- No --tools allowlist (that would hide builtins). Optional exclude list
    -- is the only “prefer nvim for edits” knob pi exposes.
    vim.list_extend(cmd, { "-e", ext })
    -- User extensions (e.g. pi-subagents) first; bridge last so it can
    -- re-activate `subagent` after pi-subagents' lazy loader hides it.
    append_extra_extensions(cmd)
    if config.opts.subagent_windows ~= false then
      vim.list_extend(cmd, { "-e", subagent_bridge_path() })
    end
    local exclude = config.opts.tools_exclude
    if exclude == nil then
      exclude = DEFAULT_EXCLUDE
    end
    if type(exclude) == "table" then
      exclude = table.concat(exclude, ",")
    end
    if type(exclude) == "string" and exclude ~= "" then
      vim.list_extend(cmd, { "--exclude-tools", exclude })
    end
  end
  if opts.no_session then
    table.insert(cmd, "--no-session")
  end
  return cmd
end

--- Attach full runtime event handler (primary slot / default client).
function M.bind_events(client)
  client = client or require("pi.client")
  client.set_on_event(on_event)
end

--- Start an isolated client job (satellite slots).
function M.start_job(client, opts)
  opts = opts or {}
  if client.is_running() then
    return client.job_id
  end
  local cwd = opts.cwd or vim.fn.getcwd()
  local cmd = opts.cmd or build_cmd(opts)
  client.start({
    cmd = cmd,
    cwd = cwd,
    on_event = opts.on_event,
    on_exit = function(code, intentional)
      M._on_client_exit(client, code, intentional)
    end,
  })
  if opts.on_event then
    client.set_on_event(opts.on_event)
  end
  return client.job_id
end

--- Fire-and-forget get_messages → paint chat (never blocks UI)
function M.hydrate_chat(opts)
  opts = opts or {}
  local client = require("pi.client")
  if not client.is_running() then
    return
  end
  hydrate_opts = opts
  client.send({ type = "get_messages", id = HYDRATE_ID })
end

--- Resolve session jsonl path for reflow (disk first — get_messages can stall).
---@param client table|nil
---@param opts { session_file?: string }|nil
---@return string|nil
local function reflow_session_path(client, opts)
  opts = opts or {}
  if type(opts.session_file) == "string" and opts.session_file ~= "" then
    return opts.session_file
  end
  local singleton = require("pi.client")
  -- Default slot: session module is already kept in sync (avoid extra RPC).
  if not client or client == singleton then
    local path
    pcall(function()
      path = require("pi.session").get().session_file
    end)
    if type(path) == "string" and path ~= "" then
      return path
    end
  end
  if not client or not client.is_running or not client.is_running() or not client.request then
    return nil
  end
  local resp = select(1, client.request({ type = "get_state", id = "reflow-state" }, 4000))
  if resp and resp.success and type(resp.data) == "table" then
    local p = resp.data.sessionFile or resp.data.session_file
    if type(p) == "string" and p ~= "" then
      return p
    end
  end
  return nil
end

--- Re-paint `buf` from session messages at the current window width
--- (hard-wrapped bubbles do not reflow on float resize alone).
--- Order: in-memory transcript → disk session file → RPC get_messages.
---@param buf integer
---@param opts { client?: table, quiet?: boolean, footer?: string|false, win?: integer, session_file?: string }|nil
---@return boolean
function M.reflow_buf(buf, opts)
  opts = opts or {}
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  local render = require("pi.render")
  local footer = opts.footer
  if footer == nil then
    footer = "·"
  end
  -- Fast path: messages already painted into this buffer (live chat).
  if render.reflow(buf, { win = opts.win, footer = footer }) then
    return true
  end
  local client = opts.client or M.rpc_client()
  local messages = {}
  local path = reflow_session_path(client, opts)
  if path then
    local loaded = select(1, require("pi.sessions").load_messages(path))
    if type(loaded) == "table" and #loaded > 0 then
      messages = loaded
    end
  end
  if #messages == 0 and client and client.is_running and client.is_running() and client.request then
    local resp, err = client.request({ type = "get_messages", id = "reflow-msgs" }, 12000)
    if not resp or not resp.success then
      if not opts.quiet then
        vim.notify("pi: reflow failed: " .. tostring(err or (resp and resp.error) or "?"), vim.log.levels.WARN)
      end
      pcall(render.repaint, buf)
      return false
    end
    messages = render.normalize_messages(resp.data or {})
  end
  if #messages == 0 then
    pcall(render.repaint, buf)
    return false
  end
  return render.reflow(buf, { win = opts.win, footer = footer, messages = messages })
end

--- Fork the current session into a new side slot at its current leaf ("btw"-style
--- side chain). The main session file is never written: the side RPC opens it
--- read-only, then `clone` branches it into a separate session file.
--- 跑完用 <leader>a> 切回主 slot,或 <leader>a_ 关掉侧链。
---@return table|nil slot
function M.branch_slot()
  local slots = require("pi.slots")
  local session = require("pi.session")
  local client = M.rpc_client()
  if not client.is_running() then
    M.ensure_started()
    client = M.rpc_client()
  end
  if not client.is_running() then
    vim.notify("pi: RPC 未就绪,无法开侧链", vim.log.levels.WARN)
    return nil
  end
  if session.get().status ~= "idle" then
    vim.notify("pi: 当前回合还在跑,等结束再开侧链", vim.log.levels.WARN)
    return nil
  end

  -- Resolve the main session file (must be persisted).
  local path
  pcall(function()
    path = session.get().session_file
  end)
  if type(path) ~= "string" or path == "" then
    local resp = select(1, client.request({ type = "get_state", id = "branch-state" }, 4000))
    if resp and resp.success and type(resp.data) == "table" then
      path = resp.data.sessionFile or resp.data.session_file
    end
  end
  if type(path) ~= "string" or path == "" or vim.fn.filereadable(path) ~= 1 then
    vim.notify("pi: 当前会话还没落盘,先发一条消息再开侧链", vim.log.levels.WARN)
    return nil
  end

  local slot, err = slots.create()
  if not slot then
    vim.notify("pi: 开侧链失败: " .. tostring(err), vim.log.levels.WARN)
    return nil
  end
  local side = slot.client
  local function fail(msg)
    vim.notify("pi: 侧链 fork 失败: " .. tostring(msg), vim.log.levels.WARN)
    pcall(function()
      slots.close(slot.id)
    end)
    return nil
  end

  -- Open the main session on the side process (read-only), then fork at the
  -- current leaf into a separate session file.
  local r1 = select(1, side.request({ type = "switch_session", sessionPath = path, id = "side-switch" }, 10000))
  if not r1 or not r1.success then
    return fail((r1 and r1.error) or "switch_session timeout")
  end
  local r2 = select(1, side.request({ type = "clone", id = "side-clone" }, 10000))
  if not r2 or not r2.success then
    return fail((r2 and r2.error) or "clone timeout")
  end

  -- The side is now on a branched session file; find it so we can paint it.
  local forked_path
  local rs = select(1, side.request({ type = "get_state", id = "side-state" }, 4000))
  if rs and rs.success and type(rs.data) == "table" then
    forked_path = rs.data.sessionFile or rs.data.session_file
  end

  pcall(function()
    slots.focus_by_id(slot.id)
  end)
  vim.schedule(function()
    pcall(function()
      M.reflow_buf(slot.chat_buf, { client = side, session_file = forked_path, footer = "· 侧链 fork" })
    end)
  end)
  vim.notify(
    "pi: 已从当前会话分叉出侧链 slot #" .. tostring(slot.id) .. "(<leader>a> 切回,<leader>a_ 关闭)",
    vim.log.levels.INFO
  )
  return slot
end

local function schedule_resume(cwd)
  if resume_scheduled then
    return
  end
  local config = require("pi.config")
  if config.opts.resume_last == false then
    return
  end
  resume_scheduled = true
  vim.defer_fn(function()
    resume_scheduled = false
    if not require("pi.client").is_running() then
      return
    end
    local latest = require("pi.sessions").latest(cwd)
    if not latest then
      return
    end
    -- UI immediately from the tail of the file. switch_session must not
    -- paint again, and must not fall through to get_messages.
    hydrate_from_path(latest.path, { footer = "· resumed session" })
    local cur = require("pi.session").get().session_file
    if cur and cur == latest.path then
      return
    end
    M.switch_session(latest.path, { skip_hydrate = true })
  end, 200)
end

function M.ensure_started(opts)
  opts = opts or {}
  pcall(function()
    require("pi.slots").ensure_default()
  end)
  -- Always target the primary slot's client (may be a satellite job).
  local client = M.rpc_client()
  if client.is_running() then
    return
  end
  local primary = nil
  pcall(function()
    primary = require("pi.slots").primary()
  end)
  -- Satellite primary: restart that job (do not confuse with singleton).
  if primary and not primary.is_default then
    pcall(function()
      require("pi.slots").ensure_primary_job()
    end)
    return
  end
  local cwd = opts.cwd or vim.fn.getcwd()
  local cmd = opts.cmd or build_cmd(opts)
  client.start({
    cmd = cmd,
    cwd = cwd,
    on_event = on_event,
    on_exit = function(code, intentional)
      M._on_client_exit(client, code, intentional)
    end,
  })
  client.set_on_event(on_event)
  vim.defer_fn(function()
    M.refresh_state()
  end, 100)
  if not opts.no_resume then
    schedule_resume(cwd)
  elseif opts.resume_path and opts.resume_path ~= "" then
    vim.defer_fn(function()
      if M.rpc_client().is_running() then
        M.switch_session(opts.resume_path)
      end
    end, 200)
  end
end

--- Start RPC without opening UI (M1 bootstrap). Safe to call repeatedly.
function M.bootstrap()
  if bootstrap_done and require("pi.client").is_running() then
    return
  end
  bootstrap_done = true
  pcall(function()
    require("pi.slots").ensure_default()
  end)
  M.ensure_started()
end

function M.refresh_state()
  local client = M.rpc_client()
  if not client.is_running() then
    return
  end
  client.send({ type = "get_state", id = "get-state" })
end

function M.prompt(message, opts)
  opts = opts or {}
  M.ensure_started()
  pcall(function()
    require("pi.slots").ensure_primary_job()
  end)
  local client = M.rpc_client()
  if not client.is_running() then
    vim.notify("pi: RPC not running (try :Pi or a+ again)", vim.log.levels.ERROR)
    return
  end
  local session = require("pi.session")
  local payload = { type = "prompt", message = message }
  -- Busy check: prefer primary slot status when multi-slot
  local busy = session.is_busy()
  pcall(function()
    local p = require("pi.slots").primary()
    if p and not p.is_default then
      busy = p.status == "busy" or p.status == "streaming"
    end
  end)
  if busy then
    local mode = opts.streamingBehavior or require("pi.config").opts.busy_submit or "steer"
    payload.streamingBehavior = mode
  elseif opts.streamingBehavior then
    payload.streamingBehavior = opts.streamingBehavior
  end
  client.send(payload)
  -- Optimistic busy
  if not busy then
    session.set_status("streaming")
    pcall(function()
      local p = require("pi.slots").primary()
      if p then
        p.status = "busy"
      end
    end)
  end
end

function M.run(message, opts)
  opts = opts or {}
  if opts.open ~= false then
    require("pi.ui").open()
  end
  M.prompt(message, opts)
end

function M.steer(message)
  M.ensure_started()
  require("pi.client").send({ type = "steer", message = message })
end

function M.follow_up(message)
  M.ensure_started()
  require("pi.client").send({ type = "follow_up", message = message })
end

--- Abort in-flight LLM turn (+ bash tools). Does not kill the RPC job unless
--- the soft abort fails (tokens keep arriving / still streaming).
--- Retries briefly: pi can ack abort before activeRun exists, then continue.
---@return boolean sent true if abort RPC was delivered
function M.abort()
  local sent = send_abort_rpc()
  require("pi.session").set_status("idle")
  pcall(function()
    require("pi.statusline").stop()
  end)
  if sent then
    abort_seq = abort_seq + 1
    local seq = abort_seq
    hard_kill_armed = true
    -- ~2.5s guard: catch turn_start/agent_start and late streaming
    abort_guard_until = vim.uv.hrtime() + (2.5 * 1e9)
    for _, delay in ipairs({ 80, 250, 700, 1500 }) do
      vim.defer_fn(function()
        if seq ~= abort_seq then
          return
        end
        send_abort_rpc()
      end, delay)
    end
    -- If still streaming after soft retries, force-kill the pi job
    vim.defer_fn(function()
      if seq ~= abort_seq or not hard_kill_armed then
        return
      end
      local client = require("pi.client")
      if client.is_running() then
        pcall(function()
          client.send({ type = "get_state", id = ABORT_CHECK_ID })
        end)
      end
    end, 900)
    vim.defer_fn(function()
      if seq ~= abort_seq or not hard_kill_armed then
        return
      end
      -- Absolute fallback: jobstop so HTTP cannot continue
      force_stop_rpc("timeout")
    end, 2000)
    vim.notify("pi: interrupted", vim.log.levels.INFO)
  else
    vim.notify("pi: interrupt ignored (RPC not running)", vim.log.levels.WARN)
  end
  return sent
end

--- Public alias of `abort`.
M.interrupt = M.abort

function M.new_session()
  M.ensure_started({ no_resume = true })
  require("pi.client").send({ type = "new_session" })
  require("pi.session").reset()
  require("pi.slash").invalidate()
  require("pi.approve").reset_sticky()
  pcall(function()
    require("pi.render").reset(require("pi.ui").chat_buf())
  end)
  vim.defer_fn(function()
    M.refresh_state()
  end, 100)
end

function M.switch_session(session_path, opts)
  opts = opts or {}
  M.ensure_started({ no_resume = true })
  skip_switch_hydrate = opts.skip_hydrate == true
  if not opts.skip_hydrate then
    pending_hydrate_path = session_path
  else
    pending_hydrate_path = nil
  end
  require("pi.client").send({ type = "switch_session", sessionPath = session_path, id = "switch-session" })
  require("pi.session").reset()
  vim.notify("pi: switching session…", vim.log.levels.INFO)
end

function M.set_session_name(name)
  M.ensure_started()
  if not name or name == "" then
    vim.ui.input({ prompt = "pi session name: " }, function(n)
      if n and n ~= "" then
        require("pi.client").send({ type = "set_session_name", name = n, id = "set-name" })
      end
    end)
    return
  end
  require("pi.client").send({ type = "set_session_name", name = name, id = "set-name" })
end

function M.cycle_model()
  M.ensure_started()
  require("pi.client").send({ type = "cycle_model", id = "cycle-model" })
  vim.notify("pi: cycling model…", vim.log.levels.INFO)
end

function M.cycle_thinking()
  M.ensure_started()
  require("pi.client").send({ type = "cycle_thinking_level", id = "cycle-think" })
  vim.notify("pi: cycling thinking…", vim.log.levels.INFO)
end

local function model_label(m)
  local prov = m.provider or "?"
  local id = m.id or "?"
  local name = m.name
  if name and name ~= "" and name ~= id then
    return string.format("%s/%s  · %s", prov, id, name)
  end
  return string.format("%s/%s", prov, id)
end

--- Fuzzy-pick a model (get_available_models → vim.ui.select → set_model)
function M.pick_model()
  M.ensure_started()
  pcall(function()
    require("pi.slots").ensure_primary_job()
  end)
  local client = M.rpc_client()
  if not client.is_running() then
    vim.notify("pi: RPC not running", vim.log.levels.ERROR)
    return
  end
  local resp, err = client.request({ type = "get_available_models", id = "get-models" }, 15000)
  if not resp or not resp.success then
    vim.notify("pi: get_available_models failed: " .. tostring(err or (resp and resp.error) or "?"), vim.log.levels.ERROR)
    return
  end
  local models = (resp.data and resp.data.models) or {}
  if #models == 0 then
    vim.notify("pi: no models available", vim.log.levels.WARN)
    return
  end

  local cur = require("pi.session").get().model
  local cur_id = type(cur) == "table" and cur.id or cur
  local cur_prov = type(cur) == "table" and cur.provider or nil

  table.sort(models, function(a, b)
    local ac = a.id == cur_id and (not cur_prov or a.provider == cur_prov)
    local bc = b.id == cur_id and (not cur_prov or b.provider == cur_prov)
    if ac ~= bc then
      return ac
    end
    if tostring(a.provider) ~= tostring(b.provider) then
      return tostring(a.provider) < tostring(b.provider)
    end
    return tostring(a.id) < tostring(b.id)
  end)

  local labels = {}
  local by_label = {}
  for _, m in ipairs(models) do
    local label = model_label(m)
    if m.id == cur_id and (not cur_prov or m.provider == cur_prov) then
      label = "● " .. label
    end
    -- disambiguate duplicate labels
    if by_label[label] then
      label = label .. " #" .. tostring(#labels + 1)
    end
    table.insert(labels, label)
    by_label[label] = m
  end

  require("pi.ui").with_picker(function(done)
    vim.ui.select(labels, { prompt = "pi model" }, function(item)
      done()
      if not item then
        return
      end
      local m = by_label[item]
      if not m or not m.id or not m.provider then
        vim.notify("pi: invalid model selection", vim.log.levels.WARN)
        return
      end
      client.send({
        type = "set_model",
        provider = m.provider,
        modelId = m.id,
        id = "set-model",
      })
    end)
  end)
end

--- Fuzzy-pick thinking level for current model
function M.pick_thinking()
  M.ensure_started()
  pcall(function()
    require("pi.slots").ensure_primary_job()
  end)
  local client = M.rpc_client()
  if not client.is_running() then
    vim.notify("pi: RPC not running", vim.log.levels.ERROR)
    return
  end
  local resp, err = client.request({ type = "get_available_thinking_levels", id = "get-think" }, 10000)
  if not resp or not resp.success then
    vim.notify("pi: get_available_thinking_levels failed: " .. tostring(err or (resp and resp.error) or "?"), vim.log.levels.ERROR)
    return
  end
  local levels = (resp.data and resp.data.levels) or resp.data or {}
  if type(levels) ~= "table" or #levels == 0 then
    vim.notify("pi: no thinking levels for this model", vim.log.levels.WARN)
    return
  end

  local cur = require("pi.session").get().thinking
  local labels = {}
  for _, lv in ipairs(levels) do
    local s = tostring(lv)
    if cur and tostring(cur) == s then
      s = "● " .. s
    end
    table.insert(labels, s)
  end

  require("pi.ui").with_picker(function(done)
    vim.ui.select(labels, { prompt = "pi thinking" }, function(item)
      done()
      if not item then
        return
      end
      local level = item:gsub("^●%s*", "")
      client.send({
        type = "set_thinking_level",
        level = level,
        id = "set-think",
      })
    end)
  end)
end

--- Toggle chat (no tools) vs auto (host tools). Restarts RPC job.
function M.set_mode(mode)
  if mode ~= "chat" and mode ~= "auto" then
    error("pi mode must be chat|auto")
  end
  local config = require("pi.config")
  config.opts.mode = mode
  require("pi.session").get().mode = mode
  local session_file = require("pi.session").get().session_file
  local client = require("pi.client")
  if client.is_running() then
    client.stop()
  end
  M.ensure_started({
    mode = mode,
    no_resume = true,
    resume_path = session_file,
  })
  vim.notify("pi: mode → " .. mode, vim.log.levels.INFO)
  pcall(function()
    require("pi.ui").refresh_title()
  end)
end

function M.toggle_mode()
  local cur = require("pi.config").opts.mode or "auto"
  M.set_mode(cur == "chat" and "auto" or "chat")
end

function M.export_html(output_path, opts)
  opts = opts or {}
  M.ensure_started()
  local client = require("pi.client")
  local payload = { type = "export_html" }
  if output_path and output_path ~= "" then
    payload.outputPath = output_path
  end
  local resp, err = client.request(payload, require("pi.config").opts.rpc_timeout * 1000)
  if not resp or not resp.success then
    -- fallback fire-and-forget if request times out / no id path
    client.send(vim.tbl_extend("force", payload, { id = "export-html" }))
    vim.notify("pi: exporting HTML… (" .. tostring(err or "async") .. ")", vim.log.levels.INFO)
    return
  end
  local path = resp.data and resp.data.path
  vim.notify("pi: exported HTML" .. (path and (": " .. path) or ""), vim.log.levels.INFO)
  if path and (opts.open ~= false) and require("pi.config").opts.export_open then
    if vim.ui.open then
      pcall(vim.ui.open, path)
    else
      pcall(vim.cmd, "edit " .. vim.fn.fnameescape(path))
    end
  end
  return path
end

--- Manually compact conversation context.
---@param opts { custom_instructions?: string }|string|nil
function M.compact(opts)
  if type(opts) == "string" then
    opts = { custom_instructions = opts }
  end
  opts = opts or {}
  M.ensure_started()
  local payload = { type = "compact", id = "compact" }
  local instr = opts.custom_instructions or opts.customInstructions
  if instr and instr ~= "" then
    payload.customInstructions = instr
  end
  require("pi.client").send(payload)
  require("pi.session").set_status("compacting")
end

---@param enabled boolean
function M.set_auto_compaction(enabled)
  enabled = not not enabled
  M.ensure_started()
  require("pi.session").set_auto_compaction(enabled)
  require("pi.client").send({
    type = "set_auto_compaction",
    enabled = enabled,
    id = "set-auto-compact",
  })
  pcall(function()
    require("pi.ui").refresh_title()
  end)
end

function M.toggle_auto_compaction()
  local cur = require("pi.session").get().auto_compaction
  if cur == nil then
    cur = true
  end
  M.set_auto_compaction(not cur)
end

function M.stop_job()
  require("pi.client").stop()
end

return M
