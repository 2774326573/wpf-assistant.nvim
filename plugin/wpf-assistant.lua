-- WPF Assistant - 插件入口
-- 命令在这里注册（模块按需 require，尽量不影响启动时间）。

if vim.fn.has("nvim-0.10") ~= 1 then
  vim.notify("WPF Assistant 需要 Neovim 0.10 及以上版本", vim.log.levels.ERROR)
  return
end

if vim.g.loaded_wpf_assistant then
  return
end
vim.g.loaded_wpf_assistant = 1

local function ensure_loaded()
  if not package.loaded["wpf-assistant"] then
    local ok, module = pcall(require, "wpf-assistant")
    if not ok then
      vim.notify("WPF Assistant 加载失败：" .. tostring(module), vim.log.levels.ERROR)
      return false
    end
    return module ~= nil
  end
  return true
end

--- 注册命令：先 require 主模块（未 setup 时使用默认配置），再执行
local function command(name, fn, opts)
  vim.api.nvim_create_user_command(name, function(args)
    if not ensure_loaded() then
      return
    end
    require("wpf-assistant.async").wrap(fn)(args)
  end, opts or { desc = "WPF Assistant: " .. name })
end

local kinds = { "window", "usercontrol", "page", "resource_dictionary", "view" }
local templates = { "wpf_app", "mvvm", "classlib", "console", "xunit" }

