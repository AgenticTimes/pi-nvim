local M = {}

M.opts = {
  executable = "pi",
  window = {
    width = 1.0,
    height = 1.0,
    border = "rounded",
    --- "full" = edge-to-edge opaque; "float" = inset translucent overlay
    layout = "float",
    min_width = 56,
    --- 0–100; only applied when layout is "float". 0 = opaque (hides
    --- file explorer / buffers behind the agent UI).
    winblend = 0,
  },
  keys = {
    toggle = "<leader>ai",
    submit = "<CR>", -- Enter submits (n + i); terminals rarely send distinct C-CR / S-CR
    newline = "<C-j>", -- Ctrl+J inserts newline (portable); S-CR also when terminal supports it
    abort = "<C-c>",
    accept = "a",
    reject = "r",
    --- Chat: preview latest touched file (BEFORE/AFTER). No accept/reject gate.
    preview = "<C-r>",
    --- Chat: pending-file list + cycle with ]f/[f.
    preview_all = "<C-o>",
    --- Global: open latest pending diff; if review chrome is already up,
    --- jump to the next pending file (wraps).
    diff = "<leader>ad",
    next_file = "]f",
    prev_file = "[f",
    mention = "@",
    history_prev = "<Up>",
    history_next = "<Down>",
    steer = "<C-s>",
    slash = "/",
    skill = "#",
    focus_cycle = "<Tab>",
    next_message = "]]",
    prev_message = "[[",
    --- M2 multi-slot
    slot_new = "<leader>a+",
    --- 侧链:从当前会话 fork 出一个独立 slot(btw 式,跑完切回主 slot)
    slot_branch = "<leader>ab",
    slot_close = "<leader>a_",
    slot_cycle = "<leader>a>",
    slot_idle = "<leader>a.",
    --- Promote slot to master: `12<leader>w` or `<leader>w` then digits.
    slot_focus = "<leader>w",
    --- Solo one slot: `7<leader>m` / `<leader>m`+digits; bare `<leader>m` restores tiles.
    slot_maximize = "<leader>m",
  },
  --- Global summon/hide (M1 primary float). Independent of keys.toggle.
  summon_key = "<C-Space>",
  --- On VimEnter: start RPC in background (no UI); notify when ready.
  bootstrap = true,
  --- Safety ceiling only; real limit is geometry with master shrunk to
  --- slot_min_width and satellites packed in the rest (see slots.capacity).
  max_slots = 64,
  --- Minimum float cell size; vertical fill first, then horizontal splits.
  slot_min_width = 24,
  slot_min_height = 6,
  write_on_accept = true,
  --- agent 回合结束时是否把待审 buffer 静默写盘。默认 false:agent 的修改
  --- 只留在 buffer 里,由你显式 accept(写盘)/reject(回滚)决定去留。
  --- 设为 true 恢复旧行为(每次回合结束自动写盘,可能覆盖你未保存的编辑)。
  write_on_agent_end = false,
  rpc_timeout = 30,
  --- 看门狗:turn 进行中若连续这么多秒收不到任何 RPC 事件(且没有正在运行的
  --- 工具,如 bash 可能长时间静默),就判定 agent 已卡住,停止 Working 并提示。
  --- 设为 0 关闭。RPC 进程意外退出时会另行自动清理,不依赖此值。
  watchdog_seconds = 120,
  busy_submit = "steer", -- "steer" | "followUp" when agent is streaming
  --- stream thinking as gray text (no role labels; OpenCode-style)
  show_thinking = true,
  --- Thinking + successful tools stay open until agent_end, then fold together
  --- (avoids mid-fold expand/collapse jitter). Errors stay open. <localleader>tc/tk still toggle.
  auto_fold = true,
  --- After each agent_end, auto-enable render-markdown.nvim on chat buffers so
  --- the finished answer reads as rendered markdown; disabled again on
  --- agent_start while streaming. Requires the host to list "pi-chat" in
  --- render-markdown file_types (with a per-filetype enabled=false override);
  --- missing plugin or unattached buffer = silent no-op.
  markdown_preview = true,
  --- "auto" = builtins + nvim host tools; "chat" = --no-tools
  mode = "auto",
  -- Soft tool preference (pi has no priority API). Default drops disk
  --- edit/write so nvim_replace_in_buffer owns buffer mutations. Set to ""
  --- or {} for a full builtin set including edit/write. bash/read/grep stay on.
  tools_exclude = { "edit", "write" },
  --- Extra pi extensions to load with `-e` while keeping `--no-extensions`
  --- (discovery of ~/.pi packages stays off). Each entry is a path, or an
  --- npm:/git: source string accepted by `pi -e`. Example:
  ---   { "~/.pi/agent/npm/node_modules/pi-subagents" }
  extensions = {},
  --- Open satellite floats when pi-subagents starts (via nvim_subagent_bridge).
  subagent_windows = true,
  --- Auto-close finished subagent viewers (false = keep until a_).
  subagent_window_autoclose = false,
  subagent_window_autoclose_ms = 8000,
  --- confirm dialogs: ask | smart | auto | deny
  approve = "ask",
  --- after export_html, open the file (edit / system open)
  export_open = true,
  --- on first RPC start, switch to newest session for cwd and hydrate chat
  resume_last = true,
  --- 在 pi.nvim 里选中模型（<Leader>am pick）时，同时把它写进 pi 全局默认
  --- （~/.pi/agent/settings.json，遵循 $PI_CODING_AGENT_DIR），让之后新起的
  --- pi 进程（annotate、新会话等）默认使用它。设为 false 只改当前会话。
  persist_model_default = true,
}

function M.setup(opts)
  M.opts = vim.tbl_deep_extend("force", M.opts, opts or {})
end

function M.root()
  local src = debug.getinfo(1, "S").source:sub(2)
  return vim.fn.fnamemodify(src, ":p:h:h:h")
end

return M
