-- WPF Assistant - 项目管理模块
-- 新建/打开 .NET(WPF) 项目与解决方案、选择启动项目、把项目加入解决方案、查看工程信息。

local M = {}

local config = require("wpf-assistant.config")
local core = require("wpf-assistant.core")
local file_manager = require("wpf-assistant.file_manager")
local history = require("wpf-assistant.history")
local system = require("wpf-assistant.system")
local templates = require("wpf-assistant.templates")

--- 可用模板：dotnet new 的模板名 + 展示名
M.templates = {
  wpf_app = { dotnet = "wpf", label = "WPF 应用（dotnet new wpf）" },
  mvvm = { dotnet = "wpf", label = "WPF + MVVM 骨架（Views/ViewModels）", mvvm = true },
  classlib = { dotnet = "classlib", label = "类库（dotnet new classlib）" },
  console = { dotnet = "console", label = "控制台应用（dotnet new console）" },
  xunit = { dotnet = "xunit", label = "xUnit 测试项目（dotnet new xunit）" },
}

function M.template_names()
  local names = {}
  for name in pairs(M.templates) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

local function require_dotnet()
  local dotnet = system.detect_dotnet()
  if not dotnet then
    core.error("未找到 dotnet CLI，请先安装 .NET SDK 并确保它在 PATH 中")
    return nil
  end
  return dotnet
end

--- 校验项目名（同时可作为程序集名/命名空间）
function M.valid_name(name)
  if type(name) ~= "string" or name == "" then
    return false, "项目名不能为空"
  end
  if not name:match("^[%a_][%w_%.]*$") then
    return false, "项目名只能包含字母、数字、下划线，且不能以数字开头"
  end
  return true
end

local function run_step(args, cwd, label, quiet)
  local result = system.run_sync(args, { cwd = cwd })
  require("wpf-assistant.index").clear()
  if not result.ok then
    if not quiet then
      local detail = vim.trim(result.stderr ~= "" and result.stderr or result.stdout)
      local tail = detail:sub(-400)
      core.error(("%s 失败：%s"):format(label, tail ~= "" and tail or ("退出码 " .. result.code)))
    end
    return false, result
  end
  return true, result
end

--- dotnet new sln 在 .NET 9+ 默认生成 .slnx，这里统一按实际文件探测
local function detect_solution(dir, name)
  for _, candidate in ipairs({
    vim.fs.joinpath(dir, name .. ".sln"),
    vim.fs.joinpath(dir, name .. ".slnx"),
  }) do
    if system.is_file(candidate) then
      return candidate
    end
  end
  local found = vim.fs.find(core.extension_matcher({ "sln", "slnx" }), { path = dir, type = "file", limit = 1 })
  return found[1]
end

