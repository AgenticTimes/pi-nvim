-- 卡死兜底:RPC 进程退出 / 长时间无事件时清掉假 Working
local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
vim.opt.runtimepath:prepend(h.root)
package.path = h.root .. "/lua/?.lua;" .. h.root .. "/lua/?/init.lua;" .. package.path

-- 1. 进程退出兜底:streaming 中被 _on_client_exit 拉回 idle,Working 消失
do
  local session = require("pi.session")
  local statusline = require("pi.statusline")
  local runtime = require("pi.runtime")
  session.reset()
  session.set_status("streaming")
  h.assert_truthy(statusline.text():find("Working", 1, true), "busy before exit: " .. statusline.text())
  runtime._on_client_exit(runtime.rpc_client(), 1, false)
  h.assert_eq(session.get().status, "idle", "status idle after exit")
  h.assert_false(statusline.text():find("Working", 1, true), "no Working after exit: " .. statusline.text())
end

-- 2. client on_exit 透传 code,并区分主动 stop()
do
  local C = require("pi.client")

  -- 2a 异常退出 → intentional=false
  local c = C.new()
  local got
  c.start({
    cmd = { "sh", "-c", "exit 7" },
    on_exit = function(code, intentional)
      got = { code = code, intentional = intentional }
    end,
  })
  vim.wait(3000, function()
    return got ~= nil
  end, 20)
  h.assert_truthy(got, "unexpected exit fired")
  h.assert_eq(got.intentional, false, "abnormal exit not intentional")

  -- 2b 主动 stop() → intentional=true
  local c2 = C.new()
  local got2
  c2.start({
    cmd = { "sleep", "10" },
    on_exit = function(code, intentional)
      got2 = { code = code, intentional = intentional }
    end,
  })
  vim.wait(500, function()
    return c2.is_running()
  end, 10)
  c2.stop()
  vim.wait(3000, function()
    return got2 ~= nil
  end, 20)
  h.assert_truthy(got2, "stop exit fired")
  h.assert_eq(got2.intentional, true, "stop marked intentional")
end

-- 3. 无事件看门狗:agent_start 后长时间无 RPC 事件 → 自动清 Working
do
  local client = require("pi.client").new()
  local runtime = require("pi.runtime")
  local session = require("pi.session")
  local statusline = require("pi.statusline")
  require("pi.config").opts.watchdog_seconds = 1
  runtime.bind_events(client) -- on_event 驱动看门狗
  session.reset()
  client._feed_for_test('{"type":"agent_start"}\n')
  h.assert_eq(session.get().status, "streaming", "streaming after agent_start")
  h.assert_truthy(statusline.text():find("Working", 1, true), "Working shown")
  local fired = vim.wait(7000, function()
    return session.get().status == "idle"
  end, 100)
  h.assert_truthy(fired, "watchdog cleared stuck Working")
  h.assert_false(statusline.text():find("Working", 1, true), "no Working after watchdog")
end

print("watchdog_test ok")
