local M = {}

local state = {
  status = "idle", -- idle|streaming|compacting
  messages = {},
  touched = {}, ---@type table[]
  running_tool = nil, ---@type string|nil 当前在跑的工具名(bash 等)
  running_tools = 0, ---@type integer 在跑的工具数
  model = nil,
  thinking = nil,
  mode = "auto",
  session_name = nil,
  session_file = nil,
  auto_compaction = nil, ---@type boolean|nil
}

function M.reset()
  state.status = "idle"
  state.messages = {}
  state.touched = {}
  state.running_tool = nil
  state.running_tools = 0
  state.model = nil
  state.thinking = nil
  state.session_name = nil
  state.session_file = nil
  -- keep mode + auto_compaction preference
  pcall(function()
    require("pi.statusline").stop()
  end)
end

local function sync_busy()
  pcall(function()
    if state.status == "streaming" then
      require("pi.statusline").start("Working")
    elseif state.status == "compacting" then
      require("pi.statusline").start("Compacting")
    else
      require("pi.statusline").stop()
    end
  end)
  pcall(function()
    require("pi.slots").sync_primary_status()
  end)
  pcall(function()
    require("pi.compact_indicator").update({
      compacting = state.status == "compacting",
      auto = state.auto_compaction,
    })
  end)
end

function M.apply_state(data)
  if type(data) ~= "table" then
    return
  end
  if data.model then
    state.model = data.model
  end
  if data.thinkingLevel then
    state.thinking = data.thinkingLevel
  end
  if data.sessionName then
    state.session_name = data.sessionName
    pcall(function()
      require("pi.slots").sync_primary_status()
    end)
  end
  if data.sessionFile then
    state.session_file = data.sessionFile
  end
  if data.autoCompactionEnabled ~= nil then
    state.auto_compaction = data.autoCompactionEnabled
    pcall(function()
      require("pi.compact_indicator").update({
        compacting = state.status == "compacting",
        auto = state.auto_compaction,
      })
    end)
  end
  if data.isCompacting then
    state.status = "compacting"
    sync_busy()
  elseif data.isStreaming then
    state.status = "streaming"
    sync_busy()
  elseif data.isStreaming == false and data.isCompacting == false then
    state.status = "idle"
    sync_busy()
  elseif data.isStreaming == false and data.isCompacting == nil then
    state.status = "idle"
    sync_busy()
  end
end

function M.title_bits()
  local bits = {}
  local mode = require("pi.config").opts.mode or state.mode or "auto"
  table.insert(bits, mode)
  if state.session_name and state.session_name ~= "" then
    table.insert(bits, state.session_name)
  end
  if type(state.model) == "table" and state.model.id then
    table.insert(bits, state.model.id)
  elseif type(state.model) == "string" then
    table.insert(bits, state.model)
  end
  if state.thinking then
    table.insert(bits, "think:" .. tostring(state.thinking))
  end
  if state.status == "streaming" then
    table.insert(bits, "…")
  elseif state.status == "compacting" then
    table.insert(bits, "compact…")
  end
  if state.auto_compaction == false then
    table.insert(bits, "no-autocompact")
  end
  return table.concat(bits, " · ")
end

function M.get()
  return state
end

function M.is_busy()
  return state.status == "streaming" or state.status == "compacting"
end

function M.set_status(s)
  state.status = s
  sync_busy()
end

function M.set_auto_compaction(enabled)
  state.auto_compaction = enabled and true or false
  pcall(function()
    require("pi.compact_indicator").update({
      compacting = state.status == "compacting",
      auto = state.auto_compaction,
    })
  end)
end

function M.touched()
  return state.touched
end

function M.record_edit(entry)
  table.insert(state.touched, entry)
  pcall(function()
    require("pi.statusline").repaint()
  end)
end

function M.remove_touched(idx)
  if idx < 1 or idx > #state.touched then
    return nil
  end
  local removed = table.remove(state.touched, idx)
  pcall(function()
    require("pi.statusline").repaint()
  end)
  pcall(function()
    local buf = require("pi.ui").chat_buf()
    if buf then
      require("pi.render").note_pending_review(buf)
    end
  end)
  return removed
end

function M.on_event(ev)
  if ev.type == "tool_execution_start" then
    state.running_tools = (state.running_tools or 0) + 1
    state.running_tool = ev.toolName or ev.name or state.running_tool
  elseif ev.type == "tool_execution_end" then
    state.running_tools = math.max(0, (state.running_tools or 0) - 1)
    if state.running_tools == 0 then
      state.running_tool = nil
    end
  elseif ev.type == "agent_start" then
    state.status = "streaming"
    sync_busy()
  elseif ev.type == "agent_end" or ev.type == "agent_settled" then
    state.running_tool = nil
    state.running_tools = 0
    if state.status ~= "compacting" then
      state.status = "idle"
      sync_busy()
    end
    pcall(function()
      require("pi.statusline").repaint()
    end)
  elseif ev.type == "compaction_start" then
    state.status = "compacting"
    sync_busy()
  elseif ev.type == "compaction_end" then
    state.status = "idle"
    sync_busy()
    pcall(function()
      require("pi.statusline").repaint()
    end)
  elseif ev.type == "response" and ev.command == "cycle_model" and ev.data then
    state.model = ev.data.model or ev.data
  elseif ev.type == "response" and ev.command == "set_model" and ev.data then
    state.model = ev.data.model or ev.data
  elseif ev.type == "response" and ev.command == "cycle_thinking_level" and ev.data then
    state.thinking = ev.data.level or ev.data
  elseif ev.type == "response" and ev.command == "set_thinking_level" and ev.data then
    state.thinking = ev.data.level or ev.data
  end
  pcall(function()
    require("pi.slots").on_primary_event(ev)
  end)
end

return M
