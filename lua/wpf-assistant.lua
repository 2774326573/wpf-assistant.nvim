-- WPF Assistant - 主模块
-- 对外 API：setup / 键位 / 各功能入口（构建、项目、XAML 生成、设计器、诊断、历史）。
-- 具体实现按职责拆到 config / core / system / templates / file_manager / project_manager /
-- build_manager / designer / doctor / history / ui 模块。

local M = {}

local config = require("wpf-assistant.config")
local core = require("wpf-assistant.core")
local ui = require("wpf-assistant.ui")

--- 初始化（在 lazy.nvim 的 config 里调用）
--- @param user_config? table
function M.setup(user_config)
  local cfg = config.setup(user_config)

  -- 把设计器路径同步到 vim.g，外部 :XamlDesigner 等命令也能用
  if not cfg.designer.resolve then config.apply_designer_global() end

  -- .xaml/.axaml 按 xml 高亮（其他配置可能已注册，重复注册无副作用）
  vim.filetype.add({ extension = { xaml = "xml", axaml = "xml" } })

  if cfg.enable_default_keymaps then
    M.setup_keymaps()
  end

  vim.schedule(function()
    pcall(function()
      require("wpf-assistant.docset").bootstrap()
    end)
  end)

  -- 打开项目内文件时自动跟随项目根并记录最近项目（用户切到具体工程文件时同步活动项目根）
  local recorded_root = nil
  local function track_project(buf, follow_active)
    if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
      return
    end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then
      return
    end
    local sln_dir = vim.fs.root(name, core.extension_matcher({ "sln", "slnx" }))
    local proj_dir = sln_dir or vim.fs.root(name, core.extension_matcher({ "csproj" }))
    if proj_dir then
      if follow_active then
        core.set_project_root(proj_dir)
      end
      if proj_dir:lower() ~= (recorded_root or ""):lower() then
        recorded_root = proj_dir
        require("wpf-assistant.history").record_project(proj_dir)
      end
    end
  end
  vim.api.nvim_create_autocmd({ "BufEnter", "BufFilePost" }, {
    group = vim.api.nvim_create_augroup("WpfAssistantRecentProject", { clear = true }),
    pattern = { "*.cs", "*.xaml", "*.axaml", "*.csproj", "*.sln", "*.slnx" },
    callback = function(ev)
      track_project(ev.buf, true)
    end,
  })
  track_project(vim.api.nvim_get_current_buf(), false)

  return cfg
end

--- @return table
function M.get_config()
  return config.get()
end

