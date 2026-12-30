-- WPF Assistant - 构建模块
-- 组装并执行 dotnet 任务（restore/build/run/watch/publish/clean/format/test/pack），
-- 负责构建目标与 Debug/Release 的选择与记忆。

local M = {}

local config = require("wpf-assistant.config")
local core = require("wpf-assistant.core")
local history = require("wpf-assistant.history")
local system = require("wpf-assistant.system")
local ui = require("wpf-assistant.ui")

--- 当前构建上下文
--- @class WpfBuildContext
--- @field root string 项目根目录
--- @field target string|nil 构建目标（.sln/.slnx/.csproj）
--- @field kind string|nil "solution" 或 "project"
--- @field project string|nil 启动项目（.csproj）
--- @field configuration string Debug/Release 等
--- @field dotnet string dotnet 可执行文件
--- @return WpfBuildContext
function M.context()
  local root = core.project_root()
  local target, kind = core.build_target(root)
  return {
    root = root,
    target = target,
    kind = kind,
    project = core.startup_project(root),
    configuration = history.get_pref(root, "configuration") or config.get_value("dotnet.configuration", "Debug"),
    dotnet = system.detect_dotnet() or config.get_value("dotnet.exe", "dotnet"),
  }
end

function M.target_label(ctx)
  if not ctx.target then
    return "（无）"
  end
  return system.relpath(ctx.root, ctx.target)
end

local function require_target(ctx)
  if not ctx.target then
    core.error(("没有找到 .sln/.slnx/.csproj（%s），可用 :WpfNewProject 新建或 :WpfOpenProject 打开工程"):format(ctx.root))
    return false
  end
  if not system.detect_dotnet() then
    core.error("未找到 dotnet CLI，请检查 PATH")
    return false
  end
  return true
end

local function require_project(ctx)
  if not ctx.project then
    core.error(("没有找到可运行的 .csproj（%s），可用 :WpfSelectProject 指定启动项目"):format(ctx.root))
    return false
  end
  if not system.detect_dotnet() then
    core.error("未找到 dotnet CLI，请检查 PATH")
    return false
  end
  return true
end

local function run(ctx, args, title, opts)
  opts = opts or {}
  return core.run_in_terminal(args, title, ctx.root, vim.tbl_extend("force", {
    target = ctx.target,
    configuration = ctx.configuration,
  }, opts))
end

function M.restore()
  local ctx = M.context()
  if not require_target(ctx) then
    return
  end
  run(ctx, { ctx.dotnet, "restore", ctx.target }, "restore", { kind = "restore" })
end

--- @param configuration? string 默认用当前配置
--- @param opts? { run_after?: boolean, target_kind?: string, extra_args?: string[], env?: table, on_success?: fun() }
--- @return boolean 是否真正发起了构建任务
function M.build(configuration, opts)
  opts = opts or {}
  local ctx = M.context()
  local conf = configuration or ctx.configuration
  if not require_target(ctx) then
    return false
  end
  local target = ctx.target
  if opts.target_kind == "solution" or opts.target_kind == "project" then
    target = core.build_target(ctx.root, opts.target_kind)
    if not target then
      core.error(("按目标 %s 未找到对应的 .sln/.csproj（%s）"):format(opts.target_kind, ctx.root))
      return false
    end
  end
  local on_exit
  if opts.run_after or opts.on_success then
    on_exit = function(code)
      if code == 0 then
        if opts.on_success then
          opts.on_success()
        end
        if opts.run_after then
          M.run()
        end
      end
    end
  end
  local argv = { ctx.dotnet, "build", target, "-c", conf }
  vim.list_extend(argv, type(opts.extra_args) == "table" and opts.extra_args or {})
  return run(ctx, argv, "build-" .. conf, {
    kind = "build",
    configuration = conf,
    target = target,
    env = opts.env,
    on_exit = on_exit,
  }) ~= nil
end

function M.build_release()
  M.build("Release")
end

function M.build_and_run()
  M.build(nil, { run_after = true })
end

