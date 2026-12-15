local M = {}
local config = require("wpf-assistant.config")
local plan = require("wpf-assistant.env_plan")
local folder = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))
local windows = vim.fn.has("win32") == 1
local sep = windows and ";" or ":"
local active, last, checked = nil, "尚未检测", {}
local function offline()
  return config.get_value("environment.offline", false)
    or vim.tbl_contains({ "1", "yes", "true", "on" }, (vim.env.NVIM_OFFLINE or ""):lower())
end
local function notify(msg, level)
  vim.notify("WPF: " .. msg, level or vim.log.levels.INFO)
end
local function close(timer)
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end
local function finish(task, ok, message)
  if task ~= active then
    return
  end
  close(task.timer)
  active = nil
  last = message
  if task.opts.done then
    task.opts.done(ok, message, task.report)
  elseif not task.opts.auto then
    notify(message, ok and vim.log.levels.INFO or vim.log.levels.WARN)
  elseif not ok and task.report and task.report.project.found then
    notify(
      "检测到缺失或不兼容的工具。:WpfEnvStatus 查看详情，:WpfSetup 安装缺失项",
      vim.log.levels.WARN
    )
  end
end

function M.status()
  if not active then
    return last
  end
  local task = active
  return ("%s · PID %s · %.1fs\n%s"):format(
    task.stage,
    task.pid or "-",
    (vim.uv.now() - task.started) / 1000,
    table.concat(task.errors, "\n")
  )
end
function M.stop()
  local task = active
  if not task then
    return false
  end
  task.stopped = true
  if task.job then
    task.stage = "正在停止"
    pcall(vim.fn.jobstop, task.job)
  else
    finish(task, false, "已取消")
  end
  return true
end

