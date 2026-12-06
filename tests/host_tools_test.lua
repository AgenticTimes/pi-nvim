local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path
vim.cmd("cd " .. vim.fn.fnameescape(h.root))

require("pi.session").reset()
local host = require("pi.host_tools")

local path = h.root .. "/demo/sample.lua"
vim.fn.writefile({
  "local M = {}",
  'function M.x() return "hello" end',
  "return M",
}, path)
vim.cmd("edit! " .. vim.fn.fnameescape(path))

local ok, msg = host.apply({
  op = "replace_in_buffer",
  path = path,
  old_text = 'return "hello"',
  new_text = 'return "world"',
})
h.assert_truthy(ok, msg)
local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
h.assert_truthy(text:find("world", 1, true), "replaced")
h.assert_eq(#require("pi.session").touched(), 1, "recorded")

-- ---------------------------------------------------------------------------
-- Windows regressions: absolute paths must never be re-prefixed with cwd, and
-- buffer lookup must tolerate backslash / drive-case differences.
-- ---------------------------------------------------------------------------
local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1

h.assert_truthy(host.is_abs("/tmp/x.lua"), "posix absolute")
h.assert_false(host.is_abs("demo/sample.lua"), "relative is not absolute")

if is_win then
  h.assert_truthy(host.is_abs("C:\\x\\y.lua"), "drive backslash is absolute")
  h.assert_truthy(host.is_abs("C:/x/y.lua"), "drive slash is absolute")
  h.assert_eq(host.canon("C:\\x\\y.lua"), "c:/x/y.lua", "canon lowercases drive + forward slashes")

  local bs = path:gsub("/", "\\")
  local okb, cb = host.apply({ op = "read_buffer", path = bs })
  h.assert_truthy(okb, cb)
  h.assert_truthy(cb:find("world", 1, true), "backslash absolute path reads same buffer (no cwd double-prefix)")

  local lower = bs:sub(1, 1):lower() .. bs:sub(2)
  local okl, cl = host.apply({ op = "read_buffer", path = lower })
  h.assert_truthy(okl, cl)
  h.assert_truthy(cl:find("world", 1, true), "drive case-insensitive match")

  local oko, mo = host.apply({ op = "open", path = bs, line = 1 })
  h.assert_truthy(oko, mo)
  h.assert_truthy(host.same_path(vim.api.nvim_buf_get_name(0), path), "open lands on expected buffer")
end

-- Relative paths resolve against the pi session cwd (getcwd fallback in tests).
local okrel, crel = host.apply({ op = "read_buffer", path = "demo/sample.lua" })
h.assert_truthy(okrel, crel)
h.assert_truthy(crel:find("world", 1, true), "relative path resolves and reads")

-- File not open in any buffer: ensure_buf must load it from disk via badd.
local fresh = h.root .. "/demo/fresh_read.lua"
vim.fn.writefile({ "alpha", "beta_fresh" }, fresh)
h.assert_false(host.buffer_for(fresh) ~= nil and vim.api.nvim_buf_is_loaded(host.buffer_for(fresh)), "fresh file starts unloaded")
local okf, cf = host.apply({ op = "read_buffer", path = fresh })
h.assert_truthy(okf, cf)
h.assert_truthy(cf:find("beta_fresh", 1, true), "unopened file loads from disk")

local okw, mw = host.apply({
  op = "replace_in_buffer",
  path = fresh,
  old_text = "beta_fresh",
  new_text = "beta_written",
})
h.assert_truthy(okw, mw)
local fbuf = host.buffer_for(fresh)
h.assert_truthy(fbuf, "buffer for fresh file")
local ftext = table.concat(vim.api.nvim_buf_get_lines(fbuf, 0, -1, false), "\n")
h.assert_truthy(ftext:find("beta_written", 1, true), "fresh file edited in its buffer")
vim.fn.delete(fresh)