local function complete_list(items)
  return function(arg_lead)
    local matches = {}
    for _, item in ipairs(items) do
      if vim.startswith(item, arg_lead) then
        matches[#matches + 1] = item
      end
    end
    return matches
  end
end

-- ==================== 菜单 / 帮助 / 诊断 ====================

command("WpfAssistant", function()
  require("wpf-assistant").show_menu()
end, { desc = "WPF Assistant 主菜单" })

command("WpfHelp", function()
  require("wpf-assistant").show_help()
end)

command("WpfCommands", function()
  require("wpf-assistant").show_commands()
end, { desc = "WPF Assistant 命令速查" })

command("WpfDoctor", function()
  require("wpf-assistant").doctor()
end)

local environment = require("wpf-assistant.environment")
environment.watch()
command("WpfSetup", function() environment.start({ install = true }) end)
command("WpfRepair", function() environment.start({ install = true, repair = true }) end)
command("WpfSdkList", function() environment.start({ list = true }) end)
command("WpfSdkInstall", function(args)
  environment.start({ install = true, version = args.args })
end, { nargs = 1, desc = "安装 SDK，例如 10 或 8.0.401" })
command("WpfEnvStatus", function() vim.notify(environment.status()) end)
command("WpfSetupStop", function()
  if not environment.stop() then vim.notify("WPF: 无进行中的环境任务") end
end)

command("WpfTasks", function()
  require("wpf-assistant").show_history()
end)

-- ==================== 项目 ====================

command("WpfNewProject", function(args)
  local wpf = require("wpf-assistant")
  local parts = vim.split(args.args, "%s+", { trimempty = true })
  if #parts >= 1 then
    wpf.new_project(parts[1], parts[2] or "wpf_app", { restore = false })
  else
    wpf.new_project_interactive()
  end
end, {
  nargs = "*",
  desc = "新建 .NET/WPF 项目 [name] [template]",
  complete = function(arg_lead, cmd_line)
    local argc = #vim.split(cmd_line, "%s+", { trimempty = true })
    if argc <= 2 then
      return complete_list(templates)(arg_lead)
    end
    return {}
  end,
})

command("WpfOpenProject", function(args)
  require("wpf-assistant").open_project(args.args ~= "" and vim.fn.expand(args.args) or nil)
end, { nargs = "?", complete = "file", desc = "打开 WPF/.NET 项目（无参数弹出最近/搜索选择器）" })

command("WpfSelectProject", function()
  require("wpf-assistant").select_startup_project()
end, { desc = "选择启动项目（run/watch/publish）" })

command("WpfAddProject", function()
  require("wpf-assistant").add_project_to_solution()
end, { desc = "把 .csproj 加入解决方案" })

command("WpfInfo", function()
  require("wpf-assistant").info()
end, { desc = "工程信息" })

-- ==================== 项目设置 / 预设 / SDK / 备份 ====================

command("WpfSettings", function()
  require("wpf-assistant").show_settings()
end, { desc = "WPF Assistant 项目设置菜单" })

command("WpfWizard", function()
  require("wpf-assistant").new_project_wizard()
end, { desc = "项目创建向导（模板/目录/解决方案/测试/SDK/预设一体）" })

command("WpfBuildPreset", function(args)
  local name = vim.trim(args.args)
  if name == "" then
    require("wpf-assistant").build_preset_menu()
  else
    require("wpf-assistant").apply_build_preset(name)
  end
end, {
  nargs = "?",
  desc = "应用/管理命名构建预设 [name]（缺省弹出菜单）",
  complete = function(arg_lead)
    local ok, matches = pcall(require, "wpf-assistant.presets")
    return ok and matches.complete("presets", arg_lead) or {}
  end,
})

command("WpfProfiles", function(args)
  local name = vim.trim(args.args)
  if name == "" then
    require("wpf-assistant").profiles_menu()
  else
    require("wpf-assistant").apply_run_profile(name)
  end
end, {
  nargs = "?",
  desc = "应用/管理命名运行配置 [name]（缺省弹出菜单）",
  complete = function(arg_lead)
    local ok, matches = pcall(require, "wpf-assistant.presets")
    return ok and matches.complete("profiles", arg_lead) or {}
  end,
})

command("WpfSelectSdk", function()
  require("wpf-assistant").select_sdk()
end, { desc = "列出 dotnet SDK 并钉到 global.json（保留其它字段）" })

command("WpfBackup", function()
  require("wpf-assistant").backup_project()
end, { desc = "备份 csproj/sln/slnx/global.json（时间戳唯一目录，只增不改）" })

-- ==================== 指南 / 模板 / 脚本 / 依赖诊断（Phase 2） ====================

command("WpfGuide", function()
  require("wpf-assistant").show_guide()
end, { desc = "WPF Assistant 工作流指南" })

command("WpfReference", function()
  require("wpf-assistant").show_reference()
end, { desc = "命令与特性速查（事件/设计器/调试入口）" })

command("WpfTemplatesOpenCustomDir", function()
  require("wpf-assistant").templates_open_custom_dir()
end, { desc = "打开用户文本模板目录（项目内 .wpf-templates 优先）" })

command("WpfTemplatesReload", function()
  require("wpf-assistant").templates_reload()
end, { desc = "重载用户文本模板" })

command("WpfScripts", function()
  require("wpf-assistant").scripts_menu()
end, { desc = "项目脚本（编辑 / 显式确认后执行）" })

command("WpfScriptsStop", function()
  require("wpf-assistant").scripts_stop()
end, { desc = "停止运行中的项目脚本（清理进程树）" })

command("WpfScriptsStatus", function()
  require("wpf-assistant").scripts_status()
end, { desc = "查看运行中的项目脚本状态" })

command("WpfPackageDoctor", function()
  require("wpf-assistant").package_doctor()
end, { desc = "NuGet 依赖健康诊断（只读）" })

command("WpfPackageSync", function()
  require("wpf-assistant").package_sync()
end, { desc = "同步还原依赖（dotnet restore）" })

-- ==================== XAML ====================

command("WpfNewXaml", function(args)
  local wpf = require("wpf-assistant")
  local parts = vim.split(args.args, "%s+", { trimempty = true })
  if #parts == 0 then
    wpf.new_xaml_interactive()
  else
    wpf.new_xaml(parts[1], parts[2] or parts[1])
  end
end, {
  nargs = "*",
  desc = "新建 XAML [kind] [name]",
  complete = function(arg_lead, cmd_line)
    local argc = #vim.split(cmd_line, "%s+", { trimempty = true })
    if argc <= 2 then
      return complete_list(kinds)(arg_lead)
    end
    return {}
  end,
})

command("WpfNewClass", function(args)
  local wpf = require("wpf-assistant")
  local name = vim.trim(args.args)
  if name == "" then
    wpf.new_class_interactive()
  else
    wpf.new_class(name)
  end
end, { nargs = "?", desc = "新建 C# 类 [Name]" })

command("WpfGenerateClass", function()
  require("wpf-assistant").generate_code_behind()
end, { desc = "为当前 XAML 生成 code-behind" })

command("WpfGenerateView", function()
  require("wpf-assistant").generate_view()
end, { desc = "为当前 XAML 生成 ViewModel 并挂 DataContext" })

-- ==================== 构建 / 运行 ====================

command("WpfBuild", function(args)
  require("wpf-assistant").build(args.args ~= "" and args.args or nil)
end, {
  nargs = "?",
  desc = "dotnet build [configuration]",
  complete = complete_list({ "Debug", "Release" }),
})

command("WpfBuildRelease", function()
  require("wpf-assistant").build("Release")
end)

command("WpfBuildRun", function()
  require("wpf-assistant").build_and_run()
end)

command("WpfRun", function()
  require("wpf-assistant").run()
end, { desc = "运行启动项目（受管输出面板）" })

command("WpfOutput", function()
  require("wpf-assistant").output()
end, { desc = "打开 WPF 运行输出面板" })

command("WpfStop", function()
  require("wpf-assistant").stop()
end, { desc = "停止运行中的 WPF 程序" })

command("WpfRestart", function()
  require("wpf-assistant").restart()
end, { desc = "重启 WPF 程序" })

command("WpfRunStatus", function()
  require("wpf-assistant").run_status()
end, { desc = "查看运行中的 WPF 程序状态" })

command("WpfConnect", function(args)
  require("wpf-assistant").connect(args.args ~= "" and args.args or nil)
end, { nargs = "?", desc = "XAML 控件绑定助手（MVVM Command / Code-behind 事件）" })

command("WpfInsertWidget", function()
  require("wpf-assistant").insert_widget()
end, { desc = "控件插入向导（类型→属性→容器→绑定→预览）" })

command("WpfWidgets", function()
  require("wpf-assistant").show_widgets()
end, { desc = "控件管理器（层级树 / 重命名 / 移动 / 复制 / 删除）" })

command("WpfWidgetProperties", function()
  require("wpf-assistant").edit_widget_properties()
end, { desc = "编辑光标处控件属性" })

command("WpfNewControl", function(args)
  local wpf = require("wpf-assistant")
  if vim.trim(args.args) ~= "" then
    wpf.new_xaml("usercontrol", vim.trim(args.args))
  else
    wpf.new_xaml_interactive()
  end
end, { nargs = "?", desc = "创建可复用用户控件 [Name]（等价 :WpfNewXaml usercontrol）" })

command("WpfEvents", function()
  require("wpf-assistant").show_events()
end, { desc = "事件管理器：列出当前视图全部绑定" })

command("WpfCheckEvents", function()
  require("wpf-assistant").check_events()
end, { desc = "检查绑定完整性（处理函数缺失）" })

command("WpfDisconnect", function()
  require("wpf-assistant").disconnect_event()
end, { desc = "解除光标处控件的事件 / Command 绑定（保留函数）" })

command("WpfJumpToHandler", function()
  require("wpf-assistant").jump_to_handler()
end, { desc = "XAML 绑定 → 处理函数" })

command("WpfLocateControl", function()
  require("wpf-assistant").locate_control()
end, { desc = "处理函数 → XAML 控件" })

command("WpfEditXaml", function()
  require("wpf-assistant").edit_xaml()
end, { desc = "在设计器打开当前 XAML 或选择项目 XAML" })

command("WpfSwitch", function()
  require("wpf-assistant").switch_related()
end, { desc = "在 XAML / Code-behind / ViewModel 间快速切换" })

command("WpfDocs", function(args)
  require("wpf-assistant").docs(args.args ~= "" and args.args or nil)
end, { nargs = "?", desc = "离线查询 .NET / WPF / NuGet API 文档" })

command("WpfDocsRebuild", function()
  require("wpf-assistant").docs_rebuild()
end, { desc = "重建离线 .NET / WPF 文档 SQLite 索引" })

command("WpfWatch", function()
  require("wpf-assistant").watch()
end)

command("WpfPublish", function()
  require("wpf-assistant").publish()
end)

command("WpfRestore", function()
  require("wpf-assistant").restore()
end)

command("WpfTest", function()
  require("wpf-assistant").test()
end)

command("WpfPack", function()
  require("wpf-assistant").pack()
end)

command("WpfClean", function()
  require("wpf-assistant").clean()
end)

command("WpfFormat", function()
  require("wpf-assistant").format()
end)

command("WpfFormatXaml", function()
  require("wpf-assistant").format_xaml()
end, { desc = "使用 XamlStyler 格式化当前 XAML 文件" })

command("WpfTarget", function()
  require("wpf-assistant").select_target()
end, { desc = "选择构建目标（sln/csproj）" })

command("WpfConfiguration", function()
  require("wpf-assistant").select_configuration()
end, { desc = "切换构建配置（Debug/Release）" })

command("WpfSelectBuildMode", function()
  require("wpf-assistant").select_configuration()
end, { desc = "切换构建模式（与 :WpfConfiguration 相同，对齐 Qt 键位）" })

command("WpfStatusline", function()
  local value = require("wpf-assistant.build_manager").statusline({ sync = true })
  vim.notify("WPF 状态栏：" .. (value ~= "" and value or "无项目"), vim.log.levels.INFO)
end, { desc = "显示当前状态栏构建指示内容" })

-- ==================== 调试（nvim-dap + netcoredbg） ====================

command("WpfDebug", function()
  require("wpf-assistant").debug_start()
end, { desc = "启动调试（必要时先构建）" })

command("WpfDebugAttach", function()
  require("wpf-assistant").debug_attach()
end, { desc = "附加到运行中的 .NET 进程" })

command("WpfDebugStatus", function()
  require("wpf-assistant").debug_status()
end, { desc = "显示调试状态（dap / netcoredbg / 启动程序）" })

command("WpfDebugSetup", function()
  require("wpf-assistant").debug_setup()
end, { desc = "准备调试环境（注册适配器与启动配置）" })

-- ==================== LSP / 文档 ====================

command("WpfLsp", function()
  require("wpf-assistant").lsp_info()
end, { desc = "显示 C# 语言服务器状态" })

command("WpfLspRestore", function()
  require("wpf-assistant").lsp_restore()
end, { desc = "dotnet restore（生成 obj/project.assets.json）" })

command("WpfGenerateDoc", function(args)
  local wpf = require("wpf-assistant")
  local parts = vim.split(args.args, "%s+", { trimempty = true })
  wpf.generate_doc(parts[1], parts[2])
end, {
  nargs = "*",
  desc = "生成文档 [type] [output]（project_doc/module_doc/api_doc/packages_doc）",
  complete = function(arg_lead, cmd_line)
    local argc = #vim.split(cmd_line, "%s+", { trimempty = true })
    if argc <= 2 then
      return complete_list({ "project_doc", "module_doc", "api_doc", "packages_doc" })(arg_lead)
    end
    return complete_list({ "docs/", "docs/project_doc.md", "docs/api_doc.md" })(arg_lead)
  end,
})

-- ==================== NuGet ====================

command("WpfNuGet", function()
  require("wpf-assistant").packages_menu()
end, { desc = "NuGet 包管理菜单" })

command("WpfListPackages", function()
  require("wpf-assistant").list_packages()
end, { desc = "列出 NuGet 依赖（含传递依赖开关）" })

command("WpfAddPackage", function(args)
  local parts = vim.split(args.args, "%s+", { trimempty = true })
  require("wpf-assistant").add_package(parts[1], parts[2])
end, { nargs = "*", desc = "添加 NuGet 包 [package] [version]" })

command("WpfUpdatePackage", function(args)
  local parts = vim.split(args.args, "%s+", { trimempty = true })
  require("wpf-assistant").update_package(parts[1])
end, { nargs = "?", desc = "把包升级到最新版本 [package]" })

command("WpfRemovePackage", function(args)
  local parts = vim.split(args.args, "%s+", { trimempty = true })
  require("wpf-assistant").remove_package(parts[1])
end, { nargs = "?", desc = "移除 NuGet 包 [package]" })

-- Independent LeXtudio backend, no VS Code host required.
vim.api.nvim_create_user_command('WpfDesigner', function(o)
  require('wpf-assistant.lextudio').start('designer', o.args ~= '' and o.args or nil)
end, {nargs='?', complete='file'})
vim.api.nvim_create_user_command('WpfHotReload', function(o)
  require('wpf-assistant.lextudio').start('runtime', o.args ~= '' and o.args or nil)
end, {nargs='?', complete='file'})
vim.api.nvim_create_user_command('WpfToolsStop', function() require('wpf-assistant.lextudio').stop() end, {})
