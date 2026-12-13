-- 会话改名:非活跃会话按 pi 的 session_info 追加;列表能读到新名字;browse 能打开
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.sessions"] = nil
local sessions = require("pi.sessions")

local tmpdir = vim.fn.tempname()
vim.fn.mkdir(tmpdir, "p")
local path = tmpdir .. "/2026-13-13T00-00-00_abcd1234.jsonl"

local lines = {
  '{"type":"session","version":3,"id":"abcd1234","timestamp":"2026-13-13T00:00:00.000Z","cwd":"/tmp/x"}',
  '{"type":"message","id":"m1","parentId":"abcd1234","message":{"role":"user","content":"hello"}}',
}
local f = assert(io.open(path, "w"))
f:write(table.concat(lines, "\n") .. "\n")
f:close()

-- 1. 追加改名
local ok, err = sessions.rename_session(path, "  我的  会话  ")
h.assert_truthy(ok, "rename ok: " .. tostring(err))

local all = {}
for line in io.lines(path) do
  all[#all + 1] = line
end
local last = vim.json.decode(all[#all])
h.assert_eq(last.type, "session_info", "appended session_info")
h.assert_eq(last.name, "我的  会话", "name sanitized (trim only)")
h.assert_eq(last.parentId, "m1", "parentId = previous leaf id")
h.assert_truthy(type(last.id) == "string" and #last.id > 0, "has id")
h.assert_truthy(last.timestamp:match("Z$"), "iso timestamp")

-- 2. 空名字 = 显式清除
h.assert_truthy(sessions.rename_session(path, ""), "clear rename ok")
local cleared = {}
for line in io.lines(path) do
  cleared[#cleared + 1] = line
end
h.assert_eq(vim.json.decode(cleared[#cleared]).name, "", "empty name clears")

-- 3. list 能读到名字
h.assert_truthy(sessions.rename_session(path, "标题X"), "rename again ok")
local orig = sessions.session_dir_for
sessions.session_dir_for = function()
  return tmpdir
end
local items = sessions.list("/whatever")
h.assert_eq(#items, 1, "one session")
h.assert_eq(items[1].name, "标题X", "list exposes name")
h.assert_truthy(items[1].label:find("标题X", 1, true) ~= nil, "label shows name")

-- 4. browse 能开浮窗(不交互,只验证建窗/键位不报错)
sessions.browse({ cwd = "/whatever" })
local opened = false
for _, w in ipairs(vim.api.nvim_list_wins()) do
  local b = vim.api.nvim_win_get_buf(w)
  if vim.bo[b].filetype == "pi-sessions" then
    opened = true
    pcall(vim.api.nvim_win_close, w, true)
  end
end
h.assert_truthy(opened, "browse opened a pi-sessions window")

-- 5. 删除会话文件
h.assert_truthy(sessions.delete_session(path), "delete ok")
h.assert_truthy(vim.fn.filereadable(path) == 0, "session file removed")
local dok, _ = sessions.delete_session(path)
h.assert_truthy(not dok, "delete missing file fails")

sessions.session_dir_for = orig
vim.fn.delete(tmpdir, "rf")
print("sessions_rename_test ok")
