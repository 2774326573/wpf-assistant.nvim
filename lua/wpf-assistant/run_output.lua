-- WPF Assistant - 运行输出与进程管理模块（对齐 qt-assistant run_output）
-- 特性：
--   1. 单一有界滚动输出缓冲区（scrollback = 10000），隐藏窗口绝不杀掉运行中的 WPF GUI 进程；
--   2. Windows GUI 可执行文件走 libuv 管道（hide = false），避免 jobstart 隐藏首个原生窗口；
--   3. 统一提供 :WpfOutput / :WpfStop / :WpfRestart / :WpfRunStatus 及 VimLeavePre 清理。

local M = {}
local api, uv = vim.api, vim.uv
local last
local leaving = false

--- 检测 Windows PE 可执行文件是否为 GUI 子系统（IMAGE_SUBSYSTEM_WINDOWS_GUI = 2）
--- @param exe string|nil
--- @return boolean
function M.is_gui(exe)
  if not exe or vim.fn.has("win32") == 0 then
    return false
  end
  local fd = uv.fs_open(exe, "r", 0)
  if not fd then
    return false
  end
  local offset = uv.fs_read(fd, 4, 60)
  local gui = false
  if offset and #offset == 4 then
    local a, b, c, d = offset:byte(1, 4)
    local pe = uv.fs_read(fd, 94, a + b * 256 + c * 65536 + d * 16777216)
    -- PE\0\0 (4B) + COFF header (20B) + OptionalHeader Subsystem offset (68B) = 92 (1-based 93..94)
    gui = pe ~= nil and pe:sub(1, 4) == "PE\0\0" and pe:sub(93, 94) == "\2\0"
  end
  uv.fs_close(fd)
  return gui
end

local function hide(run)
  if run.win and api.nvim_win_is_valid(run.win) and api.nvim_win_get_buf(run.win) == run.buf then
    if not pcall(api.nvim_win_close, run.win, false) then
      api.nvim_win_set_buf(run.win, api.nvim_create_buf(true, false))
    end
  end
end

local function show(run, enter)
  local win = vim.fn.bufwinid(run.buf)
  if win == -1 then
    win = api.nvim_open_win(run.buf, enter, {
      split = "below",
      win = -1,
      style = "minimal",
      height = math.max(1, math.min(14, math.floor(vim.o.lines / 3))),
    })
  elseif enter then
    api.nvim_set_current_win(win)
  end
  run.win = win
end

function M.show()
  if not last or not api.nvim_buf_is_valid(last.buf) then
    return vim.notify("WPF Assistant: 暂无 WPF 运行输出", vim.log.levels.INFO)
  end
  show(last, true)
end

local function terminate(run)
  if run.handle then
    if run.handle:is_closing() then
      return true
    end
    return run.handle:kill("sigterm") ~= nil
  end
  if run.job then
    local ok, stopped = pcall(vim.fn.jobstop, run.job)
    return ok and stopped == 1
  end
  return false
end