-- Only one process per task. jobstart uses Neovim's managed process tree.
local function run(task, args, cwd, timeout)
  if task.stopped then
    error("已取消")
  end
  local remaining = task.deadline - vim.uv.now()
  if remaining <= 0 then
    error("环境任务超过总时限")
  end
  local thread = coroutine.running()
  local output, errors = {}, {}
  local function collect(dst, lines)
    for _, line in ipairs(lines) do
      if #dst >= 256 then
        table.remove(dst, 1)
      end
      if line ~= "" then
        dst[#dst + 1] = line
      end
    end
  end
  local launched, job = pcall(vim.fn.jobstart, args, {
    cwd = cwd,
    stdout_buffered = true,
    stderr_buffered = true,
    env = { DOTNET_NOLOGO = "1", DOTNET_CLI_TELEMETRY_OPTOUT = "1", DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = "true" },
    on_stdout = function(_, lines)
      collect(output, lines)
    end,
    on_stderr = function(_, lines)
      collect(errors, lines)
    end,
    on_exit = function(id, code)
      vim.schedule(function()
        if task ~= active or task.job ~= id then
          return
        end
        close(task.timer)
        task.timer, task.job, task.pid = nil, nil, nil
        if task.stopped then
          return finish(task, false, "已取消")
        end
        local ok, err = coroutine.resume(thread, code, table.concat(output, "\n"), table.concat(errors, "\n"))
        if not ok then
          finish(task, false, tostring(err))
        end
      end)
    end,
  })
  if not launched or job <= 0 then
    return -1, "", "无法启动 " .. args[1] .. " " .. tostring(job)
  end
  task.job = job
  local has_pid, pid = pcall(vim.fn.jobpid, job)
  task.pid = has_pid and pid or nil
  task.timer = vim.defer_fn(function()
    if active == task and task.job == job then
      table.insert(task.errors, task.stage .. " 超时")
      pcall(vim.fn.jobstop, job)
    end
  end, math.min(timeout, remaining))
  return coroutine.yield()
end
local function child(script, ...)
  return { vim.v.progpath, "--headless", "-n", "-i", "NONE", "-u", "NONE", "-l", vim.fs.joinpath(folder, script), ... }
end
local function resolve(name)
  local path = vim.fn.exepath(name)
  if path ~= "" then
    return path
  end
end
local function paths()
  local dirs = { vim.fn.expand("~/.dotnet/tools"), vim.fn.stdpath("data") .. "/mason/bin" }
  if windows then
    table.insert(dirs, (vim.env.ProgramFiles or "C:/Program Files") .. "/dotnet")
  end
  for _, dir in ipairs(dirs) do
    if vim.fn.isdirectory(dir) == 1 and not vim.tbl_contains(vim.split(vim.env.PATH, sep, { plain = true }), dir) then
      vim.env.PATH = vim.env.PATH .. sep .. dir
    end
  end
end
local function inspect(task)
  task.stage = "检测项目和工具链"
  paths()
  local code, out, err = run(task, child("project_probe.lua", task.path), folder, 12000)
  if code ~= 0 then
    error("项目探测失败 " .. err)
  end
  local p = vim.json.decode(out)
  local r = { project = p, sdks = {}, desktop = {}, tools = {}, os = vim.uv.os_uname().sysname }
  task.report = r
  if task.opts.auto and not p.found then
    return r
  end
  local machine = (vim.env.PROCESSOR_ARCHITEW6432 or vim.env.PROCESSOR_ARCHITECTURE or vim.uv.os_uname().machine):lower()
  r.arch = ({ amd64 = "x64", x86_64 = "x64", arm64 = "arm64", aarch64 = "arm64", x86 = "x86" })[machine] or machine
  r.dotnet = resolve(config.get_value("dotnet.exe", "dotnet"))
  if r.dotnet then
    local function probe(flag, cwd)
      task.stage = "dotnet " .. flag
      local status, text, detail = run(task, { r.dotnet, flag }, cwd or folder, 12000)
      if status == 0 then
        return text
      end
      if flag == "--version" then
        r.reason = (detail ~= "" and detail or text):sub(1, 400)
      end
      return ""
    end
    r.sdk_text = probe("--list-sdks")
    for v in r.sdk_text:gmatch("(%d+%.%d+%.%d+[%w%.%-]*)%s+%[") do
      table.insert(r.sdks, v)
    end
    r.runtimes = probe("--list-runtimes")
    for v in r.runtimes:gmatch("Microsoft%.WindowsDesktop%.App%s+(%d+)%.") do
      r.desktop[tonumber(v)] = true
    end
    r.selected = probe("--version", p.cwd):match("(%d+%.%d+%.%d+[%w%.%-]*)")
  end
  local dbg = config.get_value("debug.adapter_path") or vim.g.netcoredbg_path
  r.tools.netcoredbg = (dbg and resolve(dbg)) or resolve("netcoredbg")
  r.tools["roslyn-language-server"] = resolve("roslyn-language-server")
  r.tools.csharpier = resolve(vim.fn.expand("~/.dotnet/tools/csharpier.exe")) or resolve("csharpier")
  r.tools["XamlStyler.Console"] = resolve("xstyler")
  if task.opts.repair and not offline() then
    for _, name in ipairs({ "netcoredbg", "csharpier" }) do
      local path = r.tools[name]
      if path then
        task.stage = "验证 " .. name
        local command = { path, "--version" }
        if windows and path:lower():match("%.cmd$") then
          command = { "cmd.exe", "/d", "/c", path, "--version" }
        end
        local status = run(task, command, folder, 10000)
        if status ~= 0 then
          r.tools[name] = nil
        end
      end
    end
  end
  r.items, r.issues = plan.plan(r, task.opts)
  return r
end
local function describe(r)
  local p = r.project
  local desktop = vim.tbl_keys(r.desktop)
  table.sort(desktop)
  local lines = {
    r.os .. " / " .. r.arch .. " · " .. (offline() and "离线" or "在线"),
    "目录 " .. p.cwd,
    "项目 " .. (p.project or p.solution or "未找到"),
    "TFM " .. table.concat(p.targets, ", "),
    "global.json " .. (p.global or "无") .. " " .. (p.pin or "") .. " " .. tostring(p.roll or ""),
    "dotnet " .. (r.dotnet or "未找到"),
    "SDK " .. table.concat(r.sdks, ", "),
    "当前 SDK " .. (r.selected or "不可用"),
    "Windows Desktop Runtime " .. table.concat(desktop, ", "),
  }
  if r.reason then
    table.insert(lines, r.reason)
  end
  for _, name in ipairs({ "netcoredbg", "roslyn-language-server", "csharpier", "XamlStyler.Console" }) do
    table.insert(lines, name .. " " .. (r.tools[name] or "未找到"))
  end
  for _, item in ipairs(r.items) do
    table.insert(lines, "缺少 " .. item.label)
  end
  vim.list_extend(lines, r.issues)
  if not windows then
    table.insert(lines, "WPF 本机运行和自动部署需要 Windows")
  end
  return table.concat(lines, "\n")
end

local function mason_path()
  local file = vim.api.nvim_get_runtime_file("lua/mason/init.lua", false)[1]
  if file then
    return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(file)))
  end
  local ok, lazy = pcall(require, "lazy.core.config")
  local spec = ok and lazy.plugins and lazy.plugins["mason.nvim"]
  return spec and spec.dir or vim.fn.stdpath("data") .. "/lazy/mason.nvim"
