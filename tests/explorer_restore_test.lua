local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

-- Simulate nvim-tree: open → conceal (possibly twice via slots.show+ui.open) → hide restores.
local tree_visible = true
local open_count = 0
local close_count = 0
package.loaded["nvim-tree.api"] = {
  tree = {
    is_visible = function()
      return tree_visible
    end,
    close = function()
      close_count = close_count + 1
      tree_visible = false
    end,
    open = function()
      open_count = open_count + 1
      tree_visible = true
    end,
  },
}

package.loaded["pi.config"] = nil
package.loaded["pi.ui"] = nil
package.loaded["pi.slots"] = nil
package.loaded["pi.render"] = {
  setup = function() end,
  reset = function() end,
  on_event = function() end,
  stick = function() end,
  attach_scroll = function() end,
  follow = function() end,
  toggle_tool_at_cursor = function()
    return false
  end,
  jump_message = function() end,
  toggle_fold_kind = function() end,
}
package.loaded["pi.runtime"] = {
  ensure_started = function() end,
  bind_events = function() end,
  start_job = function(client)
    client.job_id = 1
    return 1
  end,
}
package.loaded["pi.session"] = {
  get = function()
    return { status = "idle", session_name = nil }
  end,
  title_bits = function()
    return "test"
  end,
}
package.loaded["pi.statusline"] = { repaint = function() end }
package.loaded["pi.input"] = { setup = function() end }
package.loaded["pi.client"] = nil

require("pi.config").setup({
  bootstrap = false,
  summon_key = "",
  window = { layout = "float", border = "rounded", winblend = 0 },
})

local slots = require("pi.slots")
slots._reset_for_test()

-- <leader>ai show: slots.show → conceal_explorer, then ui.open → conceal_explorer again
slots.show()
h.assert_false(tree_visible, "explorer concealed while pi open")
h.assert_truthy(close_count >= 1, "tree.close called")

-- <leader>ai hide: must restore the explorer that was open before show
slots.hide()
h.assert_truthy(tree_visible, "explorer restored after hide")
h.assert_eq(open_count, 1, "tree.open called once on restore")

print("OK explorer_restore_test")
