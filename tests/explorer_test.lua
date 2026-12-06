local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

-- Fake nvim-tree.api so no plugin install is needed.
local visible = true
local closed, opened = 0, 0
package.loaded["nvim-tree.api"] = {
  tree = {
    is_visible = function() return visible end,
    close = function() visible = false; closed = closed + 1 end,
    open = function() visible = true; opened = opened + 1 end,
  },
}

package.loaded["pi.ui"] = nil
local ui = require("pi.ui")

-- Tree open; pi UI comes up and conceal runs twice (slots.show + ui.open).
ui.conceal_explorer()
ui.conceal_explorer()
h.assert_eq(closed, 1, "conceal closes the tree exactly once")
h.assert_false(visible, "tree hidden while pi UI is up")

-- Toggling pi back off must restore the explorer (regression: the second
-- conceal used to wipe tree_was_open, so restore became a no-op).
ui.restore_explorer()
h.assert_eq(opened, 1, "restore reopens the tree once")
h.assert_truthy(visible, "tree visible again after restore")

-- A second full toggle cycle behaves the same.
ui.conceal_explorer()
ui.conceal_explorer()
ui.restore_explorer()
h.assert_eq(closed, 2, "second cycle closes the tree again")
h.assert_eq(opened, 2, "second cycle restores the tree again")

-- Triple conceal with the tree visible only at the start: one close,
-- then no-ops — the pending-restore flag must survive all of them.
ui.conceal_explorer()
ui.conceal_explorer()
ui.conceal_explorer()
h.assert_eq(closed, 3, "only one close across triple conceal")
h.assert_false(visible, "tree stays hidden across repeated conceals")
ui.restore_explorer()
h.assert_eq(opened, 3, "restore reopens after repeated no-op conceals")

package.loaded["pi.ui"] = nil
package.loaded["nvim-tree.api"] = nil
