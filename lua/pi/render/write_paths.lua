-- Parse write targets from tool args and snapshot disk lines for mini-diff.
local M = {}

local SKIP = {
  ["/dev/null"] = true,
  ["/dev/stdout"] = true,
  ["/dev/stderr"] = true,
  ["-"] = true,
}

local function looks_like_path(p)
  if type(p) ~= "string" or p == "" then
    return false
  end
  if SKIP[p] then
    return false
  end
  -- Skip fd redirects, flags (-a), shell variables / globs we cannot resolve.
  if p:match("^&") or p:match("^%-") or p:match("^%$") or p:find("*", 1, true) or p:find("?", 1, true) then
    return false
  end
  return true
end

function M.norm(path)
  path = tostring(path or "")
  if path == "" then
    return nil
  end
  if not path:match("^/") and not path:match("^~") then
    path = vim.fn.getcwd() .. "/" .. path
  end
  return vim.fn.fnamemodify(path, ":p")
end

function M.rel(path)
  local abs = M.norm(path)
  if not abs then
    return nil
  end
  return vim.fn.fnamemodify(abs, ":.")
end

function M.read_lines(path)
  local abs = M.norm(path)
  if not abs then
    return {}
  end
  if vim.fn.filereadable(abs) ~= 1 then
    return {}
  end
  local ok, lines = pcall(vim.fn.readfile, abs)
  if not ok or type(lines) ~= "table" then
    return {}
  end
  return lines
end

