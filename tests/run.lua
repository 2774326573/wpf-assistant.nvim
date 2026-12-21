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

io.stdout:write(string.format('\n%d passed, %d failed\n', passed, #failures))
io.stdout:flush()
if #failures > 0 then
  vim.cmd('cquit 1')
else
  vim.cmd('qa!')
end
