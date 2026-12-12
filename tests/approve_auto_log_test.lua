-- approve auto-pass must leave a visible trace in the chat so the user can
-- audit what was allowed (then diff via <leader>ad review). Today the auto
-- branch responds silently — the user sees nothing when a write is allowed.
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local sent = {}
package.loaded["pi.client"] = {
  send = function(msg)
    sent[#sent + 1] = msg
  end,
}
local appends = {}
package.loaded["pi.render"] = {
  append = function(_, line)
    appends[#appends + 1] = line
  end,
  append_user = function() end,
}
local chat_buf = vim.api.nvim_create_buf(false, true)
package.loaded["pi.ui"] = {
  chat_buf = function()
    return chat_buf
  end,
}
package.loaded["pi.host_tools"] = { HOST_TITLE = "pi host tools" }
package.loaded["pi.notify"] = { soft_notify = function() end }
package.loaded["pi.subagent_wins"] = { handle_ui_request = function()
  return false
end }

package.loaded["pi.config"] = nil
package.loaded["pi.approve"] = nil
require("pi.config").setup({ approve = "auto" })

local approve = require("pi.approve")

-- Auto confirm: responds yes AND logs the decision to the chat.
local handled = approve.handle({
  type = "extension_ui_request",
  method = "confirm",
  id = "t1",
  title = "Allow write main.go?",
})
h.assert_truthy(handled, "confirm handled")
h.assert_eq(#sent, 1, "one response sent")
h.assert_eq(sent[1].confirmed, true, "auto-confirm = yes")
h.assert_eq(sent[1].id, "t1", "response id")
h.assert_truthy(vim.wait(300, function()
  return #appends > 0
end), "decision logged (scheduled)")
h.assert_truthy(appends[1]:find("Allow write main.go", 1, true), "log carries title: " .. tostring(appends[1]))
h.assert_truthy(appends[1]:find("yes", 1, true), "log carries outcome: " .. tostring(appends[1]))

-- Auto select: picks first option AND logs it.
appends = {}
local handled2 = approve.handle({
  type = "extension_ui_request",
  method = "select",
  id = "t2",
  title = "Pick model",
  options = {
    { label = "haiku", value = "haiku" },
    { label = "sonnet", value = "sonnet" },
  },
})
h.assert_truthy(handled2, "select handled")
h.assert_eq(#sent, 2, "second response sent")
h.assert_eq(sent[2].value, "haiku", "auto-select = first option")
h.assert_truthy(vim.wait(300, function()
  return #appends > 0
end), "select decision logged")
h.assert_truthy(appends[1]:find("Pick model", 1, true), "select log carries title: " .. tostring(appends[1]))

-- deny mode still responds and now leaves a trace too.
appends = {}
approve.set_mode("deny")
local handled3 = approve.handle({
  type = "extension_ui_request",
  method = "confirm",
  id = "t3",
  title = "Allow write utils.go?",
})
h.assert_truthy(handled3, "deny handled")
h.assert_eq(sent[3].confirmed, false, "deny-confirm = no")
h.assert_truthy(vim.wait(300, function()
  return #appends > 0
end), "deny decision logged")
h.assert_truthy(appends[1]:find("no", 1, true), "deny log carries outcome: " .. tostring(appends[1]))

-- Host-tool requests are never intercepted by approve.
local handled4 = approve.handle({
  type = "extension_ui_request",
  method = "confirm",
  id = "t4",
  title = "pi host tools",
})
h.assert_false(handled4, "host tools not intercepted")
h.assert_eq(#sent, 3, "no extra response for host tools")

print("approve_auto_log_test ok")
