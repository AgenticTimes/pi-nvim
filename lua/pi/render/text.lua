-- Pure text / markdown helpers for chat rendering (no buffer state).
local M = {}

function M.disp_w(s)
  return vim.fn.strdisplaywidth(s or "")
end

--- Fill exactly `width` display cells with `ch` (ambiwidth-safe).
function M.rep_to_width(ch, width)
  if width <= 0 then
    return ""
  end
  local cw = M.disp_w(ch)
  if cw <= 0 then
    return string.rep(" ", width)
  end
  local n = math.floor(width / cw)
  local s = string.rep(ch, n)
  local got = n * cw
  if got < width then
    s = s .. string.rep(" ", width - got)
  end
  return s
end

--- Hard-wrap a line to `width` display cells.
--- Prefer the last whitespace in the fit window (word wrap). Fall back to a
--- character cut only when the token itself is wider than `width` — otherwise
--- boxed text looks like "do N" / "OT" mid-word breaks.
function M.wrap_line(text, width, indent)
  if width < 8 or M.disp_w(text) <= width then
    return { text }
  end
  local out = {}
  local rest = text
  local ind = indent or ""
  while M.disp_w(rest) > width do
    local nchars = vim.fn.strchars(rest)
    -- 二分找最大 fit：disp_w 前缀宽度随长度单调不减，无需线性递减
    -- （clip 后的参数行可达 2000 字符，线性扫是 O(n²) 会把回放卡死）。
    local lo, hi = 1, nchars
    while lo < hi do
      local mid = math.floor((lo + hi + 1) / 2)
      if M.disp_w(vim.fn.strcharpart(rest, 0, mid)) <= width then
        lo = mid
      else
        hi = mid - 1
      end
    end
    local fit = lo
    -- Last whitespace char index in [0, fit) (0-based).
    local break_at = fit
    local sp = fit
    while sp > 0 do
      local ch = vim.fn.strcharpart(rest, sp - 1, 1)
      if ch:match("^%s$") or ch == "　" then
        break_at = sp - 1
        break
      end
      sp = sp - 1
    end
    -- No usable break (single long token) → hard cut at fit.
    if break_at < 1 then
      break_at = math.max(1, fit)
    end
    local piece = vim.fn.strcharpart(rest, 0, break_at):gsub("%s+$", "")
    -- 断点只切到空白（piece 裁剪后为空）时 cut 会被缩进补回，净进度为 0
    -- 造成死循环（长段无空白文本，如中文 JSON）；此时硬切 fit 保证前进。
    if piece == "" then
      break_at = math.max(1, fit)
      piece = vim.fn.strcharpart(rest, 0, break_at)
    end
    out[#out + 1] = piece
    rest = vim.fn.strcharpart(rest, break_at):gsub("^%s+", "")
    if rest == "" then
      break
    end
    rest = ind .. rest
  end
  if rest ~= "" then
    out[#out + 1] = rest
  end
  return out
end

--- Cap a list of lines, keeping the head and summarizing the dropped tail.
function M.cap_lines(lines, max)
  if #lines <= max then
    return lines
  end
  local out = {}
  for i = 1, max - 1 do
    out[i] = lines[i]
  end
  out[max] = string.format("… +%d lines", #lines - max + 1)
  return out
end

--- Markdown table row (optional leading gutter spaces).
--- Require ≥2 pipes so a lone "|" mid-stream is not treated as a finished row.
function M.is_md_table_row(s)
  local t = vim.trim(s or "")
  if t == "" or t:sub(1, 1) ~= "|" or t:sub(-1) ~= "|" then
    return false
  end
  local n = 0
  for _ in t:gmatch("|") do
    n = n + 1
  end
  return n >= 2
end

function M.split_md_cells(s)
  local t = vim.trim(s or "")
  t = t:gsub("^|", ""):gsub("|$", "")
  local cells = vim.split(t, "|", { plain = true })
  for i, c in ipairs(cells) do
    cells[i] = vim.trim(c)
  end
  return cells
end

function M.is_md_sep_row(cells)
  if #cells == 0 then
    return false
  end
  for _, c in ipairs(cells) do
    if c ~= "" and not c:match("^:?%-+:?$") then
      return false
    end
  end
  return true
end

local function pad_md_cell(text, width)
  local w = M.disp_w(text)
  if w >= width then
    return text
  end
  return text .. string.rep(" ", width - w)
end

local function format_md_sep(cell, width)
  local left = cell:sub(1, 1) == ":"
  local right = #cell > 0 and cell:sub(-1) == ":"
  local inner = width - (left and 1 or 0) - (right and 1 or 0)
  inner = math.max(3, inner)
  return (left and ":" or "-") .. string.rep("-", math.max(0, inner - 1)) .. (right and ":" or "")
end

--- 按 disp_w 截断到 max 并加省略号（CJK 安全，二分）。
function M.trunc_disp(s, max)
  if M.disp_w(s) <= max then
    return s
  end
  local n = vim.fn.strchars(s)
  local lo, hi = 0, n
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if M.disp_w(vim.fn.strcharpart(s, 0, mid)) <= max - 1 then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return vim.fn.strcharpart(s, 0, lo) .. "…"
end

--- 把破碎的 markdown 表格行拼回完整行。
--- 流式模型输出常见破碎形态：`| 项 |` 后跟无首管道的 `内容 |` 碎片、
--- 被撕开的分隔行。规则：完整行（首尾 | 且 ≥2 管道）独立成行；其余行
--- 拼到前一行（前一行去尾 |，碎片自带尾 | 复用，没有则补）。
--- 前驱不是表格行时原样保留（普通文本不吞）。
function M.merge_md_fragments(lines)
  -- 全块最大管道数（列数上界）：前驱行不满列 → 碎片开新单元格（补 |）；
  -- 已满列 → 单元格内折行（空格连）。
  local maxpipes = 0
  for _, line in ipairs(lines) do
    local t = vim.trim(line or "")
    local n = select(2, t:gsub("|", ""))
    if n > maxpipes then
      maxpipes = n
    end
  end
  local rows = {}
  for _, line in ipairs(lines) do
    local t = vim.trim(line or ""):gsub("%s+", " ")
    if t == "" then
      rows[#rows + 1] = t
    elseif M.is_md_table_row(t) then
      rows[#rows + 1] = t
    else
      local prev = rows[#rows]
      if type(prev) == "string" and M.is_md_table_row(prev) then
        local p = prev:gsub("%s*|%s*$", "")
        local f = t:gsub("%s+|$", " |")
        if f:sub(-1) ~= "|" then
          f = f .. " |"
        end
        local prev_pipes = select(2, prev:gsub("|", ""))
        if prev_pipes < maxpipes then
          rows[#rows] = p .. " | " .. f
        else
          rows[#rows] = p .. " " .. f
        end
      else
        rows[#rows + 1] = t
      end
    end
  end
  return rows
end

--- Pad markdown table columns to equal display width (CJK-safe).
--- Optional `budget` caps total width: wider columns are capped and their
--- cells truncated with "…" so a fat table stays inside the bubble.
function M.align_md_table(raw_lines, budget)
  local rows = {}
  for _, line in ipairs(raw_lines) do
    rows[#rows + 1] = M.split_md_cells(line)
  end
  local ncols = 0
  for _, r in ipairs(rows) do
    ncols = math.max(ncols, #r)
  end
  if ncols == 0 then
    return raw_lines
  end
  local widths = {}
  for c = 1, ncols do
    widths[c] = 3
  end
  for _, r in ipairs(rows) do
    if not M.is_md_sep_row(r) then
      for c = 1, ncols do
        widths[c] = math.max(widths[c], M.disp_w(r[c] or ""))
      end
    end
  end
  -- Budget cap: keep the assembled table inside `budget` display cells.
  if budget and budget > 12 then
    local overhead = 4 + 3 * (ncols - 1)
    local need = overhead
    for c = 1, ncols do
      need = need + widths[c]
    end
    if need > budget then
      local cap = math.max(6, math.floor((budget - overhead) / ncols))
      for c = 1, ncols do
        if widths[c] > cap then
          widths[c] = cap
        end
      end
    end
  end
  local out = {}
  for _, r in ipairs(rows) do
    local parts = {}
    local sep = M.is_md_sep_row(r)
    for c = 1, ncols do
      local cell = r[c] or ""
      if sep then
        parts[c] = format_md_sep(cell == "" and "---" or cell, widths[c])
      else
        if M.disp_w(cell) > widths[c] then
          cell = M.trunc_disp(cell, widths[c])
        end
        parts[c] = pad_md_cell(cell, widths[c])
      end
    end
    out[#out + 1] = "| " .. table.concat(parts, " | ") .. " |"
  end
  return out
end

return M
