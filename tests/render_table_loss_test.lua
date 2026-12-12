-- render_table_loss_test —— 真实场景复现：glm 响应含 md 表格 + 表后正文,
-- 用户实拍: box 只显示到 "## 进度总览" + 空行 + 孤立 "|" 就闭合,
-- 表格行与其后的全部正文("运行②③"段、"继续吗?")在渲染中丢失。
-- 文本取自 dra-driver 会话 jsonl 的原始 assistant 消息(812 字符, 无截断)。
-- Run: nvim -u NONE -l tests/render_table_loss_test.lua
local h = dofile("tests/helpers.lua")
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path
require("pi.config").setup({ bootstrap = false, auto_fold = true })
local r = require("pi.render")

local fails = 0
local function check(cond, msg, detail)
  if cond then
    print("pass " .. msg)
  else
    fails = fails + 1
    print("FAIL " .. msg .. (detail and ("\n  " .. detail) or ""))
  end
end

local TEXT = table.concat(vim.fn.readfile("/tmp/d14_text.txt", "", 10000), "\n")

-- 关键内容锚点: 表格正文行 + 表后段落 + 结尾问句
local ANCHORS = {
  "E 探活、部署与端到端",     -- 表格最后一行(丢表格=丢它)
  "运行②③",                  -- 表后正文段
  "继续吗？",                  -- 结尾问句
  "749b461",                    -- 前部交付摘要
}

local function buf_text(b)
  return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
end

local function run_stream(label, chunks)
  local b = vim.api.nvim_create_buf(false, true)
  vim.o.columns = 120
  r.on_event(b, { type = "agent_start" })
  r.on_event(b, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = "看结果\n\n" } })
  for _, c in ipairs(chunks) do
    r.on_event(b, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = c } })
  end
  r.on_event(b, { type = "agent_end" })
  local out = buf_text(b)
  for _, a in ipairs(ANCHORS) do
    check(out:find(a, 1, true) ~= nil, label .. " 锚点存在: " .. a)
  end
  return out
end

-- 方式 1: 整段一次送达
run_stream("整段", { TEXT })

-- 方式 2: 按 "\n" 逐行流式
do
  local parts = {}
  local rest = TEXT
  while true do
    local idx = rest:find("\n", 1, true)
    if not idx then
      if rest ~= "" then parts[#parts + 1] = rest end
      break
    end
    parts[#parts + 1] = rest:sub(1, idx)
    rest = rest:sub(idx + 1)
  end
  run_stream("逐行", parts)
end

-- 方式 3: 每 24 字节块流式(真实 SSE chunk 尺寸感)
do
  local parts = {}
  for i = 1, #TEXT, 24 do
    parts[#parts + 1] = TEXT:sub(i, i + 23)
  end
  run_stream("24B块", parts)
end

-- 方式 4: 每 7 字节块流式(切割最恶劣)
do
  local parts = {}
  for i = 1, #TEXT, 7 do
    parts[#parts + 1] = TEXT:sub(i, i + 6)
  end
  run_stream("7B块", parts)
end

print(fails == 0 and "== 全部通过 ==" or ("== " .. fails .. " FAIL =="))
os.exit(fails == 0 and 0 or 1)