local function push_unique(out, seen, path)
  if not looks_like_path(path) then
    return
  end
  local abs = M.norm(path)
  if not abs or seen[abs] then
    return
  end
  seen[abs] = true
  out[#out + 1] = abs
end

--- Extract write targets from a bash command (best-effort).
function M.bash_write_paths(command)
  local out, seen = {}, {}
  command = tostring(command or "")
  if command == "" then
    return out
  end

  -- cat > path <<…  /  cat >> path <<…
  for path in command:gmatch("cat%s+>>?%s*([%w%._%-/%~\128-\255]+)%s*<<") do
    push_unique(out, seen, path)
  end
  for path in command:gmatch("cat%s+>>?%s*['\"]([^'\"]+)['\"]%s*<<") do
    push_unique(out, seen, path)
  end

  -- tee / tee -a
  for path in command:gmatch("tee%s+%-a%s+['\"]([^'\"]+)['\"]") do
    push_unique(out, seen, path)
  end
  for path in command:gmatch("tee%s+%-a%s+([%w%._%-/%~\128-\255]+)") do
    push_unique(out, seen, path)
  end
  for path in command:gmatch("tee%s+['\"]([^'\"]+)['\"]") do
    push_unique(out, seen, path)
  end
  for path in command:gmatch("tee%s+([%w%._%-/%~\128-\255]+)") do
    push_unique(out, seen, path)
  end

  -- Generic > / >> targets (last resort; skip >&)
  for op, path in command:gmatch("(>>?)%s*['\"]([^'\"]+)['\"]") do
    if op then
      push_unique(out, seen, path)
    end
  end
  for op, path in command:gmatch("(>>?)%s*([%w%._%-/%~\128-\255]+)") do
    if op and not path:match("^&") then
      push_unique(out, seen, path)
    end
  end

  return out
end

--- Paths this tool is likely to write.
function M.extract_write_paths(name, args)
  local out, seen = {}, {}
  local n = tostring(name or ""):gsub("^nvim_", ""):lower()
  args = type(args) == "table" and args or {}

  if args.path and (n:find("replace", 1, true) or n:find("write", 1, true) or n == "edit") then
    push_unique(out, seen, args.path)
  elseif type(args.old_text) == "string" and type(args.new_text) == "string" and args.path then
    push_unique(out, seen, args.path)
  end

  if n == "bash" or n == "shell" or n == "run" then
    for _, p in ipairs(M.bash_write_paths(args.command)) do
      push_unique(out, seen, p)
    end
  end

  return out
end

--- 写盘形态无法解析出具体路径时广播的哨兵:disk-changed 会对全部已载入
--- buffer 做内容比对。
M.SENTINEL = "__ALL_LOADED__"

local GIT_MUTATING = {
  checkout = true,
  apply = true,
  restore = true,
  reset = true,
  rm = true,
  mv = true,
  stash = true,
  clean = true,
  revert = true,
  merge = true,
  rebase = true,
  pull = true,
  switch = true,
  ["cherry-pick"] = true,
}

--- git 子命令是否会改动工作区(跳过 -C/-c 等全局选项及其值)。
local function git_writes(command)
  local rest = command:match("%f[%w]git%s+(.+)$")
  if not rest then
    return false
  end
  local toks = {}
  for t in rest:gmatch("%S+") do
    toks[#toks + 1] = t
  end
  local i = 1
  while toks[i] do
    local t = toks[i]
    if t == "-C" or t == "-c" then
      i = i + 2 -- 选项 + 值
    elseif t:sub(1, 1) == "-" then
      i = i + 1
    else
      return GIT_MUTATING[t] == true
    end
  end
  return false
end

--- 该 bash 命令是否"可能写盘, 但常规正则抠不出目标路径"。
function M.suspects_write(command)
  command = tostring(command or "")
  if command == "" then
    return false
  end
  -- heredoc 但不是 `cat > path <<`: 如 `python3 - <<EOF`(脚本内 open().write())
  if command:find("<<", 1, true) and not command:match("cat%s+>>?%s*%S+%s*<<") then
    return true
  end
  -- 语言层写文件
  if command:find(".write(", 1, true) then
    return true
  end
  if command:match("open%(%s*[^)]*,%s*['\"][wa]") then
    return true
  end
  if
    command:find("write_text", 1, true)
    or command:find("writeFile", 1, true)
    or command:find("appendFile", 1, true)
    or command:find("fs%.write")
  then
    return true
  end
  -- 会改动工作区的 git 子命令
  if git_writes(command) then
    return true
  end
  -- 就地编辑 / 复制 / 截断
  if
    command:match("%f[%w]sed%s+[^|;]*%-i")
    or command:match("%f[%w]perl%s+[^|;]*%-i")
    or command:match("%f[%w]ruby%s+[^|;]*%-i")
  then
    return true
  end
  if
    command:match("%f[%w]cp%s")
    or command:match("%f[%w]mv%s")
    or command:match("%f[%w]install%s")
    or command:match("%f[%w]truncate%s")
    or command:match("%f[%w]dd%s")
    or command:match("%f[%w]rsync%s")
  then
    return true
  end
  return false
end

--- Snapshot disk contents before the tool runs.
---@return { path: string, rel: string, before: string[] }[]
function M.snapshot_writes(name, args)
  local snaps = {}
  for _, abs in ipairs(M.extract_write_paths(name, args)) do
    snaps[#snaps + 1] = {
      path = abs,
      rel = M.rel(abs) or abs,
      before = M.read_lines(abs),
    }
  end
  -- 写盘形态识别不了(heredoc 脚本内 write / git checkout / sed -i / cp …):
  -- 广播哨兵, 让 disk-changed.nvim 对"全部已载入 buffer"做内容比对。
  local n = tostring(name or ""):gsub("^nvim_", ""):lower()
  if (n == "bash" or n == "shell" or n == "run") and M.suspects_write(args and args.command) then
    local has = false
    for _, s in ipairs(snaps) do
      if s.path == M.SENTINEL then
        has = true
        break
      end
    end
    if not has then
      snaps[#snaps + 1] = { path = M.SENTINEL, rel = M.SENTINEL, before = {} }
    end
  end
  return snaps
end

local function lines_equal(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

--- First snapshot whose on-disk content changed.
---@return { path: string, rel: string, before: string[], after: string[] }|nil
function M.first_changed(snapshots)
  for _, s in ipairs(snapshots or {}) do
    local after = M.read_lines(s.path)
    if not lines_equal(s.before or {}, after) then
      return {
        path = s.path,
        rel = s.rel or M.rel(s.path) or s.path,
        before = s.before or {},
        after = after,
      }
    end
  end
  return nil
end

--- True when the bash command truncates (overwrite/create), not append-only.
function M.command_truncates(command)
  command = tostring(command or "")
  if command == "" then
    return false
  end
  -- cat > path (not >>)
  if command:match("cat%s+>[^>]") then
    return true
  end
  -- tee path without -a
  if command:match("tee%s+") and not command:match("tee%s+%-a") then
    return true
  end
  -- bare > redirect (not >>): char before > is not another >
  if command:match("[^>]>[^>&]") or command:match("^[>][^>&]") or command:match("%s>[^>&]") then
    return true
  end
  return false
end

--- HEAD contents for path, or nil if untracked / not a git repo.
function M.git_before_lines(path)
  local abs = M.norm(path)
  if not abs then
    return nil
  end
  local rel = vim.fn.fnamemodify(abs, ":.")
  if rel == "" or rel:match("^/") then
    return nil
  end
  local out = vim.fn.systemlist({ "git", "show", "HEAD:" .. rel })
  if vim.v.shell_error ~= 0 then
    return nil
  end
  return out
end

--- Disk before→after, or recover when tool_start raced past the write
--- (before==after): prefer git HEAD, else empty before for truncate creates.
---@return { path: string, rel: string, before: string[], after: string[] }|nil
function M.resolve_changed(snapshots, name, args)
  local hit = M.first_changed(snapshots)
  if hit then
    return hit
  end
  local n = tostring(name or ""):gsub("^nvim_", ""):lower()
  local trunc = false
  if n == "bash" or n == "shell" or n == "run" then
    trunc = M.command_truncates(args and args.command)
  elseif n:find("write", 1, true) or n == "edit" then
    trunc = true
  end
  for _, s in ipairs(snapshots or {}) do
    local after = M.read_lines(s.path)
    local before = s.before or {}
    if not lines_equal(before, after) then
      return {
        path = s.path,
        rel = s.rel or M.rel(s.path) or s.path,
        before = before,
        after = after,
      }
    end
    local git_before = M.git_before_lines(s.path)
    if git_before and not lines_equal(git_before, after) then
      return {
        path = s.path,
        rel = s.rel or M.rel(s.path) or s.path,
        before = git_before,
        after = after,
      }
    end
    if trunc and #after > 0 and git_before == nil then
      -- Late start after create: untracked file already has new contents.
      return {
        path = s.path,
        rel = s.rel or M.rel(s.path) or s.path,
        before = {},
        after = after,
      }
    end
  end
  return nil
end

return M
