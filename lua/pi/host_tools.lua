-- Execute host ops from extension_ui_request payloads
local session = require("pi.session")
local log = require("pi.log")

local M = {}
M.HOST_TITLE = "__nvim_host__"

local IS_WIN = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1

--- True when path is absolute (POSIX root, Windows drive, UNC or ~).
local function is_abs(p)
  p = tostring(p)
  return p:match("^/") ~= nil
    or p:match("^%a:[/\\]") ~= nil
    or p:match("^\\\\") ~= nil
    or p == "~"
    or p:match("^~[/\\]") ~= nil
end

--- Base dir for relative paths: the cwd the pi RPC session was spawned with
--- (what the agent resolves relative paths against), falling back to Neovim's.
local function base_cwd()
  local ok, client = pcall(require, "pi.client")
  if ok and client.cwd then
    local c = client.cwd()
    if c and c ~= "" then
      return c
    end
  end
  return vim.fn.getcwd()
end

--- Canonical absolute path: forward slashes + lowercase drive letter.
--- Neovim buffer names on Windows are "C:/Users/...", so compare in that form.
local function canon(p)
  p = tostring(p)
  if p == "~" or p:match("^~[/\\]") then
    p = vim.fn.fnamemodify(p, ":p")
  elseif not is_abs(p) then
    p = base_cwd() .. "/" .. p
  end
  if vim.fs and vim.fs.normalize then
    p = vim.fs.normalize(p)
  end
  p = p:gsub("\\", "/"):gsub("^(%a):/", function(d)
    return d:lower() .. ":/"
  end)
  p = p:gsub("/+$", "")
  if p == "" then
    p = "/"
  elseif p:match("^%a:$") then
    p = p .. "/"
  end
  return p
end

local function same_path(a, b)
  a, b = canon(a), canon(b)
  if IS_WIN then
    return a:lower() == b:lower()
  end
  return a == b
end

M.canon = canon
M.is_abs = is_abs
M.same_path = same_path

function M.buffer_for(path)
  local abs = canon(path)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(b)
    if name ~= "" and not name:match("^%a[%w+.-]*://") and same_path(name, abs) then
      return b
    end
  end
  return nil
end

function M.ensure_buf(path)
  local abs = canon(path)
  local b = M.buffer_for(abs)
  if not b then
    vim.cmd("badd " .. vim.fn.fnameescape(abs))
    b = M.buffer_for(abs)
  end
  if not b then
    return nil
  end
  if not vim.api.nvim_buf_is_loaded(b) then
    pcall(vim.fn.bufload, b)
  end
  -- Fallback: buffer is empty but the file exists on disk → read it directly.
  local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
  if (#lines == 0 or (#lines == 1 and lines[1] == "")) and vim.fn.filereadable(abs) == 1 then
    local ok, disk = pcall(vim.fn.readfile, abs)
    if ok and type(disk) == "table" and #disk > 0 then
      vim.api.nvim_buf_set_lines(b, 0, -1, false, disk)
    end
  end
  return b
end

function M.apply(op)
  if type(op) ~= "table" or not op.op then
    return false, "bad op"
  end
  if op.op == "read_buffer" then
    local path = op.path
    if not path then
      return false, "no path"
    end
    local b = M.ensure_buf(path)
    if not b then
      -- Last resort: read straight from disk when no buffer can be resolved.
      local abs = canon(path)
      if vim.fn.filereadable(abs) == 1 then
        local ok, disk = pcall(vim.fn.readfile, abs)
        if ok and type(disk) == "table" then
          return true, table.concat(disk, "\n")
        end
      end
      return false, "no buffer"
    end
    local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
    return true, table.concat(lines, "\n")
  end

  if op.op == "replace_in_buffer" then
    local path = op.path
    if not path then
      return false, "no path"
    end
    local b = M.ensure_buf(path)
    if not b then
      return false, "no buffer"
    end
    local old, new = op.old_text, op.new_text
    if type(old) ~= "string" or type(new) ~= "string" then
      return false, "missing old/new"
    end
    local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
    local text = table.concat(lines, "\n")
    local idx = text:find(old, 1, true)
    if not idx then
      local loose = old:gsub("^%s+", "")
      local li = text:find(loose, 1, true)
      if li then
        local line_start = text:sub(1, li):match(".*\n()") or 1
        local line_end = text:find("\n", li, true) or (#text + 1)
        old = text:sub(line_start, line_end - 1)
        idx = line_start
        local indent = old:match("^(%s*)") or ""
        new = indent .. new:gsub("^%s+", "")
      end
    end
    if not idx then
      return false, "old_text not found"
    end
    local before = vim.deepcopy(lines)
    local replaced = text:sub(1, idx - 1) .. new .. text:sub(idx + #old)
    local new_lines = vim.split(replaced, "\n", { plain = true })
    vim.api.nvim_buf_set_lines(b, 0, -1, false, new_lines)
    local changed_row = 1
    for i, line in ipairs(new_lines) do
      if before[i] ~= line then
        changed_row = i
        break
      end
    end
    local abs = canon(path)
    local rel = vim.fn.fnamemodify(abs, ":.")
    session.record_edit({
      path = abs,
      rel = rel,
      before = before,
      buf = b,
      changed_row = changed_row,
    })
    return true, "edited " .. rel
  end

  if op.op == "open" then
    local path = op.path
    if not path then
      return false, "no path"
    end
    local b = M.ensure_buf(path)
    if not b then
      return false, "no buffer"
    end
    local line = tonumber(op.line) or 1
    local col = tonumber(op.col) or 0
    vim.cmd("buffer " .. b)
    pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, line), math.max(0, col) })
    return true, "opened " .. vim.fn.fnamemodify(canon(path), ":.")
  end

  if op.op == "goto" then
    local path = op.path
    if not path then
      return false, "no path"
    end
    local b = M.ensure_buf(path)
    if not b then
      return false, "no buffer"
    end
    local line = tonumber(op.line) or 1
    local col = tonumber(op.col) or 0
    -- prefer existing window showing this buf
    local target_win
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(w) == b then
        target_win = w
        break
      end
    end
    if target_win then
      vim.api.nvim_set_current_win(target_win)
    else
      vim.cmd("buffer " .. b)
    end
    pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, line), math.max(0, col) })
    return true, string.format("goto %s:%d", vim.fn.fnamemodify(canon(path), ":."), line)
  end

  return false, "unknown op " .. tostring(op.op)
end

function M.handle_ui_request(req)
  if not req or req.method ~= "input" or req.title ~= M.HOST_TITLE then
    return nil
  end
  local okj, op = pcall(vim.json.decode, req.placeholder or "")
  if not okj then
    return { type = "extension_ui_response", id = req.id, value = "error:bad json" }
  end
  local ok, result = M.apply(op)
  return {
    type = "extension_ui_response",
    id = req.id,
    value = ok and result or ("error:" .. tostring(result)),
  }
end

return M