--- 键位：<leader>w* （前缀与预设可在 setup 里改）
--- 预设：compact（默认，Qt 风格：高频直达 + wa 主菜单 + wd 调试分组）
--- full：原有 32 键完整集合；minimal：仅基础集合。
function M.setup_keymaps()
  local prefix = config.get_value("keymaps.prefix", "<leader>w")
  local preset = config.get_value("keymaps.preset", "compact")

  local map = vim.keymap.set
  local function bind(key, action, desc, modes)
    map(modes or "n", prefix .. key, require("wpf-assistant.async").wrap(action), { silent = true, desc = "WPF: " .. desc })
  end

  if preset == "compact" then
    -- 高频操作直达；其余功能走主菜单和 :Wpf* 命令（与 qt-assistant 键位布局完全对齐）
    bind("a", M.show_menu, "Assistant 菜单")
    bind("g", M.show_settings, "项目设置（预设/运行配置/SDK/备份）")
    bind("p", M.new_project_interactive, "新建项目")
    bind("o", M.open_project_interactive, "打开项目")
    bind("b", function()
      M.build()
    end, "构建")
    bind("r", M.run, "运行")
    bind("l", M.output, "运行输出")
    bind("w", M.watch, "热重载（dotnet watch）")
    -- 设计器：与 Qt 的 <leader>QD 对齐
    bind("D", function()
      require("wpf-assistant.designer").open_interactive()
    end, "XAML 设计器")
    bind("e", M.edit_xaml, "编辑/选择 XAML")
    bind("s", function()
      M.connect()
    end, "控件绑定（Command / 事件）")
    bind("S", M.show_events, "事件管理器")
    bind("j", M.jump_to_handler, "跳转处理函数")
    bind("J", M.locate_control, "反向定位控件")
    bind("m", M.select_configuration, "切换构建模式")
    bind("u", M.new_xaml_interactive, "新建 XAML 文件")
    bind("i", M.insert_widget, "插入控件（双栏面板）")
    bind("I", M.show_widgets, "控件管理器")
    bind("v", M.edit_widget_properties, "控件属性编辑")
    bind("c", M.new_class_interactive, "新建 C# 类")
    bind("f", M.generate_code_behind, "从 XAML 生成代码")
    bind("h", function()
      M.docs()
    end, "离线 WPF/.NET 文档（<cword>）")
    bind("H", M.show_help, "帮助与命令速查")
    bind("db", M.debug_start, "启动调试")
    bind("da", M.debug_attach, "附加到进程")
    -- NuGet 依赖子组（对齐 Qt 的 <leader>Qt* 第三方库分组）
    bind("ta", function()
      M.add_package()
    end, "添加 NuGet 包")
    bind("tl", M.list_packages, "查看 NuGet 依赖")
    bind("tr", function()
      M.remove_package()
    end, "移除 NuGet 包")
    bind("tu", function()
      M.update_package()
    end, "升级 NuGet 包")
    bind("td", M.packages_menu, "NuGet 包管理菜单")
    M._setup_context_keymaps()
    return
  end

  -- 原有的最小集合，保持习惯不变
  bind("a", M.show_menu, "Assistant 菜单")
  bind("h", M.show_help, "帮助")
  bind("b", function()
    M.build()
  end, "Debug 构建")
  bind("B", function()
    M.build("Release")
  end, "Release 构建")
  bind("r", M.run, "运行")
  bind("w", M.watch, "dotnet watch")
  bind("x", function()
    require("wpf-assistant.designer").open_interactive()
  end, "XAML 设计器")
  bind("f", M.format, "dotnet format")
  bind("c", M.clean, "clean")
  bind("p", M.publish, "发布 win-x64")
  bind("o", M.open_project_interactive, "选择项目文件")

  if preset == "minimal" then
    return
  end

  bind("N", M.new_project_interactive, "新建项目")
  bind("n", M.new_xaml_interactive, "新建 XAML 文件")
  bind("g", M.generate_code_behind, "从 XAML 生成 code-behind")
  bind("G", M.generate_view, "从 XAML 生成 ViewModel")
  bind("A", M.build_and_run, "构建并运行")
  bind("R", M.restore, "dotnet restore")
  bind("T", M.test, "dotnet test")
  bind("P", M.pack, "dotnet pack")
  bind("K", M.select_target, "选择构建目标")
  bind("C", M.select_configuration, "切换 Debug/Release")
  bind("S", M.select_startup_project, "选择启动项目")
  bind("U", M.add_project_to_solution, "把项目加入解决方案")
  bind("i", M.info, "工程信息")
  bind("H", M.show_history, "最近任务")
  bind("D", M.doctor, "环境诊断")
  bind("X", M.debug_start, "启动调试")
  bind("Y", M.debug_attach, "附加到进程")
  bind("Z", M.debug_setup, "调试状态 / 环境准备")
  bind("L", M.lsp_info, "C# LSP 状态")
  bind("F", M.generate_doc, "生成文档")
  bind("Q", M.packages_menu, "NuGet 包管理")
  bind("E", M.show_settings, "项目设置（预设/运行配置/SDK/备份）")
  M._setup_context_keymaps()
end

