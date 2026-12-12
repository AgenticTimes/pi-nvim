-- thinking 折叠行的边框：thinking 框折叠后（… +N lines ftk to expand）
-- 每个正文行仍须带 bar chrome —— 旧单例代码里 think_box 被另一路流式
-- 抢走后，折叠/展开的 paint 会丢边框。
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.render"] = nil
package.loaded["pi.config"] = nil
local r = require("pi.render")
require("pi.config").opts.auto_fold = true

local function bar_rows(buf)
  local rows = {}
  for _, bn in ipairs(h.box_namespaces()) do
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, bn.ns, 0, -1, { details = true })) do
      local d = m[4] or {}
      if d.virt_text then
        rows[m[2]] = true
      end
    end
  end
  return rows
end

local function think_ev(delta)
  return { type = "message_update", assistantMessageEvent = { type = "thinking_delta", delta = delta } }
end

local A = vim.api.nvim_create_buf(false, true)
local B = vim.api.nvim_create_buf(false, true)
r.setup(A)
r.reset(A)
r.setup(B)
r.reset(B)

-- A: 200 行 thinking
local big = {}
for i = 1, 200 do
  big[#big + 1] = "思考第" .. i .. "行"
end
r.on_event(A, { type = "message_update", assistantMessageEvent = { type = "thinking_delta", delta = table.concat(big, "\n") } })

-- B 同时也在流式 assistant 文本
r.on_event(B, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = "乙一\n乙二" } })

-- A 的 thinking 收口 + turn 结束 → agent_end 后手动 ftk 折叠（thinking 不自动折）
r.on_event(A, { type = "agent_end" })
r.toggle_fold_kind(A, "thinking")

-- 折叠后的行必须有 bar chrome：折叠行 "… +N lines" 是正文行
local lines = vim.api.nvim_buf_get_lines(A, 0, -1, false)
local fold_line_idx = nil
for i, l in ipairs(lines) do
  if l:find("… %+%d+ lines", 1, false) or l:find("… %+%d+", 1, false) then
    fold_line_idx = i - 1
  end
end
h.assert_truthy(fold_line_idx ~= nil, "agent_end 后 thinking 应已折叠出一行 … +N lines，实际最后几行: "
  .. table.concat({ lines[#lines - 3], lines[#lines - 2], lines[#lines - 1], lines[#lines] }, " / "))

local rows = bar_rows(A)
h.assert_truthy(rows[fold_line_idx] ~= nil, "折叠行 " .. fold_line_idx .. " 必须有 bar chrome (边框)")

-- B 不受影响
local b_rows = 0
for _ in pairs(bar_rows(B)) do
  b_rows = b_rows + 1
end
h.assert_eq(b_rows, 2, "B: 2 行正文都要有 bar chrome")

print("render_fold_chrome_test ok (fold 行 " .. fold_line_idx .. " 有框; B " .. b_rows .. " 行有框)")
