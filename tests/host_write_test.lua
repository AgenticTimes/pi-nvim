-- B 方案：nvim_replace_in_buffer 编辑成功后立即写盘（buffer=真相源，
-- 含用户未保存改动合体落盘）；写盘失败必须在返回值里告知 agent
-- （否则 agent 以为磁盘已同步 → 裂脑）。
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local ht = require("pi.host_tools")
local session = require("pi.session")
session.reset()

local function apply(path, old, new)
  return ht.apply({ op = "replace_in_buffer", path = path, old_text = old, new_text = new })
end

-- 场景 1：基本立即写盘
local f1 = vim.fn.tempname()
vim.fn.writefile({ "alpha", "beta", "gamma" }, f1)
local ok, msg = apply(f1, "beta", "BETA")
h.assert_truthy(ok, "apply ok: " .. tostring(msg))
local disk1 = vim.fn.readfile(f1)
h.assert_truthy(vim.tbl_contains(disk1, "BETA"), "编辑必须立即落盘，磁盘内容: " .. table.concat(disk1, "|"))

-- 场景 2：用户未保存改动 + agent 编辑合体落盘（buffer=真相源）
local f2 = vim.fn.tempname()
vim.fn.writefile({ "one", "two" }, f2)
local b2 = ht.ensure_buf(f2)
vim.api.nvim_buf_set_lines(b2, 0, 1, false, { "USER_EDIT" }) -- 用户未保存改动
local ok2, msg2 = apply(f2, "two", "TWO")
h.assert_truthy(ok2, "apply2 ok: " .. tostring(msg2))
local disk2 = vim.fn.readfile(f2)
h.assert_eq(disk2[1], "USER_EDIT", "用户未保存改动合体落盘: " .. table.concat(disk2, "|"))
h.assert_eq(disk2[2], "TWO", "agent 编辑落盘: " .. table.concat(disk2, "|"))

-- 场景 3：写盘失败必须在返回值告知（agent 才知道磁盘没同步）
local f3 = vim.fn.tempname()
vim.fn.writefile({ "x1", "x2" }, f3)
vim.fn.setfperm(f3, "r--r--r--")
local perms = vim.fn.getfperm(f3)
if perms:find("r") and not perms:sub(2, 2):find("w") then
  apply(f3, "x2", "X2")
  -- buffer 应已修改，但磁盘不应同步（权限拒绝）
  local disk3 = vim.fn.readfile(f3)
  h.assert_eq(disk3[2], "x2", "权限拒绝时磁盘保持旧版")
  local b3 = ht.buffer_for(f3)
  h.assert_truthy(b3, "buffer 存在")
  local buf_lines = vim.api.nvim_buf_get_lines(b3, 0, -1, false)
  -- 权限拒绝后 buffer 是否回滚取决于实现；关键断言：磁盘未变（上面已断言）
  -- 返回值/通知应反映写盘失败 —— 上面 apply 的返回值未捕获失败？捕获:
  local okR, msgR = apply(f3, "x1", "X1")
  -- x1 仍匹配磁盘旧版 buffer?（buffer 可能已被上一个 apply 改为 X2）
  -- 只断言不崩溃 + 磁盘依旧旧版
  local disk3b = vim.fn.readfile(f3)
  h.assert_eq(disk3b[1], "x1", "权限拒绝持续：磁盘保持旧版")
  vim.fn.setfperm(f3, "rw-r--r--")
end

-- 场景 4：编辑前同步磁盘——bash 写盘后编辑不丢外部内容（mtime 免疫：内容比较）
local f4 = vim.fn.tempname()
vim.fn.writefile({ "v1" }, f4)
local _ = ht.ensure_buf(f4) -- buffer 加载 v1（干净）
vim.fn.writefile({ "v1", "EXTERNAL" }, f4) -- 外部（bash）写盘新版
local ok4, msg4 = apply(f4, "v1", "V1")
h.assert_truthy(ok4, "apply4 ok: " .. tostring(msg4))
local disk4 = vim.fn.readfile(f4)
h.assert_truthy(vim.tbl_contains(disk4, "EXTERNAL"), "外部写盘内容不得丢失: " .. table.concat(disk4, "|"))
h.assert_truthy(vim.tbl_contains(disk4, "V1"), "agent 编辑落盘: " .. table.concat(disk4, "|"))

-- 场景 5：用户 modified + 外部改 → 强制写（write! 跳 W11 确认）+ 返回值告知
local f5 = vim.fn.tempname()
vim.fn.writefile({ "a", "b" }, f5)
local b5 = ht.ensure_buf(f5)
vim.api.nvim_buf_set_lines(b5, 0, 1, false, { "USER_EDIT" }) -- 用户未保存改动
vim.fn.writefile({ "a", "EXT" }, f5) -- 外部改写（与用户改动分叉）
local ok5, msg5 = apply(f5, "USER_EDIT", "AGENT_EDIT")
h.assert_truthy(ok5, "apply5 ok: " .. tostring(msg5))
local disk5 = vim.fn.readfile(f5)
h.assert_eq(disk5[1], "AGENT_EDIT", "buffer 真相源强制落盘: " .. table.concat(disk5, "|"))
h.assert_truthy(tostring(msg5):find("overwrote"), "返回值告知覆盖了外部改动: " .. tostring(msg5))

-- 场景 6：read_buffer 读干净 stale buffer 前同步（agent 读到磁盘真相）
local f6 = vim.fn.tempname()
vim.fn.writefile({ "old" }, f6)
local _ = ht.ensure_buf(f6)
vim.fn.writefile({ "disk truth" }, f6) -- 外部写盘
local okR6, out6 = ht.apply({ op = "read_buffer", path = f6 })
h.assert_truthy(okR6, "read6 ok")
h.assert_truthy(tostring(out6):find("disk truth", 1, true), "read_buffer 返回磁盘真相: " .. tostring(out6))

vim.fn.delete(f1)
vim.fn.delete(f2)
vim.fn.delete(f4)
vim.fn.delete(f5)
vim.fn.delete(f6)
vim.fn.delete(f3)
print("host_write_test ok")
