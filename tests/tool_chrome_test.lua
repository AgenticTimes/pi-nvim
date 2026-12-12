local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.render.tools"] = nil
package.loaded["pi.render"] = nil
package.loaded["pi.config"] = nil
require("pi.config").setup({ bootstrap = false, auto_fold = true })
local tools = require("pi.render.tools")
local render = require("pi.render")

-- unit: chrome labels
local sub = tools.chrome_label("subagent", { agent = "worker", task = "explore slots" }, true)
h.assert_truthy(sub:find("subagent", 1, true), "subagent label: " .. tostring(sub))
h.assert_truthy(sub:find("worker", 1, true), "agent in label: " .. tostring(sub))
h.assert_truthy(sub:find("✓", 1, true), "mark in label: " .. tostring(sub))

local bash = tools.chrome_label("bash", { command = "cat > todo.md <<'EOF'\nhi\nEOF" }, false)
h.assert_truthy(bash:find("%$ cat", 1) or bash:find("$ cat", 1, true), "bash $ cmd: " .. tostring(bash))
h.assert_truthy(bash:find("✗", 1, true), "bash fail mark")

local edit_lbl = tools.chrome_label("nvim_replace_in_buffer", { path = "x", old_text = "a", new_text = "b" }, true)
h.assert_truthy(edit_lbl:find("edit ·", 1, true), "edit verb on chrome: " .. tostring(edit_lbl))
h.assert_truthy(edit_lbl:find("x", 1, true), "edit path on chrome: " .. tostring(edit_lbl))
local write_lbl = tools.chrome_label("nvim_write", { path = "todo2.md", content = "# Todo\n" }, true)
h.assert_truthy(write_lbl:find("write ·", 1, true), "write verb on chrome: " .. tostring(write_lbl))
h.assert_truthy(write_lbl:find("todo2", 1, true), "write path on chrome: " .. tostring(write_lbl))

-- universal fallback: any non-edit tool gets a chrome summary
local webfetch = tools.chrome_label("web_fetch", { url = "https://example.com/docs" }, true)h.assert_truthy(webfetch:find("web_fetch", 1, true), "generic name: " .. tostring(webfetch))
h.assert_truthy(webfetch:find("example.com", 1, true), "generic arg: " .. tostring(webfetch))
h.assert_truthy(webfetch:find("✓", 1, true), "generic mark")

local bare = tools.chrome_label("ping", {}, true)
h.assert_truthy(bare:find("ping", 1, true), "name-only chrome: " .. tostring(bare))

local fetch_body = tools.tool_block_lines("web_fetch", { url = "https://example.com/docs" }, true, 1, nil, 60)
local fj = table.concat(fetch_body, "\n")
h.assert_false(fj:find("url:", 1, true), "omitted url in body: " .. fj)
h.assert_false(fj:find("⚙ web_fetch", 1, true), "no ⚙ header for generic chrome: " .. fj)

-- body omits agent when chrome has it
local body = tools.tool_block_lines("subagent", { agent = "worker" }, true, 1, nil, 60)
local bj = table.concat(body, "\n")
h.assert_false(bj:find("agent:", 1, true), "no agent: in body: " .. bj)
h.assert_false(bj:find("⚙ subagent", 1, true), "no ⚙ header in chrome body: " .. bj)

local bash_body = tools.tool_block_lines("bash", { command = "echo hi" }, true, 1, nil, 60)
local bb = table.concat(bash_body, "\n")
h.assert_false(bb:find("%$ echo", 1) or bb:find("$ echo", 1, true), "command not dumped in body: " .. bb)

-- integration: paint chrome on tool bubble
local chat = vim.api.nvim_create_buf(false, true)
render.setup(chat)
render.reset(chat)
render.on_event(chat, {
  type = "tool_execution_start",
  toolCallId = "s1",
  toolName = "subagent",
  args = { agent = "worker", task = "short" },
})
render.on_event(chat, {
  type = "tool_execution_end",
  toolCallId = "s1",
  toolName = "subagent",
  isError = false,
})

local top = ""
for _, m in ipairs(h.box_marks(chat, h.last_box_ns(chat))) do
  local d = m[4] or {}
  if d.virt_lines_above and d.virt_lines then
    for _, chunk in ipairs(d.virt_lines[1] or {}) do
      top = top .. (chunk[1] or "")
    end
  end