--- 缓冲区上下文快捷键（对齐 qt-assistant 的 .ui/.h/.cpp 局部键位）
function M._setup_context_keymaps()
  local group = vim.api.nvim_create_augroup("WpfAssistantContextKeymaps", { clear = true })
  local function apply(bufnr)
    if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].buftype ~= "" then
      return
    end
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name == "" then
      return
    end
    local lower = name:lower()
    if lower:match("%.xaml$") or lower:match("%.axaml$") then
      -- 不绑定 <leader>gd，避免覆盖 LazyVim 全局 Git Diff (hunks)；设计器用 <leader>WD / <leader>Wx
      vim.keymap.set("n", "<leader>gc", function()
        M.generate_code_behind()
      end, { buffer = bufnr, silent = true, desc = "WPF: 从当前 XAML 生成 code-behind" })
      vim.keymap.set("n", "<leader>gv", function()
        M.switch_related()
      end, { buffer = bufnr, silent = true, desc = "WPF: 切换关联 XAML / Code-behind / ViewModel" })
    elseif lower:match("%.cs$") then
      vim.keymap.set("n", "<leader>gu", function()
        M.goto_xaml()
      end, { buffer = bufnr, silent = true, desc = "WPF: 打开对应 XAML" })
      vim.keymap.set("n", "<leader>gv", function()
        M.switch_related()
      end, { buffer = bufnr, silent = true, desc = "WPF: 切换关联 XAML / Code-behind / ViewModel" })
    end
  end

  vim.api.nvim_create_autocmd({ "BufEnter", "FileType" }, {
    group = group,
    pattern = { "*.xaml", "*.axaml", "*.cs" },
    callback = function(ev)
      apply(ev.buf)
    end,
  })
  apply(vim.api.nvim_get_current_buf())
end

-- ==================== 构建 / 运行 ====================

function M.build(configuration)
  require("wpf-assistant.build_manager").build(configuration)
end

function M.build_and_run()
  require("wpf-assistant.build_manager").build_and_run()
end

function M.run()
  require("wpf-assistant.build_manager").run()
end

function M.output()
  require("wpf-assistant.build_manager").output()
end

function M.stop()
  require("wpf-assistant.build_manager").stop()
end

function M.restart()
  require("wpf-assistant.build_manager").restart()
end

function M.run_status()
  return require("wpf-assistant.build_manager").run_status()
end

function M.watch()
  require("wpf-assistant.build_manager").watch()
end

function M.publish()
  require("wpf-assistant.build_manager").publish()
end

function M.restore()
  require("wpf-assistant.build_manager").restore()
end

function M.test()
  require("wpf-assistant.build_manager").test()
end

function M.pack()
  require("wpf-assistant.build_manager").pack()
end

function M.clean()
  require("wpf-assistant.build_manager").clean()
end

function M.format()
  require("wpf-assistant.build_manager").format()
end

function M.format_xaml()
  local bufnr = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(bufnr)
  if not (name:match("%.xaml$") or name:match("%.axaml$")) then
    vim.notify("WPF: WpfFormatXaml 仅适用于 .xaml / .axaml 文件", vim.log.levels.WARN)
    return
  end
  if vim.fn.executable("xstyler") == 0 then
    vim.notify("WPF: 未找到 xstyler，请先安装：dotnet tool install -g XamlStyler.Console", vim.log.levels.WARN)
    return
  end
  local ok, conform = pcall(require, "conform")
  if ok then
    conform.format({ bufnr = bufnr, formatters = { "xaml_styler" }, lsp_fallback = false })
    return
  end
  if vim.bo[bufnr].modified then
    vim.cmd("write")
  end
  vim.system({ "xstyler", "-f", name, "-l", "None" }, { text = true }, vim.schedule_wrap(function(res)
    if res.code == 0 then
      vim.cmd("checktime")
      vim.notify("WPF: XAML 已通过 xstyler 格式化", vim.log.levels.INFO)
    else
      vim.notify("WPF: xstyler 格式化失败\n" .. (res.stderr or res.stdout or ""), vim.log.levels.ERROR)
    end
  end))
end

function M.task_menu()
  require("wpf-assistant.build_manager").task_menu()
end

function M.show_history()
  require("wpf-assistant.build_manager").show_history()
end

function M.select_target()
  require("wpf-assistant.build_manager").select_target()
end

function M.select_configuration()
  require("wpf-assistant.build_manager").select_configuration()
end

-- ==================== 项目 ====================

--- 兼容旧接口：M.open_project() 无参数时弹出选择器
function M.open_project(path)
  local project_manager = require("wpf-assistant.project_manager")
  if path and path ~= "" then
    project_manager.open_project(path)
  else
    project_manager.open_project_interactive()
  end
