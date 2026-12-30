-- WPF Assistant - 项目脚本（WpfScripts / WpfScriptsStop / WpfScriptsStatus）
-- 发现项目内脚本文件（ps1/cmd/bat/sh/py），可查看/编辑；执行必须逐次显式确认，
-- 组装 argv 直接交给 jobstart（无 shell），带超时上限；停止时按平台清理整个进程树，
-- VimLeave 兜底清理。绝不自动执行任何脚本。

local M = {}

local config = require("wpf-assistant.config")
local core = require("wpf-assistant.core")
local system = require("wpf-assistant.system")
local ui = require("wpf-assistant.ui")

--- 校验并取正整数超时秒数：nil/NaN/无穷/小于 1/小数一律拒绝
--- @param timeout? number
--- @return number|nil
local function positive_timeout(timeout)
  local value = tonumber(timeout)
  if not value or value ~= value or value == math.huge or value < 1 or value ~= math.floor(value) then
    return nil
  end
  return value
end

--- 可发现的脚本扩展名（可在 setup 里用 scripts.extensions 覆盖）
--- @return string[]
function M.extensions()
  return config.get_value("scripts.extensions", { "ps1", "cmd", "bat", "sh", "py" })
end

--- 执行超时秒数（可在 setup 里用 scripts.timeout 覆盖；非正数回退 300）
--- @return number
function M.timeout_seconds()
  local value = positive_timeout(config.get_value("scripts.timeout", 300))
  return value or 300
end

--- 发现项目内脚本（跳过 bin/obj 等目录；上限防止大仓库拖慢）
--- @param root? string
--- @param opts? { limit?: number }
--- @return string[]
function M.discover(root, opts)
  opts = opts or {}
  root = root or core.project_root()
  return core.find_by_extension(root, M.extensions(), { limit = opts.limit or 80 })
end

--- 按扩展名组装启动 argv（无 shell：ps1 走 powershell -File，bat/cmd 走 cmd /c，其余走解释器）。
--- 批处理路径只接受安全字符集（字母/数字/`_ . / \ : -`）：cmd /c 会把后续参数拼回命令行，
--- 含空格或 `& ^ % ! " < > |` 等元字符的路径一律拒绝，避免注入/歧义。
--- @param path string
--- @return string[]|nil argv, string|nil reason 拒绝原因
function M.build_argv(path)
  local ext = (vim.fs.basename(path):match("%.([%w]+)$") or ""):lower()
  if ext == "ps1" or ext == "psm1" then
    -- 不加 -ExecutionPolicy Bypass：执行策略交给机器自己的策略决定
    return { "powershell", "-NoProfile", "-File", path }
  elseif ext == "cmd" or ext == "bat" then
    if not system.is_windows then
      return nil, "批处理脚本仅支持 Windows"
    end
    if not path:match("^[A-Za-z0-9_./\\:%-]+$") then
      return nil, "批处理路径含空格或 cmd 特殊字符（& ^ % ! \" < > |），拒绝执行；请改用无特殊字符的路径"
    end
    return { "cmd.exe", "/d", "/c", path }
  elseif ext == "sh" then
    return { "sh", path }
  elseif ext == "py" then
    return { "python", path }
  end
  return nil, "扩展名不受支持"
end

-- ==================== 运行状态 ====================

M._active = nil --- { job, pid, argv, path, root, started_at, timeout_ms, timer, title }

local function clear_active()
  local active = M._active
  M._active = nil
  if active and active.timer then
    pcall(function()
      active.timer:stop()
      active.timer:close()
    end)
  end
  return active
end

--- 当前运行中脚本的状态文本（WpfScriptsStatus）
--- @return string
function M.status()
  local active = M._active
  if not active then
    return "WPF: 无运行中的项目脚本"
  end
  if active.stopping then
    return ("WPF: 正在停止 %s（PID %s），等待进程树退出…"):format(
      vim.fs.basename(active.path),
      tostring(active.pid or "?")
    )
  end
  local elapsed = os.time() - (active.started_at or os.time())
  return ("WPF: 正在运行 %s（PID %s，已 %d 秒 / 上限 %d 秒）\n命令：%s"):format(
    active.path,
    tostring(active.pid or "?"),
    elapsed,
    math.floor((active.timeout_ms or 0) / 1000),
    core.format_command(active.argv or {})
  )
