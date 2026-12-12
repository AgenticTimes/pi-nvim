-- Tool payload <C-r> preview + tighter collapse tests.
-- Run: nvim -u NONE -l tests/tool_payload_test.lua
local h = dofile("tests/helpers.lua")
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path
require("pi.config").setup({ bootstrap = false, auto_fold = true })
local T = require("pi.render.tools")
local r = require("pi.render")

local fails = 0
local function eq(got, want, msg)
  if got ~= want then
    fails = fails + 1
    print(("FAIL %s\n  got:  %s\n  want: %s"):format(msg, vim.inspect(got), vim.inspect(want)))
  else
    print("pass " .. msg)
  end
end

-- ── A1: 成功 bash（spacer body）折叠只留 1 空行 ────────────────────────
local full = { "", "  $ python3 - <<'EOF'", "  p='x.go'", "  EOF" }
local collapsed = T.collapse_tool_lines(full, false, false)
eq(#collapsed, 1, "A1 成功折叠为 1 行")
eq(collapsed[1], "", "A1 唯一行为空（chrome bar 之外的 body 全收）")

-- ── A2: 有错时保持可见 preview ──────────────────────────────────────────
local err_full = { "", "  $ bad-cmd", "  ! boom" }
local err_collapsed = T.collapse_tool_lines(err_full, false, true)
eq(#err_collapsed >= 2, true, "A2 出错折叠仍显示 preview 行")

-- ── B1: tool_full_at — 光标行在 box 上返回 full ────────────────────────
local b = vim.api.nvim_create_buf(false, true)
vim.o.columns = 120
r.setup(b)
r.on_event(b, { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = "好" } })
r.on_event(b, { type = "agent_end" })
local args = { command = "python3 -c 'print(42)'" }
r.on_event(b, { type = "tool_execution_start", toolCallId = "t1", toolName = "bash", args = args })
r.on_event(b, { type = "tool_execution_end", toolCallId = "t1", toolName = "bash", args = args, result = "42" })
local n = vim.api.nvim_buf_line_count(b)
local found_row = nil
for row0 = 0, n - 1 do
  if r.tool_full_at and r.tool_full_at(b, row0) then
    found_row = row0
    break
  end
end
eq(found_row ~= nil, true, "B1 工具行上能取到 payload")
local payload = found_row and r.tool_full_at(b, found_row)
eq(payload and #payload > 0, true, "B1 payload 非空（含命令行）")
eq(r.tool_full_at(b, 0), nil, "B1 非工具行返回 nil")

-- ── B2: tool_result_at — result 存在 box 上 ─────────────────────────────
local result = found_row and r.tool_result_at(b, found_row)
eq(result, "42", "B2 result 可取（浮窗显示输出用）")



-- ── B3: preview_tool 浮窗 — 内容 + q 关闭 ───────────────────────────────
do
  local rv = require("pi.review")
  rv.preview_tool({ "  $ python3 -c 'print(42)'", "  long", "  body" }, "42\nok")
  local wins = vim.api.nvim_list_wins()
  eq(#wins >= 1, true, "B3 浮窗已打开")
  local fbuf = vim.api.nvim_get_current_win()
  local txt = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(fbuf), 0, -1, false), "\n")
  eq(txt:find("python3", 1, true) ~= nil, true, "B3 命令全文在浮窗")
  eq(txt:find("── output ──", 1, true) ~= nil, true, "B3 输出分节头")
  eq(txt:find("42", 1, true) ~= nil, true, "B3 输出内容在浮窗")
  -- q 关闭
  vim.api.nvim_win_set_cursor(fbuf, { 1, 0 })
  vim.api.nvim_feedkeys("q", "x", false)
  vim.cmd("sleep 10m")
  eq(vim.api.nvim_win_is_valid(fbuf), false, "B3 q 关闭浮窗")
end



-- ── B4: think_full_at — thinking box 上 <C-r> 取全文 ─────────────────────
do
  local tb = vim.api.nvim_create_buf(false, true)
  r.setup(tb)
  local big = {}
  for i = 1, 50 do
    big[#big + 1] = "思考" .. i
  end
  r.on_event(tb, { type = "message_update", assistantMessageEvent = { type = "thinking_delta", delta = table.concat(big, "\n") } })
  r.on_event(tb, { type = "message_update", assistantMessageEvent = { type = "thinking_end" } })
  r.on_event(tb, { type = "agent_end" })
  local trow = nil
  for row0 = 0, vim.api.nvim_buf_line_count(tb) - 1 do
    if r.think_full_at(tb, row0) then
      trow = row0
      break
    end
  end
  eq(trow ~= nil, true, "B4 thinking box 行可取全文")
  local tf = trow and r.think_full_at(tb, trow)
  eq(tf and #tf > 40, true, "B4 thinking 全文未折叠丢失")
end

os.exit(fails == 0 and 0 or 1)
