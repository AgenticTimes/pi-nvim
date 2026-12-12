-- 宽度缓存 per-buf：B 的窗口关闭后，B 的流式 wrap 必须用 B 自己的
-- 历史宽度，不得用 A（另一 slot 窗口）污染的 last_avail 单例 —— 否则
-- 行超宽、右边框列/┘ 被窗口右缘裁掉（“边框消失”的宽度形态）。
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.render"] = nil
local r = require("pi.render")

-- headless 的 getwininfo 宽度不可靠（一律报 columns）；清空后 bubble_avail
-- 会走 nvim_win_get_width —— 它在 headless 下返回准确的配置宽度。
vim.fn.getwininfo = function()
  return {}
end
-- headless 默认 columns=80 会把宽窗 clamp 掉；开大才能开 120 宽的窗
vim.o.columns = 200

local A = vim.api.nvim_create_buf(false, true)
local B = vim.api.nvim_create_buf(false, true)
r.setup(A)
r.reset(A)
r.setup(B)
r.reset(B)

local wide = vim.api.nvim_open_win(A, false, { relative = "editor", width = 120, height = 10, row = 0, col = 0 })
local narrow = vim.api.nvim_open_win(B, false, { relative = "editor", width = 60, height = 10, row = 0, col = 0 })

local function delta(s)
  return { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = s } }
end

-- B 在窄窗口下流一次 → 记住 B 的真实宽度
r.on_event(B, delta("乙初始"))
-- 关闭 B 的窗口（B 只剩 buffer）
vim.api.nvim_win_close(narrow, true)
-- A 在宽窗口下流一次 → 单例时代会污染 last_avail=120
r.on_event(A, delta("甲一"))

-- B 无窗口状态下继续流式：必须按 B 自己的历史宽度 wrap
local long = string.rep("乙字", 60) -- 120 显示宽
r.on_event(B, delta("\n" .. long))

-- 找到 B buffer 里最长的正文行（“乙字…”），断言它没按 A 的 120 宽画
local lines = vim.api.nvim_buf_get_lines(B, 0, -1, false)
local max_w = 0
for _, l in ipairs(lines) do
  if l:find("乙字", 1, true) then
    local w = vim.fn.strdisplaywidth(l)
    if w > max_w then
      max_w = w
    end
  end
end
h.assert_truthy(max_w <= 70, "B 的 wrap 宽度必须 ≤ B 窗口宽(60)，实际最宽行 " .. max_w
  .. " —— 用了 A 污染的宽度（右边框会被裁掉）")

vim.api.nvim_win_close(wide, true)
print("render_avail_per_buf_test ok (B 无窗 wrap 最宽行 " .. max_w .. " ≤ 70)")
