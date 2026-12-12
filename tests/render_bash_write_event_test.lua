-- bash tool_end → User PiBashWrite 事件广播（disk-changed.nvim 等独立
-- 插件监听）。pi.nvim 不依赖监听者存在与否——pcall 静默退化。
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.render"] = nil
local r = require("pi.render")

local buf = vim.api.nvim_create_buf(true, true)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "x" })
r.setup(buf)

local tmp = vim.fn.tempname()
local cmd = "echo hello > " .. tmp

local got = nil
vim.api.nvim_create_autocmd("User", {
  pattern = "PiBashWrite",
  callback = function(ev)
    got = ev.data
  end,
})

-- start 时快照写路径；end 时广播
r.on_event(buf, {
  type = "tool_execution_start",
  toolCallId = "t1",
  toolName = "bash",
  args = { command = cmd },
})
r.on_event(buf, {
  type = "tool_execution_end",
  toolCallId = "t1",
  toolName = "bash",
  args = { command = cmd },
  result = "ok",
})

h.assert_truthy(got, "PiBashWrite 事件已广播")
h.assert_truthy(type(got) == "table" and #got >= 1, "data 是路径列表")
local found = false
for _, p in ipairs(got) do
  if type(p) == "string" and p == tmp then
    found = true
  end
end
h.assert_truthy(found, "写盘路径 " .. tmp .. " 在 data 里: " .. vim.inspect(got))

-- 非写盘工具（read）不广播
got = nil
r.on_event(buf, {
  type = "tool_execution_start",
  toolCallId = "t2",
  toolName = "read",
  args = { path = tmp },
})
r.on_event(buf, {
  type = "tool_execution_end",
  toolCallId = "t2",
  toolName = "read",
  args = { path = tmp },
  result = "ok",
})
h.assert_truthy(got == nil, "read 工具不广播 PiBashWrite")

vim.fn.delete(tmp)
print("render_bash_write_event_test ok")
