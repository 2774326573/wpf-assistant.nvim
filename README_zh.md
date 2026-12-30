# wpf-assistant.nvim

Neovim 的 .NET / WPF 项目助手，功能布局参考 [qt-assistant.nvim](https://github.com/2774326573/qt-assistant.nvim)：
项目管理、XAML 生成、设计器集成、构建/运行/发布、任务历史与环境诊断都在编辑器里完成。

## 功能

- **项目管理**：`dotnet new` 模板新建工程（WPF / MVVM / 类库 / 控制台 / xUnit），自动建解决方案并加入项目、可选测试工程、可选 `dotnet restore`；选择启动项目、把已有 `.csproj` 加入解决方案、查看工程信息
- **XAML 生成**：Window / UserControl / Page / ResourceDictionary / MVVM View 模板，自动推导根命名空间并生成 `xaml.cs` code-behind（View 还会生成 `ViewModel` 并挂 `DataContext`）
- **代码生成**：新建普通 C# 类（自动推导命名空间，老式 `.csproj` 自动登记）
- **设计器集成**：复用 `:XamlDesigner` 或通过 LeXtudio 后端拉起独立 `Demo.XamlDesigner.exe`；工具箱已支持 **9 大中文分类、搜索过滤、展开/收起、纯 WPF 矢量图标与自定义控件智能匹配**；选中 `.xaml` 后直接调用设计器（不强制在 Neovim 内打开缓冲区），选择列表顶部可选“直接打开空白设计器”。LeXtudio 后端已改为分批异步扫描托管 DLL、跳过框架/资源程序集，已有构建产物时跳过重复 `dotnet build`
- **控件插入与属性编辑**：`:WpfInsertWidget`（`<leader>wi`）为**分类双栏面板**（左栏 7 大分类 + `/` 搜索过滤 + 折叠，右栏属性草稿 + 枚举属性行内下拉 + `Grid` 行/列占用预览 + 实时 XAML 预览，已移除旧五步向导）；`:WpfWidgetProperties`（`<leader>wv`）对枚举属性使用下拉选择、非枚举属性保留手动输入；`:WpfWidgets`（`<leader>wI`）管理层级树、定位、重命名、移动、复制、删除与检查
- **构建管理**：restore / build（Debug / Release）/ build+run / run / watch / publish / test / pack / clean / format，全部在底部终端分栏异步执行，退出码以通知返回
- **目标与配置**：构建目标（`.sln`/`.slnx`/`.csproj`）与 Debug/Release 可按项目记忆；`publish` 的 RID、self-contained、输出目录可配置
- **任务历史**：每个项目根记录最近任务，选择后原样重跑
- **WpfDoctor**：一键汇总 dotnet SDK、XAML 设计器、netcoredbg、csharpier/xstyler、C# 语言服务器、工程状态与缺失项建议
- **调试（nvim-dap + netcoredbg）**：一键启动调试（用 `msbuild -getProperty:TargetPath` 解析真实输出路径，未构建时先构建再启动）、附加到运行中的进程、调试状态与适配器自查
- **C# 语言服务器**：探测 OmniSharp / csharp-ls / roslyn，报告已挂载客户端与 `obj/project.assets.json`（等价于 clangd 的 `compile_commands.json`）状态
- **文档生成**：从工程结构 + C# 源码注释（`/// <summary>` / Doxygen `@brief`）生成 Markdown（工程总览 / 模块 / 公共 API / NuGet 依赖清单）
- **NuGet 管理**：依赖清单（`dotnet list package --format json`，可含传递依赖）、添加 / 升级 / 移除包、生成依赖文档
- **非 SDK 工程适配**：SDK 风格工程靠通配符自动包含新文件；老式 `.csproj` 才会把新文件写进 `ItemGroup`

### Phase 1 —— 项目设置（Qt parity）

- **`WpfSettings`（`<leader>wg`）**：聚合的项目设置菜单——概览当前工程的构建目标/配置/预设/SDK 钉版/备份，以及下面所有动作
- **`WpfWizard`**：一体化创建向导——模板 → 项目名 → 目录 → `src`/`flat` 布局 → 解决方案 → xUnit 测试，创建后可选生成默认构建预设 + 运行配置，并把 SDK 钉版写进新工程的 `global.json`；任一步取消即中止
- **`WpfBuildPreset [name]` / `WpfProfiles [name]`**：按项目根持久化的命名构建预设（配置/目标类型/附加参数如 `-p:Platform=x64`/环境变量）与运行配置（程序参数/环境变量），支持创建/选择/编辑/删除与活动项。应用时经 `build_manager` 组装 **argv 数组直接交给 `jobstart`——不经过 shell**；含空格/空串的参数（`-p:X="a b"`、`"C:\Program Files\app.exe"`）在编辑表单里可无损往返
- **`WpfSelectSdk`**：列出 `dotnet --list-sdks` 并把所选版本写入工程根 `global.json` 的 `sdk.version`；既有 `rollForward`/`allowPrerelease` 与其它顶层字段全部保留，解析失败时不覆盖，写入走临时文件原子替换
- **`WpfBackup`**：把 `*.csproj`/`*.sln`/`*.slnx`/`global.json` 复制到 `<root>/.wpf-backup/<YYYYMMDD-HHMMSS>[-n]/`（保留相对目录）。**只增不改**：同一秒自动加序号保证唯一，源文件不移动不删除，全部复制失败会回滚空目录，`.wpf-backup/` 已从项目扫描/发现中排除

### Phase 2 —— 模板 / 脚本 / 依赖健康（Qt parity 收尾）

- **用户文本模板**：`:WpfTemplatesOpenCustomDir` 打开模板目录（项目内 `.wpf-templates/` 优先，否则全局 `stdpath("data")/wpf-assistant/templates`，空目录自动写占位符说明 README）；`:WpfTemplatesReload` 重载。文件按 `<kind>.<扩展名>` 命名（`window.xaml`、`usercontrol.xaml`、`page.xaml`、`resource_dictionary.xaml`、`view.xaml`、`class.cs`、`view_model.cs`），`:WpfNewXaml` / `:WpfNewClass`（及 MVVM ViewModel 生成）优先使用，内置模板始终兜底。替换为**纯文本字面量**：`{{CLASS}}`/`{{NAME}}`、`{{NAMESPACE}}`、`{{FILE_NAME}}`、`{{DATE}}`、`{{YEAR}}`，另有 `{{VIEW}}` 等附加变量；未知占位符原样保留。**模板内容不会被解释或执行。**
- **`WpfPackageDoctor`**：只读依赖诊断——逐个 `.csproj` 报告缺 `obj/project.assets.json`（需还原）、`PackageReference` 在 `dotnet list package` 输出中未出现、旧式 `packages.config` / `nuget.config` 提示
- **`WpfPackageSync`**：对记忆的构建目标执行 `dotnet restore`（复用 `build_manager.restore`）
- **`WpfScripts` / `WpfScriptsStop` / `WpfScriptsStatus`**：发现项目脚本（默认 `ps1`/`cmd`/`bat`/`sh`/`py`，可用 `scripts.extensions` 配置），提供编辑/复制路径/状态；执行必须**逐次显式确认**（确认框展示完整命令），按扩展名组装 argv（PowerShell `-File`、`cmd /c`、`sh`、`python`）——无 shell 字符串，在受管终端分栏运行，带**硬超时**（`scripts.timeout`，默认 300 秒）。停止/超时/退出 Neovim（`VimLeavePre`）都会清理整个进程树（Windows `taskkill /T /F`）。绝不自动执行，同一时间只允许一个脚本
- **`WpfGuide` / `WpfReference`**：工作流指南与命令/特性速查，并汇总事件/Command 检查（`:WpfEvents`、`:WpfCheckEvents` 等）、设计器/XAML 入口与调试菜单快捷键

## 依赖

| 依赖 | 必需 | 说明 |
| --- | --- | --- |
| Neovim | ✅ | 0.10 及以上 |
| .NET SDK | ✅ | `dotnet` 在 PATH 中（本项目在 10.0.401 上验证） |
| XAML 设计器 | 可选 | 例如 WpfDesigner / Kaxaml；缺失时用 `<leader>ww`（dotnet watch）热重载预览 |
| nvim-dap + netcoredbg | 可选 | 调试用（LazyVim 的 `lang.dotnet` extra 已含 nvim-dap，netcoredbg 可用 mason 安装） |
| OmniSharp / csharp-ls | 可选 | C# LSP；LazyVim 的 `lang.dotnet` extra 已包含 OmniSharp 配置 |
| csharpier / xstyler | 可选 | C# / XAML 格式化；`:WpfDoctor` 会报告 |

## 安装

```lua
-- lua/plugins/wpf-assistant.lua
return {
  {
    "2774326573/wpf-assistant.nvim",
    lazy = false,
    config = function()
      require("wpf-assistant").setup({
        designer = { path = "D:/install/WpfDesigner/build-out/Demo.XamlDesigner.exe" },
      })
    end,
  },
}
```

作为本地开发副本使用（单一副本，改完立刻生效，不会再和 lazy 的克隆版本不同步）：

```lua
return {
  {
    dir = vim.fn.stdpath("config") .. "/local-plugins/wpf-assistant.nvim",
    name = "wpf-assistant.nvim",
    lazy = false,
    config = function()
      require("wpf-assistant").setup({})
    end,
  },
}
```

## 配置

```lua
require("wpf-assistant").setup({
  designer = {
    -- 也可以用 vim.g.wpf_designer_exe / vim.g.xaml_designer_exe 覆盖（优先级更高）
    path = nil,
    extra_paths = {
      "D:/install/WpfDesigner/build-out/Demo.XamlDesigner.exe",
      "D:/install/WpfDesigner/XamlDesigner/bin/Release/net9.0-windows/Demo.XamlDesigner.exe",
    },
    candidates = { "kaxaml", "xamlpadx", "xamlpad", "xaml-designer" },
  },
  dotnet = {
    exe = "dotnet",
    configuration = "Debug",
    default_template = "wpf_app",   -- 交互式新建项目时的默认模板
    solution_format = "sln",        -- sln（兼容性最好）| slnx（.NET 9+ 默认）
  },
  -- 新建文件时优先使用的目录（存在才用；否则放到当前文件所在目录或工程目录）
  directories = {
    views = "Views",
    viewmodels = "ViewModels",
    models = "Models",
    services = "Services",
    controls = "Controls",
    dialogs = "Dialogs",
    resources = "Resources",
  },
  namespace_fallback = "App",       -- 无法从 .csproj 读取 RootNamespace 时的兜底
  new_file = {
    register_in_project = true,     -- 仅非 SDK 风格工程会写回 .csproj
    open_designer = false,          -- 新建 XAML 后是否立刻用设计器打开
  },
  build = {
    target_mode = "auto",           -- auto | solution | project | prompt
    publish = { runtime = "win-x64", self_contained = false, output = "build/publish" },
    terminal = { height = 15 },
  },
  history = { limit = 20 },
  -- 调试（nvim-dap + netcoredbg）
  debug = {
    enabled = true,
    adapter_path = nil,        -- 默认自动探测 netcoredbg
    program = nil,             -- 覆盖启动程序，支持 ${configuration} / ${projectDir}
    project = nil,             -- 覆盖启动项目，默认用启动项目
    args = {},
    env = {},
    stop_at_entry = false,
    just_my_code = true,
    console = "internalConsole", -- internalConsole | integratedTerminal | externalTerminal
    build_before_debug = true,   -- 未构建时先构建再启动
  },
  -- C# 语言服务器
  lsp = {
    restore_before = false,                          -- 缺 obj/project.assets.json 时是否自动 restore
    servers = { "omnisharp", "roslyn_ls", "csharp_ls" }, -- 状态报告关注的服务器
  },
  -- 文档生成
  documentation = {
    enabled = true,
    output_dir = "docs",
    default_type = "project_doc",
  },
  packages = {
    include_transitive = false, -- 依赖清单是否默认带传递依赖
  },
  -- 用户文本模板（WpfTemplatesOpenCustomDir / WpfTemplatesReload；纯文本占位符替换，不执行模板）
  templates = {
    custom_dir = nil,             -- 默认 stdpath("data")/wpf-assistant/templates
    project_dirname = ".wpf-templates", -- 项目内模板目录，优先于全局目录
  },
  -- 项目脚本（WpfScripts；仅显式确认后执行，无 shell，超时强停并清理进程树）
  scripts = {
    timeout = 300,                                   -- 秒；到点强制停止
    extensions = { "ps1", "cmd", "bat", "sh", "py" },
  },
  enable_default_keymaps = true,
  keymaps = { prefix = "<leader>w", preset = "compact" }, -- compact | full | minimal
})
```

`target_mode = "auto"` 的解析顺序：按项目记录过的构建目标 → 解决方案 → 启动项目。

## 键位

前缀默认 `<leader>w`，可用 `keymaps.prefix` 整体挪走。注意 compact 预设的调试分组 `<leader>wd`
与 LazyVim 的"删除窗口"（`<leader>wd`）共用前缀：按 `wd` 后稍作等待（`timeoutlen`）会弹出调试子菜单，
紧接着按 `b`/`a` 则直达调试动作；介意等待可用 `preset = "full"` 或把前缀整体挪走。

### compact（默认，Qt 风格）

高频操作直达，其余功能统一收进 `<leader>wa` 主菜单和 `:Wpf*` 命令，对齐 qt-assistant 的习惯：

| 键位 | 动作 |
| --- | --- |
| `<leader>wa` | WPF 主菜单 |
| `<leader>wg` | 项目设置菜单（预设/运行配置/SDK/备份/向导） |
| `<leader>wp` | 新建项目 |
| `<leader>wo` | 打开项目 |
| `<leader>wb` | 构建（Debug） |
| `<leader>wr` | 运行启动项目（受管输出面板） |
| `<leader>wl` | 查看 WPF 运行输出（隐藏不杀 GUI） |
| `<leader>ww` | 热重载（dotnet watch） |
| `<leader>wD` / `<leader>wx` | XAML 设计器（对齐 Qt `<leader>QD`，保留 `wx` 兼容） |
| `<leader>we` | 编辑当前 / 选择项目 XAML |
| `<leader>ws` | 控件绑定助手（MVVM Command / Code-behind 事件） |
| `<leader>wu` | 新建 XAML 文件 |
| `<leader>wc` | 新建 C# 类 |
| `<leader>wf` | 从 XAML 生成代码 |
| `<leader>wh` | 离线 WPF/.NET API 文档（`<cword>`） |
| `<leader>wH` | 帮助与命令速查 |
| `<leader>wdb` | 启动调试（必要时先构建） |
| `<leader>wda` | 附加到运行中的进程 |
| `<leader>wta` / `wtl` / `wtr` / `wtu` / `wtd` | NuGet 添加 / 列表 / 移除 / 升级 / 菜单 |
| `.xaml` 下 `<leader>gc` / `<leader>gv` | 生成 code-behind / 切换关联文件（不遮盖 `<leader>gd` Git Diff） |
| `.cs` 下 `<leader>gu` / `<leader>gv` | 跳回对应 XAML / 切换 XAML↔Code-behind↔ViewModel |

> `<leader>wd` 是调试分组，设计器刻意保留在 `<leader>wx`，避免 `wd` 与 `wdb`/`wda` 的前缀等待。
> 与旧版相比 `wp`/`wc`/`wf` 的用途有变化（原发布/clean/format 保留在主菜单和 `:WpfPublish`、`:WpfClean`、`:WpfFormat`）。
> 断点/单步等仍用 nvim-dap 的默认键位（`<leader>db`、`<leader>dc` 等）。

### full / minimal（可选）

`keymaps.preset = "full"` 保留原有 32 键完整集合：

| 键位 | 动作 | | 键位 | 动作 |
| --- | --- | --- | --- | --- |
| `<leader>wa` | 主菜单 | | `<leader>wN` | 新建 .NET/WPF 项目 |
| `<leader>wb` | Debug 构建 | | `<leader>wn` | 新建 XAML 文件 |
| `<leader>wB` | Release 构建 | | `<leader>wg` | 生成 code-behind |
| `<leader>wA` | 构建并运行 | | `<leader>wG` | 生成 ViewModel |
| `<leader>wr` | 运行启动项目 | | `<leader>wS` | 选择启动项目 |
| `<leader>ww` | dotnet watch | | `<leader>wU` | 把项目加入解决方案 |
| `<leader>wp` | 发布 win-x64 | | `<leader>wi` | 工程信息 |
| `<leader>wR` | dotnet restore | | `<leader>wo` | 选择项目文件 |
| `<leader>wT` | dotnet test | | `<leader>wK` | 选择构建目标 |
| `<leader>wP` | dotnet pack | | `<leader>wC` | 切换 Debug/Release |
| `<leader>wf` | dotnet format | | `<leader>wx` | 用设计器打开当前 XAML |
| `<leader>wc` | dotnet clean | | `<leader>wD` | 环境诊断（WpfDoctor） |
| `<leader>wh` | 帮助 | | `<leader>wH` | 最近任务（可重跑） |
| `<leader>wX` | 启动调试 | | `<leader>wY` | 附加到进程 |
| `<leader>wZ` | 调试状态 / 环境准备 | | `<leader>wL` | C# LSP 状态 |
| `<leader>wF` | 生成文档 | | `<leader>wQ` | NuGet 包管理 |

> full 预设的调试键位刻意用大写，避免和 LazyVim 的窗口组冲突。

`keymaps.preset = "minimal"` 时只保留 `a h b B r w x f c p o` 这一组（与旧版插件一致）。
`<leader>wh` 帮助里展示的键位表跟随当前预设，命令速查另见 `<leader>wH` 或 `:WpfCommands`。

## 命令

| 命令 | 说明 |
| --- | --- |
| `:WpfAssistant` | 主菜单 |
| `:WpfNewProject [name] [template]` | 新建项目（模板：`wpf_app` `mvvm` `classlib` `console` `xunit`） |
| `:WpfOpenProject [path]` | 打开解决方案/项目文件（无参数则选择） |
| `:WpfSelectProject` / `:WpfAddProject` | 选择启动项目 / 把 .csproj 加入解决方案 |
| `:WpfInfo` | 工程信息（解决方案、项目、目标框架、XAML 数量） |
| `:WpfNewXaml [kind] [name]` | 新建 XAML（`window` `usercontrol` `page` `resource_dictionary` `view`） |
| `:WpfNewClass [Name]` | 新建 C# 类 |
| `:WpfGenerateClass` / `:WpfGenerateView` | 为当前 XAML 生成 code-behind / ViewModel |
| `:WpfInsertWidget` / `:WpfWidgets` / `:WpfWidgetProperties` | 分类双栏插入面板（枚举下拉 + `Grid` 预览） / 控件管理器 / 属性编辑 |
| `:WpfDesigner [project.csproj]` / `:WpfHotReload [project.csproj]` | 用独立设计器打开当前 XAML / 启动运行时 XAML 热重载 |
| `:WpfEditXaml` / `:WpfSwitch` | 编辑/选择 XAML · 在 XAML / Code-behind / ViewModel 间切换 |
| `:WpfConnect [控件]` | 控件绑定助手（MVVM Command / Code-behind 事件） |
| `:WpfBuild [configuration]` `:WpfBuildRelease` `:WpfBuildRun` | 构建 / Release 构建 / 构建后运行 |
| `:WpfRun` / `:WpfOutput` / `:WpfStop` / `:WpfRestart` / `:WpfRunStatus` | 受管运行 / 查看输出 / 停止 / 重启 / 运行状态 |
| `:WpfWatch` / `:WpfToolsStop` | dotnet watch / 停止设计器与热重载会话 |
| `:WpfDocs [keyword]` / `:WpfDocsRebuild` | 离线 .NET/WPF/NuGet API 文档查询 / 重建索引 |
| `:WpfPublish` | 发布（RID/自包含/输出目录见 `build.publish`） |
| `:WpfRestore` `:WpfTest` `:WpfPack` `:WpfClean` `:WpfFormat` | 对应的 dotnet 子命令 |
| `:WpfTarget` `:WpfConfiguration` | 选择构建目标 / Debug-Release |
| `:WpfTasks` | 最近任务（回车重跑） |
| `:WpfDebug` / `:WpfDebugAttach` | 启动调试（必要时先构建）/ 附加到运行中的进程 |
| `:WpfDebugStatus` / `:WpfDebugSetup` | 调试状态 / 注册适配器与启动配置并自查 |
| `:WpfLsp` / `:WpfLspRestore` | C# 语言服务器状态 / `dotnet restore`（生成 `obj/project.assets.json`） |
| `:WpfGenerateDoc [type] [output]` | 生成文档（`project_doc` `module_doc` `api_doc` `packages_doc`） |
| `:WpfListPackages` / `:WpfAddPackage [pkg] [ver]` | 依赖清单 / 添加包 |
| `:WpfUpdatePackage [pkg]` / `:WpfRemovePackage [pkg]` | 升级到最新 / 移除包 |
| `:WpfNuGet` | NuGet 包管理菜单 |
| `:WpfDoctor` | 环境诊断 |
| `:WpfSettings` / `:WpfWizard` | 项目设置菜单 / 项目创建向导（Phase 1） |
| `:WpfBuildPreset [name]` / `:WpfProfiles [name]` | 应用/管理命名构建预设 / 运行配置（缺省弹菜单） |
| `:WpfSelectSdk` / `:WpfBackup` | SDK 钉版写入 global.json（保留其它字段）/ 工程文件时间戳备份 |
| `:WpfGuide` / `:WpfReference` | 工作流指南 / 命令与特性速查 |
| `:WpfTemplatesOpenCustomDir` / `:WpfTemplatesReload` | 打开用户文本模板目录 / 重载（纯文本占位符，不执行模板） |
| `:WpfScripts` / `:WpfScriptsStop` / `:WpfScriptsStatus` | 项目脚本列出-编辑-确认执行 / 停止（清理进程树）/ 状态 |
| `:WpfPackageDoctor` / `:WpfPackageSync` | 依赖健康诊断（只读）/ 同步还原依赖（dotnet restore） |
| `:WpfHelp` | 帮助（键位 + 说明） |
| `:WpfCommands` | 命令速查 |

## 典型流程

```vim
" 1. 新建 MVVM 工程（含解决方案，可选测试工程）
:WpfNewProject DemoApp mvvm

" 2. 新建视图（生成 MainView.xaml + MainView.xaml.cs + MainViewModel.cs，并挂 DataContext）
:WpfNewXaml view MainView

" 3. 新建对话框窗口
:WpfNewXaml window SettingsWindow

" 4. 构建 → 运行 → 保存即热重载
:WpfBuild
:WpfRun
:WpfWatch

" 5. 发布 win-x64
:WpfPublish

" 6. 调试：先构建并启动（自动解析真实输出路径），或附加到已运行的进程
:WpfDebug
:WpfDebugAttach

" 7. 依赖与文档
:WpfListPackages
:WpfAddPackage CommunityToolkit.Mvvm 8.4.2
:WpfGenerateDoc api_doc

" 8. 环境自查
:WpfDoctor
```

## 安全模型与限制

- **不经 shell**：构建 / 包 / 脚本 / 运行类命令全部是 argv 数组直接交给 `jobstart`，用户输入不会拼进 shell 字符串
- **脚本绝不自动执行**：`:WpfScripts` 只列出文件；每次执行都要显式确认（确认框展示完整命令），带硬超时（`scripts.timeout`），停止/超时/退出 Neovim 都会先有界等待 `taskkill /T /F` 清理整个进程树、再 jobstop 兜底；PowerShell 不附加 `-ExecutionPolicy Bypass`；批处理路径含空格或 cmd 元字符时拒绝执行
- **模板是惰性文本**：占位符只做字面替换，模板内容不会被求值（无 Lua/Vimscript），未知占位符原样保留，内置模板始终兜底
- **`WpfSelectSdk` 只改 `sdk.version`**：`global.json` 其余字段保留，解析失败时不覆盖
- **`WpfBackup` 只增不改**：源文件与既有备份不移动、不覆盖、不删除；`.wpf-backup/` 已从扫描与项目发现中排除
- **`WpfPackageDoctor` 只读**；`:WpfPackageSync` 只对记忆的构建目标执行 `dotnet restore`
- 插件不下载任何东西；脚本/包功能依赖 `dotnet` / `powershell` / `python` 已在 PATH。旧式 `packages.config` 工程会被诊断标记，但 PackageReference 类命令可能不适用

## 调试说明

- 启动程序路径优先用 `dotnet msbuild <csproj> -getProperty:TargetPath -p:Configuration=<配置>` 解析，
  因此自定义 `OutputPath`（例如 VisionControl 的 `build/bin/VisionControl/debug`）也能自动命中；
  同目录存在 apphost `.exe` 时优先用它，否则用 `.dll`（netcoredbg 两者都能启动）
- 想固定路径时配 `debug.program`（支持 `${configuration}` / `${projectDir}`），
  或直接在项目 `.nvim.lua` 里往 `dap.configurations.cs` 追加自己的条目——本插件只增删自己那一条
- `<leader>wdb`（`:WpfDebug`）在产物不存在时会先构建（`:WpfBuild`）再 `dap.run()`；断点请在启动前打好

## 实现说明

- 模块划分：`config`（配置）、`system`（工具链探测/执行）、`core`（项目根、目标解析、终端任务）、
  `templates`（XAML/C#/csproj 模板）、`file_manager`（新建文件与登记）、`project_manager`（工程管理）、
  `build_manager`（dotnet 任务）、`designer`（设计器）、`debug`（nvim-dap + netcoredbg）、
  `lsp`（语言服务器与还原产物）、`docs`（文档生成）、`packages`（NuGet）、
  `history`（历史与偏好）、`ui`（选择器/菜单/报告）、`doctor`（诊断），
  以及 Phase 1/2 的 `presets`（构建预设/运行配置）、`sdk`、`backup`、`settings`、
  `custom_templates`（用户文本模板）、`scripts`（项目脚本）、`guide`（指南/速查）
- **扩展名匹配用函数谓词**：`vim.fs.find()` / `vim.fs.root()` 对字符串/表形式的 `names` 只做精确 basename
  匹配，`"*.csproj"` 这类通配符不会命中（见 `:help vim.fs.find`），所以插件统一用
  `function(name) return name:match("%.csproj$") end` 形式
- 项目根解析顺序：当前缓冲区向上找 `.sln/.slnx` → 最近的 `.csproj` → 当前工作目录；
  任务终端缓冲区会记住启动时的根目录，避免在终端里再按快捷键时解析错
- 解决方案解析同时支持经典 `.sln`（`Project(...) = ...` 行）与 `.slnx`（`<Project Path="..." />`）
- 遍历工程时会跳过 `.git`、`.vs`、`bin`、`obj`、`node_modules` 等目录

## 常见问题

- **提示"项目中没有找到 .xaml"**：确认 nvim 的当前文件在工程内（项目根解析依赖当前缓冲区），
  或先 `:WpfSelectProject`/`:WpfOpenProject` 指定工程；`:WpfDoctor` 会打印解析到的项目根与 XAML 数量
- **没有设计器**：`designer.path` / `vim.g.wpf_designer_exe` 指定路径，或用 `<leader>ww` 热重载预览
- **键位被 LazyVim 窗口组占用**：`keymaps.prefix = "<leader>W"` 之类整体挪走，或用 `preset = "minimal"`
- **调试启动后立刻退出**：用 `:WpfDebugStatus` 看"启动程序"是否为已构建产物；
  WPF 应用若在 `App` 构造前抛异常会静默退出，先在终端 `:WpfRun` 跑一次确认
- **OmniSharp 不解析工程**：多为未还原（缺 `obj/project.assets.json`）——`:WpfRestore` 还原，
  再用 `:WpfLsp` 确认状态；也可同时装 `roslyn_ls`（`dotnet tool install -g roslyn-language-server`）

## 界面截图

### 独立 XAML 设计器（分类 + 搜索 + 矢量图标）
![Xaml Designer Toolbox](docs/images/xaml-designer-toolbox.png)

### Neovim 双栏控件插入面板（`:WpfInsertWidget`）
![WPF Insert Panel](docs/images/nvim-wpf-insert-panel.png)

### Neovim 控件管理器（`:WpfWidgets`）
![WPF Widgets Manager](docs/images/nvim-wpf-widgets.png)

## 测试与验证

在插件目录下运行：

```powershell
nvim --headless -n -i NONE -u tests/minimal_init.lua -c "lua dofile('tests/run.lua')"
nvim --headless -u NONE -i NONE -n -l scripts/qt_parity_test.lua
nvim --headless -u NONE -i NONE -n -l scripts/environment_test.lua
nvim --headless -u NONE -i NONE -n -l scripts/phase1_settings_test.lua
nvim --headless -u NONE -i NONE -n -l scripts/phase2_test.lua
```

`phase1_settings_test.lua` 与 `phase2_test.lua` 为全桩测试（不执行 dotnet/shell/脚本），
覆盖 Phase 1/2：预设/运行配置 CRUD 与 argv/env 直通、`global.json` 字段保留、只增备份、
用户模板字面替换与内置兜底、脚本发现/argv/停止（`taskkill /T /F` 进程树清理）、
依赖诊断对照与指南/速查缓冲区。

最近一次验证结果（2026-12-21）：
- `tests/run.lua`：**14 passed, 0 failed**（含 `property_dropdown`、`widget_panel`、`designer.select`、`lextudio._should_skip_dll`）
- `scripts/qt_parity_test.lua`：**WPF Qt-parity tests passed**
- `scripts/environment_test.lua`：**WPF environment checks passed**

## 许可证

MIT

## 独立环境适配

插件不需要 LazyVim 或宿主的 setup-env.ps1。打开 C#、XAML、项目、解决方案或 global.json 时会延迟 400 毫秒进行只读检查。同一目录在一分钟内复用检测状态。也可在 setup 中传入 `environment = { auto_check = false, offline = true, default_sdk = 10 }`。默认开启检查，`NVIM_OFFLINE=1` 禁止插件安装。

| 命令 | 用途 |
| --- | --- |
| `:WpfDoctor` | 诊断项目和工具链，保留原有诊断内容及快捷键 |
| `:WpfSetup` | 在 Windows 安装缺失项并复检 |
| `:WpfRepair` | 复查调试器和 CSharpier，尝试恢复损坏的 SDK 或工具 |
| `:WpfSdkList` | 列出本机 SDK 和项目实际选中的版本 |
| `:WpfSdkInstall 8` 或 `:WpfSdkInstall 8.0.401` | 只安装指定 SDK，完整版本需在 winget 源中可用 |
| `:WpfEnvStatus` | 查看阶段、PID、耗时或上次结果 |
| `:WpfSetupStop` | 停止环境任务，已完成的系统安装不会回滚 |

在 Windows 上使用 winget 安装 SDK 和 Windows Desktop Runtime，使用 dotnet 全局工具安装 CSharpier、XamlStyler.Console。安装 netcoredbg 与 roslyn-language-server 时需要可用的 mason.nvim，也可自行安装到 PATH。调试界面仍需 nvim-dap。设计器属于可选组件。没有系统权限、包源缺少版本或安装失败时请查看状态报告。

探测进程只读取项目元数据，在对应目录调用 dotnet --version 判断 global.json 的实际选择。每个解决方案最多检查 256 个 C# 项目，单文件上限 2 MiB。条件表达式、旧 .NET Framework 和动态导入需要人工核对。不会修改项目文件。单个安装步骤最多 10 分钟，总计最多 30 分钟。退出 Neovim 时请求停止任务。

在插件目录运行 `nvim -u NONE -i NONE -n -l scripts/environment_test.lua` 测试探测和模拟安装。