end

--- 停止运行中的脚本（完整生命周期，绝不无限等待）：
--- 1) 标记 stopping 并关掉超时定时器（活动条目保留到退出真正处理完，期间 _execute 拒绝重入）；
--- 2) Windows 先有界等待 taskkill /T /F 清理整个进程树（不走 detach）；
--- 3) jobstop 兜底；对真实 job 先 pcall(jobwait, {job}, 1500) 等内核退出，
---    再有界 vim.wait 等 core.run_in_terminal 里 vim.schedule 的 on_exit 按 job id 处理完；
--- 4) 仍未清理则兜底清掉。VimLeavePre 用 no_wait 跳过等待。
--- @param opts? { quiet?: boolean, reason?: string, no_wait?: boolean }
--- @return boolean stopped
function M.stop(opts)
  opts = opts or {}
  local active = M._active
  if not active then
    if not opts.quiet then
      ui.info("无运行中的项目脚本")
    end
    return false
  end
  if active.stopping then
    return true -- 已在停止流程中（防重入）
  end
  active.stopping = true
  if active.timer then
    pcall(function()
      active.timer:stop()
      active.timer:close()
    end)
    active.timer = nil
  end

  local job = active.job
  -- 先判真实 job（jobstop 之后 jobpid 就查不到了）；桩/无效 job（pid<=0）跳过等待
  local pid_ok, pid = pcall(vim.fn.jobpid, job)
  local is_real = pid_ok and type(pid) == "number" and pid > 0

  if active.pid and active.pid > 0 and system.is_windows then
    -- 有界等待（最多 ~8 秒），确保进程树在 jobstop 前被真正终止
    pcall(system.run_sync, { "taskkill", "/PID", tostring(active.pid), "/T", "/F" }, { timeout = 8000 })
  end
  pcall(vim.fn.jobstop, job)

  if is_real and not opts.no_wait then
    -- 等内核真正回收 job（最多 1.5 秒）；jobwait 后再处理已排队的 schedule(on_exit)，
    -- 避免紧跟的 _execute 在旧终端拆除中途新建 term 作业导致 0xC0000005
    pcall(vim.fn.jobwait, { job }, 1500)
    vim.wait(800, function()
      return M._active == nil or (type(M._active) == "table" and M._active.job ~= job)
    end, 10)
  end
  -- 兜底：on_exit 仍未送达（或 no_wait）时此刻清理是安全的
  if M._active and M._active.job == job then
    clear_active()
  end
  if not opts.quiet then
    ui.info(("已停止脚本：%s%s"):format(vim.fs.basename(active.path), opts.reason and ("（" .. opts.reason .. "）") or ""))
  end
  return true
end

--- 真正执行（仅供确认后的调用方/测试使用；不做确认）
--- @param path string
--- @param opts? { timeout?: number }
--- @return boolean started
function M._execute(path, opts)
  opts = opts or {}
  if M._active then
    if M._active.stopping then
      ui.error("上一个脚本正在停止（等待进程树退出与回调处理完），请稍候重试")
    else
      ui.error("已有脚本在运行（先 :WpfScriptsStop）：" .. vim.fs.basename(M._active.path))
    end
    return false
  end
  local argv, reason = M.build_argv(path)
  if not argv then
    ui.error(("无法为 %s 组装启动命令：%s"):format(vim.fs.basename(path), tostring(reason)))
    return false
  end
  local timeout = positive_timeout(opts.timeout or M.timeout_seconds())
  if not timeout then
    ui.error(("超时设置无效（需为正数，秒）：%s"):format(tostring(opts.timeout or M.timeout_seconds())))
    return false
  end
  local timeout_ms = timeout * 1000
  local root = core.project_root()
  -- 注意：local 必须先单独声明再赋值——若写在 `local job = f(..., { on_exit = ... job ... })`
  -- 初始化表达式里，闭包内引用的是全局 job（恒为 nil），自然退出的守卫永远失配、活动 PID 残留
  local job
  job = core.run_in_terminal(argv, "script-" .. vim.fs.basename(path), root, {
    kind = "script",
    target = path,
    on_exit = function(_code)
      -- 按 job id 守卫：只有仍是活动脚本的退出才清理，防止停止/重启后的陈旧回调误清
      if M._active and M._active.job == job then
        clear_active()
      end
    end,
  })
  if not job then
    return false
  end

  local ok_pid, pid = pcall(vim.fn.jobpid, job)
  pid = ok_pid and type(pid) == "number" and pid > 0 and pid or nil
  local active = {
    job = job,
    pid = pid,
    argv = argv,
    path = path,
    root = root,
    started_at = os.time(),
    timeout_ms = timeout_ms,
  }
  -- 超时上限：到点强制停止（一次性定时器）
  local timer = vim.uv.new_timer()
  if timer then
    timer:start(timeout_ms, 0, function()
      vim.schedule(function()
        if M._active and M._active.job == job then
          M.stop({ quiet = false, reason = ("超时 %d 秒"):format(math.floor(timeout_ms / 1000)) })
        end
      end)
    end)
    active.timer = timer
  end
  M._active = active
  return true
