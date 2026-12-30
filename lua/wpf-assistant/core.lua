-- WPF Assistant - 核心模块
-- 项目/解决方案定位、按扩展名查找文件、命名空间与目标框架读取、终端任务执行。
--
-- 注意：vim.fs.find()/vim.fs.root() 对 string/table 形式的 names 只做精确 basename 匹配，
-- 不支持 "*.csproj" 这类通配符（见 :help vim.fs.find），因此这里统一用函数谓词匹配扩展名。

local M = {}

local config = require("wpf-assistant.config")
local history = require("wpf-assistant.history")
local system = require("wpf-assistant.system")

local function now_ms()
  return (vim.uv or vim.loop).hrtime() / 1e6
end

local function path_key(path)
  local normalized = vim.fs.normalize(path):gsub("/+$", "")
  if normalized == "" then
    normalized = "/"
  end
  return vim.fn.has("win32") == 1 and normalized:lower() or normalized
end

-- 遍历项目时按目录名跳过的目录（构建产物/依赖/版本控制）
M.skip_dirs = {
  ".git",
  ".vs",
  ".vscode",
  ".idea",
  ".zcode",
  ".nuget",
  ".cache",
  "bin",
  "obj",
  "node_modules",
  "packages",
  "TestResults",
  ".wpf-backup",
  ".venv",
  "$Recycle.Bin",
  "System Volume Information",
}

local function build_system_dir_set()
  local set = {}
  local function add(p)
    if type(p) == "string" and p ~= "" then
      set[path_key(p)] = true
    end
  end
  if vim.fn.has("win32") == 1 then
    local sys_drive = (vim.env.SystemDrive or "C:"):gsub("[/\\]+$", "")
    add(vim.env.SystemRoot or (sys_drive .. "/Windows"))
    add(vim.env.ProgramFiles or (sys_drive .. "/Program Files"))
    add(vim.env["ProgramFiles(x86)"] or (sys_drive .. "/Program Files (x86)"))
    add(vim.env.ProgramData or (sys_drive .. "/ProgramData"))
    if vim.env.USERPROFILE and vim.env.USERPROFILE ~= "" then
      add(vim.fs.joinpath(vim.env.USERPROFILE, "AppData"))
    end
    add(vim.env.APPDATA)
    add(vim.env.LOCALAPPDATA)
  end
  return set
end

local system_dir_set = build_system_dir_set()

--- 判断完整目录路径是否为操作系统/用户数据目录（按完整路径匹配，避免误伤项目内的 Views/Windows 等目录）
--- @param full_path string|nil
--- @return boolean
function M.is_system_dir(full_path)
  if type(full_path) ~= "string" or full_path == "" then
    return false
  end
  return system_dir_set[path_key(full_path)] == true
end

--- 将跳过目录列表构建为小写哈希集合（大小写不敏感）
--- @param skip? string[]
--- @return table<string, boolean>
function M.build_skip_set(skip)
  local set = {}
  for _, dir in ipairs(skip or M.skip_dirs) do
    set[tostring(dir):lower()] = true
  end
  return set
end

--- 判断目录名是否应跳过（大小写不敏感）
--- @param name string
--- @param skip_set? table<string, boolean>
--- @return boolean
function M.should_skip_dir(name, skip_set)
  if type(name) ~= "string" or name == "" then
    return false
  end
  local set = skip_set or M.build_skip_set()
  return set[name:lower()] == true
end