local function stop(next_start)
  local run = last
  if not run or not run.running then
    if next_start then
      return next_start()
    end
    -- 如果有活跃的 LeXtudio 会话，顺带提示
    local ok_lex, lex = pcall(require, "wpf-assistant.lextudio")
    local active = ok_lex and lex.active_sessions and lex.active_sessions() or {}
    if #active > 0 then
      lex.stop()
      return vim.notify(("WPF Assistant: 已停止 %d 个设计器/热重载会话"):format(#active), vim.log.levels.INFO)
    end
    return vim.notify("WPF Assistant: 当前没有运行中的 WPF 程序", vim.log.levels.INFO)
  end
  if run.stopping then
    if not next_start then
      run.next_start = nil
    end
    return
  end
  run.stopping, run.next_start = true, next_start
  if not terminate(run) then
    run.stopping, run.next_start = false, nil
    vim.notify("WPF Assistant: 停止失败，请检查 :WpfRunStatus", vim.log.levels.ERROR)
  end
end

function M.stop()
  stop(nil)
end

function M.restart()
  if last and last.running then
    local launch = last.launch
    return stop(function()
      M.start(unpack(launch))
    end)
  end
  require("wpf-assistant.build_manager").run()
end

function M.status()
  local lines = {}
  local run = last
  if run then
    local state = run.running and (run.stopping and "停止中" or "运行中")
      or ("已退出 · 退出码 " .. tostring(run.code or "未知"))
    lines[#lines + 1] = ("%s · %sPID %s\n%s\n工作目录 %s"):format(
      state,
      run.running and "" or "上次 ",
      tostring(run.pid or "未知"),
      run.launch[1][1],
      run.launch[2]
    )
  end
  local ok_lex, lex = pcall(require, "wpf-assistant.lextudio")
  local active = ok_lex and lex.active_sessions and lex.active_sessions() or {}
  for _, sess in ipairs(active) do
    lines[#lines + 1] = ("LeXtudio [%s] 运行中 · %s"):format(sess.mode, vim.fs.basename(sess.project))
  end
  if #lines == 0 then
    vim.notify("WPF Assistant: 当前没有运行中的 WPF 程序", vim.log.levels.INFO)
    return nil, false
  end
  vim.notify("WPF Assistant: " .. table.concat(lines, "\n"), vim.log.levels.INFO)
  return run and run.pid or nil, (run and run.running) or (#active > 0)
end

--- 当前最近一次运行状态（供测试/诊断只读查询）
function M.current()
  return last
end

api.nvim_create_autocmd("VimLeavePre", {
  group = api.nvim_create_augroup("WpfAssistantRunCleanup", { clear = true }),
  callback = function()
    leaving = true
    local run = last
    if not run or not run.running then
      return
    end
    run.next_start = nil
    if not run.stopping then
      terminate(run)
    end
    if run.job then
      pcall(vim.fn.jobwait, { run.job }, 1500)
    else
      vim.wait(1500, function()
        return not run.running
      end, 25)
    end
  end,
})

local function spawn_gui(run, argv, opts, channel)
  local env = vim.fn.environ()
  if opts.env and opts.env.PATH then
    env.Path = nil
  end
  local vars = {}
  for key, value in pairs(vim.tbl_extend("force", env, opts.env or {})) do
    vars[#vars + 1] = key .. "=" .. value
  end
  local streams = { uv.new_pipe(false), uv.new_pipe(false) }
  local function close(pipe)
    if pipe and not pipe:is_closing() then
      pipe:close()
    end
  end
  local pending, exit_code, timer = 2, nil, nil
  local function finish()
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
    for _, pipe in ipairs(streams) do
      close(pipe)
    end
    opts.on_exit(nil, exit_code or 0)
  end
  local ok, handle, pid = pcall(uv.spawn, argv[1], {
    args = vim.list_slice(argv, 2),
    cwd = opts.cwd,
    env = vars,
    hide = false,
    stdio = { nil, streams[1], streams[2] },
  }, function(code, signal)
    if run.handle and not run.handle:is_closing() then
      run.handle:close()
    end
    exit_code = signal == 0 and code or (128 + signal)
    if pending == 0 then
      return finish()
    end
    timer = uv.new_timer()
    timer:start(250, 0, finish)
  end)
  if not ok or not handle then
    for _, pipe in ipairs(streams) do
      close(pipe)
    end
    return false, ok and pid or handle
  end
  run.handle, run.pid = handle, pid
  for _, pipe in ipairs(streams) do
    pipe:read_start(function(err, data)
      if err or not data then
        if pipe:is_closing() then
          return
        end
        close(pipe)
        pending = pending - 1
        if pending == 0 and exit_code ~= nil then
          finish()
        end
        return
      end
      vim.schedule(function()
        if not leaving and api.nvim_buf_is_valid(run.buf) then
          api.nvim_chan_send(channel, (data:gsub("\r?\n", "\r\n")))
        end
      end)
    end)
  end
  return true, pid
end

--- 启动受管 WPF 进程并接管标准输出/错误日志
--- @param argv string[]
--- @param cwd string
--- @param gui? boolean
--- @param env_extra? table<string, string>
function M.start(argv, cwd, gui, env_extra)
  if leaving then
    return
  end
  if last and last.running then
    local active = last
    if active.stopping then
      return vim.notify("WPF Assistant: 程序正在停止", vim.log.levels.INFO)
    end
    return vim.ui.select({ "重新运行", "停止", "查看日志", "取消" }, {
      prompt = ("WPF 正在运行 · %s · PID %s"):format(vim.fs.basename(active.launch[1][1]), tostring(active.pid or "未知")),
    }, function(choice)
      if last ~= active or not active.running or active.stopping then
        return
      end
      if choice == "重新运行" then
        stop(function()
          M.start(argv, cwd, gui, env_extra)
        end)
      elseif choice == "停止" then
        M.stop()
      elseif choice == "查看日志" then
        M.show()
      end
    end)
  end
  if last and api.nvim_buf_is_valid(last.buf) then
    hide(last)
    vim.bo[last.buf].bufhidden = "wipe"
    if vim.fn.bufwinid(last.buf) == -1 then
      api.nvim_buf_delete(last.buf, { force = true })
    end
  end

  local run = { buf = api.nvim_create_buf(false, true), running = true, launch = { argv, cwd, gui, env_extra } }
  last = run
  pcall(api.nvim_buf_set_name, run.buf, "WpfAssistant://output")
  vim.bo[run.buf].bufhidden = "hide"
  vim.bo[run.buf].scrollback = 10000
  vim.b[run.buf].wpf_assistant_root = cwd
  show(run, not gui)

  local opts = {
    cwd = cwd,
    env = vim.tbl_extend("force", { DOTNET_CLI_UI_LANGUAGE = "zh-CN" }, env_extra or {}),
  }
  local channel
  if gui or #api.nvim_list_uis() == 0 then
    channel = api.nvim_open_term(run.buf, {})
    local function append(_, data)
      if data and api.nvim_buf_is_valid(run.buf) then
        local text = table.concat(data, "\n"):gsub("\r?\n", "\r\n")
        api.nvim_chan_send(channel, text)
      end
    end
    opts.on_stdout, opts.on_stderr = append, append
  else
    opts.term = true
  end

  local function finish(code)
    run.running, run.code = false, code
    if leaving or last ~= run then
      return
    end
    if channel and api.nvim_buf_is_valid(run.buf) then
      api.nvim_chan_send(channel, ("\r\n[WPF 退出码 %d]\r\n"):format(code))
    end
    if run.stopping or code == 0 then
      hide(run)
      if run.next_start then
        run.next_start()
      end
    else
      vim.notify("WPF 程序退出码 " .. tostring(code) .. "，可用 :WpfOutput 查看输出", vim.log.levels.ERROR)
    end
  end
  opts.on_exit = function(_, code)
    vim.schedule(function()
      finish(code)
    end)
  end

  local ok, id
  if gui and vim.fn.has("win32") == 1 then
    ok, id = spawn_gui(run, argv, opts, channel)
  else
    ok, id = pcall(vim.fn.jobstart, argv, opts)
    if ok and id > 0 then
      run.job = id
      local valid, pid = pcall(vim.fn.jobpid, id)
      if valid then
        run.pid = pid
      end
    end
  end

  if not ok or (type(id) == "number" and id <= 0) then
    run.running = false
    hide(run)
    return vim.notify("WPF Assistant: 无法启动 " .. argv[1] .. " (" .. tostring(id) .. ")", vim.log.levels.ERROR)
  end
  vim.keymap.set({ "n", "t" }, "<Esc>", function()
    hide(run)
  end, { buffer = run.buf, desc = "隐藏 WPF 运行输出窗口" })
  vim.keymap.set("n", "q", function()
    hide(run)
  end, { buffer = run.buf, desc = "隐藏 WPF 运行输出窗口" })
end

return M
