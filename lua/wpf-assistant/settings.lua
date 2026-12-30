-- WPF Assistant - 项目设置菜单（WpfSettings）
-- 把构建预设、运行配置、SDK 选择、工程备份与既有偏好收进同一个入口，
-- 并提供当前项目设置概览（只读报告缓冲区）。

local M = {}

local ui = require("wpf-assistant.ui")

--- 当前项目设置概览（scratch 缓冲区）
function M.overview()
  local core = require("wpf-assistant.core")
  local config = require("wpf-assistant.config")
  local history = require("wpf-assistant.history")
  local presets = require("wpf-assistant.presets")
  local sdk = require("wpf-assistant.sdk")
  local backup = require("wpf-assistant.backup")
  local build_manager = require("wpf-assistant.build_manager")
  local system = require("wpf-assistant.system")

  local root = core.project_root()
  local ctx = build_manager.context()
  local lines = {
    "# WPF Assistant 项目设置",
    "",
    ("## 项目（%s）"):format(system.relpath(vim.fn.getcwd(), root)),
    "",
    ("- 构建目标：`%s`"):format(ctx.target and system.relpath(root, ctx.target) or "（未设置）"),
    ("- 启动项目：`%s`"):format(ctx.project and system.relpath(root, ctx.project) or "（未设置）"),
    ("- 构建配置：`%s`"):format(ctx.configuration or "Debug"),
    ("- dotnet：`%s`"):format(ctx.dotnet or "未找到"),
    ("- global.json：`%s`"):format(sdk.pin_version(root) or "未钉 SDK 版本"),
    "",
    "## 构建预设（WpfBuildPreset）",
    "",
  }
  local preset_entries = presets.preset_entries()
  if #preset_entries == 0 then
    lines[#lines + 1] = "- （无）"
  end
  local active_preset = presets.active_preset()
  for _, entry in ipairs(preset_entries) do
    local mark = entry.name == active_preset and "（活动）" or ""
    lines[#lines + 1] = ("- **%s**%s：`%s`"):format(entry.name, mark, entry.label)
  end
  vim.list_extend(lines, { "", "## 运行配置（WpfProfiles）", "" })
  local profile_entries = presets.profile_entries()
  if #profile_entries == 0 then
    lines[#lines + 1] = "- （无）"
  end
  local active_profile = presets.active_profile()
  for _, entry in ipairs(profile_entries) do
    local mark = entry.name == active_profile and "（活动）" or ""
    lines[#lines + 1] = ("- **%s**%s：`%s`"):format(entry.name, mark, entry.label)
  end
  local backups = backup.list(root)
  vim.list_extend(lines, {
    "",
    ("## 工程备份（%s）"):format(#backups == 0 and "还没有" or ("最新 " .. vim.fs.basename(backups[1]))),
    "",
  })
  for index, dir in ipairs(backups) do
    if index > 5 then
      lines[#lines + 1] = ("- …共 %d 个备份（WpfBackup 查看全部）"):format(#backups)
      break
    end
    lines[#lines + 1] = ("- %s"):format(vim.fs.basename(dir))
  end
  vim.list_extend(lines, {
    "",
    "## 保存的偏好（状态文件）",
    "",
    ("- 状态文件：`%s`"):format(history.state_path()),
    ("- dotnet.configuration 默认：`%s`"):format(tostring(config.get_value("dotnet.configuration", "Debug"))),
    ("- build.target_mode：`%s`"):format(tostring(config.get_value("build.target_mode", "auto"))),
  })
  return ui.scratch("WpfAssistant://settings", lines)
end

--- 重置本项目已保存的偏好（含预设与运行配置），带确认
function M.reset_prefs()
  local core = require("wpf-assistant.core")
  local history = require("wpf-assistant.history")
  local root = core.project_root()
  ui.confirm(("清空项目 %s 的全部已保存偏好（构建目标/配置/预设/运行配置）？"):format(vim.fs.basename(root)), function(yes)
    if not yes then
      return
    end
    local entry = history.clear_prefs(root)
    ui.info(entry and "项目偏好已清空" or "该项目没有保存过偏好")
  end)
end

--- WpfSettings 菜单
function M.show()
  local wpf = require("wpf-assistant")
  local presets = require("wpf-assistant.presets")
  local sdk = require("wpf-assistant.sdk")
  local backup = require("wpf-assistant.backup")
  local build_manager = require("wpf-assistant.build_manager")

  local actions = {
    { "概览：当前项目设置", M.overview },
    { "新建项目向导（WpfWizard）", wpf.new_project_wizard },
    { "构建预设（WpfBuildPreset）", presets.menu },
    { "运行配置（WpfProfiles）", presets.profiles_menu },
    { "用活动预设构建", presets.apply_build },
    { "用活动配置运行", presets.apply_run },
    { "选择 .NET SDK 并写入 global.json（WpfSelectSdk）", sdk.select },
    { "备份工程文件（WpfBackup）", backup.create },
    { "查看工程备份", backup.report },
    { "项目脚本（WpfScripts）", wpf.scripts_menu },
    { "停止项目脚本（WpfScriptsStop）", wpf.scripts_stop },
    { "项目脚本状态（WpfScriptsStatus）", wpf.scripts_status },
    { "用户模板目录（WpfTemplatesOpenCustomDir）", wpf.templates_open_custom_dir },
    { "重载用户模板（WpfTemplatesReload）", wpf.templates_reload },
    { "依赖诊断（WpfPackageDoctor）", wpf.package_doctor },
    { "同步还原依赖（WpfPackageSync）", wpf.package_sync },
    { "切换构建目标（sln/csproj）", build_manager.select_target },
    { "切换 Debug/Release", build_manager.select_configuration },
    { "重置本项目偏好…", M.reset_prefs },
  }
  local labels = {}
  for _, action in ipairs(actions) do
    labels[#labels + 1] = action[1]
  end
  vim.ui.select(labels, { prompt = "项目设置：" }, function(_, index)
    if index then
      require("wpf-assistant.async").wrap(actions[index][2])()
    end
  end)
end

return M
