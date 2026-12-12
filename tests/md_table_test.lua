-- MD table repair + alignment tests.
-- Run: nvim -u NONE -l tests/md_table_test.lua
local h = dofile("tests/helpers.lua")
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path
local T = require("pi.render.text")

local fails = 0
local function eq(got, want, msg)
  if got ~= want then
    fails = fails + 1
    print(("FAIL %s\n  got:  %s\n  want: %s"):format(msg, vim.inspect(got), vim.inspect(want)))
  else
    print("pass " .. msg)
  end
end

-- ── Scenario 1: glm 破碎表格归并（用户实拍形态）──────────────────────────
-- 模型把单元格撕成多行：`| 项 |` 行后跟无管道的 `内容` 碎片、分隔行被撕开。
local broken = {
  "| 项       |",
  "内容          |",
  "| -------- |",
  "| 接线     | DeviceState 增 checkpointManager |",
  "写辅助                                        |",
}
local merged = T.merge_md_fragments(broken)
eq(#merged, 3, "S1 破碎 5 行归并为 3 行")
eq(merged[1], "| 项 | 内容 |", "S1 内容碎片拼回表头单元格")
eq(merged[2], "| -------- |", "S1 分隔行完整")
eq(merged[3], "| 接线 | DeviceState 增 checkpointManager 写辅助 |", "S1 尾部碎片拼回单元格")

-- ── Scenario 2: 归并后对齐 ─────────────────────────────────────────────
local aligned = T.align_md_table(merged)
eq(#aligned, 3, "S2 对齐保持 3 行")
eq(T.disp_w(aligned[1]), T.disp_w(aligned[3]), "S2 表头与数据行等宽（列对齐）")
eq(aligned[2]:match("^| %-+ | %-+ |$") ~= nil, true, "S2 分隔行跟随列宽")
-- 表头行按列对齐：第一列 "项" 的宽度一致
eq(aligned[1]:match("^| 项 +%|") ~= nil, true, "S2 第一列 pad 到统一宽度")

-- ── Scenario 3: 超宽截断（budget 限制）──────────────────────────────────
local long_cell = string.rep("很长的中文单元格内容", 20)
local fat = { "| 标题 | " .. long_cell .. " |", "| --- | --- |" }
local cap = T.align_md_table(fat, 60)
eq(T.disp_w(cap[1]) <= 60, true, "S3 超宽行被压到 budget 内")
eq(cap[1]:find("…", 1, true) ~= nil, true, "S3 截断带省略号")
eq(cap[2]:find("…", 1, true), nil, "S3 分隔行不截断")

-- ── Scenario 4: 不误伤普通文本（无 sep 行的块原样返回）───────────────────
local prose = { "普通一行", "没有管道符号", "也没分隔行" }
eq(table.concat(T.merge_md_fragments(prose), "\n"), table.concat(prose, "\n"), "S4 无管道普通文本不归并")


-- ── S5 集成：流式破碎表格 → realign 后对齐 ──────────────────────────────
do
  vim.opt.runtimepath:prepend(h.root)
  require("pi.config").setup({ bootstrap = false })
  local r = require("pi.render")
  local b = vim.api.nvim_create_buf(false, true)
  vim.o.columns = 160
  r.setup(b)
  local broken_stream = "| 项       |\n内容          |\n| -------- | -------- |\n| 接线     | DeviceState 增 checkpointManager |\n写辅助                                        |\n"
  r.on_event(b, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = broken_stream } })
  r.on_event(b, { type = "agent_end" })
  local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
  local nonblank = {}
  for _, l in ipairs(lines) do
    if vim.trim(l) ~= "" then
      nonblank[#nonblank + 1] = vim.trim(l)
    end
  end
  local tbl = {}
  for _, l in ipairs(nonblank) do
    if l:find("|", 1, true) then
      tbl[#tbl + 1] = l
    end
  end
  eq(#tbl, 3, "S5 破碎流归并后 3 个表格行")
  eq(tbl[1]:find("项", 1, true) and tbl[1]:find("内容", 1, true) and tbl[1]:find("写辅助", 1, true) == nil, true, "S5 表头拼回、尾部碎片不在表头")
  eq(tbl[3]:find("写辅助", 1, true) ~= nil, true, "S5 尾部碎片拼回数据行")
  eq(T.disp_w(tbl[1]), T.disp_w(tbl[2]), "S5 表头/分隔行等宽（列对齐）")
end

os.exit(fails == 0 and 0 or 1)
