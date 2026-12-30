-- WPF Assistant - 指南与速查（WpfGuide / WpfReference）
-- WpfGuide：从建项目到发布的工作流指南；WpfReference：既有命令/键位速查，
-- 并汇总事件/Command 检查、设计器 XAML、调试菜单等入口。
-- 键位占位一律用单个 %s 填 p(key)（key 只出现在参数里，避免出现 wbb 之类重复后缀）。

local M = {}

local function main()
  return require("wpf-assistant")
end

local function key_fmt(prefix)
  return function(key)
    return ("%s%s"):format(prefix, key)
  end
end

--- WpfGuide：工作流指南（只读缓冲区；返回缓冲区号）
function M.guide()
  local ui = require("wpf-assistant.ui")
  local prefix = require("wpf-assistant.config").get_value("keymaps.prefix", "<leader>w")
  local p = key_fmt(prefix)
  local lines = {
    "# WPF Assistant 工作流指南",
    "",
    ("键位前缀 `%s`（compact 预设）；所有功能也都有 `:Wpf*` 命令。"):format(prefix),
    "",
    "## 1. 建项目",
    "",
    "- `:WpfWizard` 项目创建向导（模板/目录/布局/解决方案/测试/SDK/预设一体）",
    ("- 或 `%s` 普通新建 / `:WpfNewProject [name] [template]`；`:WpfOpenProject` 打开已有工程"):format(p("p")),
    "",
    "## 2. 项目设置（`:WpfSettings` / " .. ("`%s`）"):format(p("g")) .. "",
    "",
    "- 构建预设 `:WpfBuildPreset [name]`：命名配置+目标+附加参数+环境变量，持久化按项目保存",
    "- 运行配置 `:WpfProfiles [name]`：程序参数+环境变量，按名称应用到受管运行",
    "- SDK 钉版 `:WpfSelectSdk`：写入 global.json，保留其它字段",
    "- 备份 `:WpfBackup`：csproj/sln/slnx/global.json 时间戳快照，只增不改",
    "",
    "## 3. 写 XAML / 控件",
    "",
    ("- `%s` 新建 XAML（可用用户文本模板），`%s` 新建 C# 类，`%s` 生成 code-behind"):format(p("u"), p("c"), p("f")),
    ("- `%s` 插入控件向导，`%s` 控件管理器，`%s` 控件属性，`%s` / `%s` 设计器"):format(p("i"), p("I"), p("v"), p("D"), p("e")),
    "",
    "## 4. 绑定 / 事件",
    "",
    ("- `%s` 控件绑定（Command/事件），`%s` 事件管理器，`%s` 跳转处理函数，`%s` 反向定位控件"):format(p("s"), p("S"), p("j"), p("J")),
    "- `:WpfCheckEvents` 检查绑定完整性；`:WpfDisconnect` 解绑",
    "",
    "## 5. 构建 / 运行 / 调试",
    "",
    ("- `%s` 构建，`%s` 运行启动项目，`%s` 输出，`%s` dotnet watch，`%s` 切换 Debug/Release")
      :format(p("b"), p("r"), p("l"), p("w"), p("m")),
    "- 命名运行配置只有经 `:WpfProfiles [name]`（或设置菜单“用配置运行”）才会带上参数/环境变量；`" .. p("r") .. "` 是普通受管运行",
    ("- `%s` 调试启动，`%s` 附加进程；`:WpfDebugStatus` / `:WpfDebugSetup`"):format(p("db"), p("da")),
    "",
    "## 6. 依赖 / 文档 / 脚本",
    "",
    ("- `%s` 添加包，`%s` NuGet 菜单；`:WpfPackageDoctor` 依赖诊断，`:WpfPackageSync` 还原同步"):format(p("ta"), p("td")),
    ("- `%s` 离线文档，`%s` 帮助；`:WpfGuide` 本指南，`:WpfReference` 命令速查"):format(p("h"), p("H")),
    "- `:WpfScripts` 项目脚本（显式确认后执行；`:WpfScriptsStop`/`:WpfScriptsStatus`）",
    "- `:WpfTemplatesOpenCustomDir` 用户文本模板目录；`:WpfTemplatesReload` 重载",
    "",
    "## 安全边界",
    "",
    "- 所有构建/包/脚本命令走 argv 数组直接交给 jobstart，不经过 shell。",
    "- 脚本执行需逐次显式确认，有超时上限，退出 Neovim 自动清理进程树。",
    "- 用户模板只做纯文本替换，模板内容不会被解释或执行。",
  }
  return ui.scratch("WpfAssistant://guide", lines)