--- 目录相对 project_dir 的所有段 → 命名空间段（与 file_manager.namespace_for 的分段规则一致）
local function ns_segments(project_dir, dir, fallback)
  local rel = vim.fs.relpath(project_dir, dir)
  if not rel or rel == "." or rel == "" then
    return fallback
  end
  local segments = {}
  for segment in vim.gsplit(rel, "[/\\]") do
    if segment ~= "" and segment ~= "." then
      segments[#segments + 1] = file_manager.class_name(segment)
    end
  end
  if #segments == 0 then
    return fallback
  end
  return table.concat(segments, ".")
end

local function scaffold_mvvm(project_dir, name)
  local views_dir = vim.fs.joinpath(project_dir, config.get_value("directories.views", "Views"))
  local vm_dir = vim.fs.joinpath(project_dir, config.get_value("directories.viewmodels", "ViewModels"))
  pcall(vim.fn.mkdir, views_dir, "p")
  pcall(vim.fn.mkdir, vm_dir, "p")

  local view_ns = name .. "." .. ns_segments(project_dir, views_dir, "Views")
  local vm_ns = name .. "." .. ns_segments(project_dir, vm_dir, "ViewModels")
  local view_xaml = vim.fs.joinpath(views_dir, "MainView.xaml")
  local view_cs = view_xaml .. ".cs"
  local vm_cs = vim.fs.joinpath(vm_dir, "MainViewModel.cs")

  -- 先写 MVVM 文件（不覆盖已有文件）；任一写入失败则保留模板默认（不删 MainWindow、不改 App.xaml）
  local plan = {
    { view_xaml, templates.xaml("view", "MainView", view_ns) },
    { view_cs, templates.code_behind("view", "MainView", view_ns, {
      view_model = "MainViewModel",
      view_model_namespace = vm_ns,
    }) },
    { vm_cs, templates.view_model("MainViewModel", vm_ns) },
  }

  -- 预检：任一目标已存在则整体跳过（避免部分覆盖或半套骨架），保留默认模板
  local existing = {}
  for _, entry in ipairs(plan) do
    if system.is_file(entry[1]) then
      existing[#existing + 1] = system.relpath(project_dir, entry[1])
    end
  end
  if #existing > 0 then
    core.warn(("MVVM 骨架目标已存在，跳过脚手架：%s"):format(table.concat(existing, "、")))
    return nil
  end

  local written = {}
  for _, entry in ipairs(plan) do
    local ok, err = system.write_file(entry[1], entry[2])
    if not ok then
      core.warn(("MVVM 骨架写入失败：%s（%s）"):format(system.relpath(project_dir, entry[1]), tostring(err)))
      -- 回滚本次已写入的新文件，避免残留半成品
      for _, path in ipairs(written) do
        local removed, res = pcall(vim.fn.delete, path)
        if not removed or res ~= 0 then
          core.warn(("回滚失败，请手动删除：%s"):format(system.relpath(project_dir, path)))
        end
      end
      return nil
    end
    written[#written + 1] = entry[1]
  end

  -- App 启动保护：App.xaml 缺失 / 无 StartupUri / 改写失败 → 保留默认 MainWindow，不删除
  local app_xaml = vim.fs.joinpath(project_dir, "App.xaml")
  local view_rel = (system.relpath(project_dir, view_xaml)):gsub("\\", "/")
  local app_ok = false
  if not system.is_file(app_xaml) then
    core.warn("App.xaml 缺失，保留默认 MainWindow 启动")
  else
    local lines = system.read_lines(app_xaml)
    local replaced = false
    for index, line in ipairs(lines) do
      if line:find("StartupUri", 1, true) then
        local new_line, count = line:gsub('StartupUri="[^"]*"', ('StartupUri="%s"'):format(view_rel))
        if count > 0 then
          lines[index] = new_line
          replaced = true
        end
      end
    end
    if not replaced then
      core.warn("App.xaml 未找到 StartupUri，保留默认 MainWindow 启动")
    else
      local ok, err = system.replace_file_staged(app_xaml, table.concat(lines, "\n"))
      if not ok then
        core.warn(("App.xaml 改写失败，保留默认 MainWindow 启动：%s"):format(tostring(err)))
      else
        app_ok = true
      end
    end
  end

  -- 仅在 App.xaml 已成功指向 MainView 后才删除模板默认窗口
  if app_ok then
    for _, leftover in ipairs({ "MainWindow.xaml", "MainWindow.xaml.cs" }) do
      local path = vim.fs.joinpath(project_dir, leftover)
      if system.is_file(path) then
        local removed, res = pcall(vim.fn.delete, path)
        if not removed or res ~= 0 then
          core.warn(("删除 %s 失败，可能与新启动窗口并存"):format(leftover))
        end
      end
    end
  end
  return written, app_ok
end
-- 测试钩子：headless 回归直接驱动内部实现
M._scaffold_mvvm = scaffold_mvvm

--- 新建项目（同步执行 dotnet new，便于随后继续脚手架）
--- @param name string 项目名
--- @param template_name string M.templates 的键
--- @param opts? table 可选：dir / layout("flat"|"src") / solution / tests / restore / open
--- @return string|nil 主项目 .csproj 路径
function M.new_project(name, template_name, opts)
  opts = opts or {}
  template_name = template_name or config.get_value("dotnet.default_template", "wpf_app")
  local template = M.templates[template_name]
  if not template then
    core.error(("未知模板：%s（可选：%s）"):format(tostring(template_name), table.concat(M.template_names(), ", ")))
    return nil
  end
  local valid, message = M.valid_name(name)
  if not valid then
    core.error(message)
    return nil
  end
  local dotnet = require_dotnet()
  if not dotnet then
    return nil
  end

  local parent = vim.fs.normalize((vim.fn.fnamemodify(opts.dir or vim.fn.getcwd(), ":p"):gsub("[/\\]$", "")))
  local root = vim.fs.joinpath(parent, name)
  local layout = opts.layout or "src"
  local project_dir = layout == "src" and vim.fs.joinpath(root, "src", name) or root

  if system.is_dir(root) and vim.fn.glob(vim.fs.joinpath(root, "**/*.csproj")) ~= "" then
    core.warn(("目录已存在同名工程：%s"):format(root))
    return nil
  end
  pcall(vim.fn.mkdir, project_dir, "p")

  local new_args = { dotnet, "new", template.dotnet, "-n", name, "-o", project_dir, "--no-restore" }
  local ok = run_step(new_args, root, ("dotnet new %s"):format(template.dotnet))
  if not ok then
    return nil
  end

  local project = vim.fs.joinpath(project_dir, name .. ".csproj")
  if not system.is_file(project) then
    core.error(("未找到生成的工程文件：%s"):format(project))
    return nil
  end

  local extras, app_ok
  if template.mvvm then
    extras, app_ok = scaffold_mvvm(project_dir, name)
  end

  local sln
  if opts.solution ~= false then
    local format = config.get_value("dotnet.solution_format", "sln")
    -- 新版 SDK 支持 --format；老版本不认识该参数，失败后按默认格式重试
    local sln_ok = run_step(
      { dotnet, "new", "sln", "-n", name, "-o", root, "--format", format },
      root,
      "dotnet new sln",
      true
    )
    if not sln_ok then
      sln_ok = run_step({ dotnet, "new", "sln", "-n", name, "-o", root }, root, "dotnet new sln")
    end
    if sln_ok then
      sln = detect_solution(root, name)
      if sln then
        run_step({ dotnet, "sln", sln, "add", project }, root, "dotnet sln add")
      else
        core.warn("解决方案文件未找到，已跳过 dotnet sln add")
      end
    else
      sln = nil
    end
  end

  if opts.tests then
    local tests_dir = vim.fs.joinpath(root, "tests", name .. ".Tests")
    local tests_ok = run_step(
      { dotnet, "new", "xunit", "-n", name .. ".Tests", "-o", tests_dir, "--no-restore" },
      root,
      "dotnet new xunit"
    )
    if tests_ok then
      local test_project = vim.fs.joinpath(tests_dir, name .. ".Tests.csproj")
      run_step({ dotnet, "add", test_project, "reference", project }, root, "dotnet add reference")
      if sln then
        run_step({ dotnet, "sln", sln, "add", test_project }, root, "dotnet sln add")
      end
    end
  end

  if opts.restore ~= false then
    core.info("正在还原依赖（dotnet restore）…")
    run_step({ dotnet, "restore", sln or project }, root, "dotnet restore")
  end

  history.set_pref(root, "startup_project", project)
  if sln then
    history.set_pref(root, "build_target", sln)
  end
  history.record_project(root)

  core.info(("项目已创建：%s%s"):format(root, sln and ("（解决方案 " .. vim.fs.basename(sln) .. "）") or ""))
  if extras and #extras > 0 then
    -- 实际写入文件的相对路径（视图 / ViewModel），不硬编码目录名
    local view_rel = (system.relpath(project_dir, extras[1] or "")):gsub("\\", "/")
    local vm_rel = (system.relpath(project_dir, extras[3] or "")):gsub("\\", "/")
    if app_ok then
      core.info(("MVVM 骨架：%s + %s，App.xaml 已指向 %s"):format(view_rel, vm_rel, view_rel))
    else
      core.info(("MVVM 文件已生成；默认启动窗口保留（App.xaml 未更新为 %s）"):format(view_rel))
    end
  end

  if opts.open ~= false then
    vim.cmd("edit " .. vim.fn.fnameescape(sln or project))
  end
  return project
end

--- 交互式新建项目
function M.new_project_interactive()
  local names = M.template_names()
  local labels = {}
  for index, template_name in ipairs(names) do
    labels[index] = ("%s — %s"):format(template_name, M.templates[template_name].label)
  end
  vim.ui.select(labels, { prompt = "选择项目模板：" }, function(_, index)
    if not index then
      return
    end
    local template_name = names[index]
    vim.ui.input({ prompt = "项目名：", default = "MyWpfApp" }, function(name)
      if not name or name == "" then
        return
      end
      vim.ui.input({
        prompt = "父目录：",
        default = vim.fn.getcwd(),
        completion = "dir",
      }, function(dir)
        if not dir or dir == "" then
          return
        end
        vim.ui.select({ "是（推荐）", "否" }, { prompt = "创建解决方案 .sln 并把项目加入？" }, function(choice)
          vim.ui.select({ "是", "否" }, { prompt = "同时创建 xUnit 测试项目？" }, function(with_tests)
            require("wpf-assistant.async").wrap(M.new_project)(name, template_name, {
              dir = dir,
              solution = choice == "是（推荐）",
              tests = with_tests == "是",
            })
          end)
        end)
      end)
    end)
  end)
end

--- 项目创建向导（WpfWizard）：模板/项目名/目录/布局/解决方案/测试一体化，
--- 创建后可选默认构建预设 + 运行配置，以及 SDK 钉版（写入新项目根的 global.json）
function M.wizard()
  local names = M.template_names()
  local labels = {}
  for index, template_name in ipairs(names) do
    labels[index] = ("%s — %s"):format(template_name, M.templates[template_name].label)
  end
  vim.ui.select(labels, { prompt = "向导 · 选择项目模板：" }, function(_, index)
    if not index then
      return
    end
    local template_name = names[index]
    vim.ui.input({ prompt = "项目名：", default = "MyWpfApp" }, function(name)
      if not name or name == "" then
        return
      end
      vim.ui.input({ prompt = "父目录：", default = vim.fn.getcwd(), completion = "dir" }, function(dir)
        if not dir or dir == "" then
          return
        end
        vim.ui.select({ "src 布局（推荐）", "flat 布局" }, { prompt = "目录布局：" }, function(layout_choice)
          if not layout_choice then
            return
          end
          vim.ui.select({ "是（推荐）", "否" }, { prompt = "创建解决方案 .sln 并把项目加入？" }, function(sln_choice)
            if not sln_choice then
              return
            end
            vim.ui.select({ "否", "是" }, { prompt = "同时创建 xUnit 测试项目？" }, function(tests_choice)
              if not tests_choice then
                return
              end
              vim.ui.select(
                { "跳过（稍后 WpfSettings）", "默认预设 + 运行配置", "选择 SDK 钉版", "预设/运行配置 + SDK" },
                { prompt = "创建后继续设置：" },
                function(followup_choice)
                  if not followup_choice then
                    return
                  end
                  require("wpf-assistant.async").wrap(function()
                    local project = M.new_project(name, template_name, {
                      dir = dir,
                      layout = layout_choice == "flat 布局" and "flat" or "src",
                      solution = sln_choice == "是（推荐）",
                      tests = tests_choice == "是",
                    })
                    if not project then
                      return
                    end
                    local parent = vim.fs.normalize((vim.fn.fnamemodify(dir, ":p"):gsub("[/\\]$", "")))
                    M.wizard_followup(vim.fs.joinpath(parent, name), followup_choice)
                  end)()
                end
              )
            end)
          end)
        end)
      end)
    end)
  end)
end

--- 向导后半段：新工程就位后在新根上创建预设/运行配置与 SDK 钉版（便于测试单独驱动）
--- @param root string 新项目根
--- @param choice string 用户在向导最后一步的选择
function M.wizard_followup(root, choice)
  choice = type(choice) == "string" and choice or ""
  local core = require("wpf-assistant.core")
  local presets = require("wpf-assistant.presets")
  local sdk = require("wpf-assistant.sdk")

  core.set_project_root(root)
  if choice:match("预设") then
    local target_kind = core.solution(root) and "solution" or nil
    local preset_ok = presets.save_preset("default", { target_kind = target_kind })
    local profile_ok = presets.save_profile("default", {})
    if preset_ok and profile_ok then
      presets.set_active_preset(preset_ok)
      presets.set_active_profile(profile_ok)
      core.info("已创建并激活默认构建预设与运行配置（WpfSettings 里可改）")
    end
  end
  if choice:match("SDK") then
    sdk.select()
  end
end

local uv = vim.uv or vim.loop
local active_discovery_cancel = nil
local discovery_cache = {}
M._current_project = nil

local ignored_scan_dirs = {
  [".git"] = true,
  [".hg"] = true,
  [".svn"] = true,
  [".idea"] = true,
  [".vs"] = true,
  [".vscode"] = true,
  [".zcode"] = true,
  ["build"] = true,
  ["out"] = true,
  ["bin"] = true,
  ["obj"] = true,
  ["debug"] = true,
  ["release"] = true,
  ["node_modules"] = true,
  ["packages"] = true,
  ["testresults"] = true,
  [".wpf-backup"] = true,
  [".venv"] = true,
  ["venv"] = true,
  ["3rdparty"] = true,
  ["third_party"] = true,
  ["vendor"] = true,
  [".cache"] = true,
}

local function normalize_dir(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  local absolute = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(path), ":p"))
  if absolute ~= "/" and not absolute:match("^%a:/$") then
    absolute = absolute:gsub("/+$", "")
  end
  return absolute
end

local core_skip_set = core.build_skip_set()

local function is_ignored_scan_dir(lower)
  return ignored_scan_dirs[lower]
    or core_skip_set[lower]
    or lower:match("^build[_%-]") ~= nil
    or lower:match("^%.build") ~= nil
    or lower:match("^cmake%-build") ~= nil
end

local function scan_one_dir(node, max_depth, max_entries, visited_entries)
  local handle = uv.fs_scandir(node.path)
  if not handle then
    return false, false, {}, visited_entries
  end
  local has_sln, has_csproj = false, false
  local child_dirs = {}
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    visited_entries = visited_entries + 1
    local lower = name:lower()
    if kind == "file" then
      if lower:match("%.slnx?$") then
        has_sln = true
      elseif lower:match("%.csproj$") then
        has_csproj = true
      end
    elseif kind == "directory" and node.depth < max_depth and not is_ignored_scan_dir(lower) then
      local child = node.path .. "/" .. name
      if not core.is_system_dir(child) then
        child_dirs[#child_dirs + 1] = child
      end
    end
    if visited_entries >= max_entries then
      break
    end
  end
  return has_sln, has_csproj, child_dirs, visited_entries
end

--- 取消正在进行的异步项目搜索
function M.cancel_project_discovery()
  if active_discovery_cancel then
    active_discovery_cancel()
    active_discovery_cancel = nil
  end
end

--- 异步有界扫描目录下的 WPF/.NET 项目根（对齐 qt-assistant discover_projects_async）
--- 若某目录包含 .sln/.slnx，记录该目录为项目根并剪枝不再下钻其子目录，避免把多项目解决方案拆成多条。
--- @param opts? { paths?: string[], limit?: integer, depth?: integer, max_dirs?: integer, max_entries?: integer, refresh?: boolean }
--- @param callback fun(projects: string[], stats: table)
--- @return function cancel
function M.discover_projects_async(opts, callback)
  opts = opts or {}
  assert(type(callback) == "function", "discover_projects_async requires callback")

  local roots, root_seen = {}, {}
  local raw_paths = (opts.paths and #opts.paths > 0) and opts.paths or { core.project_root(), vim.fn.getcwd() }
  for _, p in ipairs(raw_paths) do
    local normalized = normalize_dir(p)
    if normalized and vim.fn.isdirectory(normalized) == 1 and not root_seen[normalized:lower()] then
      root_seen[normalized:lower()] = true
      roots[#roots + 1] = normalized
    end
  end

  local limit = math.max(1, math.floor(tonumber(opts.limit) or 20))
  local max_depth = math.max(0, math.floor(tonumber(opts.depth) or 3))
  local max_dirs = math.max(1, math.floor(tonumber(opts.max_dirs) or 1200))
  local max_entries = math.max(1, math.floor(tonumber(opts.max_entries) or 25000))
  local cache_key = table.concat(roots, "\n") .. "|" .. limit .. "|" .. max_depth .. "|" .. max_dirs .. "|" .. max_entries

  M.cancel_project_discovery()
  local cancelled, finished = false, false
  local function cancel()
    cancelled = true
  end
  active_discovery_cancel = cancel

  local cached = not opts.refresh and discovery_cache[cache_key]
  if cached and os.time() - cached.timestamp < 120 then
    vim.schedule(function()
      if not cancelled then
        callback(vim.deepcopy(cached.projects), {
          reason = "cached",
          directories = 0,
          entries = 0,
          truncated = cached.truncated,
          cached = true,
        })
      end
    end)
    return cancel
  end

  local queue = {}
  local queued = {}
  for _, r in ipairs(roots) do
    queue[#queue + 1] = { path = r, depth = 0 }
    queued[r:lower()] = true
  end

  local results, result_seen = {}, {}
  local head, visited_dirs, visited_entries = 1, 0, 0

  local function add_result(dir)
    local k = dir:lower()
    if not result_seen[k] then
      result_seen[k] = true
      results[#results + 1] = dir
    end
  end

  local function finish(reason)
    if cancelled or finished then
      return
    end
    finished = true
    if active_discovery_cancel == cancel then
      active_discovery_cancel = nil
    end
    local truncated = reason ~= "complete"
    discovery_cache[cache_key] = {
      projects = vim.deepcopy(results),
      timestamp = os.time(),
      truncated = truncated,
    }
    vim.schedule(function()
      if not cancelled then
        callback(results, {
          reason = reason,
          directories = visited_dirs,
          entries = visited_entries,
          truncated = truncated,
          cached = false,
        })
      end
    end)
  end

  local step_slice
  step_slice = function()
    if cancelled or finished then
      return
    end
    local started = uv.hrtime()
    -- 每个事件循环分片最多占用 4ms，既不阻塞 UI，又避免逐目录调度造成的慢扫描
    while true do
      if cancelled or finished then
        return
      end
      if #results >= limit then
        return finish("limit")
      end
      if visited_dirs >= max_dirs then
        return finish("directory_limit")
      end
      if visited_entries >= max_entries then
        return finish("entry_limit")
      end
      if head > #queue then
        return finish("complete")
      end

      local node = queue[head]
      head = head + 1
      visited_dirs = visited_dirs + 1

      local has_sln, has_csproj, child_dirs
      has_sln, has_csproj, child_dirs, visited_entries = scan_one_dir(node, max_depth, max_entries, visited_entries)
      if has_sln then
        add_result(node.path)
      else
        if has_csproj then
          add_result(node.path)
        end
        for _, child in ipairs(child_dirs) do
          local ck = child:lower()
          if not queued[ck] and #queue < max_dirs then
            queued[ck] = true
            queue[#queue + 1] = { path = child, depth = node.depth + 1 }
          end
        end
      end

      if uv.hrtime() - started >= 4000000 then
        vim.schedule(step_slice)
        return
      end
    end
  end

  vim.schedule(step_slice)
  return cancel
end

--- 检测目录内是否存在 .sln/.slnx/.csproj（不依赖当前项目索引缓存，避免跨目录切换时触发 index.files 校验异常）
local function inspect_project_dir(dir)
  local matches = core.find_by_extension(dir, { "sln", "slnx", "csproj" }, { limit = 32 })
  local sln, sln_depth = nil, math.huge
  local projects = {}
  for _, path in ipairs(matches) do
    local lower = path:lower()
    if lower:match("%.slnx?$") then
      local _, level = path:gsub("[/\\]", "")
      if level < sln_depth then
        sln, sln_depth = path, level
      end
    elseif lower:match("%.csproj$") then
      projects[#projects + 1] = path
    end
  end
  if not sln and #projects == 0 then
    return nil
  end
  local startup = history.get_pref(dir, "startup_project")
  if type(startup) ~= "string" or not system.is_file(startup) then
    startup = (sln and core.solution_projects(sln)[1]) or projects[1]
  end
  return {
    solution = sln,
    startup = startup,
    projects = projects,
  }
end

--- 打开项目（对齐 Qt 助手：切工作目录 cd + 写入最近历史 + 通知，不强行切缓冲区）
--- @param path? string 目录或 .sln/.slnx/.csproj 文件路径
--- @return boolean
function M.open_project(path)
  local target = normalize_dir(path or vim.fn.getcwd())
  if not target then
    core.error("无效的项目路径")
    return false
  end

  if system.is_file(target) then
    -- 传入具体 .sln/.csproj 时，归约到对应项目根目录
    local dir = vim.fs.dirname(target)
    local sln_root = vim.fs.root(target, core.extension_matcher({ "sln", "slnx" }))
    target = normalize_dir(sln_root or dir)
  end

  if not target or vim.fn.isdirectory(target) ~= 1 then
    core.error(("目录不存在：%s"):format(tostring(path or target)))
    return false
  end

  local info = inspect_project_dir(target)
  if not info then
    core.warn(("该目录下未检测到 .sln/.slnx/.csproj：%s"):format(target))
    return false
  end

  vim.cmd("cd " .. vim.fn.fnameescape(target))
  core.set_project_root(target)
  require("wpf-assistant.index").clear()
  pcall(function()
    vim.b[0].wpf_root_lookup = nil
  end)

  M._current_project = {
    path = target,
    name = vim.fs.basename(target),
    solution = info.solution,
    startup = info.startup,
  }
  history.record_project(target)

  local label = info.solution and vim.fs.basename(info.solution)
    or (info.startup and vim.fs.basename(info.startup) or ".NET")
  core.info(("已打开 WPF/.NET 项目（%s）：%s"):format(label, target))
  return true
end

--- 交互式打开项目（对齐 Qt 助手 <leader>Qo：秒开最近历史 + 异步目录搜索 + 浏览输入路径）
function M.open_project_interactive()
  M.cancel_project_discovery()

  local function prompt_for_path(default_path)
    vim.ui.input({
      prompt = "WPF/.NET 项目路径：",
      default = default_path or vim.fn.getcwd(),
      completion = "dir",
    }, function(path)
      if path and vim.trim(path) ~= "" then
        M.open_project(vim.trim(path))
      end
    end)
  end

  local show_picker
  show_picker = function(discovered)
    local items, seen = {}, {}
    local function add_item(path, source)
      local absolute = normalize_dir(path)
      if not absolute or vim.fn.isdirectory(absolute) ~= 1 then
        return
      end
      local k = absolute:lower()
      if seen[k] then
        return
      end
      seen[k] = true
      items[#items + 1] = {
        label = absolute .. (source and (" (" .. source .. ")") or ""),
        path = absolute,
      }
    end

    for _, path in ipairs(history.get_recent_projects()) do
      add_item(path)
    end
    for _, path in ipairs(discovered or {}) do
      add_item(path, "auto")
    end

    items[#items + 1] = { label = "[在目录中搜索 WPF/.NET 项目…]", action = "search" }
    items[#items + 1] = { label = "[浏览 / 输入其他项目路径…]", action = "browse" }

    vim.ui.select(items, {
      prompt = "打开 WPF/.NET 项目：",
      format_item = function(item)
        return item.label
      end,
    }, function(choice)
      if not choice then
        return
      end
      if choice.path then
        M.open_project(choice.path)
      elseif choice.action == "browse" then
        prompt_for_path()
      elseif choice.action == "search" then
        vim.ui.input({
          prompt = "搜索项目目录：",
          default = vim.fn.getcwd(),
          completion = "dir",
        }, function(root)
          if not root or vim.trim(root) == "" then
            return
          end
          core.info("正在扫描 WPF/.NET 项目（可继续编辑）…")
          M.discover_projects_async({
            paths = { vim.trim(root) },
            limit = 20,
            depth = 3,
          }, function(projects, stats)
            if #projects == 0 then
              core.warn("在该目录下未发现 WPF/.NET 项目：" .. root)
            elseif stats.truncated then
              core.info("项目扫描达到上限，已展示部分结果。")
            end
            show_picker(projects)
          end)
        end)
      end
    end)
  end

  show_picker(nil)
end

--- 选择启动项目（run/watch/publish 用），按项目根记忆
function M.select_startup_project()
  local root = core.project_root()
  local projects = core.projects(root)
  if #projects == 0 then
    core.error(("没有找到 .csproj（%s）"):format(root))
    return
  end
  local current = core.startup_project(root)
  vim.ui.select(projects, {
    prompt = "选择启动项目（run / watch / publish 使用）：",
    format_item = function(project)
      local label = system.relpath(root, project)
      if project == current then
        label = label .. "  ← 当前"
      end
      local framework = core.project_target_framework(project)
      if framework then
        label = label .. ("  [%s]"):format(framework)
      end
      return label
    end,
  }, function(project)
    if project then
      history.set_pref(root, "startup_project", project)
      core.info(("启动项目已设为：%s"):format(system.relpath(root, project)))
    end
  end)
end

--- 把一个未登记的 .csproj 加入解决方案
function M.add_project_to_solution()
  local root = core.project_root()
  local sln = core.solution(root)
  if not sln then
    core.error(("没有找到解决方案文件（%s）"):format(root))
    return
  end
  local registered = {}
  for _, project in ipairs(core.solution_projects(sln)) do
    registered[vim.fs.normalize(project):lower()] = true
  end
  local candidates = {}
  for _, project in ipairs(core.projects(root)) do
    if not registered[vim.fs.normalize(project):lower()] then
      candidates[#candidates + 1] = project
    end
  end
  if #candidates == 0 then
    core.info("解决方案已包含所有 .csproj")
    return
  end
  vim.ui.select(candidates, {
    prompt = "选择要加入解决方案的项目：",
    format_item = function(project)
      return system.relpath(root, project)
    end,
  }, function(project)
    if not project then
      return
    end
    local dotnet = system.detect_dotnet()
    if not dotnet then
      core.error("未找到 dotnet CLI")
      return
    end
    core.run_in_terminal({ dotnet, "sln", sln, "add", project }, "sln-add", root, { kind = "project" })
  end)
end

--- 工程信息（写入只读 scratch 缓冲区）
function M.info()
  local root = core.project_root()
  local sln = core.solution(root)
  local projects = core.projects(root)
  local target, kind = core.build_target(root)
  local startup = core.startup_project(root)
  local xaml_files = require("wpf-assistant.file_manager").xaml_files(root)

  local lines = {
    "# WPF Assistant - 工程信息",
    "",
    ("- 项目根目录：`%s`"):format(root),
    ("- 解决方案：`%s`"):format(sln and system.relpath(root, sln) or "（无）"),
    ("- 启动项目：`%s`"):format(startup and system.relpath(root, startup) or "（未确定，用 :WpfSelectProject 选择）"),
    ("- 构建目标：`%s`（%s）"):format(
      target and system.relpath(root, target) or "（无）",
      kind or "-"
    ),
    ("- 构建配置：`%s`"):format(
      history.get_pref(root, "configuration") or config.get_value("dotnet.configuration", "Debug")
    ),
    ("- XAML 文件：%d 个"):format(#xaml_files),
    "",
    "## 项目列表",
    "",
  }
  if #projects == 0 then
    lines[#lines + 1] = "（没有找到 .csproj）"
  else
    for _, project in ipairs(projects) do
      lines[#lines + 1] = ("- `%s`  [%s]%s"):format(
        system.relpath(root, project),
        core.project_target_framework(project) or "?",
        core.is_sdk_style(project) and "" or "  （非 SDK 风格）"
      )
    end
  end

  if sln then
    local registered = core.solution_projects(sln)
    lines[#lines + 1] = ""
    lines[#lines + 1] = "## 解决方案内项目"
    lines[#lines + 1] = ""
    if #registered == 0 then
      lines[#lines + 1] = "（解析不到，可能是 .slnx 或新格式）"
    else
      for _, project in ipairs(registered) do
        lines[#lines + 1] = ("- `%s`"):format(system.relpath(root, project))
      end
    end
  end

  require("wpf-assistant.ui").scratch("WpfAssistant://info", lines)
end

return M
