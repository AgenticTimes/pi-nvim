-- 写盘安全回归:agent 编辑不经 accept 不落盘;用户未保存改动永不被覆盖
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

-- 隔离:禁 runtime,真实加载 session/review/render/host_tools/ui
package.loaded["pi.runtime"] = {
  ensure_started = function() end,
  prompt = function() end,
  abort = function() end,
}
for _, m in ipairs({ "pi.config", "pi.session", "pi.review", "pi.render", "pi.host_tools", "pi.ui" }) do
  package.loaded[m] = nil
end

local config = require("pi.config")
local session = require("pi.session")
local review = require("pi.review")
local render = require("pi.render")
local host = require("pi.host_tools")

config.setup({ bootstrap = false })
config.opts.write_on_accept = true
config.opts.write_on_agent_end = false

local chat = vim.api.nvim_create_buf(false, true)
render.setup(chat)

local tmp = {}
local function mkfile(lines)
  local path = vim.fn.tempname() .. "_" .. tostring(#tmp) .. ".txt"
  vim.fn.writefile(lines, path)
  tmp[#tmp + 1] = { path = path, bufs = {} }
  return path
end

local function mkbuf(path, lines)
  -- bufadd+bufload 才是真正读盘的 file-backed buffer;create_buf+set_name
  -- 会让 :w 报 E13(File exists),测不出真实写盘行为
  local b = vim.fn.bufadd(path)
  vim.fn.bufload(b)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  -- API set_lines 即使内容相同也会置 modified;按“干净 buffer”重置,
  -- 需要模拟未保存改动的用例再显式置 true
  vim.bo[b].modified = false
  return b
end

local function disk_is(path, lines)
  local d = vim.fn.readfile(path)
  if #d ~= #lines then
    return false
  end
  for i = 1, #d do
    if d[i] ~= lines[i] then
      return false
    end
  end
  return true
end

-- ---------------------------------------------------------------
-- 1) agent_end(note_pending_review)默认不再静默写盘
session.reset()
local f1 = mkfile({ "one", "two" })
local b1 = mkbuf(f1, { "one", "EDITED" })
vim.bo[b1].modified = true
session.record_edit({
  path = f1, rel = f1, before = { "one", "two" }, after = { "one", "EDITED" },
  buf = b1, changed_row = 2, source = "buffer",
})
render.note_pending_review(chat)
h.assert_truthy(disk_is(f1, { "one", "two" }), "agent_end 不得写盘:磁盘仍是 before")
h.assert_truthy(#session.touched() == 1, "entry 保留等待审阅")

-- 2) write_on_agent_end=true 恢复自动写盘,但跳过用户又改过的 buffer
session.reset()
local f2 = mkfile({ "a1" })
local b2 = mkbuf(f2, { "a1", "AGENT" }) -- agent 改过(=after)
vim.bo[b2].modified = true
session.record_edit({
  path = f2, rel = f2, before = { "a1" }, after = { "a1", "AGENT" },
  buf = b2, changed_row = 2, source = "buffer",
})
local f3 = mkfile({ "b1" })
local b3 = mkbuf(f3, { "b1", "USER-TYPED" }) -- 用户在 agent 改后又打了字
vim.bo[b3].modified = true
session.record_edit({
  path = f3, rel = f3, before = { "b1" }, after = { "b1", "AGENT" },
  buf = b3, changed_row = 2, source = "buffer",
})
config.opts.write_on_agent_end = true
render.note_pending_review(chat)
config.opts.write_on_agent_end = false
h.assert_truthy(disk_is(f2, { "a1", "AGENT" }), "自动写盘仅限与 after 一致的 buffer")
h.assert_truthy(disk_is(f3, { "b1" }), "用户打过字的 buffer 绝不写盘")

-- 3) accept(buffer 源)写盘;reject 回滚 buffer 且不碰磁盘
session.reset()
local f4 = mkfile({ "keep", "OLD" })
local b4 = mkbuf(f4, { "keep", "NEW" })
vim.bo[b4].modified = true
session.record_edit({
  path = f4, rel = f4, before = { "keep", "OLD" }, after = { "keep", "NEW" },
  buf = b4, changed_row = 2, source = "buffer",
})
review.open(1)
review.accept()
h.assert_truthy(disk_is(f4, { "keep", "NEW" }), "accept 写盘")

session.reset()
local f5 = mkfile({ "keep", "OLD" })
local b5 = mkbuf(f5, { "keep", "NEW" })
vim.bo[b5].modified = true
session.record_edit({
  path = f5, rel = f5, before = { "keep", "OLD" }, after = { "keep", "NEW" },
  buf = b5, changed_row = 2, source = "buffer",
})
review.open(1)
review.reject()
h.assert_truthy(disk_is(f5, { "keep", "OLD" }), "reject 不碰磁盘(agent 改动从未写盘)")
local lines5 = vim.api.nvim_buf_get_lines(b5, 0, -1, false)
h.assert_eq(lines5[2], "OLD", "reject 回滚 buffer")
h.assert_false(vim.bo[b5].modified, "reject 后 modified 与磁盘一致")

