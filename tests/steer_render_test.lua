-- steer(流中提交新消息)渲染回归:
-- bug: 流式输出时 render.append_user 只关盒子、不重置 streaming_* 标志。
-- steer 后新一轮 thinking/text delta 在 ensure_*_header 里因标志仍为 true
-- 而早退,box 句柄已为 nil → 新输出没有任何盒子边框(用户看到的"虚框消失")。
-- 修复: append_user 重置流式标志 + on_event 处理 turn_start(pi 在 steer 后
-- 为新 turn 重发 turn_start,见 pi-agent-core agent-loop.js)。
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local r = require("pi.render")

local function find_row(buf, needle)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if l:find(needle, 1, true) then
      return i - 1
    end
  end
  return nil
end

--- 某行在所有盒 ns 里出现过的 virt_text 高亮组集合
local function row_hls(buf, row0)
  local set = {}
  for _, bn in ipairs(h.box_namespaces()) do
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, bn.ns, 0, -1, { details = true })) do
      if m[2] == row0 and m[4] and m[4].virt_text then
        for _, vt in ipairs(m[4].virt_text) do
          if vt[2] then
            set[vt[2]] = true
          end
        end
      end
    end
  end
  return set
end

local function think_delta(buf, s)
  r.on_event(buf, { type = "message_update", assistantMessageEvent = { type = "thinking_delta", delta = s } })
end

local function text_delta(buf, s)
  r.on_event(buf, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = s } })
end

-- ── S1: thinking 流中 steer(无 turn_start —— 仅 append_user 修复层) ──
do
  local b = vim.api.nvim_create_buf(true, true)
  r.reset(b)
  r.on_event(b, { type = "agent_start" })
  think_delta(b, "第一段思考内容")

  r.append_user(b, "中途新请求")

  think_delta(b, "第二段思考内容")

  local row2 = find_row(b, "第二段思考内容")
  h.assert_truthy(row2 ~= nil, "S1: steer 后新思考内容必须在 buffer 里")
  local hls2 = row_hls(b, row2)
  h.assert_truthy(hls2["PiThinkBar"] ~= nil, "S1: steer 后新思考必须有虚框 bar chrome(虚框消失回归)")

  local rowu = find_row(b, "中途新请求")
  h.assert_truthy(rowu ~= nil, "S1: 用户气泡必须在 buffer 里")
  local hlsu = row_hls(b, rowu)
  h.assert_truthy(hlsu["PiYouBar"] ~= nil, "S1: 用户气泡必须有自己的蓝条 chrome")
  h.assert_truthy(hlsu["PiThinkBar"] == nil, "S1: 用户气泡不能被吞进思考虚框")

  local row1 = find_row(b, "第一段思考内容")
  h.assert_truthy(row1 ~= nil, "S1: 旧思考内容必须在 buffer 里")
  local hls1 = row_hls(b, row1)
  h.assert_truthy(hls1["PiThinkBar"] ~= nil, "S1: 被打断的旧思考虚框必须完好")

  vim.api.nvim_buf_delete(b, { force = true })
end

-- ── S2: 正文流中 steer(assistant 盒) ──
do
  local b = vim.api.nvim_create_buf(true, true)
  r.reset(b)
  r.on_event(b, { type = "agent_start" })
  text_delta(b, "第一段回答内容")

  r.append_user(b, "中途新请求二")

  text_delta(b, "第二段回答内容")

  local row2 = find_row(b, "第二段回答内容")
  h.assert_truthy(row2 ~= nil, "S2: steer 后新回答必须在 buffer 里")
  local hls2 = row_hls(b, row2)
  h.assert_truthy(hls2["PiAsstBar"] ~= nil, "S2: steer 后新回答必须有答案盒 bar chrome(裸文本回归)")

  local row1 = find_row(b, "第一段回答内容")
  local hls1 = row_hls(b, row1)
  h.assert_truthy(row1 ~= nil and hls1["PiAsstBar"] ~= nil, "S2: 被打断的旧答案盒必须完好")

  vim.api.nvim_buf_delete(b, { force = true })
end

-- ── S3: 带 turn_start 的完整事件序列(pi core 实际行为) ──
do
  local b = vim.api.nvim_create_buf(true, true)
  r.reset(b)
  r.on_event(b, { type = "agent_start" })
  think_delta(b, "turn前思考")

  -- input.submit 的实际调用序列
  r.stick()
  r.append_user(b, "steer 消息")
  r.on_event(b, { type = "turn_start" })

  think_delta(b, "turn后思考")

  local row2 = find_row(b, "turn后思考")
  h.assert_truthy(row2 ~= nil, "S3: turn_start 后新思考必须在 buffer 里")
  local hls2 = row_hls(b, row2)
  h.assert_truthy(hls2["PiThinkBar"] ~= nil, "S3: turn_start 后新思考必须有虚框 chrome")

  -- 新虚框必须是完整的盒: 顶框 + 底框
  local ns2
  for _, bn in ipairs(h.box_namespaces()) do
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(b, bn.ns, 0, -1, {})) do
      if m[2] == row2 then
        ns2 = bn.ns
      end
    end
  end
  h.assert_truthy(ns2 ~= nil, "S3: 新思考必须有自己的盒 ns")
  local tops, bottoms = 0, 0
  for _, m in ipairs(h.box_marks(b, ns2)) do
    local d = m[4] or {}
    if d.virt_lines_above and d.virt_lines then
      tops = tops + 1
    elseif d.virt_lines then
      bottoms = bottoms + 1
    end
  end
  h.assert_truthy(tops >= 1, "S3: 新思考虚框必须有顶框")
  h.assert_truthy(bottoms >= 1, "S3: 新思考虚框必须有底框")

  vim.api.nvim_buf_delete(b, { force = true })
end

-- ── S4: 正常(非 busy)流程不受影响 —— agent_start 老路径 ──
do
  local b = vim.api.nvim_create_buf(true, true)
  r.reset(b)
  r.on_event(b, { type = "agent_start" })
  text_delta(b, "正常回答")
  r.on_event(b, { type = "agent_end" })

  local row = find_row(b, "正常回答")
  local hls = row and row_hls(b, row) or {}
  h.assert_truthy(row ~= nil and hls["PiAsstBar"] ~= nil, "S4: 正常流程答案盒不受影响")

  r.append_user(b, "下一问")
  r.on_event(b, { type = "agent_start" })
  text_delta(b, "再一个回答")
  r.on_event(b, { type = "agent_end" })

  local row2 = find_row(b, "再一个回答")
  local hls2 = row2 and row_hls(b, row2) or {}
  h.assert_truthy(row2 ~= nil and hls2["PiAsstBar"] ~= nil, "S4: 第二轮正常答案盒不受影响")

  vim.api.nvim_buf_delete(b, { force = true })
end

print("OK steer_render (流中 steer 虚框消失回归 ×4)")