--- 生成按扩展名匹配的谓词，供 vim.fs.find / vim.fs.root 使用
--- @param extensions string[] 不含点的扩展名，大小写不敏感
function M.extension_matcher(extensions)
  local lowered = {}
  for _, ext in ipairs(extensions) do
    lowered[#lowered + 1] = ext:lower()
  end
  return function(name)
    local ext = name:match("%.([^./\\]+)$")
    return ext ~= nil and vim.tbl_contains(lowered, ext:lower())
  end
end

--- 递归查找指定扩展名的文件（绝对路径）
--- @param root string
--- @param extensions string[]
--- @param opts? { limit?: number, skip?: string[] }
--- @return string[]
function M.find_by_extension(root, extensions, opts)
  opts = opts or {}
  if not system.is_dir(root) then
    return {}
  end
  local matcher = M.extension_matcher(extensions)
  local limit = opts.limit or math.huge
  local skip_set = M.build_skip_set(opts.skip)
  local found = {}
  local iterator = vim.fs.dir(root, {
    depth = opts.depth or math.huge,
    skip = function(dir)
      if skip_set[vim.fs.basename(dir):lower()] then
        return false
      end
      return not M.is_system_dir(vim.fs.joinpath(root, dir))
    end,
  })
  local async = require("wpf-assistant.async")
  local started = async.active() and vim.uv.hrtime()
  for name, type_ in iterator do
    if started and vim.uv.hrtime() - started >= 2000000 then
      async.await(function(done) done(true) end)
      started = vim.uv.hrtime()
    end
    if type_ == "file" and matcher(vim.fs.basename(name)) then
      found[#found + 1] = vim.fs.joinpath(root, name)
      if #found >= limit then
        break
      end
    end
  end
  table.sort(found)
  return found
end

--- @return string|nil
function M.first_by_extension(root, extensions, opts)
  local found = M.find_by_extension(root, extensions, vim.tbl_extend("force", opts or {}, { limit = 1 }))
  return found[1]
end

local function root_source()
  local file = vim.api.nvim_buf_get_name(0)
  if file ~= "" and vim.bo.buftype == "" then
    return file
  end
  return vim.fn.getcwd()
end

M._active_root = nil

--- 显式设置当前活动项目根目录（由 :WpfOpenProject 调用，对齐 Qt 助手行为）
--- @param root string|nil
function M.set_project_root(root)
  if type(root) == "string" and root ~= "" and system.is_dir(root) then
    M._active_root = vim.fs.normalize(root)
  else
    M._active_root = nil
  end
end

function M.clear_project_root()
  M._active_root = nil
end

--- 当前项目根目录：终端记录的根 → 显式打开的活动项目根 → 当前文件向上找 .sln/.csproj → cwd
--- @return string
function M.project_root()
  -- 任务终端缓冲区会记录启动时的工作目录，避免在终端里再按快捷键时解析错误
  local buffer = vim.api.nvim_get_current_buf()
  local cached = vim.b[buffer].wpf_assistant_root
  if type(cached) == "string" and system.is_dir(cached) then
    return cached
  end

  if type(M._active_root) == "string" and system.is_dir(M._active_root) then
    return M._active_root
  end

  local source = root_source()
  local index = require("wpf-assistant.index")
  local cwd = vim.fn.getcwd()
  local memo = vim.b[buffer].wpf_root_lookup
  if memo and memo.source == source and memo.cwd == cwd and memo.version == index.version
    and now_ms() - memo.time < 15000 then return memo.root end
  -- Walk each ancestor once, preserving solution precedence over a nearer project.
  local dir = system.is_dir(source) and source or vim.fs.dirname(source)
  local solution, project
  while dir do
    local scan = vim.uv.fs_scandir(dir)
    while scan do
      local name, kind = vim.uv.fs_scandir_next(scan)
      if not name then break end
      if kind == "file" then
        local lower = name:lower()
        if lower:match("%.slnx?$") then solution = dir; break end
        if not project and lower:match("%.csproj$") then project = dir end
      end
    end
    local parent = vim.fs.dirname(dir)
    if solution or parent == dir then break end
    dir = parent
  end
  local root = solution or project or cwd
  vim.b[buffer].wpf_root_lookup = {
    source = source,
    cwd = cwd,
    version = index.version,
    root = root,
    has_marker = (solution or project) ~= nil,
    time = now_ms(),
  }
  return root
end

--- 判断目录是否为已确认的 WPF/.NET 项目根（非递归，用于状态栏等热路径避免回退到普通目录后全树扫描）
--- @param root string|nil
--- @return boolean
function M.is_project_root(root)
  if type(root) ~= "string" or root == "" or not system.is_dir(root) then
    return false
  end
  local target_key = path_key(root)
  local buffer = vim.api.nvim_get_current_buf()
  local cached = vim.b[buffer].wpf_assistant_root
  if type(cached) == "string" and cached ~= "" and path_key(cached) == target_key then
    return true
  end
  if type(M._active_root) == "string" and M._active_root ~= "" and path_key(M._active_root) == target_key then
    return true
  end
  local index = require("wpf-assistant.index")
  local memo = vim.b[buffer].wpf_root_lookup
  if memo and memo.version == index.version and now_ms() - memo.time < 15000 and path_key(memo.root) == target_key then
    return memo.has_marker == true
  end
  local scan = (vim.uv or vim.loop).fs_scandir(root)
  while scan do
    local name, kind = (vim.uv or vim.loop).fs_scandir_next(scan)
    if not name then
      break
    end
    if kind == "file" then
      local lower = name:lower()
      if lower:match("%.slnx?$") or lower:match("%.csproj$") then
        return true
      end
    end
  end
  return false
end

--- 项目内所有 .csproj（已跳过 bin/obj 等目录）
--- @return string[]
function M.projects(root, limit)
  local projects = {}
  for _, path in ipairs(require("wpf-assistant.index").files(root or M.project_root())) do
    if path:lower():match("%.csproj$") then
      projects[#projects+1] = path
      if limit and #projects >= limit then break end
    end
  end
  return projects
end

--- @return string|nil
function M.solution(root)
  local best, depth = nil, math.huge
  for _, path in ipairs(require("wpf-assistant.index").files(root or M.project_root())) do
    if path:lower():match("%.slnx?$") then
      local _, level = path:gsub("[/\\]", "")
      if level < depth then best, depth = path, level end
    end
  end
  return best
end

--- 解析 .sln（经典格式）与 .slnx（XML 格式）中登记的项目路径
--- @return string[]
function M.solution_projects(sln)
  if not system.is_file(sln) then
    return {}
  end
  local dir = vim.fs.dirname(sln)
  local projects = {}
  local seen = {}

  local function add(rel)
    if not rel or not rel:lower():match("%.csproj$") then
      return
    end
    local path = vim.fs.normalize(vim.fs.joinpath(dir, (rel:gsub("\\", "/"))))
    if system.is_file(path) and not seen[path:lower()] then
      seen[path:lower()] = true
      projects[#projects + 1] = path
    end
  end

  local is_xml = sln:lower():match("%.slnx$") ~= nil
  for _, line in ipairs(system.read_lines(sln)) do
    if is_xml then
      for rel in line:gmatch('<Project[^>]-Path="([^"]+)"') do
        add(rel)
      end
    else
      -- 经典 .sln 格式：Project("{类型 GUID}") = "名字", "相对路径.csproj", "{项目 GUID}"
      add(line:match('^%s*Project%(%s*"{[^}]*}"%s*%)%s*=%s*"[^"]*"%s*,%s*"([^"]+)"'))
    end
  end
  return projects
end

--- 启动项目：记录过的偏好 → 解决方案中的第一个项目 → 唯一的项目 → 第一个 .csproj
--- @return string|nil
function M.startup_project(root)
  root = root or M.project_root()

  local pref = history.get_pref(root, "startup_project")
  if type(pref) == "string" and system.is_file(pref) then
    return pref
  end

  local sln = M.solution(root)
  if sln then
    local from_solution = M.solution_projects(sln)
    if from_solution[1] then
      return from_solution[1]
    end
  end

  return M.projects(root, 1)[1]
end

--- 构建目标：解决方案或单个项目
--- @param root string|nil
--- @param mode? string 覆盖配置里的 build.target_mode
--- @return string|nil target, string|nil kind "solution" | "project"
function M.build_target(root, mode)
  root = root or M.project_root()
  mode = mode or config.get_value("build.target_mode", "auto")

  if mode == "solution" then
    local sln = M.solution(root)
    return sln, sln and "solution" or nil
  elseif mode == "project" then
    local project = M.startup_project(root)
    return project, project and "project" or nil
  end

  local pref = history.get_pref(root, "build_target")
  if type(pref) == "string" and system.is_file(pref) then
    local lower = pref:lower()
    local is_solution = lower:match("%.sln$") ~= nil or lower:match("%.slnx$") ~= nil
    return pref, is_solution and "solution" or "project"
  end

  local sln = M.solution(root)
  if sln then
    return sln, "solution"
  end
  local project = M.startup_project(root)
  return project, project and "project" or nil
end

--- 读取 .csproj 的根命名空间（没有则用程序集名，再退回文件名）
--- @return string
function M.project_namespace(project)
  local fallback = vim.fs.basename(project or ""):gsub("%.csproj$", "")
  if fallback == "" then
    fallback = config.get_value("namespace_fallback", "App")
  end
  if not system.is_file(project) then
    return fallback
  end
  local content = table.concat(system.read_lines(project), "\n")
  local namespace = content:match("<RootNamespace>%s*([^<%s]+)%s*</RootNamespace>")
    or content:match("<AssemblyName>%s*([^<%s]+)%s*</AssemblyName>")
  return namespace or fallback
end

--- @return string|nil
function M.project_target_framework(project)
  if not system.is_file(project) then
    return nil
  end
  local content = table.concat(system.read_lines(project), "\n")
  return content:match("<TargetFramework>%s*([^<%s]+)%s*</TargetFramework>")
    or content:match("<TargetFrameworks>%s*([^<%s]+)%s*</TargetFrameworks>")
end

--- 判断 .csproj 是否为 WPF 工程（<UseWPF>true</UseWPF>）
--- @return boolean
function M.is_wpf_project(project)
  if not system.is_file(project) then
    return false
  end
  local content = table.concat(system.read_lines(project), "\n"):gsub("<!%-%-.-%-%->", "")
  local val = content:match("<UseWPF>%s*([^<%s]+)%s*</UseWPF>")
  return val ~= nil and val:lower() == "true"
end

--- SDK 风格工程（新式 .csproj）会隐式包含 .cs/.xaml，不需要手动登记文件
--- @return boolean
function M.is_sdk_style(project)
  if not system.is_file(project) then
    return true
  end
  for i, line in ipairs(system.read_lines(project)) do
    if i > 20 then
      break
    end
    if line:match("<Project") then
      return line:match("Sdk%s*=") ~= nil
    end
  end
  return true
end

--- 项目名（.csproj 文件名去扩展名，对应 MSBuildProjectName）
--- @return string
function M.project_name(project)
  local base = vim.fs.basename(project or ""):gsub("%.[Cc][Ss][Pp][Rr][Oo][Jj]$", "")
  if base == "" then
    return config.get_value("namespace_fallback", "App")
  end
  return base
end

--- 解析 .NET 8+ Artifacts 输出根目录（Directory.Build.props 中的 UseArtifactsOutput / ArtifactsPath）
--- @return string|nil
function M.artifacts_root(project)
  if not project or project == "" then
    return nil
  end
  local dir = vim.fs.dirname(vim.fs.normalize(project))
  while dir and dir ~= "" do
    local props = vim.fs.joinpath(dir, "Directory.Build.props")
    if system.is_file(props) then
      local content = table.concat(system.read_lines(props), "\n")
      -- 去除 XML 注释，避免误匹配被注释掉的配置
      content = content:gsub("<!%-%-.-%-%->", "")
      local use_artifacts = content:match("<UseArtifactsOutput>%s*([^<%s]+)%s*</UseArtifactsOutput>")
      local raw_path = content:match("<ArtifactsPath>%s*([^<]+)%s*</ArtifactsPath>")
      if (use_artifacts and use_artifacts:lower() == "true") or (raw_path and vim.trim(raw_path) ~= "") then
        if raw_path and vim.trim(raw_path) ~= "" then
          local resolved = vim.trim(raw_path)
            :gsub("%$%(MSBuildThisFileDirectory%)", (dir:gsub("%%", "%%%%")) .. "/")
            :gsub("\\", "/")
          if not resolved:match("^%a:/") and not vim.startswith(resolved, "/") then
            resolved = vim.fs.joinpath(dir, resolved)
          end
          return vim.fs.normalize(resolved)
        end
        return vim.fs.normalize(vim.fs.joinpath(dir, "artifacts"))
      end
    end
    local parent = vim.fs.dirname(dir)
    if not parent or parent == dir then
      break
    end
    dir = parent
  end
  return nil
end

--- 项目内与某个文件配套的输出目录等（预留：dotnet build 的输出路径）
--- @return string
function M.project_dir(project)
  return vim.fs.dirname(project) or M.project_root()
end

function M.relpath(base, target)
  return system.relpath(base, target)
end

-- ==================== 通知 ====================

local function notify(message, level)
  vim.notify("WPF Assistant: " .. message, level or vim.log.levels.INFO)
end

function M.info(message)
  notify(message, vim.log.levels.INFO)
end

function M.warn(message)
  notify(message, vim.log.levels.WARN)
end

function M.error(message)
  notify(message, vim.log.levels.ERROR)
end

-- ==================== 终端任务 ====================

--- 在底部开一个分栏（高度自适应，窗口太小时退回普通分栏）
function M.open_split(height)
  height = math.max(5, math.min(height or 15, (vim.o.lines or 24) - 4))
  local ok = pcall(vim.cmd, ("botright %dsplit"):format(height))
  if not ok then
    pcall(vim.cmd, "botright split")
  end
end

--- 把参数列表格式化成可读命令（用于展示/历史记录）
function M.format_command(args)
  local parts = {}
  for _, arg in ipairs(args) do
    if arg:find("%s") then
      parts[#parts + 1] = '"' .. arg .. '"'
    else
      parts[#parts + 1] = arg
    end
  end
  return table.concat(parts, " ")
end

--- 为终端任务开底部分栏 + 全新 scratch 缓冲区。
--- split 会把当前缓冲区一起带进新窗口：直接在"当前缓冲区"上改名会把活源文件缓冲区改掉，
--- 且 term 作业要求未修改缓冲区（源文件有未保存修改时第二次运行会失败）——
--- 所以新窗口必须 enew 换成任务专用缓冲；任一步失败都关掉分栏安全中止，原缓冲区原样保留。
--- @param height number|nil
--- @param title string
--- @param root string
--- @return integer|nil buffer 失败返回 nil
local function open_task_split(height, title, root)
  local before_windows = #vim.api.nvim_list_wins()
  local source_buffer = vim.api.nvim_get_current_buf()
  height = math.max(5, math.min(height or 15, (vim.o.lines or 24) - 4))
  local ok = pcall(vim.cmd, ("botright %dsplit"):format(height))
  if not ok then
    ok = pcall(vim.cmd, "botright split")
  end
  if not ok or #vim.api.nvim_list_wins() <= before_windows then
    return nil
  end
  if not pcall(vim.cmd, "enew") then
    pcall(vim.api.nvim_win_close, 0, false)
    return nil
  end
  local buffer = vim.api.nvim_get_current_buf()
  if buffer == source_buffer then
    pcall(vim.api.nvim_win_close, 0, false)
    return nil
  end
  pcall(vim.api.nvim_buf_set_name, buffer, "WpfAssistant://" .. title)
  vim.bo[buffer].buflisted = false
  vim.b[buffer].wpf_assistant_root = root
  return buffer
end

--- 在底部终端分栏里异步执行命令
--- @param args string[]
--- @param title string 终端缓冲区标题（WpfAssistant://<title>）
--- @param root? string 工作目录，默认当前项目根
--- @param opts? table 可选：kind / configuration / target / record / env / on_exit(code)
function M.run_in_terminal(args, title, root, opts)
  opts = opts or {}
  root = root or M.project_root()

  local buffer
  if opts.buffer_name ~= false then
    buffer = open_task_split(config.get_value("build.terminal.height", 15), title, root)
    if not buffer then
      M.error(("无法为任务「%s」打开终端分栏（当前缓冲区已原样保留）"):format(title))
      return nil
    end
  end

  if opts.record ~= false then
    history.add({
      root = root,
      title = title,
      args = args,
      kind = opts.kind,
      configuration = opts.configuration,
      target = opts.target,
    })
  end

  local job_opts = {
    cwd = root,
    term = true,
    on_exit = function(_, code)
      vim.schedule(function()
        local ok = code == 0
        local level = ok and vim.log.levels.INFO or vim.log.levels.ERROR
        notify(("%s（%s）"):format(title, ok and "完成" or ("退出码 " .. code)), level)
        if opts.on_exit then
          opts.on_exit(code)
        end
      end)
    end,
  }
  if type(opts.env) == "table" and not vim.tbl_isempty(opts.env) then
    job_opts.env = opts.env
  end

  local job = vim.fn.jobstart(args, job_opts)
  if job <= 0 then
    if buffer then
      -- jobstart 失败：关掉刚开的任务分栏，不留孤儿空分栏
      pcall(vim.api.nvim_win_close, 0, false)
    end
    M.error(("无法启动命令：%s"):format(M.format_command(args)))
    return nil
  end
  return job
end

--- 终端里再跑一遍历史命令（不重复写历史）
function M.rerun(entry)
  if type(entry) ~= "table" or type(entry.args) ~= "table" then
    return
  end
  local root = entry.root or M.project_root()
  if not system.is_dir(root) then
    M.error(("历史命令的项目目录已不存在：%s"):format(tostring(root)))
    return
  end
  M.run_in_terminal(entry.args, entry.title or "rerun", root, { record = false, kind = entry.kind })
end

return M
