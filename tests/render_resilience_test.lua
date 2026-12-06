-- 渲染韧性测试:
-- A. wrap_line 对长段无空白文本(中文 JSON 等)必须终止 — 曾经死循环
-- B. 画盒中途单次 extmark 失败(模拟 Ctrl-C 中断死循环)不得留下只有顶框的鬼盒
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local text = require("pi.render.text")

-- ── A. wrap_line 终止性 ───────────────────────────────────────
do
  -- 曾经死循环的形态: 断点窗口内无空白(只有行首缩进), cut 被缩进补回
  local no_ws = "  ~/桌面/nvim/pi-nvim）\",\"path\":\"/home/e0008243/桌面/nvim/pi-nvim/lua/pi/"
    .. string.rep("中文无空白内容", 120)
  local t0 = os.clock()
  local out = text.wrap_line(no_ws, 40, "  ")
  local dt = os.clock() - t0
  h.assert_truthy(#out > 1, "wrap 必须切出多行")
  h.assert_truthy(dt < 2, "wrap 不能死循环/超时: " .. dt .. "s")
  -- 所有行不超宽
  for _, l in ipairs(out) do
    h.assert_truthy(text.disp_w(l) <= 40, "行宽越界: " .. text.disp_w(l))
  end
  -- 2000 字符量级也要快(曾经 O(n²))
  local big = string.rep("冲突标记内容ab ", 180)
  t0 = os.clock()
  out = text.wrap_line("x " .. big, 40, "  ")
  dt = os.clock() - t0
  h.assert_truthy(dt < 2, "长行 wrap 性能回归: " .. dt .. "s")
  h.assert_truthy(#out > 50, "长行 wrap 行数异常: " .. #out)
  print("OK wrap_terminate (rows=" .. #out .. ", " .. string.format("%.3fs", dt) .. ")")
end

-- ── B. 中断不留鬼盒 ─────────────────────────────────────────
package.loaded["pi.render"] = nil
local render = require("pi.render")

local real_set_extmark = vim.api.nvim_buf_set_extmark
local fail_at = -1 ---@type integer 在第 fail_at 次 set_extmark 抛一次错(模拟 Ctrl-C)
local count = 0
vim.api.nvim_buf_set_extmark = function(...)
  count = count + 1
  if count == fail_at then
    error("simulated interrupt")
  end
  return real_set_extmark(...)
end

-- 每个中断点 K 都不得产生残缺盒: 每行要有 bar chrome, 顶/底规则齐全
for K = 1, 12 do
  package.loaded["pi.render"] = nil
  local r = require("pi.render")
  local b = vim.api.nvim_create_buf(false, true)
  r.setup(b)
  r.reset(b)
  count = 0
  fail_at = K
  pcall(r.on_event, b, {
    type = "message_update",
    assistantMessageEvent = { type = "text_delta", delta = "行一\n行二\n行三" },
  })
  fail_at = -1
  pcall(r.on_event, b, { type = "agent_end" })

  -- 盒 ns 统计
  local rows_with_bar = {}
  local tops, bottoms = 0, 0
  for _, bn in ipairs(h.box_namespaces()) do
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(b, bn.ns, 0, -1, { details = true })) do
      local d = m[4] or {}
      if d.virt_text then
        rows_with_bar[m[2]] = true
      end
      if d.virt_lines_above and d.virt_lines then
        tops = tops + 1
      elseif d.virt_lines then
        bottoms = bottoms + 1
      end
    end
  end
  local body_rows = 0
  for _ in pairs(rows_with_bar) do
    body_rows = body_rows + 1
  end
  h.assert_eq(body_rows, 3, "K=" .. K .. ": 3 行正文必须有 bar chrome (鬼盒=行缺 chrome)")
  h.assert_truthy(tops <= 1, "K=" .. K .. ": 顶框重复")
  h.assert_truthy(bottoms <= 1, "K=" .. K .. ": 底框重复")
  vim.api.nvim_buf_delete(b, { force = true })
end
print("OK render_resilience (12 个中断点全部无鬼盒)")

-- ── C. 流式重排不得在缓冲区尾部积累鬼规则 ──────────────────
do
  package.loaded["pi.render"] = nil
  local r = require("pi.render")
  local b = vim.api.nvim_create_buf(false, true)
  r.setup(b)
  r.reset(b)
  local function td(s)
    r.on_event(b, {
      type = "message_update",
      assistantMessageEvent = { type = "text_delta", delta = s },
    })
  end
  r.on_event(b, { type = "agent_start" })
  td("第一段：")
  td("这是逐词")
  td("流式输出")
  td("的文本。\n\n## 标题\n")
  td("- 列表项一\n- 列表项二\n- 列表项三\n")
  td("长行测试 ")
  td(string.rep("很长的中文无空格行内容", 30))
  td(" 继续")
  td("接在长行后面\n")
  td("新段落\n\n又一新段落\n\n")
  td("结尾。")
  r.on_event(b, { type = "agent_end" })

  local n = vim.api.nvim_buf_line_count(b)
  local pad_start = math.max(0, n - 2)
  for _, bn in ipairs(h.box_namespaces()) do
    local tops, bottoms = 0, 0
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(b, bn.ns, 0, -1, { details = true })) do
      local d = m[4] or {}
      if d.virt_lines_above and d.virt_lines then
        tops = tops + 1
      elseif d.virt_lines then
        bottoms = bottoms + 1
      end
      -- 所有 chrome 必须在正文区内: clamp 到缓冲区末尾的就是鬼框
      h.assert_truthy(m[2] < pad_start, "盒 ns=" .. bn.seq .. " 的 mark 落在 pad/缓冲区末尾 (row=" .. m[2] .. ") — 鬼框回归")
    end
    h.assert_truthy(tops <= 1, "顶规则重复×" .. tops)
    h.assert_truthy(bottoms <= 1, "底规则重复×" .. bottoms)
  end
  print("OK stream_no_ghost (流式后无 clamp 鬼规则)")
  vim.api.nvim_buf_delete(b, { force = true })
end

vim.api.nvim_buf_set_extmark = real_set_extmark