end

function M.open_project_interactive()
  require("wpf-assistant.project_manager").open_project_interactive()
end

function M.new_project_interactive()
  require("wpf-assistant.project_manager").new_project_interactive()
end

--- 以脚本方式新建项目（也便于测试）
function M.new_project(name, template, opts)
  return require("wpf-assistant.project_manager").new_project(name, template, opts)
end

function M.select_startup_project()
  require("wpf-assistant.project_manager").select_startup_project()
end

function M.add_project_to_solution()
  require("wpf-assistant.project_manager").add_project_to_solution()
end

function M.info()
  require("wpf-assistant.project_manager").info()
end

-- ==================== 项目设置（预设 / 运行配置 / SDK / 备份 / 向导） ====================

function M.show_settings()
  require("wpf-assistant.settings").show()
end

function M.new_project_wizard()
  require("wpf-assistant.project_manager").wizard()
end

function M.build_preset_menu()
  require("wpf-assistant.presets").menu()
end

function M.profiles_menu()
  require("wpf-assistant.presets").profiles_menu()
end

--- @param name? string 缺省用活动预设
function M.apply_build_preset(name)
  return require("wpf-assistant.presets").apply_build(name)
end

--- @param name? string 缺省用活动配置
function M.apply_run_profile(name)
  return require("wpf-assistant.presets").apply_run(name)
end

function M.select_sdk()
  require("wpf-assistant.sdk").select()
end

function M.backup_project()
  require("wpf-assistant.backup").create()
end

function M.backup_report()
  require("wpf-assistant.backup").report()
end

-- ==================== 模板 / 脚本 / 依赖诊断 / 指南（Phase 2） ====================

function M.templates_open_custom_dir()
  require("wpf-assistant.custom_templates").open_custom_dir()
end

function M.templates_reload()
  local count = require("wpf-assistant.custom_templates").reload()
  core.info(("用户文本模板已重载（当前 %d 个）"):format(count))
  return count
end

function M.scripts_menu()
  require("wpf-assistant.scripts").menu()
end

function M.scripts_stop()
  require("wpf-assistant.scripts").stop()
end

function M.scripts_status()
  vim.notify(require("wpf-assistant.scripts").status(), vim.log.levels.INFO)
end

function M.package_doctor()
  require("wpf-assistant.packages").doctor()
end

function M.package_sync()
  require("wpf-assistant.packages").sync()
end

function M.show_guide()
  require("wpf-assistant.guide").guide()
end

function M.show_reference()
  require("wpf-assistant.guide").reference()
end

-- ==================== XAML ====================

--- 新建 XAML（脚本方式）
function M.new_xaml(kind, name, opts)
  return require("wpf-assistant.file_manager").new_xaml(kind, name, opts)
end

function M.new_xaml_interactive()
  local templates = require("wpf-assistant.templates")
  local names = templates.kind_names()
  local labels = {}
  for index, name in ipairs(names) do
    labels[index] = ("%s — %s"):format(name, templates.kinds[name].description or "")
  end
  vim.ui.select(labels, { prompt = "新建 XAML 类型：" }, function(_, index)
    if not index then
      return
    end
    local kind = names[index]
    local info = templates.kinds[kind]
    ui.input("文件名/类名", info.default, function(name)
      require("wpf-assistant.file_manager").new_xaml(kind, name)
    end)
  end)
end

--- 新建普通 C# 类（脚本方式，便于命令/键位复用）
function M.new_class(name)
  return require("wpf-assistant.file_manager").new_class(name)
end

function M.new_class_interactive()
  ui.input("类名", "MyClass", function(name)
    if name and name ~= "" then
      require("wpf-assistant.file_manager").new_class(name)
    end
  end)
end

function M.generate_code_behind()
  require("wpf-assistant.file_manager").generate_code_behind(nil)
end

function M.generate_view()
  require("wpf-assistant.file_manager").generate_view(nil)
end

-- ==================== 设计器 / 绑定 / 上下文跳转 / 诊断 ====================

function M.open_designer(file)
  require("wpf-assistant.designer").open(file)
end