end

local function install(task, item)
  if item.satisfied then
    return
  end
  local opts = task.opts
  local args
  if item.kind == "SDK" or item.kind == "DesktopRuntime" then
    if opts.skip_winget then
      return
    end
    if not resolve("winget") then
      return "缺少 winget，请安装 App Installer"
    end
    args = plan.winget(item, task.report.arch)
    if item.repair then
      args[2] = "repair"
    end
  elseif item.kind == "Mason" then
    if opts.skip_mason then
      return
    end
    local mason = mason_path()
    if vim.fn.isdirectory(mason) == 0 then
      return "请先安装 mason.nvim 或手工安装 " .. item.value
    end
    args = child("mason_install.lua", mason, item.value, opts.repair and "repair" or "install")
  else
    paths()
    local dotnet = resolve(config.get_value("dotnet.exe", "dotnet"))
    if not dotnet then
      return "缺少 dotnet"
    end
    args = { dotnet, "tool", opts.repair and "update" or "install", "--global", item.value }
  end
  local code, out, err = run(task, args, folder, 600000)
  if code ~= 0 then
    return ("exit %d %s"):format(code, (err ~= "" and err or out):sub(-600))
  end
end

local function execute(task)
  local opts = task.opts
  local r = inspect(task)
  if opts.auto and not r.project.found then
    return finish(task, true, "当前目录没有 .NET 项目")
  end
  if opts.list then
    return finish(
      task,
      #r.sdks > 0,
      ".NET SDK: " .. table.concat(r.sdks, ", ") .. "\n当前 SDK: " .. (r.selected or "无")
    )
  end
  if opts.install then
    if offline() or not windows then
      return finish(task, false, "已跳过安装\n" .. describe(r))
    end
    if opts.repair and not r.selected and not r.project.pin and #r.sdks > 0 then
      local n = r.sdks[#r.sdks]:match("^%d+")
      if plan.valid_version(n) then
        table.insert(r.items, 1, { kind = "SDK", value = n, label = "SDK repair " .. n, repair = true })
      end
    end
    for i, item in ipairs(r.items) do
      task.stage = ("%d/%d %s"):format(i, #r.items, item.label)
      if opts.progress then
        opts.progress(task.stage)
      else
        notify(task.stage)
      end
      local problem = install(task, item)
      if item.kind == "SDK" and not problem and not opts.skip_winget then
        local updated = inspect(task)
        for _, next_item in ipairs(r.items) do
          if next_item.kind == "DesktopRuntime" and updated.desktop[tonumber(next_item.value)] then
            next_item.satisfied = true
          end
        end
      end
      if problem then
        table.insert(task.errors, item.label .. " " .. problem)
      end
    end
    if #r.items > 0 then
      r = inspect(task)
    end
  end
  local missing = 0
  for _, item in ipairs(r.items) do
    local skip = (opts.skip_winget and (item.kind == "SDK" or item.kind == "DesktopRuntime"))
      or (opts.skip_mason and item.kind == "Mason")
    if not skip then
      missing = missing + 1
    end
  end
  local ok = missing == 0 and #task.errors == 0 and #r.issues == 0 and (windows or not r.project.wpf)
  local msg = (ok and "检查通过" or "请检查以下环境问题") .. "\n" .. describe(r)
  if #task.errors > 0 then
    msg = msg .. "\n" .. table.concat(task.errors, "\n")
  end
  finish(task, ok, msg)
end

function M.start(opts)
  opts = opts or {}
  opts.default_sdk = opts.default_sdk or config.get_value("environment.default_sdk", 10)
  if opts.version and not plan.valid_version(opts.version) then
    notify("示例 :WpfSdkInstall 10 或 :WpfSdkInstall 8.0.401", vim.log.levels.ERROR)
    return false
  end
  local file = vim.api.nvim_buf_get_name(0)
  opts.path = opts.path or (vim.bo.buftype == "" and file ~= "" and file or vim.fn.getcwd())
  if active then
    if active.opts.auto and not opts.auto then
      local old = active
      old.opts.done = function()
        vim.schedule(function()
          M.start(opts)
        end)
      end
      M.stop()
      return true
    end
    if not opts.auto then
      notify("已有任务运行中，使用 :WpfEnvStatus 或 :WpfSetupStop")
    end
    return false
  end
  local now = vim.uv.now()
  local task = {
    opts = opts,
    path = vim.fn.fnamemodify(opts.path, ":p"),
    started = now,
    stage = "准备",
    errors = {},
    deadline = now + (opts.install and 1800000 or 60000),
  }
  active = task
  local ok, err = coroutine.resume(coroutine.create(execute), task)
  if not ok then
    finish(task, false, tostring(err))
  end
  return true
end
function M.doctor()
  local buf = vim.api.nvim_get_current_buf()
  M.start({
    done = function(_, msg, report)
      if not report or msg == "已取消" then
        return notify(msg)
      end
      if vim.api.nvim_get_current_buf() ~= buf then
        return notify("诊断已完成，使用 :WpfEnvStatus 查看")
      end
      require("wpf-assistant.async").wrap(function()
        require("wpf-assistant.doctor").show(msg, report)
      end)()
    end,
  })
end

local timer
function M.watch()
  local group = vim.api.nvim_create_augroup("WpfEnvironment", { clear = true })
  local function check(buf, force)
    if not config.get_value("environment.auto_check", true) or vim.bo[buf].buftype ~= "" then
      return
    end
    local path = vim.api.nvim_buf_get_name(buf)
    if
      not path:lower():match("%.cs$")
      and not path:lower():match("%.xaml$")
      and not path:lower():match("%.csproj$")
      and not path:lower():match("%.slnx?$")
      and not path:lower():match("global%.json$")
    then
      return
    end
    local key = vim.fs.dirname(path)
    if not force and checked[key] and vim.uv.now() - checked[key] < 60000 then
      return
    end
    close(timer)
    timer = vim.defer_fn(function()
      timer = nil
      if vim.api.nvim_get_current_buf() ~= buf then
        return
      end
      if not config.get_value("environment.auto_check", true) then
        return
      end
      if vim.tbl_count(checked) > 128 then
        checked = {}
      end
      if M.start({ auto = true, path = path }) then
        checked[key] = vim.uv.now()
      end
    end, 400)
  end
  vim.api.nvim_create_autocmd("BufReadPost", {
    group = group,
    pattern = { "*.cs", "*.xaml", "*.csproj", "*.sln", "*.slnx", "global.json" },
    callback = function(ev)
      check(ev.buf, false)
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    pattern = { "*.csproj", "*.sln", "*.slnx", "global.json" },
    callback = function(ev)
      checked = {}
      check(ev.buf, true)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      close(timer)
      M.stop()
    end,
  })
  check(vim.api.nvim_get_current_buf(), false)
end
return M
