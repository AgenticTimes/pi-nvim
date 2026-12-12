-- Hide-during-response contract (the "leader ai hides the UI while the LLM
-- streams" workflow):
--   1. user hides UI (<leader>ai) → a subagent spawn (subagent_windows=true)
--      must NOT force the UI back open; the viewer slot is still created so
--      it surfaces on the next toggle.
--   2. auto-summon when the UI was never opened still opens the UI.
--   3. when the response finishes while hidden, a message tells the user.
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local ui_open = false
package.loaded["pi.ui"] = {
  chat_buf = function()
    return vim.api.nvim_create_buf(false, true)
  end,
  chat_win = function()
    return nil
  end,
  is_open = function()
    return ui_open
  end,
  open = function()
    ui_open = true
  end,
  close = function()
    ui_open = false
  end,
  close_input = function() end,
  adopt_chat_buf = function() end,
  adopt_chat_win = function() end,
  open_input = function() end,
  refresh_title = function() end,
  conceal_explorer = function() end,
  ensure_backdrop = function() end,
}
package.loaded["pi.render"] = {
  attach_scroll = function() end,
  setup = function() end,
  reset = function() end,
  follow = function() end,
  repaint = function() end,
  toggle_tool_at_cursor = function()
    return false
  end,
  toggle_fold_kind = function() end,
  jump_message = function() end,
  on_event = function() end,
}
package.loaded["pi.compact_indicator"] = { hide = function() end }
package.loaded["pi.statusline"] = { repaint = function() end }
package.loaded["pi.session"] = {
  get = function()
    return {}
  end,
}
package.loaded["pi.client"] = {
  is_running = function()
    return true
  end,
  start = function() end,
  stop = function() end,
  send = function() end,
  set_on_event = function() end,
  new = function()
    return package.loaded["pi.client"]
  end,
}
package.loaded["pi.runtime"] = {
  bind_events = function() end,
  start_job = function() end,
  ensure_started = function() end,
}
package.loaded["pi.notify"] = { soft_notify = function() end }
package.loaded["pi.config"] = nil
package.loaded["pi.slots"] = nil
package.loaded["pi.subagent_wins"] = nil

require("pi.config").setup({
  subagent_windows = true,
  window = { width = 1, height = 1, layout = "float" },
})

vim.o.columns = 200
vim.o.lines = 60

local slots = require("pi.slots")
slots._reset_for_test()
slots.ensure_default()

local sw = require("pi.subagent_wins")
sw._reset_for_test()

-- User opened the UI, then hid it while a response was streaming.
slots.show()
h.assert_truthy(slots.is_visible(), "shown after show()")
slots.hide()
h.assert_false(slots.is_visible(), "hidden after hide()")

local msgs = {}
local orig_notify = vim.notify
vim.notify = function(m)
  msgs[#msgs + 1] = tostring(m)
end

-- Subagent spawns while hidden: viewer slot must be created, UI must stay hidden.
local handled = sw.handle({
  v = 1,
  op = "started",
  runId = "r-hide-1",
  agent = "scout",
  goal = "say hi",
})
vim.notify = orig_notify
h.assert_truthy(handled, "started handled")
h.assert_eq(slots.count(), 2, "viewer slot created")
h.assert_false(slots.is_visible(), "spawn must NOT re-show a user-hidden UI")

-- Re-toggle: viewer surfaces alongside the default slot.
slots.show()
h.assert_truthy(slots.is_visible(), "re-shown on toggle")
local live_n = 0
for _ in ipairs(slots.live()) do
  live_n = live_n + 1
end
h.assert_eq(live_n, 2, "viewer kept for re-show")

-- Response finishes while hidden → one message, none while visible.
slots.hide()
local p = slots.primary()
p.status = "busy"
msgs = {}
vim.notify = function(m)
  msgs[#msgs + 1] = tostring(m)
end
slots.on_primary_event({ type = "agent_end" })
vim.notify = orig_notify
h.assert_eq(#msgs, 1, "one completion message while hidden")
h.assert_truthy(msgs[1] and msgs[1]:find("pi", 1, true), "message mentions pi: " .. tostring(msgs[1]))

slots.show()
p.status = "busy"
msgs = {}
vim.notify = function(m)
  msgs[#msgs + 1] = tostring(m)
end
slots.on_primary_event({ type = "agent_end" })
vim.notify = orig_notify
h.assert_eq(#msgs, 0, "silent when visible")

-- Auto-summon preserved: UI never opened (never hidden by user) → spawn opens it.
slots._reset_for_test()
slots.ensure_default()
sw._reset_for_test()
local handled2 = sw.handle({
  v = 1,
  op = "started",
  runId = "r-auto-1",
  agent = "worker",
  goal = "g",
})
h.assert_truthy(handled2, "auto-summon case handled")
h.assert_truthy(slots.is_visible(), "auto-summon still opens UI when never hidden")

print("slots_hide_spawn_test ok")
