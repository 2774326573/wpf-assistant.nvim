-- Headless checks for wpf-assistant.nvim.
-- Mirrors qt-assistant.nvim's tests/run.lua: pure-logic checks only, no UI round-trips.
-- Usage: nvim --headless -n -i NONE -u tests/minimal_init.lua -c "lua dofile('tests/run.lua')"

local failures = {}
local passed = 0

local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    io.stdout:write('ok   ' .. name .. '\n')
  else
    table.insert(failures, name .. ': ' .. tostring(err))
    io.stderr:write('FAIL ' .. name .. ': ' .. tostring(err) .. '\n')
  end
end

local function eq(actual, expected, msg)
  if actual ~= expected then
    error((msg or 'values differ') .. '\n  expected: ' .. vim.inspect(expected) .. '\n  actual:   ' .. vim.inspect(actual), 2)
  end
end

local function truthy(value, msg)
  if not value then
    error(msg or 'expected truthy value', 2)
  end
end

local root = vim.fn.getcwd()

local function temp_dir(name)
  local dir = vim.fn.tempname() .. '-' .. name
  vim.fn.mkdir(dir, 'p')
  return dir
end

local function write_file(path, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
  vim.fn.writefile(lines, path)
end

check('required modules exist', function()
  for _, name in ipairs({
    'wpf-assistant',
    'wpf-assistant.bindings',
    'wpf-assistant.events',
    'wpf-assistant.build_manager',
    'wpf-assistant.core',
    'wpf-assistant.history',
    'wpf-assistant.file_manager',
    'wpf-assistant.presets',
    'wpf-assistant.sdk',
    'wpf-assistant.backup',
    'wpf-assistant.settings',
    'wpf-assistant.custom_templates',
    'wpf-assistant.scripts',
    'wpf-assistant.packages',
    'wpf-assistant.guide',
  }) do
    local ok, mod = pcall(require, name)
    if not ok then
      error('failed to require ' .. name .. ': ' .. tostring(mod))
    end
    if type(mod) ~= 'table' then
      error(name .. ' did not return a table')
    end
  end
end)

check('registered commands resolve to real functions', function()
  vim.g.loaded_wpf_assistant = nil
  vim.cmd('runtime plugin/wpf-assistant.lua')
  local defined = vim.api.nvim_get_commands({})
  for _, name in ipairs({
    'WpfAssistant', 'WpfBuild', 'WpfRun', 'WpfConfiguration', 'WpfSelectBuildMode', 'WpfConnect',
    'WpfEvents', 'WpfCheckEvents', 'WpfDisconnect', 'WpfJumpToHandler', 'WpfLocateControl',
    'WpfDebug', 'WpfDebugAttach',
    'WpfSettings', 'WpfWizard', 'WpfBuildPreset', 'WpfProfiles', 'WpfSelectSdk', 'WpfBackup',
    'WpfGuide', 'WpfReference', 'WpfTemplatesOpenCustomDir', 'WpfTemplatesReload',
    'WpfScripts', 'WpfScriptsStop', 'WpfScriptsStatus', 'WpfPackageDoctor', 'WpfPackageSync',
  }) do
    if not defined[name] then
      error('user command is not registered: ' .. name)
    end
  end
end)

check('collect_controls parses multi-line tags, names and commands', function()
  local bindings = require('wpf-assistant.bindings')
  local xaml = table.concat({
    '<Window x:Class="App.MainWindow"',
    '        xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">',
    '  <!-- <Button x:Name="Hidden" Content="nope" /> -->',
    '  <StackPanel>',
    '    <Button x:Name="SaveButton"',
    '            Content="保存"',
    '            Command="{Binding SaveCommand}" />',
    '    <TextBox Name="UserName" />',
    '    <CheckBox IsChecked="True">选项</CheckBox>',
    '  </StackPanel>',
    '</Window>',
  }, '\n')
  local items = bindings.collect_controls(xaml)
  local names = {}
  for _, item in ipairs(items) do
    names[#names + 1] = (item.name or '?') .. ':' .. item.kind .. ':' .. tostring(item.start_line)
  end
  -- 注释里的控件要忽略；根 Window 与无名称的 CheckBox 因类型受支持也要收录
  eq(table.concat(names, ','), '?:Window:1,SaveButton:Button:5,UserName:TextBox:8,?:CheckBox:9')
  local save
  for _, item in ipairs(items) do
    if item.name == 'SaveButton' then
      save = item
      break
    end
  end
  truthy(save, 'SaveButton should be collected')
  eq(save.label, '保存')
  eq(save.command, '{Binding SaveCommand}')
  eq(save.self_closing, true)
  eq(save.supports_command, true)
end)

check('collect_event_handlers returns args and compatibility filter works', function()
  local bindings = require('wpf-assistant.bindings')
  local cs = table.concat({
    'public partial class MainWindow : Window',
    '{',
    '    public MainWindow() { InitializeComponent(); }',
    '    private void Save_Click(object sender, RoutedEventArgs e) { }',
    '    private void Close_Click(object sender, System.ComponentModel.CancelEventArgs e) { }',
    '    private void OnlySender(object sender) { }',
    '    private void Unrelated(int x) { }',
    '}',
  }, '\n')
  local handlers = bindings.collect_event_handlers(cs)
  local by_name = {}
  for _, handler in ipairs(handlers) do
    by_name[handler.name] = handler.args
  end
  eq(by_name.Save_Click, 'RoutedEventArgs')
  eq(by_name.Close_Click, 'System.ComponentModel.CancelEventArgs')
  eq(by_name.OnlySender, '')
  eq(by_name.Unrelated, nil)
  truthy(bindings.handler_compatible('RoutedEventArgs', 'RoutedEventArgs'))
  truthy(bindings.handler_compatible('System.ComponentModel.CancelEventArgs', 'CancelEventArgs'))
  truthy(bindings.handler_compatible('RoutedEventArgs', ''))
  truthy(not bindings.handler_compatible('RoutedEventArgs', 'TextChangedEventArgs'))
end)

check('xaml attr edits: update, insert, self-closing and removal', function()
  local bindings = require('wpf-assistant.bindings')
  local lines = {
    '  <Button x:Name="SaveButton"',
    '          Content="保存" />',
    '  <Button x:Name="Cancel" Click="Cancel_Click">取消</Button>',
    '  <TextBox x:Name="Name" TextChanged="Name_Changed"></TextBox>',
  }
  local multi = { start_line = 1, end_line = 2, self_closing = true }
  local updated, s, e = bindings.build_xaml_attr_edit(lines, multi, 'Click', 'Save_Click')
  eq(s, 1)
  eq(e, 2)
  -- 多行标签：新属性沿用最后一行缩进、插到闭合符前
  eq(updated[#updated], '          Click="Save_Click" />')
  -- 已有属性就地更新
  local inline = { start_line = 3, end_line = 3, self_closing = false }
  local upd2 = bindings.build_xaml_attr_edit(lines, inline, 'Click', 'Cancel_Click2')
  eq(upd2[1], '  <Button x:Name="Cancel" Click="Cancel_Click2">取消</Button>')
  -- 移除属性（同行）与移除独占一行的属性
  local removed, rs = bindings.remove_xaml_attr(lines, inline, 'Click')
  eq(rs, 3)
  eq(removed[1], '  <Button x:Name="Cancel">取消</Button>')
  local own_line = { start_line = 4, end_line = 4, self_closing = false }
  local removed2 = bindings.remove_xaml_attr(lines, own_line, 'TextChanged')
  eq(removed2[1], '  <TextBox x:Name="Name"></TextBox>')
  -- 不存在的属性返回 nil
  local missing = bindings.remove_xaml_attr(lines, inline, 'Checked')
  eq(missing, nil)
end)

check('find_class_insert_row locates the closing brace with indentation', function()
  local bindings = require('wpf-assistant.bindings')
  local cs = table.concat({
    'using System;',
    '',
    'namespace App',
    '{',
    '    public partial class MainWindow : Window',
    '    {',
    '        public MainWindow() { }',
    '    }',
    '}',
  }, '\n')
  local row, indent = bindings.find_class_insert_row(cs)
  eq(row, 7) -- 0-based：类结束 } 的前一行
  eq(indent, '        ') -- 类缩进（4 空格）+ 成员缩进（4 空格）
end)

check('events.collect_current lists bindings with handler status', function()
  local dir = temp_dir('events-collect')
  local project = dir .. '/Demo/Demo.csproj'
  write_file(project, {
    '<Project Sdk="Microsoft.NET.Sdk">',
    '  <PropertyGroup>',
    '    <TargetFramework>net8.0-windows</TargetFramework>',
    '    <UseWPF>true</UseWPF>',
    '    <PlatformTarget>x64</PlatformTarget>',
    '  </PropertyGroup>',
    '</Project>',
  })
  local xaml = dir .. '/Demo/MainWindow.xaml'
  write_file(xaml, {
    '<Window x:Class="Demo.MainWindow"',
    '        xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"',
    '        d:DataContext="{d:DesignInstance vm:MainWindowViewModel}">',
    '  <Button x:Name="SaveButton" Content="保存" Click="Save_Click" />',
    '  <Button x:Name="BadButton" Content="坏" Click="Missing_Click" />',
    '  <Button x:Name="VmButton" Content="VM" Command="{Binding SaveCommand}" />',
    '  <Button x:Name="VmBad" Content="VM坏" Command="{Binding OtherCommand}" />',
    '</Window>',
  })
  write_file(dir .. '/Demo/MainWindow.xaml.cs', {
    'using System.Windows;',
    'namespace Demo',
    '{',
    '    public partial class MainWindow : Window',
    '    {',
    '        private void Save_Click(object sender, RoutedEventArgs e) { }',
    '    }',
    '}',
  })
  write_file(dir .. '/Demo/MainWindowViewModel.cs', {
    'using CommunityToolkit.Mvvm.Input;',
    'namespace Demo.ViewModels',
    '{',
    '    public partial class MainWindowViewModel',
    '    {',
    '        [RelayCommand]',
    '        private void Save() { }',
    '    }',
    '}',
  })

  local core = require('wpf-assistant.core')
  core.set_project_root(dir)
  local events = require('wpf-assistant.events')
  local data = events.collect_current(xaml)
  truthy(data, 'collect_current should resolve the project context')
  eq(#data.entries, 4)
  local by_key = {}
  for _, entry in ipairs(data.entries) do
    by_key[entry.name .. '.' .. entry.attr] = entry
  end
  eq(by_key['SaveButton.Click'].handler, 'Save_Click')
  eq(by_key['SaveButton.Click'].exists, true)
  eq(by_key['BadButton.Click'].exists, false)
  eq(by_key['VmButton.Command'].kind, 'command')
  eq(by_key['VmButton.Command'].handler, 'SaveCommand')
  eq(by_key['VmButton.Command'].exists, true)
  eq(by_key['VmBad.Command'].exists, false)

  -- 状态栏指示（默认非阻塞：冷缓存先返回空串并触发异步预热，就绪后返回完整指示）
  local build_manager = require('wpf-assistant.build_manager')
  local index = require('wpf-assistant.index')
  index.clear()
  eq(build_manager.statusline(), '')
  truthy(vim.wait(3000, function()
    return build_manager.statusline() ~= ''
  end, 10), 'statusline should populate asynchronously after warmup')
  local statusline = build_manager.statusline()
  truthy(statusline:find('WPF', 1, true) ~= nil, 'statusline should include WPF: ' .. statusline)
  truthy(statusline:find('NET 8', 1, true) ~= nil, 'statusline should include framework: ' .. statusline)
  truthy(statusline:find('x64', 1, true) ~= nil, 'statusline should include arch: ' .. statusline)
  truthy(statusline:find('Debug', 1, true) ~= nil, 'statusline should include configuration: ' .. statusline)
  core.clear_project_root()
end)

check('widgets: element tree, snippet generation and parent insertion', function()
  local widgets = require('wpf-assistant.widgets')
  local xaml = table.concat({
    '<Window x:Class="App.MainWindow">',
    '  <Grid>',
    '    <StackPanel>',
    '      <Button x:Name="Old" Content="旧" />',
    '    </StackPanel>',
    '    <Button x:Name="Solo" />',
    '  </Grid>',
    '</Window>',
  }, '\n')
  local tree = widgets.collect_tree(xaml)
  local paths = {}
  for _, item in ipairs(tree) do
    paths[#paths + 1] = item.path
  end
  eq(table.concat(paths, ','), 'Window,Window └ Grid,Window └ Grid └ StackPanel,'
    .. 'Window └ Grid └ StackPanel └ Old,Window └ Grid └ Solo')
  local stack_panel = tree[3]
  eq(stack_panel.container, true)
  eq(stack_panel.depth, 2)

  -- 控件片段生成：属性多时多行、少时单行
  local lines = widgets.test_build_lines('Button', {
    name = 'saveButton', text = '保存', text_attr = 'Content',
    width = '100', height = '32', grid_row = 1, grid_col = 0, tooltip = '保存当前文件',
  })
  eq(lines[1], '<Button')
  eq(lines[#lines], ' />')
  truthy(table.concat(lines, '\n'):find('x:Name="saveButton"', 1, true) ~= nil)
  truthy(table.concat(lines, '\n'):find('Grid.Row="1"', 1, true) ~= nil)
  local short = widgets.test_build_lines('Button', { name = 'ok' })
  eq(short[1], '<Button x:Name="ok" />')

  -- 插入父容器：自闭合展开、闭合标签独立行
  local src_lines = vim.split(xaml, '\n', { plain = true })
  local solo = tree[5]
  local plan = widgets.test_insert_into_parent(src_lines, solo, { '<Label Content="新增" />' })
  eq(plan.replace_start, solo.start_line)
  eq(plan.lines[1], '    <Button x:Name="Solo">')
  eq(plan.lines[2], '        <Label Content="新增" />')
  eq(plan.lines[3], '    </Button>')
  local panel = tree[3]
  local plan2 = widgets.test_insert_into_parent(src_lines, panel, { '<Label Content="追加" />' })
  eq(plan2.lines[#plan2.lines - 1], '        <Label Content="追加" />')
  eq(plan2.lines[#plan2.lines], '    </StackPanel>')
end)

check('build context honors remembered configuration per project', function()
  local dir = temp_dir('build-config')
  write_file(dir .. '/App.sln', { 'Microsoft Visual Studio Solution File, Format Version 12.00' })
  write_file(dir .. '/App/App.csproj', {
    '<Project Sdk="Microsoft.NET.Sdk">',
    '  <PropertyGroup>',
    '    <OutputType>WinExe</OutputType>',
    '    <TargetFramework>net8.0-windows</TargetFramework>',
    '    <UseWPF>true</UseWPF>',
    '  </PropertyGroup>',
    '</Project>',
  })
  local core = require('wpf-assistant.core')
  local history = require('wpf-assistant.history')
  local build_manager = require('wpf-assistant.build_manager')
  core.set_project_root(dir)
  eq(build_manager.context().configuration, 'Debug')
  history.set_pref(dir, 'configuration', 'Release')
  eq(build_manager.context().configuration, 'Release')
  -- 状态栏即时反映模式
  truthy(build_manager.statusline():find('Release', 1, true) ~= nil, 'statusline should show Release')
  core.clear_project_root()
end)

check('statusline stays empty and does not scan non-project directories', function()
  local empty_dir = temp_dir('non-project')
  local old_cwd = vim.fn.getcwd()
  local core = require('wpf-assistant.core')
  local index = require('wpf-assistant.index')
  local build_manager = require('wpf-assistant.build_manager')
  core.clear_project_root()
  index.clear()
  vim.cmd.cd(empty_dir)
  eq(build_manager.statusline(), '')
  vim.wait(30, function() return index.peek(core.project_root()) ~= nil end, 5)
  eq(index.peek(core.project_root()), nil)
  eq(build_manager.statusline({ sync = true }), '')
  eq(core.is_system_dir(empty_dir .. '/Views/Windows'), false)
  if vim.fn.has('win32') == 1 then
    eq(core.is_system_dir(vim.env.SystemRoot or 'C:/Windows'), true)
  end
  vim.cmd.cd(old_cwd)
end)

check('property_dropdown: enum lookup and non-enum fallback', function()
  local dropdown = require('wpf-assistant.property_dropdown')
  eq(dropdown.get_enum('HorizontalAlignment')[1], 'Left')
  eq(dropdown.get_enum('VerticalAlignment')[4], 'Stretch')
  eq(dropdown.get_enum('Visibility')[3], 'Collapsed')
  eq(dropdown.get_enum('IsEnabled')[1], 'True')
  eq(dropdown.get_enum('Margin'), nil)
  eq(dropdown.get_enum('Text'), nil)
end)

check('widget_panel: categories, filtering, grid occupancy and enum snippet attrs', function()
  local widgets = require('wpf-assistant.widgets')
  local panel = require('wpf-assistant.widget_panel')
  eq(#widgets.CATEGORIES, 7)
  local groups = widgets.category_groups(nil)
  eq(#groups, 7)
  truthy(#panel.filter_groups(groups, 'Button') >= 1)
  local by_zh = panel.filter_groups(groups, '表格')
  eq(#by_zh, 1)
  eq(by_zh[1].items[1].kind, 'DataGrid')
  local by_cat = panel.filter_groups(groups, '日期与时间')
  eq(#by_cat, 1)
  eq(#by_cat[1].items, 2)

  local xaml = table.concat({
    '<Window>',
    '  <Grid>',
    '    <Button x:Name="btn1" Grid.Row="0" Grid.Column="1" />',
    '  </Grid>',
    '</Window>',
  }, '\n')
  local tree = widgets.collect_tree(xaml)
  local occ = panel.grid_occupancy(tree, tree[2])
  eq(occ.rows, 1)
  eq(occ.cols, 2)
  eq(occ.cells['0:1'].name, 'btn1')

  local parents = { tree[1], tree[2] }
  local inner = panel.innermost_parent(parents, 3)
  eq(inner.kind, 'Grid')

  local preview = table.concat(panel.render_layout_preview(tree, tree[2], { kind = 'Label', name = '', grid_row = 0, grid_col = 0 }), '\n')
  truthy(preview:find('btn1', 1, true) ~= nil, 'grid preview should show existing child btn1')
  truthy(preview:find('+ Label', 1, true) ~= nil, 'grid preview should show draft + Label')
  local win_preview = table.concat(panel.render_layout_preview(tree, tree[1], { kind = 'Label', name = '' }), '\n')
  truthy(win_preview:find('Grid', 1, true) ~= nil, 'container preview should show child Grid')

  local lines = widgets.test_build_lines('Button', {
    name = 'saveBtn',
    text = '保存',
    text_attr = 'Content',
    horizontal_alignment = 'Right',
    visibility = 'Collapsed',
    grid_row = 1,
    grid_col = 2,
  })
  local joined = table.concat(lines, '\n')
  truthy(joined:find('HorizontalAlignment="Right"', 1, true) ~= nil)
  truthy(joined:find('Visibility="Collapsed"', 1, true) ~= nil)
  truthy(joined:find('Grid.Row="1"', 1, true) ~= nil)
  truthy(joined:find('Grid.Column="2"', 1, true) ~= nil)
end)

check('designer.select: includes blank designer option and skips nvim edit', function()
  local dir = temp_dir('designer-select')
  local xaml = dir .. '/MainWindow.xaml'
  write_file(xaml, { '<Window />' })
  local core = require('wpf-assistant.core')
  local designer = require('wpf-assistant.designer')
  core.set_project_root(dir)
  local prev_buf = vim.api.nvim_get_current_buf()
  local orig_select = vim.ui.select
  local orig_open = designer.open
  local captured_items, opened_file
  designer.open = function(file)
    opened_file = file
    return true
  end
  vim.ui.select = function(items, _, on_choice)
    captured_items = items
    on_choice(items[2])
  end
  designer.select()
  vim.ui.select = orig_select
  designer.open = orig_open
  core.clear_project_root()

  truthy(captured_items and captured_items[1].blank == true, 'first option should be blank designer')
  truthy(opened_file and opened_file:lower():match('mainwindow%.xaml$') ~= nil, 'should pass selected xaml to designer.open')
  eq(vim.api.nvim_get_current_buf(), prev_buf, 'designer.select should not open the file inside nvim')
end)

check('lextudio: should_skip_dll filters framework/resource DLLs only', function()
  local lx = require('wpf-assistant.lextudio')
  eq(lx._should_skip_dll('C:/app/zh-Hans/MyApp.resources.dll'), true)
  eq(lx._should_skip_dll('C:/app/System.Text.Json.dll'), true)
  eq(lx._should_skip_dll('C:/app/Microsoft.Extensions.Logging.dll'), true)
  eq(lx._should_skip_dll('C:/app/PresentationFramework.dll'), true)
  eq(lx._should_skip_dll('C:/app/MyApp.dll'), false)
  eq(lx._should_skip_dll('C:/app/iNKORE.UI.WPF.Modern.dll'), false)
end)

-- ==================== 本轮修复的回归测试 ====================

local function read_file(path)
  return table.concat(vim.fn.readfile(path), '\n')
end

local function load_buf(path, lines)
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end

local function all_name_attrs(text)
  local names = {}
  for name in text:gmatch('[x%:]?Name%s*=%s*"([^"]*)"') do
    names[#names + 1] = name
  end
  for name in text:gmatch("[x%:]?Name%s*=%s*'([^']*)'") do
    names[#names + 1] = name
  end
  return names
end

check('templates: mvvm namespace flows from callers', function()
  local templates = require('wpf-assistant.templates')
  local cs = templates.code_behind('view', 'MainView', 'App.Views', {
    view_model = 'MainViewModel',
    view_model_namespace = 'App.ViewModels',
  })
  truthy(cs:find('using App%.ViewModels;') ~= nil, 'code-behind 应使用真实 ViewModel 命名空间')
  truthy(cs:find('DataContext = new MainViewModel%(%);') ~= nil)
  local fallback = templates.code_behind('view', 'MainView', 'App.Views', { view_model = 'MainViewModel' })
  truthy(fallback:find('using App%.Views%.ViewModels;') ~= nil, '缺省时保持旧回退行为')
  local vm = templates.view_model('MainViewModel', 'App.ViewModels')
  truthy(vm:find('namespace App%.ViewModels;') ~= nil)
  truthy(vm:find('ViewModels%.ViewModels') == nil, '不应出现重复 ViewModels 段')
end)

check('scaffold: happy path rewrites App startup and removes MainWindow', function()
  local pm = require('wpf-assistant.project_manager')
  local dir = temp_dir('scaffold-ok')
  vim.fn.writefile({ '<Application StartupUri="MainWindow.xaml">', '</Application>' }, dir .. '/App.xaml')
  vim.fn.writefile({ '<Window>', '</Window>' }, dir .. '/MainWindow.xaml')
  vim.fn.writefile({ '// code' }, dir .. '/MainWindow.xaml.cs')
  local written, app_ok = pm._scaffold_mvvm(dir, 'MyApp')
  truthy(type(written) == 'table' and #written == 3, '应写入 3 个 MVVM 文件')
  eq(app_ok, true)
  truthy(read_file(dir .. '/App.xaml'):find('StartupUri="Views/MainView%.xaml"') ~= nil)
  truthy(vim.fn.filereadable(dir .. '/MainWindow.xaml') == 0, 'MainWindow 应已删除')
  truthy(vim.fn.filereadable(dir .. '/MainWindow.xaml.cs') == 0)
  truthy(read_file(dir .. '/Views/MainView.xaml.cs'):find('using MyApp%.ViewModels;') ~= nil)
  truthy(read_file(dir .. '/ViewModels/MainViewModel.cs'):find('namespace MyApp%.ViewModels;') ~= nil)
  truthy(read_file(dir .. '/Views/MainView.xaml'):find('x:Class="MyApp%.Views%.MainView"') ~= nil)
end)

check('scaffold: preflight skips when targets exist, keeps defaults', function()
  local pm = require('wpf-assistant.project_manager')
  local dir = temp_dir('scaffold-exists')
  local app = '<Application StartupUri="MainWindow.xaml">'
  vim.fn.writefile({ app, '</Application>' }, dir .. '/App.xaml')
  vim.fn.writefile({ '<Window>', '</Window>' }, dir .. '/MainWindow.xaml')
  vim.fn.mkdir(dir .. '/Views', 'p')
  vim.fn.writefile({ '<Window>', '</Window>' }, dir .. '/Views/MainView.xaml')
  local result, app_ok = pm._scaffold_mvvm(dir, 'MyApp')
  eq(result, nil)
  truthy(app_ok == nil, '失败时不应报告 App 已更新')
  eq(read_file(dir .. '/App.xaml'), app .. '\n</Application>')
  truthy(vim.fn.filereadable(dir .. '/MainWindow.xaml') == 1, '默认窗口应保留')
  truthy(vim.fn.filereadable(dir .. '/Views/MainView.xaml.cs') == 0, '不应写入半套骨架')
end)

check('scaffold: missing App.xaml or StartupUri keeps default window', function()
  local pm = require('wpf-assistant.project_manager')
  local no_app = temp_dir('scaffold-noapp')
  vim.fn.writefile({ '<Window>', '</Window>' }, no_app .. '/MainWindow.xaml')
  local written, app_ok = pm._scaffold_mvvm(no_app, 'MyApp')
  truthy(type(written) == 'table' and #written == 3)
  eq(app_ok, false)
  truthy(vim.fn.filereadable(no_app .. '/MainWindow.xaml') == 1, 'App.xaml 缺失时保留 MainWindow')

  local no_uri = temp_dir('scaffold-nouri')
  vim.fn.writefile({ '<Application>', '</Application>' }, no_uri .. '/App.xaml')
  vim.fn.writefile({ '<Window>', '</Window>' }, no_uri .. '/MainWindow.xaml')
  local written2, app_ok2 = pm._scaffold_mvvm(no_uri, 'MyApp')
  truthy(type(written2) == 'table' and #written2 == 3)
  eq(app_ok2, false)
  truthy(vim.fn.filereadable(no_uri .. '/MainWindow.xaml') == 1, '无 StartupUri 时保留 MainWindow')
  eq(read_file(no_uri .. '/App.xaml'), '<Application>\n</Application>', 'App.xaml 内容不应被改动')
end)

check('scaffold: write failure rolls back partial files and keeps defaults', function()
  local pm = require('wpf-assistant.project_manager')
  local dir = temp_dir('scaffold-rollback')
  local app = '<Application StartupUri="MainWindow.xaml">'
  vim.fn.writefile({ app, '</Application>' }, dir .. '/App.xaml')
  vim.fn.writefile({ '<Window>', '</Window>' }, dir .. '/MainWindow.xaml')
  vim.fn.writefile({ 'not a directory' }, dir .. '/ViewModels')
  local result, app_ok = pm._scaffold_mvvm(dir, 'MyApp')
  eq(result, nil)
  truthy(app_ok == nil)
  truthy(vim.fn.filereadable(dir .. '/Views/MainView.xaml') == 0, '已写入的视图应回滚删除')
  truthy(vim.fn.filereadable(dir .. '/Views/MainView.xaml.cs') == 0)
  eq(read_file(dir .. '/App.xaml'), app .. '\n</Application>', 'App.xaml 不应被改动')
  truthy(vim.fn.filereadable(dir .. '/MainWindow.xaml') == 1, '默认窗口应保留')
  truthy(vim.fn.filereadable(dir .. '/ViewModels') == 1)
end)

check('file_manager: mvvm namespace end-to-end (view in subdir)', function()
  local core = require('wpf-assistant.core')
  local fm = require('wpf-assistant.file_manager')
  local dir = temp_dir('fm-ns')
  vim.fn.writefile({
    '<Project Sdk="Microsoft.NET.Sdk">',
    '<PropertyGroup><RootNamespace>App</RootNamespace></PropertyGroup>',
    '</Project>',
  }, dir .. '/App.csproj')
  core._active_root = dir
  local views = dir .. '/Views'
  local path = fm.new_xaml('view', 'AboutView', { dir = views, open = false })
  truthy(path ~= nil, 'new_xaml 应成功')
  local cs = read_file(views .. '/AboutView.xaml.cs')
  truthy(cs:find('using App%.ViewModels;') ~= nil,
    'code-behind 应 using 项目根 ViewModels 命名空间（而非 App.Views.ViewModels）')
  truthy(cs:find('App%.Views%.ViewModels') == nil, '不应再出现错误命名空间')
  truthy(cs:find('DataContext = new AboutViewModel%(%);') ~= nil)
  truthy(read_file(dir .. '/ViewModels/AboutViewModel.cs'):find('namespace App%.ViewModels;') ~= nil)
  truthy(read_file(views .. '/AboutView.xaml'):find('x:Class="App%.Views%.AboutView"') ~= nil)
  core._active_root = nil
end)

check('widgets rename: XAML-only, updates internal refs, never touches C#', function()
  local widgets = require('wpf-assistant.widgets')
  local dir = temp_dir('rename-only')
  local xaml_path = dir .. '/MainWindow.xaml'
  local buf = load_buf(xaml_path, {
    '<Window x:Class="App.MainWindow">',
    '  <Grid>',
    '    <StackPanel>',
    '      <Button x:Name="Save" Content="{Binding ElementName=Save}" Tag="{x:Reference Save}" />',
    '      <Label Tag="{x:Reference Name=Save}" Content="{Binding ElementName=SaveOther}" />',
    '    </StackPanel>',
    '    <Button x:Name="Other" />',
    '    <Button Name="Plain" Content="{Binding ElementName=Plain}" />',
    '    <Button />',
    '  </Grid>',
    '</Window>',
  })
  local cs_path = dir .. '/MainWindow.xaml.cs'
  local cs_source = { '// generated', 'var save = "Save";', '' }
  vim.fn.writefile(cs_source, cs_path)

  local item = { name = 'Save', kind = 'Button', start_line = 4, end_line = 4, depth = 3 }
  widgets._rename_widget({ xaml = xaml_path }, item, 'SaveBtn')
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  truthy(text:find('x:Name="SaveBtn"') ~= nil, 'x:Name 应更新')
  truthy(text:find('ElementName=SaveBtn') ~= nil, 'ElementName 引用应同步')
  truthy(text:find('{x:Reference SaveBtn}') ~= nil, 'x:Reference 引用应同步')
  truthy(text:find('{x:Reference Name=SaveBtn}') ~= nil, 'x:Reference Name= 形式应同步（其他行的改动不能丢）')
  truthy(text:find('ElementName=SaveOther') ~= nil, '不同名的其他引用不应被误改')
  truthy(text:find('x:Name="Save"') == nil, '旧名不应残留')
  truthy(text:find('x:Name="Other"') ~= nil, '其他控件不受影响')
  eq(read_file(cs_path), table.concat(cs_source, '\n'), 'C# 文件绝不应被改写')

  -- 裸 Name= 应更新 Name 本身，而不是追加 x:Name
  local plain = { name = 'Plain', kind = 'Button', start_line = 8, end_line = 8, depth = 2 }
  widgets._rename_widget({ xaml = xaml_path }, plain, 'PlainBtn')
  text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  truthy(text:find('Name="PlainBtn"') ~= nil, '裸 Name= 应原地更新')
  truthy(text:find('x:Name="PlainBtn"') == nil, '不应额外追加 x:Name')
  truthy(text:find('ElementName=PlainBtn') ~= nil, '裸名控件的引用应同步')

  -- 未命名控件：重名一律拒绝；可用名则直接写入
  local unnamed = { kind = 'Button', start_line = 9, end_line = 9, depth = 2, self_closing = true }
  local before = text
  widgets._rename_widget({ xaml = xaml_path }, unnamed, 'Other')
  eq(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'), before, '未命名控件也不能占用已有名称')
  widgets._rename_widget({ xaml = xaml_path }, unnamed, '1Bad')
  eq(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'), before, '非法标识符应中止')
  widgets._rename_widget({ xaml = xaml_path }, unnamed, 'Fresh')
  text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  truthy(text:find('x:Name="Fresh"') ~= nil, '未命名控件应写入新名')
  vim.api.nvim_buf_delete(buf, { force = true })
end)

check('widgets copy: unique names for whole subtree incl. descendants and refs', function()
  local widgets = require('wpf-assistant.widgets')
  local dir = temp_dir('copy-unique')
  local xaml_path = dir .. '/MainWindow.xaml'
  local buf = load_buf(xaml_path, {
    '<Window>',
    '  <StackPanel x:Name="Panel1">',
    '    <Button x:Name="Save" />',
    "    <Button x:Name='Sq' />",
    '    <TextBlock Name="Title" Text="{Binding ElementName=Save}" Tag="{x:Reference Save}" />',
    '    <Label Tag="{x:Reference Name=Save}" Content="{Binding ElementName=Solo}" />',
    '  </StackPanel>',
    '  <Button x:Name="Solo" />',
    '  <Button x:Name="Save_copy" />',
    '</Window>',
  })
  local item = { name = 'Panel1', kind = 'StackPanel', start_line = 2, end_line = 7, depth = 1 }
  widgets._copy_widget({ xaml = xaml_path }, item)
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')

  -- 根与子级都获得整文件唯一的新名
  truthy(text:find('x:Name="Panel1_copy"') ~= nil)
  truthy(text:find('x:Name="Save_copy1"') ~= nil, 'Save_copy 已被占用，应跳到 Save_copy1')
  truthy(text:find("x:Name='Sq_copy'") ~= nil, '单引号名称也应分配新名')
  truthy(text:find('Name="Title_copy"') ~= nil, '子级 Name= 也应分配新名')
  -- 块内引用同步到新名；块外引用不动
  truthy(text:find('ElementName=Save_copy1') ~= nil, 'ElementName 应指向新名')
  truthy(text:find('{x:Reference Save_copy1}') ~= nil)
  truthy(text:find('{x:Reference Name=Save_copy1}') ~= nil)
  truthy(text:find('ElementName=Solo') ~= nil, '块外的 Solo 引用应保持')
  -- 原块保持不变
  truthy(text:find('x:Name="Panel1"') ~= nil)
  truthy(text:find('x:Name="Save"') ~= nil)
  truthy(text:find('x:Name="Save_copy"') ~= nil)
  -- 文件内名称两两唯一
  local names = all_name_attrs(text)
  local seen = {}
  for _, name in ipairs(names) do
    truthy(seen[name] == nil, '名称应唯一，重复：' .. name)
    seen[name] = true
  end
  eq(#names, 10, '应有 10 个带名控件（6 原有 + 4 副本）')
  vim.api.nvim_buf_delete(buf, { force = true })
end)

check('widgets: attached AutomationProperties.Name is not a control name', function()
  local widgets = require('wpf-assistant.widgets')
  local xaml = table.concat({
    '<Window>',
    '  <Button AutomationProperties.Name="Robo" />',
    '</Window>',
  }, '\n')
  local tree = widgets.collect_tree(xaml)
  truthy(tree[2].name == nil, 'AutomationProperties.Name 不应被当作控件名')

  -- 复制：附加属性原样保留，不参与唯一名分配
  local dir = temp_dir('ap-name')
  local path = dir .. '/MainWindow.xaml'
  local buf = load_buf(path, vim.split(xaml, '\n', { plain = true }))
  widgets._copy_widget({ xaml = path }, { kind = 'Button', start_line = 2, end_line = 2, depth = 1 })
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  local _, count = text:gsub('AutomationProperties%.Name="Robo"', '')
  eq(count, 2, '复制后附加属性应原样出现两次')
  truthy(text:find('Robo_copy') == nil, '附加属性不应参与改名')
  truthy(text:find('x:Name=') == nil, '不应追加 x:Name')
  vim.api.nvim_buf_delete(buf, { force = true })

  -- 重命名：裸 Name 检测不命中附加属性，未命名控件直接写入 x:Name
  local buf2 = load_buf(path, vim.split(xaml, '\n', { plain = true }))
  widgets._rename_widget({ xaml = path },
    { kind = 'Button', start_line = 2, end_line = 2, depth = 1, self_closing = true }, 'Fresh')
  local text2 = table.concat(vim.api.nvim_buf_get_lines(buf2, 0, -1, false), '\n')
  truthy(text2:find('x:Name="Fresh"') ~= nil, '未命名控件应写入 x:Name')
  truthy(text2:find('AutomationProperties%.Name="Robo"') ~= nil, '附加属性不应被改动')
  vim.api.nvim_buf_delete(buf2, { force = true })
end)

check('widgets: positional x:Reference ignores Name= syntax even with spaces', function()
  local widgets = require('wpf-assistant.widgets')
  local dir = temp_dir('xref-spaces')
  local path = dir .. '/MainWindow.xaml'
  local buf = load_buf(path, {
    '<Window>',
    '  <Button x:Name="Name" Tag="{x:Reference Name}" />',
    '  <Button x:Name="Other" Tag="{x:Reference Name = Save}" />',
    '  <Button x:Name="Save" Tag="{x:Reference Name=Save}" />',
    '</Window>',
  })
  local item = { name = 'Name', kind = 'Button', start_line = 2, end_line = 2, depth = 1 }
  widgets._rename_widget({ xaml = path }, item, 'NameCtrl')
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  truthy(text:find('x:Name="NameCtrl"') ~= nil, '控件 Name 应重命名')
  truthy(text:find('{x:Reference NameCtrl}') ~= nil, '位置形式 {x:Reference Name} 应同步')
  truthy(text:find('{x:Reference Name = Save}') ~= nil, 'Name= 语法（= 前有空白）不应被位置形式误改')
  truthy(text:find('{x:Reference Name=Save}') ~= nil, 'Name= 语法不应被位置形式误改')
  truthy(text:find('x:Name="Name"') == nil, '旧名不应残留')
  vim.api.nvim_buf_delete(buf, { force = true })
end)

check('system: write checks write+close, staged replace is atomic', function()
  local system = require('wpf-assistant.system')
  local dir = temp_dir('system-io')
  local ok = system.write_file(dir .. '/a.txt', 'hello\r\nworld\n')
  eq(ok, true)
  eq(read_file(dir .. '/a.txt'), 'hello\nworld', 'CRLF 应统一为 LF')

  local blocker = dir .. '/x'
  vim.fn.writefile({ 'file, not dir' }, blocker)
  local ok2, err = system.write_file(blocker .. '/nested.txt', 'a')
  eq(ok2, false, '目录被同名文件占用时应失败')
  truthy(err ~= nil and err ~= '')

  local target = dir .. '/b.txt'
  system.write_file(target, 'old')
  local ok3, err3 = system.replace_file_staged(target, 'new content')
  eq(ok3, true)
  eq(read_file(target), 'new content')
  truthy(vim.fn.filereadable(dir .. '/b.txt.wpf-assistant.tmp') == 0, '暂存文件不应残留')
  truthy(err3 == nil)

  -- 暂存文件必须唯一：预存在的 .tmp 不能被截断，也不应残留 .XXXXXX 暂存文件
  system.write_file(dir .. '/c.txt', 'old')
  system.write_file(dir .. '/c.txt.wpf-assistant.tmp', 'precious')
  local ok4 = system.replace_file_staged(dir .. '/c.txt', 'replaced')
  eq(ok4, true)
  eq(read_file(dir .. '/c.txt'), 'replaced')
  eq(read_file(dir .. '/c.txt.wpf-assistant.tmp'), 'precious', '预存在的 .tmp 不应被截断')
  eq(#vim.fn.glob(dir .. '/c.txt.*', false, true), 1, '改名后不应残留暂存文件')

  -- mkstemp 失败（父目录不存在）应返回失败且不创建任何文件
  local ok5, err5 = system.replace_file_staged(dir .. '/missing-dir/c.txt', 'x')
  eq(ok5, false)
  truthy(err5 ~= nil and err5 ~= '')
  eq(system.is_file(dir .. '/missing-dir'), false)
end)


io.stdout:write(string.format('\n%d passed, %d failed\n', passed, #failures))
io.stdout:flush()
if #failures > 0 then
  vim.cmd('cquit 1')
else
  vim.cmd('qa!')
end
