local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

local context = require("pi.context")
local b = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(b, h.root .. "/demo/_ctx.lua")
vim.api.nvim_set_current_buf(b)
vim.api.nvim_buf_set_lines(b, 0, -1, false, { "alpha", "beta line", "gamma" })
vim.api.nvim_win_set_cursor(0, { 2, 0 })

local out = context.expand("see @this please")
h.assert_truthy(out:find("beta line", 1, true), "@this")

out = context.expand("full @buffer end")
h.assert_truthy(out:find("alpha", 1, true) and out:find("gamma", 1, true), "@buffer")

local out = context.expand("vis @visible ok")
h.assert_truthy(out:find("alpha", 1, true), "@visible includes current")

-- project_root should be repo root, not .../.git (trailing-slash dirname trap)
local root = context.project_root()
h.assert_false(root:match("%.git[/\\]?$"), "not the .git dir: " .. root)
h.assert_truthy(vim.fn.isdirectory(root) == 1, "root is a dir")
-- Compare in canonical (forward-slash) form: project_root is normalized, the
-- test helper keeps native separators.
local win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local function fwd(p)
  return (p:gsub("\\", "/"))
end
local function paths_eq(a, b)
  a, b = fwd(a), fwd(b)
  if win then
    return a:lower() == b:lower()
  end
  return a == b
end
h.assert_truthy(paths_eq(root, h.root), "project_root == test repo root: got " .. root .. ", want " .. h.root)
-- listing must be project files, not .git/objects
local files = vim.fn.systemlist({ "git", "-C", root, "ls-files", "--cached" })
h.assert_truthy(#files > 0, "git ls-files under root")
h.assert_false((files[1] or ""):match("^objects/"), "not listing inside .git")