function M.select_designer_file()
  require("wpf-assistant.designer").select()
end

--- 当前为 XAML 时直接打开设计器，否则列出项目 XAML 选择编辑/打开（对齐 Qt <leader>Qe）
function M.edit_xaml()
  local current = vim.api.nvim_buf_get_name(0)
  if current:lower():match("%.xaml$") or current:lower():match("%.axaml$") then
    require("wpf-assistant.designer").open(current)
  else
    require("wpf-assistant.designer").select()
  end
end

--- 控件 Command / 事件绑定助手（对齐 Qt :QtConnect / <leader>Qs）
function M.connect(requested)
  require("wpf-assistant.bindings").pick(requested)
end

--- 控件插入向导（对齐 Qt :QtInsertWidget / <leader>Qi）
function M.insert_widget()
  require("wpf-assistant.widgets").insert()
end

--- 控件管理器（对齐 Qt :QtWidgets / <leader>QI）
function M.show_widgets()
  require("wpf-assistant.widgets").show()
end

--- 控件属性编辑（对齐 Qt :QtWidgetProperties / <leader>Qv）
function M.edit_widget_properties()
  require("wpf-assistant.widgets").properties()
end

--- 事件管理器：列出当前视图全部事件/命令绑定（对齐 Qt <leader>QS）
function M.show_events()
  require("wpf-assistant.events").show()
end

--- 跳转到光标处绑定的处理函数（XAML → Code-behind/ViewModel）
function M.jump_to_handler()
  return require("wpf-assistant.events").jump_to_handler()
end

--- 反向定位控件（Code-behind 处理函数 → XAML 控件）
function M.locate_control()
  return require("wpf-assistant.events").locate_control()
end

--- 检查绑定完整性（处理函数缺失/已删除）
function M.check_events()
  return require("wpf-assistant.events").check()
end

--- 解除光标处控件的事件/命令绑定（默认保留函数实现）
function M.disconnect_event()
  return require("wpf-assistant.events").disconnect()
end

--- 从 .xaml.cs / *ViewModel.cs 跳回对应 .xaml（对齐 Qt <leader>gu）
function M.goto_xaml()
  local ctx = require("wpf-assistant.bindings").resolve_context()
  if ctx.xaml then
    vim.cmd("edit " .. vim.fn.fnameescape(ctx.xaml))
    return true
  end
  core.warn("未找到对应的 XAML 文件")
  return false
end

