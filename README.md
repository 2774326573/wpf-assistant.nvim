# wpf-assistant.nvim

Neovim assistant for .NET / WPF projects. Feature layout follows
[qt-assistant.nvim](https://github.com/2774326573/qt-assistant.nvim): project management,
XAML scaffolding, designer integration, build/run/publish, task history and environment
diagnostics — all without leaving the editor.

中文文档见 [README_zh.md](README_zh.md)。

## Environment management

Opening a project schedules a read-only check. Use `:WpfDoctor` for the report and `:WpfSetup` or `:WpfRepair` to install or repair dependencies on Windows. Use `:WpfSdkList` and `:WpfSdkInstall 8.0.401` for SDK selection. Track progress with `:WpfEnvStatus` and cancel with `:WpfSetupStop`. Set `NVIM_OFFLINE=1` to disable installation.

No host configuration is required. Windows provisioning uses winget, dotnet global tools and mason.nvim for netcoredbg and roslyn-language-server. The debugger UI requires nvim-dap. The CLI resolves global.json in the project directory. Check conditional targets and legacy .NET Framework projects manually. An unavailable pinned SDK is reported without rewriting global.json.

## Features

- **Projects** — create .NET/WPF projects from `dotnet new` templates (`wpf_app`, `mvvm`,
  `classlib`, `console`, `xunit`), optionally with a solution and an xUnit test project; pick
  the startup project, add an existing `.csproj` to the solution, inspect project info.
- **XAML scaffolding** — Window / UserControl / Page / ResourceDictionary / MVVM View
  templates. Namespaces are derived from the project's `RootNamespace` and folder layout;
  a matching `xaml.cs` code-behind is generated (MVVM views also get a `ViewModel` wired as
  `DataContext`).
- **Designer integration** — reuses `:XamlDesigner` or launches the standalone `Demo.XamlDesigner.exe` via the LeXtudio backend. The customized toolbox provides **9 collapsible categories, live search, expand/collapse all, crisp WPF vector icons with smart custom-control matching, and single-line ellipsis**. Selecting a `.xaml` file opens it directly in the designer without forcing a Neovim buffer open, with a top option to launch a blank designer. The LeXtudio backend scans managed DLLs asynchronously in batches, skips framework/resource assemblies, and skips redundant `dotnet build` when `TargetPath` already exists.
- **Widget panel & properties** — `:WpfInsertWidget` opens a **categorized dual-pane panel** (left: 7 categories + `/` filter + folding; right: draft attributes with inline enum dropdowns, `Grid` occupancy preview, and live XAML preview — replacing the legacy 5-step wizard). `:WpfWidgetProperties` uses dropdown pickers for enum attributes and manual input for others. `:WpfWidgets` provides the tree manager (locate, rename, move, copy, delete, check).
- **Build management** — restore / build (Debug & Release) / build+run / run / watch /
  publish / test / pack / clean / format, all async in a bottom terminal split with the exit
  code reported back.
- **Targets & configuration** — build target (`.sln`/`.slnx`/`.csproj`) and Debug/Release are
  remembered per project root; publish RID, self-contained flag and output dir are configurable.
- **Task history** — recent tasks per project root, re-runnable from a picker.
- **WpfDoctor** — one command reporting dotnet SDKs, XAML designer, netcoredbg,
  csharpier/xstyler, C# language servers, project state and hints for what is missing.
- **Debugging (nvim-dap + netcoredbg)** — one-key launch (the real output path is resolved with
  `msbuild -getProperty:TargetPath`, and the project is built first when needed), attach to a
  running process, plus a debug status/env self-check.
- **C# language servers** — detects OmniSharp / csharp-ls / roslyn, reports attached clients and
  the state of `obj/project.assets.json` (the .NET analogue of clangd's `compile_commands.json`).
- **Documentation** — Markdown generated from project structure and C# XML/Doxygen comments
  (project overview, modules, public API, NuGet dependencies).
- **NuGet** — dependency listing (`dotnet list package --format json`, transitive optional),
  add / update / remove packages, dependency document.
- **Legacy project support** — SDK-style projects pick up new files via globbing; classic
  `.csproj` files get explicit `ItemGroup` entries.

### Phase 1 — project settings (Qt parity)

- **`WpfSettings` (`<leader>wg`)** — one cohesive settings menu: overview of the current
  project's build target / configuration / presets / SDK pin / backups, plus every action below.
- **`WpfWizard`** — integrated creation: template → name → directory → `src`/`flat` layout →
  solution → xUnit tests → optionally create default build preset + run profile and pin an SDK
  into the new project's `global.json`.
- **`WpfBuildPreset [name]` / `WpfProfiles [name]`** — persistent, per-project named build
  presets (configuration, target kind, extra args like `-p:Platform=x64`, env vars) and run
  profiles (program args, env vars) with create/select/edit/delete and an active slot. Applying
  goes through `build_manager`, which assembles an **argv array handed straight to `jobstart`
  — no shell is involved**. Quoted args (`-p:X="a b"`, `"C:\Program Files\app.exe"`) and empty
  args round-trip losslessly in the edit forms.
- **`WpfSelectSdk`** — lists `dotnet --list-sdks` and pins the chosen version into the project
  root `global.json`; existing `rollForward` / `allowPrerelease` and any other top-level fields
  are preserved, an unparseable file is never overwritten, and the write is atomic
  (temp-file + rename).
- **`WpfBackup`** — copies `*.csproj` / `*.sln` / `*.slnx` / `global.json` to
  `<root>/.wpf-backup/<YYYYMMDD-HHMMSS>[-n]/`, preserving relative layout. Backups are
  **append-only**: a same-second backup gets a unique suffix, sources are never moved or
  deleted, a fully failed copy rolls back its empty directory, and the directory is excluded
  from all project scans/discovery. `WpfSettings` lists past backups; the copy-failure path is
  reported as a failure.

### Phase 2 — templates, scripts, dependency health (Qt parity)

- **User text templates** — `:WpfTemplatesOpenCustomDir` opens (and seeds with a README) the
  template directory — project-local `.wpf-templates/` wins over the global
  `stdpath("data")/wpf-assistant/templates`. `:WpfTemplatesReload` rescans. Files are named
  `<kind>.<ext>` (`window.xaml`, `usercontrol.xaml`, `page.xaml`, `resource_dictionary.xaml`,
  `view.xaml`, `class.cs`, `view_model.cs`) and are used by `:WpfNewXaml` / `:WpfNewClass`
  (and MVVM ViewModel generation) ahead of the built-ins, which always remain the fallback.
  Substitution is **literal text only** — `{{CLASS}}`/`{{NAME}}`, `{{NAMESPACE}}`,
  `{{FILE_NAME}}`, `{{DATE}}`, `{{YEAR}}` plus extra vars like `{{VIEW}}`; unknown placeholders
  stay untouched. **Template content is never interpreted or executed.**
- **`WpfPackageDoctor`** — read-only dependency report per `.csproj`: missing
  `obj/project.assets.json` (needs restore), `PackageReference`s that don't appear in
  `dotnet list package` output, legacy `packages.config` / `nuget.config` notes.
- **`WpfPackageSync`** — runs `dotnet restore` for the remembered build target via
  `build_manager.restore()`.
- **`WpfScripts` / `WpfScriptsStop` / `WpfScriptsStatus`** — discovers project scripts
  (`ps1`, `cmd`, `bat`, `sh`, `py` by default, `scripts.extensions` configurable), offers
  edit / copy-path / status, and executes **only after an explicit per-run confirmation**
  showing the full command. Execution builds an extension-specific argv (PowerShell `-File`
  without `-ExecutionPolicy Bypass`, `cmd /c` for space-free/metacharacter-free batch paths
  only, `sh`, `python`) — no shell string — runs in the managed terminal split with a
  **bounded timeout** (`scripts.timeout`, default 300 s). Stop and timeout termination wait
  (bounded) for `taskkill /T /F` to clean up the whole process tree before stopping the job, `VimLeavePre` cleans up on exit, and
  nothing is ever executed automatically. Only one script runs at a time.
- **`WpfGuide` / `WpfReference`** — workflow guide and a command/feature cheat sheet that also
  collects the event/Command checks (`:WpfEvents`, `:WpfCheckEvents`, …), designer/XAML entries
  and the debug menu shortcuts.

## Requirements

| Requirement | Needed | Notes |
| --- | --- | --- |
| Neovim | yes | 0.10+ |
| .NET SDK | yes | `dotnet` on `PATH` (verified with 10.0.401) |
| XAML designer | optional | e.g. WpfDesigner / Kaxaml; otherwise use `dotnet watch` hot reload |
| nvim-dap + netcoredbg | optional | debugging (LazyVim's `lang.dotnet` extra ships nvim-dap; install netcoredbg via mason) |
| OmniSharp / csharp-ls | optional | C# LSP; LazyVim's `lang.dotnet` extra already configures OmniSharp |
| csharpier / xstyler | optional | C# / XAML formatting; reported by `:WpfDoctor` |

## Installation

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

Or point at a local checkout so there is only one copy to maintain:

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

## Configuration

```lua
require("wpf-assistant").setup({
  designer = {
    path = nil, -- vim.g.wpf_designer_exe / vim.g.xaml_designer_exe take precedence
    extra_paths = {
      "D:/install/WpfDesigner/build-out/Demo.XamlDesigner.exe",
      "D:/install/WpfDesigner/XamlDesigner/bin/Release/net9.0-windows/Demo.XamlDesigner.exe",
    },
    candidates = { "kaxaml", "xamlpadx", "xamlpad", "xaml-designer" },
  },
  dotnet = {
    exe = "dotnet",
    configuration = "Debug",
    default_template = "wpf_app",
    solution_format = "sln", -- sln (most compatible) | slnx (.NET 9+ default)
  },
  directories = {
    views = "Views",
    viewmodels = "ViewModels",
    models = "Models",
    services = "Services",
    controls = "Controls",
    dialogs = "Dialogs",
    resources = "Resources",
  },
  namespace_fallback = "App",
  new_file = {
    register_in_project = true, -- only classic (non-SDK) .csproj are edited
    open_designer = false,
  },
  build = {
    target_mode = "auto", -- auto | solution | project | prompt
    publish = { runtime = "win-x64", self_contained = false, output = "build/publish" },
    terminal = { height = 15 },
  },
  history = { limit = 20 },
  debug = {
    enabled = true,
    adapter_path = nil, -- auto-detected netcoredbg
    program = nil, -- override the launch executable; ${configuration} / ${projectDir} supported
    project = nil, -- override the launched project
    args = {},
    env = {},
    stop_at_entry = false,
    just_my_code = true,
    console = "internalConsole", -- internalConsole | integratedTerminal | externalTerminal
    build_before_debug = true, -- build first when the output is missing
  },
  lsp = {
    restore_before = false,
    servers = { "omnisharp", "roslyn_ls", "csharp_ls" },
  },
  documentation = { enabled = true, output_dir = "docs", default_type = "project_doc" },
  packages = { include_transitive = false },
  templates = {
    custom_dir = nil, -- default stdpath("data")/wpf-assistant/templates
    project_dirname = ".wpf-templates", -- per-project override, wins over custom_dir
  },
  scripts = {
    timeout = 300, -- seconds; hard limit, the process tree is killed on expiry
    extensions = { "ps1", "cmd", "bat", "sh", "py" },
  },
  enable_default_keymaps = true,
  keymaps = { prefix = "<leader>w", preset = "compact" }, -- compact | full | minimal
})
```

With `target_mode = "auto"` the build target resolves as: remembered target → solution →
startup project.

## Keymaps

Default prefix is `<leader>w`; change `keymaps.prefix` to move the whole namespace.

### compact (default, Qt style)

High-frequency actions are direct; everything else lives in the `<leader>wa` main menu and
`:Wpf*` commands, mirroring the qt-assistant layout:

| Key | Action |
| --- | --- |
| `<leader>wa` | main menu |
| `<leader>wg` | project settings menu (presets / run profiles / SDK / backups / wizard) |
| `<leader>wp` | new project |
| `<leader>wo` | open project (recent history + async directory search + browse) |
| `<leader>wb` | build (Debug) |
| `<leader>wr` | run startup project (managed output split) |
| `<leader>wl` | show WPF run output (hiding never kills GUI app) |
| `<leader>ww` | hot reload (dotnet watch) |
| `<leader>wD` / `<leader>wx` | XAML designer (Qt-aligned `D` + legacy `x`) |
| `<leader>we` | edit current / pick project XAML |
| `<leader>ws` | control binding assistant (MVVM Command / Code-behind event) |
| `<leader>wu` | new XAML file |
| `<leader>wc` | new C# class |
| `<leader>wf` | generate code from XAML |
| `<leader>wh` | offline .NET / WPF / NuGet API docs (`<cword>`) |
| `<leader>wH` | help & command cheat sheet |
| `<leader>wdb` | start debugging (builds first if needed) |
| `<leader>wda` | attach to a running process |
| `<leader>wta` / `wtl` / `wtr` / `wtu` / `wtd` | NuGet add / list / remove / update / menu |
| `.xaml` `<leader>gc` / `<leader>gv` | generate code-behind / switch related files |
| `.cs` `<leader>gu` / `<leader>gv` | jump to XAML / switch XAML ↔ code-behind ↔ ViewModel |

> `<leader>wd` is the debug group; the designer deliberately stays on `<leader>wx` so `wd`
> does not add prefix latency to `wdb` / `wda`. Compared with older releases `wp` / `wc` /
> `wf` changed meaning (publish / clean / format remain in the main menu and
> `:WpfPublish` / `:WpfClean` / `:WpfFormat`). Breakpoints and stepping keep the default
> nvim-dap keys (`<leader>db`, `<leader>dc`, …).

### full / minimal (opt-in)

`keymaps.preset = "full"` keeps the original 32-key set:

| Key | Action | | Key | Action |
| --- | --- | --- | --- | --- |
| `<leader>wa` | main menu | | `<leader>wN` | new project |
| `<leader>wb` | Debug build | | `<leader>wn` | new XAML file |
| `<leader>wB` | Release build | | `<leader>wg` | generate code-behind |
| `<leader>wA` | build and run | | `<leader>wG` | generate ViewModel |
| `<leader>wr` | run startup project | | `<leader>wS` | select startup project |
| `<leader>ww` | dotnet watch | | `<leader>wU` | add project to solution |
| `<leader>wp` | publish win-x64 | | `<leader>wi` | project info |
| `<leader>wR` | dotnet restore | | `<leader>wo` | open project file |
| `<leader>wT` | dotnet test | | `<leader>wK` | select build target |
| `<leader>wP` | dotnet pack | | `<leader>wC` | switch Debug/Release |
| `<leader>wf` | dotnet format | | `<leader>wx` | open current XAML in designer |
| `<leader>wc` | dotnet clean | | `<leader>wD` | WpfDoctor |
| `<leader>wh` | help | | `<leader>wH` | recent tasks |
| `<leader>wX` | start debugging | | `<leader>wY` | attach to process |
| `<leader>wZ` | debug status / env setup | | `<leader>wL` | C# LSP status |
| `<leader>wF` | generate documentation | | `<leader>wQ` | NuGet package management |

> Debug keys in the full preset are deliberately uppercase so they do not clash with
> LazyVim's window group (`<leader>wd` delete window, `<leader>wm` zoom).

`keymaps.preset = "minimal"` keeps only `a h b B r w w x f c p o`, i.e. the original set.
The help window (`<leader>wh`) shows the keymap table for the active preset; the command
cheat sheet lives on `<leader>wH` / `:WpfCommands`.

## Commands

`:WpfAssistant`, `:WpfNewProject [name] [template]`, `:WpfOpenProject [path]`,
`:WpfSelectProject`, `:WpfAddProject`, `:WpfInfo`, `:WpfNewXaml [kind] [name]`,
`:WpfNewClass [Name]`, `:WpfGenerateClass`, `:WpfGenerateView`, `:WpfDesigner [project.csproj]`,
`:WpfHotReload [project.csproj]`, `:WpfToolsStop`, `:WpfEditXaml`, `:WpfSwitch`, `:WpfConnect [control]`,
`:WpfBuild [configuration]`, `:WpfBuildRelease`, `:WpfBuildRun`, `:WpfRun`, `:WpfOutput`,
`:WpfStop`, `:WpfRestart`, `:WpfRunStatus`, `:WpfWatch`, `:WpfDocs [keyword]`, `:WpfDocsRebuild`,
`:WpfPublish`, `:WpfRestore`, `:WpfTest`, `:WpfPack`, `:WpfClean`, `:WpfFormat`,
`:WpfTarget`, `:WpfConfiguration`, `:WpfTasks`, `:WpfDoctor`, `:WpfHelp`, `:WpfCommands`,
`:WpfDebug`, `:WpfDebugAttach`, `:WpfDebugStatus`, `:WpfDebugSetup`, `:WpfLsp`,
`:WpfLspRestore`, `:WpfGenerateDoc [type] [output]`, `:WpfListPackages`,
`:WpfAddPackage [package] [version]`, `:WpfUpdatePackage [package]`,
`:WpfRemovePackage [package]`, `:WpfNuGet`.

Phase 1 / Phase 2 additions: `:WpfSettings`, `:WpfWizard`, `:WpfBuildPreset [name]`,
`:WpfProfiles [name]`, `:WpfSelectSdk`, `:WpfBackup`, `:WpfGuide`, `:WpfReference`,
`:WpfTemplatesOpenCustomDir`, `:WpfTemplatesReload`, `:WpfScripts`, `:WpfScriptsStop`,
`:WpfScriptsStatus`, `:WpfPackageDoctor`, `:WpfPackageSync`.

## Typical workflow

```vim
:WpfNewProject DemoApp mvvm   " solution + MVVM scaffold + App.xaml -> Views/MainView.xaml
:WpfNewXaml view MainView     " MainView.xaml + .xaml.cs + MainViewModel.cs (DataContext wired)
:WpfNewXaml window SettingsWindow
:WpfBuild
:WpfRun
:WpfWatch                     " hot reload on save
:WpfPublish                   " win-x64
:WpfDebug                     " build if needed, then launch netcoredbg
:WpfDebugAttach               " attach to a running process
:WpfListPackages              " NuGet dependency report
:WpfGenerateDoc api_doc       " Markdown API docs from XML/Doxygen comments
:WpfDoctor                    " environment self-check
```

## Implementation notes

- Modules: `config`, `system`, `core`, `templates`, `file_manager`, `project_manager`,
  `build_manager`, `designer`, `debug`, `lsp`, `docs`, `packages`, `history`, `ui`, `doctor`,
  plus Phase 1/2: `presets` (build presets & run profiles), `sdk`, `backup`, `settings`,
  `custom_templates`, `scripts`, `guide`.
- Debugging resolves the launch executable with
  `dotnet msbuild <csproj> -getProperty:TargetPath -p:Configuration=<config>`, so custom
  `OutputPath` layouts work too; an apphost `.exe` next to the `.dll` wins, otherwise the
  `.dll` is used (netcoredbg accepts both). Only the plugin's own entry in
  `dap.configurations.cs` is replaced, user entries are kept.
- **Extension matching uses predicates**: `vim.fs.find()` / `vim.fs.root()` only match exact
  base names and explicitly do not support globs such as `"*.csproj"` for string/table
  `names` (see `:help vim.fs.find`), so the plugin always passes a function matcher.
- Project root resolution: nearest `.sln`/`.slnx` upward → nearest `.csproj` → cwd. Task
  terminal buffers remember the root they were started from.
- Solution parsing supports classic `.sln` lines and `.slnx` XML.
- Traversal skips `.git`, `.vs`, `bin`, `obj`, `node_modules`, etc.

## Screenshots

### Standalone XAML Designer (Categories, Search & Vector Icons)
![Xaml Designer Toolbox](docs/images/xaml-designer-toolbox.png)

### Neovim Dual-Pane Widget Panel (`:WpfInsertWidget`)
![WPF Insert Panel](docs/images/nvim-wpf-insert-panel.png)

### Neovim Widget Manager (`:WpfWidgets`)
![WPF Widgets Manager](docs/images/nvim-wpf-widgets.png)

## Security model & limitations

- **No shell** — build / package / script / run invocations are argv arrays handed straight to
  `jobstart`; user input never reaches a shell string.
- **Scripts never run automatically** — `:WpfScripts` only lists files; each execution requires
  an explicit confirmation showing the full command, runs under a hard timeout
  (`scripts.timeout`), and stop/timeout/Neovim-exit terminate the whole process tree.
- **Templates are inert text** — placeholders are substituted literally; template bodies are
  never evaluated (no Lua/Vimscript), unknown placeholders stay verbatim, and the built-in
  templates remain the fallback.
- **`WpfSelectSdk` is surgical** — only `sdk.version` in `global.json` changes; all other
  fields survive, and an unparseable file is never overwritten.
- **`WpfBackup` is append-only** — sources and earlier backups are never moved, overwritten or
  deleted; `.wpf-backup/` is excluded from scans and project discovery.
- **`WpfPackageDoctor` is read-only**; `WpfPackageSync` only runs `dotnet restore` for the
  remembered build target.
- The plugin downloads nothing; script/package features need `dotnet` / `powershell` / `python`
  already on PATH. Legacy `packages.config` projects are flagged by the doctor but the
  PackageReference commands may not apply to them.

## Testing

Run from the plugin directory:

```powershell
nvim --headless -n -i NONE -u tests/minimal_init.lua -c "lua dofile('tests/run.lua')"
nvim --headless -u NONE -i NONE -n -l scripts/qt_parity_test.lua
nvim --headless -u NONE -i NONE -n -l scripts/environment_test.lua
nvim --headless -u NONE -i NONE -n -l scripts/phase1_settings_test.lua
nvim --headless -u NONE -i NONE -n -l scripts/phase2_test.lua
```

`phase1_settings_test.lua` and `phase2_test.lua` are fully stubbed (no `dotnet`, no shell, no
script execution) and cover the Phase 1/2 surfaces: preset/profile CRUD + argv/env pass-through,
`global.json` field preservation, append-only backups, custom-template substitution and
built-in fallback, script discovery/argv/stop (process-tree cleanup via `taskkill /T /F`),
package doctor diffing, and the guide/reference buffers.

Latest verification (2026-12-21):
- `tests/run.lua`: **14 passed, 0 failed** (covers `property_dropdown`, `widget_panel`, `designer.select`, `lextudio._should_skip_dll`)
- `scripts/qt_parity_test.lua`: **WPF Qt-parity tests passed**
- `scripts/environment_test.lua`: **WPF environment checks passed**

## License

MIT

## Standalone designer and XAML Hot Reload

LeXtudio integration is included. On Windows with .NET SDK 10, run `./install-lextudio-wpf.ps1` from this plugin directory. GitHub and NuGet access is required. The default tools directory is `D:/install/wpf-nvim-tools`; use `-ToolsRoot` and set `vim.g.wpf_tools_root` for another location.

Commands: `:WpfDesigner [project.csproj]`, `:WpfHotReload [project.csproj]`, `:WpfToolsStop`. Save XAML to synchronize. The designer loads project resources and filters native SDK DLLs; toolbox groups can collapse. See [integration details](docs/LeXtudio.md) for limitations and validation.