end

--- 交互执行：显示完整 argv 并要求逐次显式确认（绝不自动执行）
--- @param path string
--- @param opts? { timeout?: number }
--- @return boolean started
function M.run(path, opts)
  opts = opts or {}
  local argv, reason = M.build_argv(path)
  if not argv then
    ui.error(("无法为 %s 组装启动命令：%s"):format(vim.fs.basename(path), tostring(reason)))
    return false
  end
  if M._active then
    ui.error("已有脚本在运行（先 :WpfScriptsStop）")
    return false
  end
  local timeout = positive_timeout(opts.timeout or M.timeout_seconds())
  if not timeout then
    ui.error(("超时设置无效（需为正数，秒）：%s"):format(tostring(opts.timeout or M.timeout_seconds())))
    return false
  end
  ui.confirm(("执行项目脚本？\n脚本：%s\n命令：%s\n工作目录：%s\n超时：%d 秒（超时/停止会清理整个进程树）")
    :format(vim.fs.basename(path), core.format_command(argv), core.project_root(), timeout),
    function(yes)
      if yes then
        M._execute(path, { timeout = timeout })
      end
    end)
  return false -- 确认是异步的；结果以状态查询为准
end

--- 菜单：选择脚本 → 选择动作（查看/编辑/执行/复制路径/停止/状态）
--- @param root? string
function M.menu(root)
  local scripts = M.discover(root)
  if #scripts == 0 then
    ui.info(("项目里没有可发现的脚本（扩展名：%s）"):format(table.concat(M.extensions(), ", ")))
    return
  end
  vim.ui.select(scripts, {
    prompt = "项目脚本（只列出，不会自动执行）：",
    root = core.project_root(),
  }, function(choice)
    if not choice then
      return
    end
    local actions = {
      { "编辑脚本", function()
        vim.cmd("edit " .. vim.fn.fnameescape(choice))
      end },
      { "执行脚本（会再次显式确认）", function()
        M.run(choice)
      end },
      { "复制路径到系统剪贴板", function()
        vim.fn.setreg("+", choice)
        vim.fn.setreg('"', choice)
        ui.info("已复制：" .. choice)
      end },
      { "查看运行状态（WpfScriptsStatus）", function()
        vim.notify(M.status(), vim.log.levels.INFO)
      end },
      { "停止运行中的脚本（WpfScriptsStop）", function()
        M.stop()
      end },
    }
    local labels = {}
    for _, action in ipairs(actions) do
      labels[#labels + 1] = action[1]
    end
    vim.ui.select(labels, { prompt = vim.fs.basename(choice) .. "：" }, function(_, index)
      if index then
        actions[index][2]()
      end
    end)
  end)
end

-- 会话退出兜底：清理仍在运行的脚本进程树（退出时跳过 jobwait/vim.wait，避免拖慢退出）
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("WpfAssistantScriptsCleanup", { clear = true }),
  callback = function()
    if M._active then
      M.stop({ quiet = true, reason = "退出 Neovim", no_wait = true })
    end
  end,
})

return M