end
h.assert_truthy(top:find("subagent", 1, true), "chrome has subagent: " .. top)
h.assert_truthy(top:find("worker", 1, true), "chrome has worker: " .. top)
h.assert_false(top:find("toolcall", 1, true), "default toolcall label replaced: " .. top)

local mid = table.concat(vim.api.nvim_buf_get_lines(chat, 0, -1, false), "\n")
h.assert_false(mid:find("agent: worker", 1, true), "body omits agent: " .. mid)

print("OK tool_chrome_test")

-- 长路径写全：~ 化保留目录层次（不得 basename 化丢上下文）
local home = vim.env.HOME or "/home/e0008243"
local deep = home .. "/source/eac8810/dra-driver-epu/kubelet_plugin.go"
local lbl_deep = tools.edit_path_label(deep)
h.assert_truthy(lbl_deep:find("~/source/", 1, true), "edit_path_label ~化: " .. tostring(lbl_deep))
h.assert_truthy(lbl_deep:find("dra-driver-epu", 1, true), "目录层次保留: " .. tostring(lbl_deep))
h.assert_eq(lbl_deep, vim.fn.fnamemodify(deep, ":~"), "edit_path_label = 全路径~化")

local grep_lbl = tools.chrome_label("grep", { path = deep, pattern = "ResourceClaim" }, true)
h.assert_truthy(grep_lbl:find("~/source/", 1, true), "grep 路径~化: " .. tostring(grep_lbl))
h.assert_truthy(grep_lbl:find("dra-driver-epu", 1, true), "grep 目录保留: " .. tostring(grep_lbl))

local edit_deep = tools.chrome_label("nvim_replace_in_buffer", { path = deep, old_text = "a", new_text = "b" }, true)
h.assert_truthy(edit_deep:find("~/source/", 1, true), "edit chrome 路径~化: " .. tostring(edit_deep))
h.assert_truthy(edit_deep:find("kubelet_plugin", 1, true), "edit chrome 完整文件名: " .. tostring(edit_deep))

local read_deep = tools.chrome_label("read", { path = deep }, true)
h.assert_truthy(read_deep:find("~/source/", 1, true), "read 路径~化: " .. tostring(read_deep))

-- ── 耗时后缀: start→end 间隔画上 box(感知可测量) ─────────────────────
local chat2 = vim.api.nvim_create_buf(false, true)
render.setup(chat2)
vim.o.columns = 120
render.on_event(chat2, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = "x" } })
render.on_event(chat2, { type = "agent_end" })
render.on_event(chat2, {
  type = "tool_execution_start",
  toolCallId = "d1",
  toolName = "bash",
  args = { command = "docker images | head -3" },
})
vim.wait(150, function() return false end) -- 跑事件循环推进 uv.now()
render.on_event(chat2, {
  type = "tool_execution_end",
  toolCallId = "d1",
  toolName = "bash",
  args = { command = "docker images | head -3" },
  result = "img1\nimg2",
})
local top2 = ""
for _, m in ipairs(h.box_marks(chat2, h.last_box_ns(chat2))) do
  local d = m[4] or {}
  if d.virt_lines_above and d.virt_lines then
    for _, chunk in ipairs(d.virt_lines[1] or {}) do
      top2 = top2 .. (chunk[1] or "")
    end
  end
end
h.assert_truthy(top2:find("· %d+%.%d+s"), "chrome 顶行含耗时(0.1s 级): " .. top2)

-- 无 start 的 end(missed start, 历史重放)不显示耗时也不崩
local chat3 = vim.api.nvim_create_buf(false, true)
render.setup(chat3)
render.on_event(chat3, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = "y" } })
render.on_event(chat3, { type = "agent_end" })
render.on_event(chat3, {
  type = "tool_execution_end",
  toolCallId = "d9",
  toolName = "bash",
  args = { command = "ls" },
  result = "a",
})
local top3 = ""
for _, m in ipairs(h.box_marks(chat3, h.last_box_ns(chat3))) do
  local d = m[4] or {}
  if d.virt_lines_above and d.virt_lines then
    for _, chunk in ipairs(d.virt_lines[1] or {}) do
      top3 = top3 .. (chunk[1] or "")
    end
  end
end
h.assert_false(top3:find("· %d", 1), "无 start 不显示耗时: " .. top3)
print("OK 耗时后缀")
