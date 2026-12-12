-- chat_preview: after agent_end the chat buffer's markdown preview
-- (render-markdown.nvim) flips on; agent_start/setup flip it off.
-- Runs headless (-u NONE): the real render-markdown is never on rtp, so we
-- stub its manager; an unstubbed require fails → no-op path is covered too.
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local calls = {}
package.loaded["render-markdown.core.manager"] = {
  set_buf = function(buf, on)
    calls[#calls + 1] = { buf = buf, on = on }
  end,
}

package.loaded["pi.render"] = nil
package.loaded["pi.config"] = nil
require("pi.config").setup({ bootstrap = false, markdown_preview = true })
local render = require("pi.render")

local b = vim.api.nvim_create_buf(false, true)
render.setup(b)
render.reset(b)

-- setup() disables preview on the chat buffer itself (old code called the
-- public buf_disable, which targets the *current* buffer instead).
h.assert_eq(#calls, 1, "setup disabled once")
h.assert_eq(calls[1].buf, b, "setup targeted the chat buffer")
h.assert_false(calls[1].on, "setup turns preview off")

-- One turn: agent_start pauses again, agent_end re-enables.
render.on_event(b, { type = "agent_start" })
h.assert_eq(#calls, 2, "agent_start recorded")
h.assert_eq(calls[2].buf, b, "agent_start targets the chat buffer")
h.assert_false(calls[2].on, "agent_start pauses preview")

render.on_event(b, { type = "agent_end" })
h.assert_eq(#calls, 3, "agent_end recorded")
h.assert_eq(calls[3].buf, b, "agent_end targets the chat buffer")
h.assert_truthy(calls[3].on, "agent_end enables preview")

-- Second turn repeats off→on (no drift).
render.on_event(b, { type = "agent_start" })
render.on_event(b, { type = "agent_end" })
h.assert_eq(#calls, 5, "second turn off+on")
h.assert_false(calls[4].on, "second turn paused")
h.assert_truthy(calls[5].on, "second turn enabled")

-- Option off → no further calls.
require("pi.config").opts.markdown_preview = false
render.on_event(b, { type = "agent_start" })
render.on_event(b, { type = "agent_end" })
h.assert_eq(#calls, 5, "option off: no calls")

-- Plugin missing → silent no-op (require fails under pcall).
require("pi.config").opts.markdown_preview = true
package.loaded["render-markdown.core.manager"] = nil
render.on_event(b, { type = "agent_start" })
render.on_event(b, { type = "agent_end" })
h.assert_eq(#calls, 5, "missing plugin: silent no-op")
