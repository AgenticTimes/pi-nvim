-- refresh_slot_title must skip nvim_win_set_config when the computed title
-- string is unchanged. message_update fires per streamed token; an
-- unconditional set_config per event re-configured the float dozens of times
-- per second (visible lag while pressing <leader>ai during a response).
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

package.loaded["pi.ui"] = {
  chat_buf = function()
    return vim.api.nvim_create_buf(false, true)
  end,
  chat_win = function()
    return nil
  end,
  is_open = function()
    return false
  end,
  open = function() end,
  close = function() end,
  close_input = function() end,
  adopt_chat_buf = function() end,
  adopt_chat_win = function() end,
  open_input = function() end,
  refresh_title = function() end,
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
package.loaded["pi.config"] = nil
package.loaded["pi.slots"] = nil

require("pi.config").setup({ bootstrap = false })

local slots = require("pi.slots")
slots._reset_for_test()
local s = slots.ensure_default()

h.assert_truthy(slots.refresh_slot_title, "refresh_slot_title exported for reuse/tests")

-- Real float so title config round-trips through nvim.
s.win = vim.api.nvim_open_win(s.chat_buf, false, {
  relative = "editor",
  width = 60,
  height = 8,
  row = 1,
  col = 1,
  style = "minimal",
  border = "rounded",
})
s.status = "busy"
s.goal = "cache test"
s.activity = "replying"

h.assert_eq(slots.refresh_slot_title(s), true, "first refresh applies config")
local cfg = vim.api.nvim_win_get_config(s.win)
local parts = {}
if type(cfg.title) == "table" then
  for _, chunk in ipairs(cfg.title) do
    if type(chunk) == "string" then
      parts[#parts + 1] = chunk
    elseif type(chunk) == "table" then
      parts[#parts + 1] = tostring(chunk[1])
    end
  end
else
  parts[#parts + 1] = tostring(cfg.title)
end
local title = table.concat(parts)
h.assert_truthy(title:find("cache test", 1, true), "title painted: " .. title)

h.assert_eq(slots.refresh_slot_title(s), false, "unchanged title skipped")

s.activity = "bash: rg"
h.assert_eq(slots.refresh_slot_title(s), true, "changed activity re-applies")

print("slots_title_cache_test ok")
