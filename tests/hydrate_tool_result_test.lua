-- hydrate_tool_result —— 会话重放(重开 nvim / 切 slot)时, 历史 toolResult
-- 消息的输出要随 tool box 一起挂上, 否则 <C-r> 浮窗只有命令没有输出。
-- 回归动机: 用户实拍——重启后按 <C-r> 看不到 shell 命令输出。
-- Run: nvim -u NONE -l tests/hydrate_tool_result_test.lua
local h = dofile("tests/helpers.lua")
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path
require("pi.config").setup({ bootstrap = false })
local r = require("pi.render")

local fails = 0
local function eq(got, want, msg)
  if got ~= want then
    fails = fails + 1
    print(("FAIL %s\n  got:  %s\n  want: %s"):format(msg, vim.inspect(got), vim.inspect(want)))
  else
    print("pass " .. msg)
  end
end

local b = vim.api.nvim_create_buf(false, true)
vim.o.columns = 120
r.setup(b)

-- jsonl 真实形态: assistant 带 toolCall(id), toolResult 消息带 toolCallId
local msgs = {
  { role = "user", content = "跑测试" },
  {
    role = "assistant",
    content = {
      { type = "text", text = "好，跑 make" },
      { type = "toolCall", id = "t1", name = "bash", arguments = { command = "make check 2>&1 | tail -4" } },
    },
  },
  {
    role = "toolResult",
    toolCallId = "t1",
    toolName = "bash",
    content = { { type = "text", text = "ok 1 - case a\nok 2 - case b" } },
  },
  { role = "assistant", content = { { type = "text", text = "全过" } } },
}

local n = r.hydrate(b, msgs)
eq(n > 0, true, "hydrate 渲染了消息")

-- 找 tool box 行, 验证 payload 上挂了 result
local rows = vim.api.nvim_buf_line_count(b)
local found, result = nil, nil
for row0 = 0, rows - 1 do
  if r.tool_full_at(b, row0) then
    found = row0
    result = r.tool_result_at(b, row0)
    break
  end
end
eq(found ~= nil, true, "重放后有 tool box")
eq(type(result), "string", "重放后 result 已挂上(非 nil)")
eq(result and result:find("ok 1 %- case a") ~= nil, true, "result 是历史输出原文")
eq(result and result:find("ok 2 %- case b") ~= nil, true, "result 含多行输出")

-- 兼容: 无 toolResult 消息的旧会话仍是 nil(不崩)
local b2 = vim.api.nvim_create_buf(false, true)
r.setup(b2)
local n2 = r.hydrate(b2, {
  { role = "user", content = "q" },
  { role = "assistant", content = {
    { type = "text", text = "a" },
    { type = "toolCall", id = "t9", name = "bash", arguments = { command = "ls" } },
  } },
})
local r2 = nil
for row0 = 0, vim.api.nvim_buf_line_count(b2) - 1 do
  if r.tool_full_at(b2, row0) then
    r2 = r.tool_result_at(b2, row0)
    break
  end
end
eq(r2, nil, "无 toolResult 的旧会话 result=nil 不崩")

print(fails == 0 and "== 全部通过 ==" or ("== " .. fails .. " FAIL =="))
os.exit(fails == 0 and 0 or 1)
