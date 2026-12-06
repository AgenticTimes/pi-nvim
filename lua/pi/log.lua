-- Gated debug logger: appends one timestamped line to the log file when
-- vim.g.pi_debug is set. Must never throw (io errors are swallowed).
local M = {}

local function is_on()
  local v = vim.g.pi_debug
  return v == true or v == 1 or v == "1"
end

function M.enabled()
  return is_on()
end

function M.path()
  return vim.fn.stdpath("log") .. "/pi.nvim.log"
end

function M.write(fmt, ...)
  if not is_on() then
    return
  end
  local args = { ... }
  pcall(function()
    local line
    if fmt == nil or #args == 0 then
      line = ""
    elseif type(fmt) == "string" then
      line = string.format(fmt, table.unpack(args))
    else
      line = tostring(fmt)
      for _, v in ipairs(args) do
        line = line .. " " .. tostring(v)
      end
    end
    local f, err = io.open(M.path(), "a")
    if not f then
      return
    end
    local ok, werr = pcall(function()
      f:write(string.format("[%s pid=%s] %s\n", os.date("%Y-%m-%d %H:%M:%S"), vim.fn.getpid(), line))
      f:close()
    end)
    if not ok then
      pcall(f.close, f)
    end
  end)
end

return M
