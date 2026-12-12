-- 双 slot 并发流式：两个 chat buffer 同时接收 assistant delta 时，各自的
-- box chrome（边框）必须都完整生长并收口。流式状态曾是模块级单例
-- （asst_box / streaming_assistant / ...）——后开始的流抢走（或被顶掉）
-- 句柄，另一侧的边框停止生长/直接消失。
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.render"] = nil
local r = require("pi.render")

local function box_chrome(buf)
  local rows_with_bar, tops, bottoms = {}, 0, 0
  for _, bn in ipairs(h.box_namespaces()) do
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, bn.ns, 0, -1, { details = true })) do
      local d = m[4] or {}
      if d.virt_text then
        rows_with_bar[m[2]] = true
      end
      if d.virt_lines_above and d.virt_lines then
        tops = tops + 1
      elseif d.virt_lines then
        bottoms = bottoms + 1
      end
    end
  end
  local n = 0
  for _ in pairs(rows_with_bar) do
    n = n + 1
  end
  return n, tops, bottoms
end

local function delta(s)
  return { type = "message_update", assistantMessageEvent = { type = "text_delta", delta = s } }
end

local A = vim.api.nvim_create_buf(false, true)
local B = vim.api.nvim_create_buf(false, true)
r.setup(A)
r.reset(A)
r.setup(B)
r.reset(B)

-- A 开始流式，两条正文
r.on_event(A, delta("甲一\n甲二"))
-- B 在 A 未结束时开始流式
r.on_event(B, delta("乙一\n乙二"))
-- 两边继续
r.on_event(A, delta("\n甲三"))
r.on_event(B, delta("\n乙三"))
-- 两边收尾
r.on_event(A, { type = "agent_end" })
r.on_event(B, { type = "agent_end" })

local a_rows, a_tops, a_bottoms = box_chrome(A)
local b_rows, b_tops, b_bottoms = box_chrome(B)
h.assert_eq(a_rows, 3, "A: 3 行正文都要有 bar chrome (边框消失=" .. (3 - a_rows) .. " 行)")
h.assert_eq(a_bottoms, 1, "A: 恰好一个底框，收 " .. a_bottoms)
h.assert_eq(b_rows, 3, "B: 3 行正文都要有 bar chrome (边框消失=" .. (3 - b_rows) .. " 行)")
h.assert_eq(b_bottoms, 1, "B: 恰好一个底框，收 " .. b_bottoms)

-- 场景 2：「一次响应拆进多个框」——A 先结束会清掉全局流式 flag/句柄
--（旧单例代码），B 的下一个 delta 便会另开一个新框。per-buf 后 B 的
-- 响应必须始终在一个框里（恰好一个顶框 + 一个底框）。
local C = vim.api.nvim_create_buf(false, true)
local D = vim.api.nvim_create_buf(false, true)
r.setup(C)
r.reset(C)
r.setup(D)
r.reset(D)

r.on_event(C, delta("丙一"))
r.on_event(D, delta("丁一"))
-- C 先结束（清它自己的状态——不得影响 D）
r.on_event(C, { type = "agent_end" })
-- D 继续流式：不得另开新框
r.on_event(D, delta("\n丁二"))
r.on_event(D, delta("\n丁三"))
r.on_event(D, { type = "agent_end" })

local d_rows, d_tops, d_bottoms = box_chrome(D)
h.assert_eq(d_tops, 1, "D: 整个响应恰一个顶框，另开新框=" .. (d_tops - 1))
h.assert_eq(d_bottoms, 1, "D: 恰好一个底框，拆框=" .. d_bottoms)
h.assert_eq(d_rows, 3, "D: 3 行正文都要有 bar chrome")

print("render_dual_stream_test ok (A: " .. a_rows .. " bar/" .. a_bottoms .. " bottom, B: " .. b_rows .. " bar/" .. b_bottoms .. " bottom; D: " .. d_rows .. " bar/" .. d_tops .. " top/" .. d_bottoms .. " bottom)")
