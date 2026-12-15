-- nvim --headless -u NONE -i NONE -n -l scripts/qt_parity_test.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
vim.opt.rtp:prepend(root)

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/state", "p")
vim.env.XDG_STATE_HOME = tmp .. "/state"

local core = require("wpf-assistant.core")
local lsp = require("wpf-assistant.lsp")
local debug_mod = require("wpf-assistant.debug")
local bindings = require("wpf-assistant.bindings")
local run_output = require("wpf-assistant.run_output")
local docset = require("wpf-assistant.docset")
local history = require("wpf-assistant.history")
local project_manager = require("wpf-assistant.project_manager")

local function run_tests()
  -- 1. Artifacts layout support (Directory.Build.props)
  vim.fn.mkdir(tmp .. "/src/DemoApp", "p")
  vim.fn.mkdir(tmp .. "/build/obj/DemoApp", "p")
  vim.fn.mkdir(tmp .. "/build/bin/DemoApp/debug", "p")
  vim.fn.writefile({
    "<Project>",
    "  <PropertyGroup>",
    "    <UseArtifactsOutput>true</UseArtifactsOutput>",
    "    <ArtifactsPath>$(MSBuildThisFileDirectory)build</ArtifactsPath>",
    "  </PropertyGroup>",
    "</Project>",
  }, tmp .. "/Directory.Build.props")
  local csproj = tmp .. "/src/DemoApp/DemoApp.csproj"
  vim.fn.writefile({
    '<Project Sdk="Microsoft.NET.Sdk">',
    "  <PropertyGroup><TargetFramework>net9.0-windows</TargetFramework><UseWPF>true</UseWPF></PropertyGroup>",
    "</Project>",
  }, csproj)
  vim.fn.writefile({ "{}" }, tmp .. "/build/obj/DemoApp/project.assets.json")
  vim.fn.writefile({ "MZ" }, tmp .. "/build/bin/DemoApp/debug/DemoApp.exe")

  local artifacts = core.artifacts_root(csproj)
  assert(artifacts and vim.fs.normalize(artifacts) == vim.fs.normalize(tmp .. "/build"), "artifacts_root mismatch: " .. tostring(artifacts))
  assert(lsp.has_assets(csproj), "lsp.has_assets should detect artifacts project.assets.json")
  local pred = debug_mod.conventional_program_path(csproj, "Debug")
  assert(pred and pred:lower():match("build/bin/demoapp/debug/demoapp%.exe$"), "unexpected predicted path: " .. tostring(pred))

  -- 2. Bindings: XAML control collection & multi-line attribute editing
  local sample_xaml = [[
<Window x:Class="DemoApp.Views.MainWindow"
        xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:d="http://schemas.microsoft.com/expression/blend/2008"
        xmlns:ui="http://schemas.inkore.net/lib/ui/wpf/modern"
        xmlns:vm="clr-namespace:DemoApp.ViewModels"
        d:DataContext="{d:DesignInstance vm:MainViewModel, IsDesignTimeCreatable=False}">
    <StackPanel>
        <ui:AppBarButton Label="保存"
                         ToolTip="保存设置" />
        <Button x:Name="CancelBtn" Content="取消" Command="{Binding OldCommand}" />
        <TextBox x:Name="InputBox" />
    </StackPanel>
</Window>
]]
  local vm_cls, vm_ns = bindings.parse_design_datacontext(sample_xaml)
  assert(vm_cls == "MainViewModel" and vm_ns == "DemoApp.ViewModels", "parse_design_datacontext failed")

  local controls = bindings.collect_controls(sample_xaml)
  assert(#controls == 4, "expected 4 controls (Window, AppBarButton, Button, TextBox), got " .. #controls)
  assert(controls[2].tag == "ui:AppBarButton" and controls[2].label == "保存" and controls[2].supports_command)
  assert(controls[3].name == "CancelBtn" and controls[3].command == "{Binding OldCommand}")
  assert(controls[4].name == "InputBox" and not controls[4].supports_command)

  local xaml_lines = vim.split(sample_xaml, "\n", { plain = true })
  local updated_add, s1, e1 = bindings.build_xaml_attr_edit(xaml_lines, controls[2], "Command", "{Binding SaveCommand}")
  local joined_add = table.concat(updated_add, "\n")
  assert(joined_add:find('Command="{Binding SaveCommand}" />', 1, true), "multi-line attr insert failed: " .. joined_add)
  assert(s1 == controls[2].start_line and e1 == controls[2].end_line)

  local updated_rep = bindings.build_xaml_attr_edit(xaml_lines, controls[3], "Command", "{Binding CancelCommand}")
  assert(updated_rep[1]:find('Command="{Binding CancelCommand}"', 1, true), "replace existing attr failed: " .. updated_rep[1])

  -- 3. Bindings: ViewModel [RelayCommand] & ICommand scanning + insert row detection
  local sample_vm = [[
namespace DemoApp.ViewModels;

public partial class MainViewModel : ObservableObject
{
    public ICommand LegacyCommand { get; }

    [RelayCommand(CanExecute = nameof(CanSave))]
    private async Task SaveAsync()
    {
        await Task.CompletedTask;
    }

    [RelayCommand]
    private void Cancel(Window? w) { }
}
]]
  local cmds = bindings.collect_commands(sample_vm)
  local cmd_names = vim.tbl_map(function(c) return c.name end, cmds)
  assert(vim.tbl_contains(cmd_names, "LegacyCommand"), "missing LegacyCommand")
  assert(vim.tbl_contains(cmd_names, "SaveCommand"), "missing SaveCommand (from SaveAsync)")
  assert(vim.tbl_contains(cmd_names, "CancelCommand"), "missing CancelCommand")

  local insert_row, indent = bindings.find_class_insert_row(sample_vm)
  assert(insert_row and insert_row > 10 and indent == "    ", "find_class_insert_row failed")

  -- Regression: braces inside strings/verbatim strings/comments must not confuse class closing brace
  local tricky_cs = [[
namespace DemoApp;
public class Tricky
{
    private string a = "}";
    private string b = @"}}";
    /* } } } */
    private void Foo() { var x = '{'; /* } */ }
}
]]
  local tricky_lines = vim.split(tricky_cs, "\n", { plain = true })
  local tricky_row = bindings.find_class_insert_row(tricky_cs)
  assert(tricky_row == 7 and tricky_lines[tricky_row + 1] == "}", "braces in literals broke find_class_insert_row: " .. tostring(tricky_row))

  -- 4. Run output lifecycle (non-GUI short process in headless mode)
  local echo_cmd = vim.fn.has("win32") == 1 and { "cmd.exe", "/c", "echo WPF_RUN_OK" } or { "sh", "-c", "echo WPF_RUN_OK" }
  run_output.start(echo_cmd, tmp, false)
  local finished = vim.wait(5000, function()
    local cur = run_output.current()
    if not cur or cur.running then
      return false
    end
    local text = table.concat(vim.api.nvim_buf_get_lines(cur.buf, 0, -1, false), "\n")
    return text:find("WPF_RUN_OK", 1, true) ~= nil
  end, 50)
  assert(finished, "run_output command did not finish or capture stdout")
  assert(run_output.current().code == 0, "run_output exit code expected 0")

  -- 5. Real VisionControl project verification (if present on host)
  local vc_xaml = "E:/TP_LinkWorks/VisionControl/src/VisionControl/Views/Windows/SettingsWindow.xaml"
  if vim.fn.filereadable(vc_xaml) == 1 then
    vim.cmd("cd E:/TP_LinkWorks/VisionControl")
    local ctx_from_xaml = bindings.resolve_context(vc_xaml)
    assert(ctx_from_xaml.xaml and ctx_from_xaml.xaml:lower():match("settingswindow%.xaml$"))
    assert(ctx_from_xaml.code_behind and ctx_from_xaml.code_behind:lower():match("settingswindow%.xaml%.cs$"))
    assert(ctx_from_xaml.viewmodel and ctx_from_xaml.viewmodel:lower():match("settingsviewmodel%.cs$"),
      "failed to resolve SettingsViewModel.cs from SettingsWindow.xaml")

    local ctx_from_vm = bindings.resolve_context(ctx_from_xaml.viewmodel)
    assert(ctx_from_vm.xaml and ctx_from_vm.xaml:lower():match("settingswindow%.xaml$"),
      "failed to reverse-resolve SettingsWindow.xaml from SettingsViewModel.cs")

    local vc_controls = bindings.collect_controls(table.concat(vim.fn.readfile(vc_xaml), "\n"))
    assert(#vc_controls >= 6, "expected >=6 interactive controls in SettingsWindow.xaml, got " .. #vc_controls)

    local vc_cmds = bindings.collect_commands(table.concat(vim.fn.readfile(ctx_from_xaml.viewmodel), "\n"))
    local vc_cmd_names = vim.tbl_map(function(c) return c.name end, vc_cmds)
    for _, expected in ipairs({ "SaveCommand", "RevertCommand", "SaveAndCloseCommand", "CancelCommand", "MoveProductToStartPositionCommand" }) do
      assert(vim.tbl_contains(vc_cmd_names, expected), "missing command in SettingsViewModel: " .. expected)
    end

    local vc_proj = "E:/TP_LinkWorks/VisionControl/src/VisionControl/VisionControl.csproj"
    assert(core.is_wpf_project(vc_proj) == true, "VisionControl.csproj should be detected as WPF project")
    local vc_exe = "E:/TP_LinkWorks/VisionControl/build/bin/VisionControl/debug/VisionControl.exe"
    if vim.fn.filereadable(vc_exe) == 1 then
      -- VisionControl uses <OutputType>Exe</OutputType> + <UseWPF>true</UseWPF>
      assert(run_output.is_gui(vc_exe) == false, "VisionControl.exe is OutputType=Exe (CUI subsystem)")
    end
    local lex_exe = require("wpf-assistant.lextudio").designer_exe()
    if lex_exe and vim.fn.filereadable(lex_exe) == 1 then
      assert(run_output.is_gui(lex_exe) == true, "Demo.XamlDesigner.exe should be detected as Windows GUI subsystem")
    end
  end

  -- 6. Offline docset status & query check (if index exists)
  local ds = docset.status()
  assert(ds.db ~= nil, "docset db path missing")

  -- 7. Qt-style project opening: recent history, async bounded discovery (with .sln pruning), cd without buffer jump
  local scan_root = tmp .. "/workspace"
  local sln_repo = scan_root .. "/MultiProjApp"
  local standalone_repo = scan_root .. "/SingleApp"
  vim.fn.mkdir(sln_repo .. "/src/App", "p")
  vim.fn.mkdir(sln_repo .. "/src/Core", "p")
  vim.fn.mkdir(standalone_repo, "p")
  vim.fn.writefile({ "Microsoft Visual Studio Solution File" }, sln_repo .. "/MultiProjApp.sln")
  vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk"></Project>' }, sln_repo .. "/src/App/App.csproj")
  vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk"></Project>' }, sln_repo .. "/src/Core/Core.csproj")
  vim.fn.writefile({ '<Project Sdk="Microsoft.NET.Sdk"></Project>' }, standalone_repo .. "/SingleApp.csproj")

  local found_projects, scan_stats
  project_manager.discover_projects_async({ paths = { scan_root }, depth = 3, limit = 10, refresh = true }, function(list, stats)
    found_projects, scan_stats = list, stats
  end)
  assert(vim.wait(4000, function() return found_projects ~= nil end, 25), "discover_projects_async timed out")
  -- Solution root should prune nested src/*.csproj so only 2 projects are reported
  assert(#found_projects == 2, "expected 2 discovered projects (with .sln pruning), got " .. #found_projects .. ": " .. vim.inspect(found_projects))
  assert(scan_stats and scan_stats.reason == "complete")

  local prev_buf = vim.api.nvim_get_current_buf()
  local prev_cwd = vim.fn.getcwd()
  -- Regression: calling open_project from inside async.wrap while cwd is a DIFFERENT directory must succeed
  local async_ok, async_done = false, false
  require("wpf-assistant.async").wrap(function()
    async_ok = project_manager.open_project(sln_repo)
    async_done = true
  end)()
  assert(vim.wait(3000, function() return async_done end, 25), "async open_project did not finish")
  assert(async_ok == true, "open_project(dir) inside async.wrap should succeed")
  assert(vim.fs.normalize(vim.fn.getcwd()):lower() == vim.fs.normalize(sln_repo):lower(), "open_project should cd to project root")
  assert(vim.fs.normalize(core.project_root()):lower() == vim.fs.normalize(sln_repo):lower(), "core.project_root() should follow opened project")
  assert(vim.api.nvim_get_current_buf() == prev_buf, "open_project (Option A) should not switch current buffer")

  -- Regression: staying on a file from Project A after open_project(Project B) must keep Project B active
  vim.cmd("edit " .. vim.fn.fnameescape(standalone_repo .. "/SingleApp.csproj"))
  assert(project_manager.open_project(sln_repo) == true)
  assert(vim.fs.normalize(core.project_root()):lower() == vim.fs.normalize(sln_repo):lower(), "active root must override stale buffer root")

  local recent = history.get_recent_projects()
  assert(#recent >= 1 and vim.fs.normalize(recent[1]):lower() == vim.fs.normalize(sln_repo):lower(), "recent_projects missing opened project")

  -- Opening via nested .csproj file should resolve to parent solution root
  assert(project_manager.open_project(sln_repo .. "/src/App/App.csproj") == true)
  assert(vim.fs.normalize(vim.fn.getcwd()):lower() == vim.fs.normalize(sln_repo):lower())

  -- Interactive picker should show recent projects + search + browse actions immediately
  local orig_select = vim.ui.select
  local captured_items
  vim.ui.select = function(items)
    captured_items = items
  end
  project_manager.open_project_interactive()
  vim.ui.select = orig_select
  assert(type(captured_items) == "table" and #captured_items >= 3, "picker should include recent + search + browse")
  assert(captured_items[#captured_items - 1].action == "search")
  assert(captured_items[#captured_items].action == "browse")

  core.clear_project_root()
  vim.cmd("cd " .. vim.fn.fnameescape(prev_cwd))
end

local ok, err = xpcall(run_tests, debug.traceback)
vim.fn.delete(tmp, "rf")
assert(ok, err)
print("WPF Qt-parity tests passed")