end

--- WpfReference：命令/键位速查 + 专项入口汇总（返回缓冲区号）
function M.reference()
  local ui = require("wpf-assistant.ui")
  local wpf = main()
  local config = require("wpf-assistant.config")
  local prefix = config.get_value("keymaps.prefix", "<leader>w")
  local preset = config.get_value("keymaps.preset", "compact")
  local lines = {
    "# WPF Assistant 命令与特性速查",
    "",
    ("键位预设：`%s`（完整键位见 `:WpfHelp`）；本页聚焦命令与专项入口。"):format(preset),
    "",
    "## 事件 / Command 检查",
    "",
    ("- `:WpfEvents`（`%s`）事件管理器：列出当前视图全部绑定"):format(key_fmt(prefix)("S")),
    "- `:WpfCheckEvents` 检查处理函数缺失；`:WpfDisconnect` 解除光标处绑定",
    ("- `:WpfJumpToHandler`（`%s`）XAML 绑定 → 处理函数；`:WpfLocateControl`（`%s`）反向定位控件")
      :format(key_fmt(prefix)("j"), key_fmt(prefix)("J")),
    ("- `:WpfConnect [控件]`（`%s`）绑定助手（MVVM Command / code-behind 事件）"):format(key_fmt(prefix)("s")),
    "",
    "## 设计器 / XAML",
    "",
    ("- `:WpfEditXaml`（`%s`）设计器打开当前 XAML / 选择项目 XAML"):format(key_fmt(prefix)("e")),
    "- `:WpfDesigner [file]` 独立设计器；`:WpfHotReload` 运行时热重载；`:WpfToolsStop` 停止",
    ("- `:WpfSwitch`（`%s`，XAML/code-behind 局部键）XAML ↔ code-behind ↔ ViewModel 切换"):format(key_fmt(prefix)("gv")),
    ("- `:WpfNewXaml [kind] [name]`（`%s`）、`:WpfNewClass [Name]`（`%s`）")
      :format(key_fmt(prefix)("u"), key_fmt(prefix)("c")),
    ("- `:WpfInsertWidget`（`%s`）、`:WpfWidgets`（`%s`）、`:WpfWidgetProperties`（`%s`）")
      :format(key_fmt(prefix)("i"), key_fmt(prefix)("I"), key_fmt(prefix)("v")),
    "",
    "## 调试菜单",
    "",
    ("- `%s` 启动调试（`:WpfDebug`），`%s` 附加进程（`:WpfDebugAttach`）")
      :format(key_fmt(prefix)("db"), key_fmt(prefix)("da")),
    "- `:WpfDebugStatus` 调试状态；`:WpfDebugSetup` 注册适配器与启动配置",
    ("- 运行面板：`%s`（`:WpfOutput`）、`:WpfStop` / `:WpfRestart` / `:WpfRunStatus`"):format(key_fmt(prefix)("l")),
    "",
    "## 项目设置（Phase 1）",
    "",
    ("- `%s` / `:WpfSettings` 设置菜单；`:WpfWizard` 创建向导"):format(key_fmt(prefix)("g")),
    "- `:WpfBuildPreset [name]` / `:WpfProfiles [name]`；`:WpfSelectSdk`；`:WpfBackup`",
    "",
    "## 脚本 / 模板 / 依赖（Phase 2）",
    "",
    "- `:WpfScripts` 项目脚本（编辑/显式确认执行）；`:WpfScriptsStop` / `:WpfScriptsStatus`",
    "- `:WpfTemplatesOpenCustomDir` / `:WpfTemplatesReload` 用户文本模板",
    "- `:WpfPackageDoctor` 依赖诊断；`:WpfPackageSync` 同步还原",
    "",
    "## 命令总表",
    "",
  }
  vim.list_extend(lines, wpf.get_command_lines())
  return ui.scratch("WpfAssistant://reference", lines)
end

return M
