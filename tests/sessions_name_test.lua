-- session 列表必须显示 pi 写入的 session_info 名字。
-- pi CLI --name / RPC set_session_name 都追加 {"type":"session_info","name":...}
-- 条目（取最新一条，空名=清除）；pi.nvim 的 peek_meta 只认老格式
-- {"type":"session","name"}，导致命名会话在列表里显示回落到首条用户消息。
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local sessions = require("pi.sessions")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
local cwd = tmp .. "/proj"
vim.fn.mkdir(cwd, "p")

local dir = sessions.session_dir_for(cwd)
vim.fn.mkdir(vim.fn.fnamemodify(dir, ":h"), "p")
vim.fn.mkdir(dir, "p")

local function write_jsonl(name, entries)
  local lines = {}
  for _, e in ipairs(entries) do
    lines[#lines + 1] = vim.json.encode(e)
  end
  vim.fn.writefile(lines, dir .. "/" .. name)
end

-- pi 真实格式：session header + session_info 命名 + 首条用户消息
write_jsonl("a.jsonl", {
  { type = "session", id = "s1", cwd = cwd, timestamp = "2026-12-09T10:00:00Z" },
  { type = "session_info", id = "e1", parentId = "s1", timestamp = "2026-12-09T10:01:00Z", name = "GPU 驱动分析" },
  { type = "message", id = "m1", parentId = "e1", timestamp = "2026-12-09T10:02:00Z", message = { role = "user", content = "帮我分析这个驱动的行为" } },
})

-- 老格式（header 自带 name）也应继续工作
write_jsonl("b.jsonl", {
  { type = "session", id = "s2", cwd = cwd, timestamp = "2026-12-09T11:00:00Z", name = "老格式名字" },
  { type = "message", id = "m2", parentId = "s2", timestamp = "2026-12-09T11:01:00Z", message = { role = "user", content = "老格式的首条" } },
})

-- 最新一条 session_info 生效（后写覆盖前写）
write_jsonl("c.jsonl", {
  { type = "session", id = "s3", cwd = cwd, timestamp = "2026-12-09T12:00:00Z" },
  { type = "session_info", id = "e2", parentId = "s3", timestamp = "2026-12-09T12:01:00Z", name = "旧名" },
  { type = "session_info", id = "e3", parentId = "e2", timestamp = "2026-12-09T12:02:00Z", name = "新名" },
})

-- 尾部 append 的重命名（pi setSessionName 的真实形态）：必须被读到
write_jsonl("d.jsonl", {
  { type = "session", id = "s4", cwd = cwd, timestamp = "2026-12-09T13:00:00Z" },
  { type = "message", id = "m4", parentId = "s4", timestamp = "2026-12-09T13:01:00Z", message = { role = "user", content = "改名前的首条消息" } },
  { type = "message", id = "m5", parentId = "m4", timestamp = "2026-12-09T13:02:00Z", message = { role = "assistant", content = "好的" } },
  { type = "session_info", id = "e9", parentId = "m5", timestamp = "2026-12-09T13:59:00Z", name = "尾部改的新名" },
})

-- 空名 = 显式清除：回落到 preview
write_jsonl("e.jsonl", {
  { type = "session", id = "s5", cwd = cwd, timestamp = "2026-12-09T14:00:00Z" },
  { type = "session_info", id = "e5", parentId = "s5", timestamp = "2026-12-09T14:01:00Z", name = "先起个名" },
  { type = "message", id = "m6", parentId = "e5", timestamp = "2026-12-09T14:02:00Z", message = { role = "user", content = "清除名字测试的首条" } },
  { type = "session_info", id = "e6", parentId = "m6", timestamp = "2026-12-09T14:59:00Z", name = "" },
})

local items = sessions.list(cwd)
h.assert_eq(#items, 5, "5 个 session 文件")

local by_file = {}
for _, it in ipairs(items) do
  by_file[vim.fn.fnamemodify(it.path, ":t")] = it.label
end
h.assert_truthy(by_file["a.jsonl"]:find("GPU 驱动分析", 1, true) ~= nil,
  "session_info 名字必须显示，实际 label: " .. by_file["a.jsonl"])
h.assert_truthy(by_file["b.jsonl"]:find("老格式名字", 1, true) ~= nil,
  "老格式 header name 继续工作，实际 label: " .. by_file["b.jsonl"])
h.assert_truthy(by_file["c.jsonl"]:find("新名", 1, true) ~= nil,
  "最新 session_info 覆盖旧的，实际 label: " .. by_file["c.jsonl"])
h.assert_truthy(by_file["c.jsonl"]:find("旧名", 1, true) == nil,
  "旧 session_info 名不应再显示，实际 label: " .. by_file["c.jsonl"])
h.assert_truthy(by_file["d.jsonl"]:find("尾部改的新名", 1, true) ~= nil,
  "尾部 append 的改名必须生效，实际 label: " .. by_file["d.jsonl"])
h.assert_truthy(by_file["e.jsonl"]:find("清除名字测试的首条", 1, true) ~= nil,
  "空名=显式清除，回落 preview，实际 label: " .. by_file["e.jsonl"])
h.assert_truthy(by_file["e.jsonl"]:find("先起个名", 1, true) == nil,
  "清除后不应再显示旧名，实际 label: " .. by_file["e.jsonl"])

vim.fn.delete(tmp, "rf")
print("sessions_name_test ok")