local function launch_program(ctx, program, opts)
  opts = opts or {}
  local run_output = require("wpf-assistant.run_output")
  local extra_args = type(opts.args) == "table" and opts.args or {}
  local argv, cwd, gui
  if program and system.is_file(program) then
    cwd = vim.fs.dirname(program)
    if program:lower():match("%.exe$") then
      argv = { program }
      gui = run_output.is_gui(program) or core.is_wpf_project(ctx.project)
    else
      argv = { ctx.dotnet, program }
      gui = core.is_wpf_project(ctx.project)
    end
  else
    cwd = ctx.root
    argv = { ctx.dotnet, "run", "--project", ctx.project, "-c", ctx.configuration }
    gui = false
    if #extra_args > 0 then
      argv[#argv + 1] = "--"
    end
  end
  vim.list_extend(argv, extra_args)

  history.add({
    root = ctx.root,
    title = "run",
    args = argv,
    kind = "run",
    configuration = ctx.configuration,
    target = ctx.project,
  })
  run_output.start(argv, cwd, gui, type(opts.env) == "table" and opts.env or nil)
  return true
end

--- @param opts? { skip_build?: boolean, configuration?: string, args?: string[], env?: table }
--- @return boolean 是否真正发起了运行/构建任务
function M.run(opts)
  opts = opts or {}
  local ctx = M.context()
  if type(opts.configuration) == "string" and opts.configuration ~= "" then
    ctx.configuration = opts.configuration
  end
  if not require_project(ctx) then
    return false
  end

  local debug = require("wpf-assistant.debug")
  local program = debug.conventional_program_path(ctx.project, ctx.configuration)
  if program and system.is_file(program) then
    return launch_program(ctx, program, opts) == true
  end

  if not opts.skip_build then
    core.info("未找到已构建产物，先构建再运行…")
    return M.build(opts.configuration, {
      on_success = function()
        M.run({
          skip_build = true,
          configuration = opts.configuration,
          args = opts.args,
          env = opts.env,
        })
      end,
    }) == true
  end

  program = debug.program_path(ctx.project, ctx.configuration)
  return launch_program(ctx, program, opts) == true
end

function M.output()
  require("wpf-assistant.run_output").show()
end

function M.stop()
  require("wpf-assistant.run_output").stop()
end

function M.restart()
  require("wpf-assistant.run_output").restart()
end

function M.run_status()
  return require("wpf-assistant.run_output").status()
end

function M.watch()
  local ctx = M.context()
  if not require_project(ctx) then
    return
  end
  run(ctx, { ctx.dotnet, "watch", "--project", ctx.project, "-c", ctx.configuration }, "watch", { kind = "watch" })
end

function M.publish()
  local ctx = M.context()
  if not require_project(ctx) then
    return
  end
  local runtime = config.get_value("build.publish.runtime", "win-x64")
  local self_contained = config.get_value("build.publish.self_contained", false)
  local output = config.get_value("build.publish.output", "build/publish")
  local output_dir = output:match("^%a:[/\\]") and output or vim.fs.joinpath(ctx.root, output)

  run(ctx, {
    ctx.dotnet,
    "publish",
    ctx.project,
    "-c",
    "Release",
    "-r",
    runtime,
    "--self-contained",
    self_contained and "true" or "false",
    "-o",
    output_dir,
  }, "publish-" .. runtime, { kind = "publish", configuration = "Release" })
end

function M.clean()
  local ctx = M.context()
  if not require_target(ctx) then
    return
  end
  run(ctx, { ctx.dotnet, "clean", ctx.target }, "clean", { kind = "clean" })
end

function M.format()
  local ctx = M.context()
  if not require_target(ctx) then
    return
  end
  run(ctx, { ctx.dotnet, "format", ctx.target }, "format", { kind = "format" })
end

function M.test()
  local ctx = M.context()
  if not require_target(ctx) then
    return
  end
  run(ctx, { ctx.dotnet, "test", ctx.target }, "test", { kind = "test" })
end

function M.pack()
  local ctx = M.context()
  if not require_project(ctx) then
    return
  end
  run(ctx, { ctx.dotnet, "pack", ctx.project, "-c", "Release" }, "pack", {
    kind = "pack",
    configuration = "Release",
  })
end

--- 选择构建目标（解决方案或某个 .csproj），按项目根记忆
function M.select_target()
  local root = core.project_root()
  local candidates = require("wpf-assistant.index").files(root)
  if #candidates == 0 then
    core.error(("没有找到 .sln/.slnx/.csproj（%s）"):format(root))
    return
  end
  local current = core.build_target(root)
  ui.select(candidates, {
    prompt = "选择构建目标（build/clean/format/test）：",
    root = root,
    current = current,
  }, function(target)
    history.set_pref(root, "build_target", target)
    core.info(("构建目标已设为：%s"):format(system.relpath(root, target)))
  end)
end

--- 切换 Debug/Release（也可输入自定义配置，如 Debug-x64）
function M.select_configuration()
  local root = core.project_root()
  local current = history.get_pref(root, "configuration") or config.get_value("dotnet.configuration", "Debug")
  local choices = { "Debug", "Release", "自定义…" }
  ui.select(choices, { prompt = "构建配置（当前 " .. current .. "）：", current = current }, function(choice)
    if choice == "自定义…" then
      ui.input("构建配置", current, function(value)
        history.set_pref(root, "configuration", value)
        core.info(("构建配置已设为：%s"):format(value))
      end)
      return
    end
    history.set_pref(root, "configuration", choice)
    core.info(("构建配置已设为：%s"):format(choice))
  end)
end

local function relative_time(timestamp)
  if type(timestamp) ~= "number" then
    return ""
  end
  local delta = os.time() - timestamp
  if delta < 60 then
    return "刚刚"
  elseif delta < 3600 then
    return ("%d 分钟前"):format(delta / 60)
  elseif delta < 86400 then
    return ("%d 小时前"):format(delta / 3600)
  end
  return os.date("%m-%d %H:%M", timestamp)
end

--- 最近任务：选择后原样重跑
function M.show_history()
  local root = core.project_root()
  local entries = history.list(root)
  if #entries == 0 then
    core.info("还没有任务历史")
    return
  end
  local labels = {}
  local by_label = {}
  for _, entry in ipairs(entries) do
    local label = ("%s  ·  %s  ·  %s"):format(
      relative_time(entry.time),
      entry.title or "task",
      core.format_command(entry.args or {})
    )
    -- 同一命令重复出现时保留最早一条，避免选择器里出现重复标签
    if not by_label[label] then
      by_label[label] = entry
      labels[#labels + 1] = label
    end
  end
  vim.ui.select(labels, { prompt = "最近任务（回车重跑）：" }, function(label)
    local entry = label and by_label[label]
    if entry then
      core.rerun(entry)
    end
  end)
end

--- 任务菜单（供主菜单之外的独立入口使用）
function M.task_menu()
  local actions = {
    { "restore", M.restore },
    { "build(Debug)", function()
      M.build("Debug")
    end },
    { "build(Release)", M.build_release },
    { "build + run", M.build_and_run },
    { "run", M.run },
    { "watch", M.watch },
    { "publish", M.publish },
    { "test", M.test },
    { "format", M.format },
    { "clean", M.clean },
    { "pack", M.pack },
  }
  local labels = {}
  for _, action in ipairs(actions) do
    labels[#labels + 1] = action[1]
  end
  vim.ui.select(labels, { prompt = "dotnet 任务：" }, function(_, index)
    if index then
      actions[index][2]()
    end
  end)
end

--- csproj 静态信息（TargetFramework / PlatformTarget），按项目路径缓存
local csproj_cache = {}

local function csproj_segments(project)
  if not project or project == "" then
    return nil, nil
  end
  local cached = csproj_cache[project]
  if cached then
    return cached.framework, cached.arch
  end
  local framework, arch
  if system.is_file(project) then
    local content = table.concat(system.read_lines(project), "\n"):gsub("<!%-%-.-%-%->", "")
    local tfm = content:match("<TargetFramework>%s*([^<%s]+)%s*</TargetFramework>")
      or content:match("<TargetFrameworks>%s*([^<%s]+)%s*</TargetFrameworks>")
    if tfm then
      local ver = tfm:match("^net(%d+%.%d+)")
      framework = ver and ("NET " .. ver) or tfm
    end
    arch = content:match("<PlatformTarget>%s*([^<%s]+)%s*</PlatformTarget>")
      or content:match("<Platform>%s*([^<%s]+)%s*</Platform>")
    if arch then
      arch = arch:lower() == "anycpu" and "AnyCPU" or arch
    end
  end
  csproj_cache[project] = { framework = framework, arch = arch }
  return framework, arch
end

--- 状态栏指示：WPF │ NET 8 │ Release │ x64；无项目或缓存未就绪时返回空串（默认绝不阻塞主线程）
--- @param opts? { sync?: boolean }
function M.statusline(opts)
  opts = opts or {}
  local root = core.project_root()
  if not root or root == "" then
    return ""
  end
  if not opts.sync then
    local index = require("wpf-assistant.index")
    local cached = index.peek(root)
    if not cached then
      if core.is_project_root(root) then
        index.search(root, function()
          pcall(vim.cmd, "redrawstatus")
        end)
      end
      return ""
    end
    if #cached == 0 then
      return ""
    end
  end
  local ok, ctx = pcall(M.context)
  if not ok or (not ctx.target and not ctx.project) then
    return ""
  end
  local segments = { "WPF" }
  local framework, arch = csproj_segments(ctx.project)
  if framework then
    segments[#segments + 1] = framework
  end
  segments[#segments + 1] = ctx.configuration or "Debug"
  if arch then
    segments[#segments + 1] = arch
  end
  return table.concat(segments, " │ ")
end

return M
