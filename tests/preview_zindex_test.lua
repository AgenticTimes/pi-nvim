-- <C-r> 工具预览浮窗必须浮在 chat 窗(z=55)之上 —— 曾因默认 zindex=50 被整个盖住
local h = dofile("tests/helpers.lua")
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path
require("pi.config").setup({ bootstrap = false })
local review = require("pi.review")

local function eq(got, want, msg)
  if got ~= want then
    error(("%s: got %s, want %s"):format(msg, vim.inspect(got), vim.inspect(want)), 0)
  end
end

-- 模拟 pi.nvim chat 浮窗(z=55, ui.lua 主窗层级)
local chat_buf = vim.api.nvim_create_buf(false, true)
local chat_win = vim.api.nvim_open_win(chat_buf, false, {
  relative = "editor",
  row = vim.o.lines - 10,
  col = 0,
  width = vim.o.columns,
  height = 10,
  style = "minimal",
  zindex = 55,
})
eq(vim.api.nvim_win_get_config(chat_win).zindex, 55, "chat 模拟窗层级就绪")

-- 打开工具预览
review.preview_tool({ "$ make check", "✓ ok" }, "ok 1 - a", " tool · full payload ")
local prev = vim.api.nvim_get_current_win()
local cfg = vim.api.nvim_win_get_config(prev)
eq(cfg.relative, "editor", "预览浮窗相对 editor")
assert(cfg.zindex and cfg.zindex > 55, "预览浮窗必须盖过 chat(z=55): z=" .. tostring(cfg.zindex))
-- 尺寸/位置在屏内
assert(cfg.height >= 5 and cfg.row + cfg.height <= vim.o.lines, "浮窗高度与 row 在屏内")
assert(cfg.width >= 20 and cfg.col + cfg.width <= vim.o.columns, "浮窗宽度与 col 在屏内")

-- 内容: full + output 分隔
local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(prev), 0, -1, false)
local joined = table.concat(lines, "\n")
assert(joined:find("make check", 1, true), "含命令行")
assert(joined:find("── output ──", 1, true), "含 output 分隔")
assert(joined:find("ok 1 %- a"), "含输出")

-- q 关闭
vim.api.nvim_win_close(prev, true)
assert(not vim.api.nvim_win_is_valid(prev), "q/关闭后浮窗失效")
vim.api.nvim_win_close(chat_win, true)
print("OK preview_zindex_test")