--- 在当前视图的 XAML / Code-behind / ViewModel 之间快速切换（:WpfSwitch / <leader>gv）
function M.switch_related()
  local current = vim.fs.normalize(vim.api.nvim_buf_get_name(0))
  local ctx = require("wpf-assistant.bindings").resolve_context(current)
  local candidates = {}
  local function push(label, path)
    if path and path:lower() ~= current:lower() then
      candidates[#candidates + 1] = { label = label, path = path }
    end
  end
  push("XAML  · " .. (ctx.xaml and vim.fs.basename(ctx.xaml) or ""), ctx.xaml)
  push("Code-behind  · " .. (ctx.code_behind and vim.fs.basename(ctx.code_behind) or ""), ctx.code_behind)
  push("ViewModel  · " .. (ctx.viewmodel and vim.fs.basename(ctx.viewmodel) or ""), ctx.viewmodel)

  if #candidates == 0 then
    core.warn("未找到关联的 XAML / Code-behind / ViewModel 文件")
    return false
  end
  if #candidates == 1 then
    vim.cmd("edit " .. vim.fn.fnameescape(candidates[1].path))
    return true
  end
  vim.ui.select(candidates, {
    prompt = "切换关联文件：",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if choice then
      vim.cmd("edit " .. vim.fn.fnameescape(choice.path))
    end
  end)
  return true
end

function M.docs(query)
  require("wpf-assistant.docset").show(query)
end

function M.docs_rebuild()
  require("wpf-assistant.docset").rebuild()
end

function M.doctor()
  require("wpf-assistant.environment").doctor()
end

-- ==================== 调试（nvim-dap + netcoredbg） ====================

function M.debug_start()
  require("wpf-assistant.debug").start()
end

function M.debug_attach()
  require("wpf-assistant.debug").attach()
end

function M.debug_status()
  require("wpf-assistant.debug").status()
end

function M.debug_setup()
  require("wpf-assistant.debug").setup_debugging()
end

-- ==================== LSP / 文档 / NuGet ====================

function M.lsp_info()
  require("wpf-assistant.lsp").info()
end

function M.lsp_restore()
  require("wpf-assistant.lsp").restore()
end

--- 生成文档：不传类型时弹出选择
function M.generate_doc(doc_type, output)
  local docs = require("wpf-assistant.docs")
  if not doc_type or doc_type == "" then
    docs.pick()
    return
  end
  docs.show(doc_type, output)
end

function M.packages_menu()
  require("wpf-assistant.packages").menu()
end

function M.list_packages()
  require("wpf-assistant.packages").report()
end

function M.add_package(package, version)
  require("wpf-assistant.packages").add(package, version)
end

function M.remove_package(package)
  require("wpf-assistant.packages").remove(package)
end

function M.update_package(package)
  require("wpf-assistant.packages").update(package)
end

-- ==================== 帮助 / 菜单 ====================

function M.show_menu()
  ui.main_menu()
end

--- 当前预设的键位说明（帮助页用）
local function keymap_lines(prefix, preset)
  if preset == "compact" then
    return {
      ("- `%sa`  主菜单（低频功能都在这里），`%sh` 离线 WPF/.NET 文档，`%sH` 帮助与命令速查"):format(prefix, prefix, prefix),
      ("- `%sg`  项目设置（构建预设 / 运行配置 / SDK / 备份 / 向导）"):format(prefix),
      ("- `%sp`  新建项目，`%so`  打开项目"):format(prefix, prefix),
      ("- `%sb`  构建，`%sr`  运行，`%sl`  运行输出，`%sw`  热重载（dotnet watch）"):format(prefix, prefix, prefix, prefix),
      ("- `%sD`  XAML 设计器，`%se`  编辑/选择 XAML，`%ss`  控件绑定（Command/事件）"):format(prefix, prefix, prefix),
      ("- `%su`  新建 XAML，`%sc`  新建 C# 类，`%sf`  从 XAML 生成代码"):format(prefix, prefix, prefix),
      ("- `%sdb` 启动调试，`%sda` 附加到进程（`%sd` 为调试分组）"):format(prefix, prefix, prefix),
      ("- `%sta` 添加包，`%stl` 依赖清单，`%str` 移除包，`%stu` 升级包，`%std` NuGet 菜单"):format(prefix, prefix, prefix, prefix, prefix),
      ("- 局部上下文：`.xaml` 下 `<leader>gc` 生成代码 / `<leader>gv` 切关联文件；`.cs` 下 `<leader>gu` 跳 XAML / `<leader>gv` 切关联文件"),
      "",
      ("完整键位用 `keymaps.preset = \"full\"`（原有 32 键）或 `\"minimal\"`（仅基础集合）；"),
      "Release 构建、test/pack、文档生成、环境安装等低频操作在主菜单与 `:Wpf*` 命令里。",
    }
  elseif preset == "minimal" then
    return {
      ("- `%sa`  主菜单，`%sh`  帮助"):format(prefix, prefix),
      ("- `%sb` / `%sB`  Debug / Release 构建，`%sA`  构建并运行"):format(prefix, prefix, prefix),
      ("- `%sr`  运行，`%sw`  dotnet watch，`%sx`  XAML 设计器"):format(prefix, prefix, prefix),
      ("- `%sf`  format，`%sc`  clean，`%sp`  发布，`%so`  选择项目文件"):format(prefix, prefix, prefix, prefix),
    }
  end

  -- full：完整集合
  return {
    ("- `%sa`  主菜单"):format(prefix),
    ("- `%sb` / `%sB`  Debug / Release 构建"):format(prefix, prefix),
    ("- `%sA`  构建并运行，`%sr` 运行，`%sw` dotnet watch"):format(prefix, prefix, prefix),
    ("- `%sR`  restore，`%sT` test，`%sP` pack，`%sf` format，`%sc` clean"):format(prefix, prefix, prefix, prefix, prefix),
    ("- `%sp`  发布 win-x64，`%sK` 选择构建目标，`%sC` 切换 Debug/Release"):format(prefix, prefix, prefix),
    ("- `%sN`  新建项目，`%sn` 新建 XAML，`%sg` 生成 code-behind，`%sG` 生成 ViewModel"):format(prefix, prefix, prefix, prefix),
    ("- `%sS`  选择启动项目，`%sU` 加入解决方案，`%si` 工程信息，`%so` 选择项目文件"):format(prefix, prefix, prefix, prefix),
    ("- `%sx`  用设计器打开当前 XAML，`%sD` 环境诊断，`%sH` 最近任务，`%sh` 本帮助"):format(prefix, prefix, prefix, prefix),
    ("- `%sX`  启动调试，`%sY` 附加到进程，`%sZ` 调试状态/环境准备"):format(prefix, prefix, prefix),
    ("- `%sL`  C# LSP 状态，`%sF` 生成文档，`%sQ` NuGet 包管理，`%sE` 项目设置"):format(prefix, prefix, prefix, prefix),
  }
end

local function command_lines()
  return {
    "| 命令 | 说明 |",
    "| --- | --- |",
    "| `:WpfAssistant` | 主菜单 |",
    "| `:WpfSettings` | 项目设置菜单（概览/预设/运行配置/SDK/备份/向导） |",
    "| `:WpfWizard` | 项目创建向导（模板/目录/解决方案/测试/SDK/预设一体） |",
    "| `:WpfBuildPreset [name]` | 应用/管理命名构建预设（经 build_manager 走 argv，无 shell） |",
    "| `:WpfProfiles [name]` | 应用/管理命名运行配置（程序参数与环境变量） |",
    "| `:WpfSelectSdk` | 列出 dotnet SDK 并钉到 global.json（保留其它字段） |",
    "| `:WpfBackup` | 备份 csproj/sln/slnx/global.json（时间戳唯一目录，只增不改） |",
    "| `:WpfNewProject [name] [template]` | 新建 .NET/WPF 项目（模板：wpf_app, mvvm, classlib, console, xunit） |",
    "| `:WpfOpenProject [path]` | 打开解决方案/项目文件（无参数则选择） |",
    "| `:WpfSelectProject` | 选择启动项目 |",
    "| `:WpfAddProject` | 把 .csproj 加入解决方案 |",
    "| `:WpfInfo` | 工程信息 |",
    "| `:WpfNewXaml [kind] [name]` | 新建 XAML（window, usercontrol, page, resource_dictionary, view） |",
    "| `:WpfNewClass [Name]` | 新建 C# 类 |",
    "| `:WpfGenerateClass` | 为当前 XAML 生成 code-behind |",
    "| `:WpfGenerateView` | 为当前 XAML 生成 ViewModel 并挂 DataContext |",
    "| `:WpfDesigner [project.csproj]` | 用独立设计器打开当前 XAML |",
    "| `:WpfHotReload [project.csproj]` | 启动运行时 XAML 热重载（保存即推送） |",
    "| `:WpfEditXaml` / `:WpfSwitch` | 编辑/选择 XAML · 在 XAML/Code-behind/ViewModel 间切换 |",
    "| `:WpfConnect [控件]` | 控件绑定助手（MVVM Command / Code-behind 事件） |",
    "| `:WpfBuild [configuration]` | dotnet build |",
    "| `:WpfBuildRun` | 构建成功后运行 |",
    "| `:WpfRun` / `:WpfOutput` | 受管运行启动项目 / 打开运行输出面板（隐藏不杀 GUI） |",
    "| `:WpfStop` / `:WpfRestart` / `:WpfRunStatus` | 停止 / 重启 / 查看运行中的 WPF 进程状态 |",
    "| `:WpfWatch` / `:WpfToolsStop` | dotnet watch / 停止设计器与热重载会话 |",
    "| `:WpfDocs [keyword]` / `:WpfDocsRebuild` | 离线查询 .NET/WPF/NuGet API 文档 / 重建本地索引 |",
    "| `:WpfPublish` | 发布 win-x64（配置见 build.publish） |",
    "| `:WpfRestore` / `:WpfTest` / `:WpfPack` | dotnet restore / test / pack |",
    "| `:WpfClean` / `:WpfFormat` / `:WpfFormatXaml` | dotnet clean / format / XamlStyler 格式化当前 XAML |",
    "| `:WpfTarget` / `:WpfConfiguration` | 选择构建目标 / Debug-Release |",
    "| `:WpfTasks` | 最近任务（可重跑） |",
    "| `:WpfDebug` / `:WpfDebugAttach` | 启动调试（必要时先构建）/ 附加到运行中的进程 |",
    "| `:WpfDebugStatus` / `:WpfDebugSetup` | 调试状态 / 注册适配器与配置并自查 |",
    "| `:WpfLsp` / `:WpfLspRestore` | C# 语言服务器状态 / 生成还原产物（obj/project.assets.json） |",
    "| `:WpfGenerateDoc [type] [output]` | 生成文档（project_doc, module_doc, api_doc, packages_doc） |",
    "| `:WpfListPackages` / `:WpfAddPackage [pkg] [ver]` | 依赖清单 / 添加包 |",
    "| `:WpfUpdatePackage [pkg]` / `:WpfRemovePackage [pkg]` | 升级到最新 / 移除包 |",
    "| `:WpfNuGet` | NuGet 包管理菜单 |",
    "| `:WpfPackageDoctor` | 依赖健康诊断（缺还原/引用对照，只读） |",
    "| `:WpfPackageSync` | 同步还原依赖（dotnet restore） |",
    "| `:WpfScripts` / `:WpfScriptsStop` / `:WpfScriptsStatus` | 项目脚本列出-编辑-确认执行 / 停止（清理进程树）/ 状态 |",
    "| `:WpfTemplatesOpenCustomDir` / `:WpfTemplatesReload` | 打开用户文本模板目录 / 重载（纯文本占位符替换，不执行模板） |",
    "| `:WpfGuide` / `:WpfReference` | 工作流指南 / 命令与特性速查 |",
    "| `:WpfDoctor` | 环境诊断 |",
    "| `:WpfSetup` / `:WpfRepair` | 安装缺失工具 / 修复 |",
    "| `:WpfSdkList` / `:WpfSdkInstall 10` | 列出 / 安装 SDK |",
    "| `:WpfEnvStatus` / `:WpfSetupStop` | 查看进度 / 停止 |",
    "| `:WpfHelp` | 帮助（键位 + 说明） |",
    "| `:WpfCommands` | 命令速查（本表） |",
  }
end

--- 命令速查：只看命令表
function M.show_commands()
  local lines = {
    "# WPF Assistant 命令速查",
    "",
    "## 命令",
    "",
  }
  vim.list_extend(lines, command_lines())
  ui.scratch("WpfAssistant://commands", lines)
end

--- 供 guide.lua / WpfReference 复用命令总表
function M.get_command_lines()
  return command_lines()
end

function M.show_help()
  local prefix = config.get_value("keymaps.prefix", "<leader>w")
  local preset = config.get_value("keymaps.preset", "compact")
  local lines = {
    "# WPF Assistant 帮助",
    "",
    ("键位前缀：`%s`，预设：`%s`（都可在 setup({ keymaps = { ... } }) 里改）"):format(prefix, preset),
    "",
    "## 键位",
    "",
  }
  vim.list_extend(lines, keymap_lines(prefix, preset))
  vim.list_extend(lines, {
    "",
    "## 命令",
    "",
  })
  vim.list_extend(lines, command_lines())
  vim.list_extend(lines, {
    "",
    "## 说明",
    "",
    "- 所有构建类命令都在底部终端分栏异步执行，退出码会以通知形式返回。",
    "- 项目根目录按当前缓冲区向上查找 `.sln/.slnx/.csproj` 得到（任务终端内会沿用启动时的根目录）。",
    "- SDK 风格工程的新文件靠通配符自动纳入编译；非 SDK 风格工程才会写回 `.csproj`。",
  })
  ui.scratch("WpfAssistant://help", lines)
end

return M
