-- Streaming boundary regressions:
--  * text → tool → text must never merge answer text onto tool output lines
--    (the visible "上一行和正在输出的文字重叠到一行" bug).
--  * plain in-box streaming must still merge mid-line deltas.
--  * incremental box growth must not stack chrome extmarks and the bottom
--    border must sit on the current last row (the deferred-paint staleness
--    that read as last-line jitter).
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.render"] = nil
local render = require("pi.render")

local function new_chat()
  local b = vim.api.nvim_create_buf(false, true)
  render.setup(b)
  render.reset(b)
  render.on_event(b, { type = "agent_start" })
  return b
end

local function text_delta(b, s)
  render.on_event(b, {
    type = "message_update",
    assistantMessageEvent = { type = "text_delta", delta = s },
  })
end

local function run_tool(b, name, args, err)
  render.on_event(b, {
    type = "tool_execution_start",
    toolCallId = "t1",
    toolName = name,
    args = args,
  })
  render.on_event(b, {
    type = "tool_execution_end",
    toolCallId = "t1",
    toolName = name,
    isError = err ~= nil,
    result = err or "ok",
  })
end

local function find_line(b, needle)
  local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
  for i, l in ipairs(lines) do
    if l:find(needle, 1, true) then
      return i, l
    end
  end
  return nil
end

-- 1) text without trailing newline → failing bash tool → text resumes:
--    answer text must start on its own line, error lines must stay intact.
do
  local b = new_chat()
  text_delta(b, "我先看看:")
  run_tool(b, "bash", { command = "cat x" }, "cat: x: No such file\nexit 1")
  text_delta(b, "结论是")
  local _, err_line = find_line(b, "! exit 1")
  h.assert_truthy(err_line == "  ! exit 1", "tool error line intact, got: " .. tostring(err_line))
  local i, ans = find_line(b, "结论是")
  h.assert_truthy(i, "answer line exists")
  h.assert_eq(ans, "结论是", "answer text must not merge onto tool output: " .. tostring(ans))
  h.assert_false(err_line:find("结论", 1, true), "no tool/answer overlap")
end

-- 1b) successful tool between text deltas: same invariant.
do
  local b = new_chat()
  text_delta(b, "看看")
  run_tool(b, "bash", { command = "ls" }, nil)
  text_delta(b, "继续")
  local i, ans = find_line(b, "继续")
  h.assert_truthy(i, "answer line exists after successful tool")
  h.assert_eq(ans, "继续", "answer intact after successful tool: " .. tostring(ans))
end

-- 2) plain streaming keeps merging inside the box.
do
  local b = new_chat()
  text_delta(b, "ab")
  text_delta(b, "cd")
  local _, l = find_line(b, "abcd")
  h.assert_eq(l, "abcd", "mid-line deltas still merge: " .. tostring(l))
  text_delta(b, "x\n")
  text_delta(b, "y")
  local _, y = find_line(b, "y")
  h.assert_truthy(y == "y", "post-newline delta starts a new line: " .. tostring(y))
end

-- 3) thinking without trailing newline → answer text: no merge onto thinking row.
do
  local b = new_chat()
  render.on_event(b, {
    type = "message_update",
    assistantMessageEvent = { type = "thinking_delta", delta = "思考中" },
  })
  render.on_event(b, {
    type = "message_update",
    assistantMessageEvent = { type = "thinking_end" },
  })
  text_delta(b, "答案")
  local _, t = find_line(b, "思考中")
  h.assert_truthy(t == "思考中", "thinking line intact: " .. tostring(t))
  local _, a = find_line(b, "答案")
  h.assert_truthy(a == "答案", "answer on its own line: " .. tostring(a))
end

-- 4) incremental growth: no chrome stacking, bottom border on the live row.
do
  local b = new_chat()
  text_delta(b, "第一行\n")
  for i = 1, 5 do
    text_delta(b, "增长行" .. i .. "\n")
  end
  local ns = h.last_box_ns(b)
  h.assert_truthy(ns, "assistant box painted")
  local marks = h.box_marks(b, ns)
  local min_row, max_row
  for _, m in ipairs(marks) do
    if not min_row or m[2] < min_row then
      min_row = m[2]
    end
    if not max_row or m[2] > max_row then
      max_row = m[2]
    end
  end
  local rows = max_row - min_row + 1
  -- per row: left bar + right border; plus exactly one top rule and one bottom rule
  h.assert_eq(#marks, rows * 2 + 2, "no stacked chrome after 5 growths: rows=" .. rows .. " marks=" .. #marks)
  -- bottom rule (╰ …) must sit on the last covered row, not one row above
  local bottom_row
  for _, m in ipairs(marks) do
    local d = m[4] or {}
    if d.virt_lines and not d.virt_lines_above then
      local first = ""
      for _, chunk in ipairs(d.virt_lines[1] or {}) do
        first = first .. (chunk[1] or "")
      end
      if first:find("╰", 1, true) then
        bottom_row = m[2]
      end
    end
  end
  h.assert_eq(bottom_row, max_row, "bottom border follows the streaming last row (staleness fix)")
end

print("stream_boundary_test: all assertions passed")