-- 4) reject 拒绝吃掉用户后续输入
session.reset()
local f6 = mkfile({ "x1" })
local b6 = mkbuf(f6, { "x1", "AGENT", "USER" })
vim.bo[b6].modified = true
session.record_edit({
  path = f6, rel = f6, before = { "x1" }, after = { "x1", "AGENT" },
  buf = b6, changed_row = 2, source = "buffer",
})
review.open(1)
local rejected = review.reject()
h.assert_false(rejected, "用户改过 → reject 不自动回滚")
h.assert_truthy(#session.touched() == 1, "entry 保留待手动处理")
local lines6 = vim.api.nvim_buf_get_lines(b6, 0, -1, false)
h.assert_eq(lines6[3], "USER", "用户输入未丢")
h.assert_truthy(disk_is(f6, { "x1" }), "磁盘未动")

-- 5) register_disk_change:buffer 与命令输出同源 → 镜像到 buffer
session.reset()
local f7 = mkfile({ "d1", "d2" })
local b7 = mkbuf(f7, { "d1", "d2" }) -- 未修改,与磁盘一致
vim.fn.writefile({ "d1", "D2-CMD" }, f7) -- bash 改盘
review.register_disk_change({
  path = f7, rel = f7, before = { "d1", "d2" }, after = { "d1", "D2-CMD" },
})
local t7 = session.touched()[1]
h.assert_truthy(t7 and t7.source == "disk", "disk 源 entry")
h.assert_eq(t7.buf, b7, "同源 buffer 用作 AFTER pane")
local lines7 = vim.api.nvim_buf_get_lines(b7, 0, -1, false)
h.assert_eq(lines7[2], "D2-CMD", "无未保存改动 → 镜像命令输出")

-- 6) register_disk_change:buffer 有未保存用户改动 → 绝不覆盖,用 scratch 预览
session.reset()
local f8 = mkfile({ "e1", "e2" })
local b8 = mkbuf(f8, { "e1", "e2", "USER" })
vim.bo[b8].modified = true
vim.fn.writefile({ "e1", "E2-CMD" }, f8) -- bash 改盘
review.register_disk_change({
  path = f8, rel = f8, before = { "e1", "e2" }, after = { "e1", "E2-CMD" },
})
local t8 = session.touched()[1]
h.assert_truthy(t8 and t8.source == "disk", "disk 源 entry(conflict)")
h.assert_truthy(t8.buf ~= b8, "预览用 scratch,不是用户 buffer")
local lines8 = vim.api.nvim_buf_get_lines(b8, 0, -1, false)
h.assert_eq(lines8[3], "USER", "用户未保存改动仍在")
h.assert_truthy(vim.bo[b8].modified, "用户 buffer modified 保持")
local scratch_lines = vim.api.nvim_buf_get_lines(t8.buf, 0, -1, false)
h.assert_eq(scratch_lines[2], "E2-CMD", "scratch 显示命令输出")

-- 7) reject(disk 源,同源 buffer):磁盘回滚 + buffer 重载
session.reset()
local f9 = mkfile({ "k1", "k2" })
local b9 = mkbuf(f9, { "k1", "k2" })
vim.fn.writefile({ "k1", "K2-CMD" }, f9)
review.register_disk_change({
  path = f9, rel = f9, before = { "k1", "k2" }, after = { "k1", "K2-CMD" },
})
review.open(1)
review.reject()
h.assert_truthy(disk_is(f9, { "k1", "k2" }), "disk 源 reject 还原磁盘")
local lines9 = vim.api.nvim_buf_get_lines(b9, 0, -1, false)
h.assert_eq(lines9[2], "k2", "同源 buffer 重载为磁盘内容")

-- 8) accept(disk 源,conflict buffer):磁盘保留命令版,用户 buffer 不动
session.reset()
local f10 = mkfile({ "z1", "z2" })
local b10 = mkbuf(f10, { "z1", "z2", "USER" })
vim.bo[b10].modified = true
vim.fn.writefile({ "z1", "Z2-CMD" }, f10)
review.register_disk_change({
  path = f10, rel = f10, before = { "z1", "z2" }, after = { "z1", "Z2-CMD" },
})
review.open(1)
review.accept()
h.assert_truthy(disk_is(f10, { "z1", "Z2-CMD" }), "accept 保留命令写盘结果")
local lines10 = vim.api.nvim_buf_get_lines(b10, 0, -1, false)
h.assert_eq(lines10[3], "USER", "accept 不覆盖用户未保存改动")
h.assert_eq(#session.touched(), 0, "accept 移除 entry")

-- cleanup
for _, it in ipairs(tmp) do
  for _, b in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
    if b.name == it.path then
      pcall(vim.api.nvim_buf_delete, b.bufnr, { force = true })
    end
  end
  pcall(vim.fn.delete, it.path)
end
pcall(vim.api.nvim_buf_delete, chat, { force = true })
print("OK write_safety_test")
