-- 审阅角标 + <leader>ad 语义:is_open 状态机、右上角 winbar cue、AFTER 窗口 a/r 提示
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.runtime"] = {
  ensure_started = function() end,
  prompt = function() end,
  abort = function() end,
}
local chatwin ---@type integer
package.loaded["pi.ui"] = {
  chat_win = function()
    return chatwin
  end,
  is_open = function()
    return true
  end,
  open = function() end,
  focus_chat = function() end,
}
for _, m in ipairs({ "pi.config", "pi.session", "pi.review", "pi.render", "pi.statusline" }) do
  package.loaded[m] = nil
end

local config = require("pi.config")
local session = require("pi.session")
local review = require("pi.review")
local statusline = require("pi.statusline")

config.setup({ bootstrap = false })

local chat = vim.api.nvim_create_buf(false, true)
require("pi.render").setup(chat)
chatwin = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
  relative = "editor",
  row = 0,
  col = 0,
  width = 40,
  height = 5,
})

local function mkentry(rel, lines)
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, b, "pi://cue/" .. rel)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  return {
    path = "/tmp/" .. rel,
    rel = rel,
    before = { "old" },
    after = vim.list_extend({}, lines),
    buf = b,
    changed_row = 1,
    source = "buffer",
  }
end

-- 1) 有待审文件:右上角 winbar 出现 ◎ N 待审 · a/r(右对齐 %=)
h.assert_false(review.is_open(), "初始未打开审阅")
session.record_edit(mkentry("cue_a.txt", { "new-a" }))
session.record_edit(mkentry("cue_b.txt", { "new-b" }))
statusline.repaint()
local cue = statusline.review_cue()
h.assert_eq(cue, "◎ 2 待审 · a/r", "review_cue 文本")
h.assert_eq(statusline.text(), "Review · 2", "lualine 文本保持原样")
local wb = vim.api.nvim_get_option_value("winbar", { scope = "local", win = chatwin })
h.assert_truthy(wb:find("%%=", 1, false) ~= nil, "winbar 右对齐(%=): " .. wb)
h.assert_truthy(wb:find("◎ 2 待审 · a/r", 1, false) ~= nil, "winbar 含 a/r 提示: " .. wb)
h.assert_truthy(wb:find("PiReview", 1, false) ~= nil, "winbar 用 PiReview 高亮")

-- 2) preview 打开审阅:AFTER 窗口 winbar 右侧带 a accept · r reject
review.preview()
h.assert_truthy(review.is_open(), "preview 后 is_open")
local code_win = vim.api.nvim_get_current_win()
local cwb = vim.api.nvim_get_option_value("winbar", { scope = "local", win = code_win })
h.assert_truthy(cwb:find("AFTER", 1, false) ~= nil, "AFTER 标题: " .. cwb)
h.assert_truthy(cwb:find("a accept · r reject", 1, false) ~= nil, "a/r 提示: " .. cwb)

-- 3) 已打开时 <leader>ad 语义 = next(1) 跳到下一个待审文件
review.next(1)
h.assert_truthy(review.is_open(), "next 后仍打开")

-- 4) 队列清空:winbar cue 消失;quit 关闭审阅
session.reset()
statusline.repaint()
wb = vim.api.nvim_get_option_value("winbar", { scope = "local", win = chatwin })
h.assert_eq(wb, "", "无待审时 winbar 清空")
review.quit()
h.assert_false(review.is_open(), "quit 后 is_open=false")

pcall(vim.api.nvim_win_close, chatwin, true)
pcall(vim.api.nvim_buf_delete, chat, { force = true })
print("OK review_cue_test")
