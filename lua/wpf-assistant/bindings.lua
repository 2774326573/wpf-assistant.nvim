-- WPF Assistant - XAML 控件绑定助手（对齐 qt-assistant :QtConnect / <leader>Qs）
-- 支持：
--   1. MVVM Command 绑定：扫描关联 ViewModel 的 [RelayCommand] / ICommand，或自动生成新 [RelayCommand]，
--      在 XAML 控件上写入/更新 Command="{Binding ...}"；
--   2. Code-behind 事件绑定：为控件选择常用路由事件（Click / SelectionChanged / TextChanged 等），
--      同步在 XAML 写入事件属性并在 .xaml.cs 插入事件处理方法；
--   3. 关联文件解析（.xaml ↔ .xaml.cs ↔ *ViewModel.cs），同时供上下文跳转复用。
-- 所有编辑仅作用于缓冲区（可撤销，不强行写盘）。

local M = {}
local api = vim.api

local function warn(msg)
  vim.notify("WpfConnect: " .. msg, vim.log.levels.WARN)
end

local function info(msg)
  vim.notify("WpfConnect: " .. msg, vim.log.levels.INFO)
end

local COMMAND_CONTROLS = {
  Button = true,
  RepeatButton = true,
  ToggleButton = true,
  CheckBox = true,
  RadioButton = true,
  MenuItem = true,
  Hyperlink = true,
  AppBarButton = true,
  AppBarToggleButton = true,
  SplitButton = true,
  DropDownButton = true,
  ToggleSplitButton = true,
}

local EVENTS = {}
local function register_events(kinds, list)
  for k in kinds:gmatch("%S+") do
    EVENTS[k] = list
  end
end

register_events(
  "Button RepeatButton MenuItem Hyperlink AppBarButton SplitButton DropDownButton",
  { { name = "Click", args = "RoutedEventArgs" } }
)
register_events("ToggleButton CheckBox RadioButton AppBarToggleButton", {
  { name = "Click", args = "RoutedEventArgs" },
  { name = "Checked", args = "RoutedEventArgs" },
  { name = "Unchecked", args = "RoutedEventArgs" },
})
register_events("ToggleSwitch", {
  { name = "Toggled", args = "RoutedEventArgs" },
})
register_events("TextBox RichTextBox", {
  { name = "TextChanged", args = "TextChangedEventArgs" },
  { name = "KeyDown", args = "KeyEventArgs" },
  { name = "LostFocus", args = "RoutedEventArgs" },
})
register_events("PasswordBox", {
  { name = "PasswordChanged", args = "RoutedEventArgs" },
  { name = "KeyDown", args = "KeyEventArgs" },
})
register_events("ComboBox ListBox ListView DataGrid TabControl", {
  { name = "SelectionChanged", args = "SelectionChangedEventArgs" },
  { name = "MouseDoubleClick", args = "MouseButtonEventArgs" },
})
register_events("TreeView", {
  { name = "SelectedItemChanged", args = "RoutedPropertyChangedEventArgs<object>" },
})
register_events("Slider", {
  { name = "ValueChanged", args = "RoutedPropertyChangedEventArgs<double>" },
})
register_events("NumberBox", {
  { name = "ValueChanged", args = "RoutedEventArgs" },
})
register_events("DatePicker", {
  { name = "SelectedDateChanged", args = "SelectionChangedEventArgs" },
})
register_events("Window", {
  { name = "Loaded", args = "RoutedEventArgs" },
  { name = "Closing", args = "System.ComponentModel.CancelEventArgs" },
  { name = "Closed", args = "EventArgs" },
  { name = "KeyDown", args = "KeyEventArgs" },
})
register_events("UserControl Page", {
  { name = "Loaded", args = "RoutedEventArgs" },
  { name = "Unloaded", args = "RoutedEventArgs" },
})

local INTERACTIVE_KINDS = {}
for k in pairs(COMMAND_CONTROLS) do
  INTERACTIVE_KINDS[k] = true
end
for k in pairs(EVENTS) do
  INTERACTIVE_KINDS[k] = true
end

local function read_text(path)
  if not path or path == "" then
    return ""
  end
  local b = vim.fn.bufnr(path)
  if b >= 0 and api.nvim_buf_is_loaded(b) then
    return table.concat(api.nvim_buf_get_lines(b, 0, -1, false), "\n")
  end
  if vim.fn.filereadable(path) == 1 then
    return table.concat(vim.fn.readfile(path), "\n")
  end
  return ""
end

local function editable_buf(path)
  local b = vim.fn.bufadd(path)
  vim.fn.bufload(b)
  if not vim.bo[b].modifiable or vim.bo[b].readonly then
    warn("文件只读：" .. path)
    return nil
  end
  return b
end

local function mask_xml_comments(text)
  return (text:gsub("<!%-%-.-%-%->", function(s)
    return s:gsub("[^\n]", " ")
  end))
end

local function mask_cs_comments(text)
  text = text:gsub("/%*.-%*/", function(s)
    return s:gsub("[^\n]", " ")
  end)
  text = text:gsub("//[^\n]*", "")
  return text
end

local function extract_attr(attrs, name)
  return attrs:match("%f[%w_:]" .. name .. '%s*=%s*"([^"]*)"')
    or attrs:match("%f[%w_:]" .. name .. "%s*=%s*'([^']*)'")
end

--- 从 XAML 提取关联 ViewModel 类名与命名空间（基于 d:DataContext）
--- @param xaml_text string
--- @return string|nil vm_class, string|nil clr_namespace
function M.parse_design_datacontext(xaml_text)
  local clean = mask_xml_comments(xaml_text or "")
  local dc = clean:match('d:DataContext%s*=%s*"([^"]+)"') or clean:match("d:DataContext%s*=%s*'([^']+)'")
  if not dc then
    return nil, nil
  end
  -- 匹配 {d:DesignInstance vm:SettingsViewModel, ...} / {d:DesignInstance Type=vm:SettingsViewModel} / {d:DesignInstance {x:Type vm:SettingsViewModel}}
  local after = dc:match("DesignInstance%s+(.+)") or dc
  after = after:gsub("x:Type%s+", ""):gsub("Type%s*=%s*", "")
  local prefix, cls = after:match("([%a_][%w_]*):([%a_][%w_]*)")
  if not cls then
    return nil, nil
  end
  local ns
  if prefix then
    local decl = clean:match("xmlns:" .. prefix .. '%s*=%s*"([^"]+)"')
      or clean:match("xmlns:" .. prefix .. "%s*=%s*'([^']+)'")
    if decl then
      ns = decl:match("clr%-namespace:([^;%s]+)")
    end
  end
  return cls, ns
end

--- 按扩展名扫描项目源码文件（优先限定在当前 .csproj 目录，避免扫 build/3rdparty）
local function find_source_files(root, project, extensions)
  local core = require("wpf-assistant.core")
  local search_root = project and core.project_dir(project) or root
  local skip = vim.list_extend(vim.deepcopy(core.skip_dirs), { "build", "3rdparty", "tools" })
  local files = core.find_by_extension(search_root, extensions, { skip = skip })
  if #files == 0 and search_root ~= root then
    files = core.find_by_extension(root, extensions, { skip = skip })
  end
  return files
end

local function find_file_by_stem(root, project, stem, ext)
  local target = (stem .. ext):lower()
  local ext_no_dot = ext:gsub("^%.", "")
  for _, path in ipairs(find_source_files(root, project, { ext_no_dot })) do
    if vim.fs.basename(path):lower() == target then
      return vim.fs.normalize(path)
    end
  end
  return nil
end

--- 解析当前文件对应的 XAML / Code-behind / ViewModel 上下文
--- @param file? string
--- @return { xaml: string|nil, code_behind: string|nil, viewmodel: string|nil, vm_class: string|nil, root: string }
function M.resolve_context(file)
  local core = require("wpf-assistant.core")
  local file_manager = require("wpf-assistant.file_manager")
  file = vim.fs.normalize(file or api.nvim_buf_get_name(0))
  local root = core.project_root()
  local project = file_manager.project_for(file) or core.startup_project(root)
  local lower = file:lower()

  local xaml, code_behind, viewmodel, vm_class

  if lower:match("%.xaml$") or lower:match("%.axaml$") then
    xaml = file
    local cb = file .. ".cs"
    if vim.fn.filereadable(cb) == 1 or vim.fn.bufloaded(cb) == 1 then
      code_behind = vim.fs.normalize(cb)
    end
  elseif lower:match("%.xaml%.cs$") or lower:match("%.axaml%.cs$") then
    code_behind = file
    local x = file:gsub("%.[Cc][Ss]$", "")
    if vim.fn.filereadable(x) == 1 or vim.fn.bufloaded(x) == 1 then
      xaml = vim.fs.normalize(x)
    end
  elseif lower:match("%.cs$") then
    local stem = vim.fn.fnamemodify(file, ":t:r")
    if stem:match("ViewModel$") then
      viewmodel = file
      vm_class = stem
      -- 1. 在项目 .xaml 中按 d:DataContext 反查；若多个视图共享同一 ViewModel（如子控件），
      --    优先与 ViewModel 名前缀匹配的 Window/View/Page（例如 SettingsViewModel -> SettingsWindow.xaml）
      local base = stem:gsub("ViewModel$", "")
      local base_low = base:lower()
      local preferred_stems = {
        [base_low .. "window"] = 0,
        [base_low .. "view"] = 1,
        [base_low .. "page"] = 2,
        [base_low .. "dialog"] = 3,
        [base_low .. "control"] = 4,
        [base_low] = 5,
      }
      local matches = {}
      for _, path in ipairs(find_source_files(root, project, { "xaml", "axaml" })) do
        local cls = M.parse_design_datacontext(read_text(path))
        if cls == stem then
          local xstem = vim.fn.fnamemodify(path, ":t:r"):lower()
          local rank = preferred_stems[xstem] or (xstem:match("window$") and 10 or 20)
          matches[#matches + 1] = { path = vim.fs.normalize(path), rank = rank }
        end
      end
      if #matches > 0 then
        table.sort(matches, function(a, b)
          if a.rank ~= b.rank then
            return a.rank < b.rank
          end
          return a.path < b.path
        end)
        xaml = matches[1].path
      end
      -- 2. 若未写 d:DataContext，按命名约定反查
      if not xaml then
        for _, suffix in ipairs({ "Window", "View", "Page", "Control", "Dialog", "" }) do
          local candidate = find_file_by_stem(root, project, base .. suffix, ".xaml")
          if candidate then
            xaml = candidate
            break
          end
        end
      end
      if xaml then
        local cb = xaml .. ".cs"
        if vim.fn.filereadable(cb) == 1 or vim.fn.bufloaded(cb) == 1 then
          code_behind = vim.fs.normalize(cb)
        end
      end
    end
  end

  -- 从 XAML / Code-behind 解析 ViewModel
  if not viewmodel and xaml then
    local xaml_text = read_text(xaml)
    local cls, clr_ns = M.parse_design_datacontext(xaml_text)
    if not cls and code_behind then
      local cb_text = read_text(code_behind)
      cls = cb_text:match("([%a_][%w_]*ViewModel)%f[^%w_]")
    end
    if not cls then
      local stem = vim.fn.fnamemodify(xaml, ":t:r")
      local base = stem:gsub("(Window|Page|UserControl|Control|View|Dialog)$", "")
      if base == "" then
        base = stem
      end
      cls = base .. "ViewModel"
    end
    vm_class = cls

    -- 优先按 clr-namespace 精确拼路径，其次项目源码目录按文件名匹配
    local xaml_proj = file_manager.project_for(xaml) or project
    if xaml_proj and clr_ns then
      local proj_ns = core.project_namespace(xaml_proj)
      local rel_ns = clr_ns
      if vim.startswith(clr_ns, proj_ns .. ".") then
        rel_ns = clr_ns:sub(#proj_ns + 2)
      end
      local sub_path = rel_ns:gsub("%.", "/") .. "/" .. cls .. ".cs"
      local exact = vim.fs.normalize(vim.fs.joinpath(core.project_dir(xaml_proj), sub_path))
      if vim.fn.filereadable(exact) == 1 or vim.fn.bufloaded(exact) == 1 then
        viewmodel = exact
      end
    end
    if not viewmodel and cls then
      viewmodel = find_file_by_stem(root, xaml_proj, cls, ".cs")
    end
  end

  return {
    xaml = xaml,
    code_behind = code_behind,
    viewmodel = viewmodel,
    vm_class = vm_class,
    root = root,
  }
end

--- 扫描 XAML 中的可绑定控件（支持多行标签与带前缀控件如 ui:AppBarButton）
--- @param xaml_text string
--- @return table[]
function M.collect_controls(xaml_text)
  local clean = mask_xml_comments(xaml_text or "")
  local items = {}

  -- 计算字节偏移对应的 1-based 行号
  local line_starts = { 1 }
  local pos = 1
  while true do
    local nl = clean:find("\n", pos, true)
    if not nl then
      break
    end
    line_starts[#line_starts + 1] = nl + 1
    pos = nl + 1
  end
  local function line_of(offset)
    local lo, hi = 1, #line_starts
    while lo < hi do
      local mid = math.floor((lo + hi + 1) / 2)
      if line_starts[mid] <= offset then
        lo = mid
      else
        hi = mid - 1
      end
    end
    return lo
  end

  -- 逐标签扫描（跳过 </...>、<?...?>、<!...>）
  local i = 1
  local len = #clean
  while i <= len do
    local lt = clean:find("<", i, true)
    if not lt then
      break
    end
    local next_ch = clean:sub(lt + 1, lt + 1)
    if next_ch == "/" or next_ch == "?" or next_ch == "!" then
      local gt = clean:find(">", lt + 1, true)
      i = gt and (gt + 1) or (len + 1)
    else
      -- 解析标签直到引号外的 '>'
      local j = lt + 1
      local quote = nil
      while j <= len do
        local ch = clean:sub(j, j)
        if quote then
          if ch == quote then
            quote = nil
          end
        else
          if ch == '"' or ch == "'" then
            quote = ch
          elseif ch == ">" then
            break
          end
        end
        j = j + 1
      end
      if j > len then
        break
      end

      local raw = clean:sub(lt, j)
      local tag = raw:match("^<%s*([%a_][%w_%.:%-]*)")
      if tag and not tag:find(".", 1, true) then
        local kind = tag:match(":([^:]+)$") or tag
        local attrs = raw:sub(#tag + 2, -2)
        local self_closing = attrs:match("/%s*$") ~= nil
        local xname = extract_attr(attrs, "x:Name") or extract_attr(attrs, "Name")
        if xname or INTERACTIVE_KINDS[kind] then
          local label = extract_attr(attrs, "Label")
            or extract_attr(attrs, "Content")
            or extract_attr(attrs, "Header")
            or extract_attr(attrs, "Title")
            or extract_attr(attrs, "ToolTip")
          local cmd = extract_attr(attrs, "Command")
          items[#items + 1] = {
            tag = tag,
            kind = kind,
            name = xname,
            label = label,
            command = cmd,
            start_line = line_of(lt),
            end_line = line_of(j),
            self_closing = self_closing,
            supports_command = COMMAND_CONTROLS[kind] == true,
          }
        end
      end
      i = j + 1
    end
  end

  return items
end

--- 扫描 ViewModel 中的 [RelayCommand] 与 ICommand 属性
--- @param vm_text string
--- @return { name: string, kind: string, method?: string }[]
function M.collect_commands(vm_text)
  local clean = mask_cs_comments(vm_text or "")
  local lines = vim.split(clean, "\n", { plain = true })
  local found = {}
  local seen = {}

  local function add(name, kind, method)
    if not name or name == "" or seen[name] then
      return
    end
    seen[name] = true
    found[#found + 1] = { name = name, kind = kind, method = method }
  end

  local pending_relay = false
  for _, line in ipairs(lines) do
    local trimmed = vim.trim(line)
    if trimmed:match("^%[RelayCommand") then
      pending_relay = true
    elseif pending_relay then
      if trimmed == "" or trimmed:match("^%[") then
        -- 保持等待下一个属性/方法签名
      else
        local method = trimmed:match("([%a_][%w_]*)%s*%(")
        if method then
          local base = method:gsub("Async$", "")
          add(base .. "Command", "RelayCommand", method)
        end
        pending_relay = false
      end
    end

    -- 显式 ICommand / IRelayCommand / RelayCommand 属性
    local prop = trimmed:match("public%s+[%w_<>,%.%s%?]*Command[%w_<>%?]*%s+([%a_][%w_]*)%s*[%{%=]")
    if prop then
      add(prop, "ICommand")
    end
  end

  table.sort(found, function(a, b)
    return a.name < b.name
  end)
  return found
end

--- 扫描 Code-behind 中已有的事件处理器方法
--- @param cb_text string
--- @return string[]
function M.collect_event_handlers(cb_text)
  local clean = mask_cs_comments(cb_text or "")
  local names = {}
  local seen = {}
  for name in clean:gmatch("void%s+([%a_][%w_]*)%s*%(%s*object%?*%s+[%a_][%w_]*%s*,") do
    if not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

--- 为控件返回常用路由事件列表
--- @param kind string
--- @return { name: string, args: string }[]
function M.events_for(kind)
  return EVENTS[kind] or { { name = "Loaded", args = "RoutedEventArgs" } }
end

--- 在 XAML 行列表中为指定控件写入或更新属性（返回新行列表与目标行号）
--- @param lines string[]
--- @param item table
--- @param attr string
--- @param value string
--- @return string[] updated_slice, number start_line, number end_line
function M.build_xaml_attr_edit(lines, item, attr, value)
  local slice = {}
  for l = item.start_line, item.end_line do
    slice[#slice + 1] = lines[l] or ""
  end
  local joined = table.concat(slice, "\n")
  local pat_dq = "(%f[%w_:]" .. attr .. '%s*=%s*)"[^"]*"'
  local pat_sq = "(%f[%w_:]" .. attr .. "%s*=%s*)'[^']*'"
  local escaped_val = value:gsub("%%", "%%%%")

  if joined:match(pat_dq) then
    joined = joined:gsub(pat_dq, '%1"' .. escaped_val .. '"', 1)
    return vim.split(joined, "\n", { plain = true }), item.start_line, item.end_line
  elseif joined:match(pat_sq) then
    joined = joined:gsub(pat_sq, '%1"' .. escaped_val .. '"', 1)
    return vim.split(joined, "\n", { plain = true }), item.start_line, item.end_line
  end

  local attr_text = ('%s="%s"'):format(attr, value)
  if #slice == 1 then
    local line = slice[1]
    if item.self_closing then
      line = line:gsub("(%s*)/>(%s*)$", " " .. attr_text .. " />%2", 1)
    else
      line = line:gsub("(%s*)>(%s*)$", " " .. attr_text .. ">%2", 1)
    end
    return { line }, item.start_line, item.end_line
  end

  -- 多行标签：沿用最后一行属性的缩进，在最后一行闭合符前插入新属性行
  local indent = slice[#slice]:match("^(%s*)") or "    "
  local last_line = slice[#slice]
  local close_suffix = item.self_closing and " />" or ">"
  local stripped = last_line:gsub("%s*/?>%s*$", "")
  slice[#slice] = stripped
  slice[#slice + 1] = indent .. attr_text .. close_suffix
  return slice, item.start_line, item.end_line
end

--- 屏蔽 C# 注释、字符串字面量与字符字面量（保留换行符），避免大括号计数被字面量干扰
local function mask_cs_code(text)
  local out = {}
  local i, n = 1, #(text or "")
  while i <= n do
    local ch = text:sub(i, i)
    local nxt = text:sub(i + 1, i + 1)
    if ch == "/" and nxt == "/" then
      local nl = text:find("\n", i + 2, true)
      if nl then
        out[#out + 1] = "\n"
        i = nl + 1
      else
        break
      end
    elseif ch == "/" and nxt == "*" then
      local close = text:find("*/", i + 2, true)
      local seg = close and text:sub(i, close + 1) or text:sub(i)
      out[#out + 1] = seg:gsub("[^\n]", " ")
      i = close and (close + 2) or (n + 1)
    elseif (ch == "@" and nxt == '"') or (ch == "$" and nxt == "@" and text:sub(i + 2, i + 2) == '"') or (ch == "@" and nxt == "$" and text:sub(i + 2, i + 2) == '"') then
      -- 逐字字符串 @"..." / $@"..." / @$"..."（"" 为转义）
      local start_q = text:find('"', i, true)
      local j = start_q + 1
      while j <= n do
        local c = text:sub(j, j)
        if c == '"' then
          if text:sub(j + 1, j + 1) == '"' then
            j = j + 2
          else
            j = j + 1
            break
          end
        else
          if c == "\n" then
            out[#out + 1] = "\n"
          end
          j = j + 1
        end
      end
      out[#out + 1] = " "
      i = j
    elseif ch == '"' or ch == "'" then
      local quote = ch
      local j = i + 1
      while j <= n do
        local c = text:sub(j, j)
        if c == "\\" then
          j = j + 2
        elseif c == quote then
          j = j + 1
          break
        elseif c == "\n" then
          out[#out + 1] = "\n"
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      out[#out + 1] = " "
      i = j
    else
      out[#out + 1] = ch
      i = i + 1
    end
  end
  return table.concat(out)
end

--- 计算在 C# 类体结束大括号前插入新成员的行号与缩进
--- @param cs_text string
--- @return number|nil insert_row_0based, string indent
function M.find_class_insert_row(cs_text)
  local raw_lines = vim.split(cs_text or "", "\n", { plain = true })
  local clean_lines = vim.split(mask_cs_code(cs_text or ""), "\n", { plain = true })
  local class_line
  for i, line in ipairs(clean_lines) do
    if line:match("%f[%w_]class%s+[%a_][%w_]*") then
      class_line = i
      break
    end
  end
  if not class_line then
    return nil, "    "
  end
  local depth = 0
  local opened = false
  local close_line
  for i = class_line, #clean_lines do
    local clean = clean_lines[i] or ""
    local _, opens = clean:gsub("{", "")
    local _, closes = clean:gsub("}", "")
    if opens > 0 then
      opened = true
    end
    depth = depth + opens - closes
    if opened and depth == 0 then
      close_line = i
      break
    end
  end
  if not close_line then
    return nil, "    "
  end
  local class_indent = (raw_lines[close_line] or ""):match("^(%s*)") or ""
  return close_line - 1, class_indent .. "    "
end

local function control_label(item)
  local parts = { item.tag }
  if item.name then
    parts[#parts + 1] = "#" .. item.name
  end
  if item.label and item.label ~= "" then
    parts[#parts + 1] = '"' .. item.label .. '"'
  end
  if item.command and item.command ~= "" then
    parts[#parts + 1] = "[" .. item.command .. "]"
  end
  return ("%s  (L%d)"):format(table.concat(parts, " "), item.start_line)
end

local function suggest_identifier(item, fallback)
  local base = item.name or item.kind or fallback or "Action"
  base = base:gsub("[^%w_]", "")
  if base == "" or base:match("^%d") then
    base = fallback or "Action"
  end
  return (base:gsub("^%l", string.upper))
end

local function apply_edits(ctx, item, attr, attr_value, cs_target, cs_lines, summary)
  vim.ui.select({ "确认写入", "取消" }, { prompt = "4/4 " .. summary }, function(choice)
    if choice ~= "确认写入" then
      return
    end
    local xaml_buf = editable_buf(ctx.xaml)
    if not xaml_buf then
      return
    end
    local cs_buf
    if cs_target and cs_lines then
      cs_buf = editable_buf(cs_target)
      if not cs_buf then
        return
      end
    end

    local cur_lines = api.nvim_buf_get_lines(xaml_buf, 0, -1, false)
    if ctx.xaml_snapshot and table.concat(cur_lines, "\n") ~= ctx.xaml_snapshot then
      return warn("XAML 文件在等待确认期间已改动，请重新运行 :WpfConnect")
    end
    local updated, s_line, e_line = M.build_xaml_attr_edit(cur_lines, item, attr, attr_value)
    vim.bo[xaml_buf].buflisted = true
    api.nvim_buf_set_lines(xaml_buf, s_line - 1, e_line, false, updated)

    if cs_buf and cs_lines then
      local cs_text = table.concat(api.nvim_buf_get_lines(cs_buf, 0, -1, false), "\n")
      local insert_row, indent = M.find_class_insert_row(cs_text)
      if not insert_row then
        warn("无法定位 C# 类结束位置：" .. vim.fs.basename(cs_target))
      else
        local indented = { "" }
        for _, line in ipairs(cs_lines) do
          indented[#indented + 1] = line == "" and "" or (indent .. line)
        end
        vim.bo[cs_buf].buflisted = true
        api.nvim_buf_set_lines(cs_buf, insert_row, insert_row, false, indented)
        if api.nvim_get_current_buf() ~= cs_buf then
          vim.cmd("sbuffer " .. cs_buf)
        end
        api.nvim_win_set_cursor(0, { insert_row + #indented - 1, #indent + 4 })
        info(("已更新 %s 并生成方法于 %s（请检查并保存）"):format(vim.fs.basename(ctx.xaml), vim.fs.basename(cs_target)))
        return
      end
    end

    if api.nvim_get_current_buf() ~= xaml_buf then
      vim.cmd("edit " .. vim.fn.fnameescape(ctx.xaml))
    end
    api.nvim_win_set_cursor(0, { s_line, 0 })
    info(("已写入 %s=\"%s\" 到 %s"):format(attr, attr_value, vim.fs.basename(ctx.xaml)))
  end)
end

local function choose_command(ctx, item)
  local vm_text = read_text(ctx.viewmodel)
  local commands = M.collect_commands(vm_text)
  local options = {}
  if ctx.viewmodel then
    options[#options + 1] = { create = true, label = "新建 [RelayCommand] 方法…" }
  end
  options[#options + 1] = { manual = true, label = "手动输入绑定名…" }
  for _, cmd in ipairs(commands) do
    options[#options + 1] = { name = cmd.name, label = ("%s  (%s)"):format(cmd.name, cmd.kind) }
  end

  vim.ui.select(options, {
    prompt = "3/4 选择 ViewModel Command · " .. control_label(item),
    format_item = function(o)
      return o.label
    end,
  }, function(sel)
    if not sel then
      return
    end
    if sel.name then
      local binding = "{Binding " .. sel.name .. "}"
      return apply_edits(
        ctx,
        item,
        "Command",
        binding,
        nil,
        nil,
        ("写入 Command=\"%s\" 到 %s"):format(binding, vim.fs.basename(ctx.xaml))
      )
    end
    if sel.manual then
      local default = suggest_identifier(item, "Action") .. "Command"
      vim.ui.input({ prompt = "3/4 输入 Command 名称：", default = default }, function(name)
        name = vim.trim(name or "")
        if not name:match("^[%a_][%w_%.]*$") then
          return warn("无效的 Command 名称")
        end
        local binding = "{Binding " .. name .. "}"
        apply_edits(
          ctx,
          item,
          "Command",
          binding,
          nil,
          nil,
          ("写入 Command=\"%s\" 到 %s"):format(binding, vim.fs.basename(ctx.xaml))
        )
      end)
      return
    end
    if sel.create then
      local default_method = suggest_identifier(item, "Execute")
      vim.ui.input({ prompt = "3/4 输入 [RelayCommand] 方法名（自动生成 *Command）：", default = default_method }, function(method)
        method = vim.trim(method or "")
        if not method:match("^[%a_][%w_]*$") then
          return warn("请输入有效的 C# 方法名")
        end
        local cmd_name = method:gsub("Async$", "") .. "Command"
        local binding = "{Binding " .. cmd_name .. "}"
        local cs_lines = {
          "[RelayCommand]",
          ("private void %s()"):format(method),
          "{",
          "    // TODO",
          "}",
        }
        apply_edits(
          ctx,
          item,
          "Command",
          binding,
          ctx.viewmodel,
          cs_lines,
          ("在 %s 新建 [RelayCommand] %s() 并绑定 %s"):format(vim.fs.basename(ctx.viewmodel), method, binding)
        )
      end)
    end
  end)
end

local function choose_event_handler(ctx, item, ev)
  local cb_text = read_text(ctx.code_behind)
  local handlers = M.collect_event_handlers(cb_text)
  local options = {}
  if ctx.code_behind then
    options[#options + 1] = { create = true, label = "新建事件处理器方法…" }
  end
  for _, h in ipairs(handlers) do
    options[#options + 1] = { name = h, label = h }
  end
  if #options == 0 then
    options[#options + 1] = { manual = true, label = "仅写入 XAML 事件名…" }
  end

  vim.ui.select(options, {
    prompt = ("3/4 事件处理器 · %s.%s"):format(item.name or item.tag, ev.name),
    format_item = function(o)
      return o.label
    end,
  }, function(sel)
    if not sel then
      return
    end
    if sel.name then
      return apply_edits(
        ctx,
        item,
        ev.name,
        sel.name,
        nil,
        nil,
        ("写入 %s=\"%s\" 到 %s"):format(ev.name, sel.name, vim.fs.basename(ctx.xaml))
      )
    end
    local suggested = (item.name and (item.name .. "_" .. ev.name)) or ("On" .. suggest_identifier(item, "") .. ev.name)
    vim.ui.input({ prompt = "3/4 输入事件处理器方法名：", default = suggested }, function(name)
      name = vim.trim(name or "")
      if not name:match("^[%a_][%w_]*$") then
        return warn("请输入有效的 C# 方法名")
      end
      if sel.manual or not ctx.code_behind then
        return apply_edits(
          ctx,
          item,
          ev.name,
          name,
          nil,
          nil,
          ("写入 %s=\"%s\" 到 %s"):format(ev.name, name, vim.fs.basename(ctx.xaml))
        )
      end
      local cs_lines = {
        ("private void %s(object sender, %s e)"):format(name, ev.args or "RoutedEventArgs"),
        "{",
        "    // TODO",
        "}",
      }
      apply_edits(
        ctx,
        item,
        ev.name,
        name,
        ctx.code_behind,
        cs_lines,
        ("在 %s 新建 %s 并绑定 %s"):format(vim.fs.basename(ctx.code_behind), name, ev.name)
      )
    end)
  end)
end

local function choose_target_action(ctx, item)
  local actions = {}
  if item.supports_command then
    local vm_hint = ctx.viewmodel and (" → " .. vim.fs.basename(ctx.viewmodel)) or ""
    actions[#actions + 1] = { kind = "command", label = "Command（MVVM 绑定" .. vm_hint .. "）" }
  end
  for _, ev in ipairs(M.events_for(item.kind)) do
    actions[#actions + 1] = { kind = "event", ev = ev, label = ("%s（Code-behind · %s）"):format(ev.name, ev.args) }
  end
  actions[#actions + 1] = { kind = "custom_event", label = "手动输入事件名…" }

  vim.ui.select(actions, {
    prompt = "2/4 选择绑定方式 / 事件 · " .. control_label(item),
    format_item = function(a)
      return a.label
    end,
  }, function(act)
    if not act then
      return
    end
    if act.kind == "command" then
      return choose_command(ctx, item)
    elseif act.kind == "event" then
      return choose_event_handler(ctx, item, act.ev)
    elseif act.kind == "custom_event" then
      vim.ui.input({ prompt = "2/4 输入 WPF 事件名（如 Click / Loaded）：" }, function(name)
        name = vim.trim(name or "")
        if not name:match("^[%a_][%w_]*$") then
          return warn("无效的事件名")
        end
        choose_event_handler(ctx, item, { name = name, args = "RoutedEventArgs" })
      end)
    end
  end)
end

--- 主入口：:WpfConnect [控件过滤名] / <leader>Ws
function M.pick(requested)
  local current = vim.fs.normalize(api.nvim_buf_get_name(0))
  if not current:lower():match("%.xaml$") and not current:lower():match("%.axaml$") and not current:lower():match("%.cs$") then
    return warn("请在 .xaml、.xaml.cs 或 *ViewModel.cs 文件中使用")
  end
  local ctx = M.resolve_context(current)
  if not ctx.xaml then
    return warn("未找到关联的 .xaml 文件，请先打开目标 XAML")
  end
  local xaml_text = read_text(ctx.xaml)
  ctx.xaml_snapshot = xaml_text
  local items = M.collect_controls(xaml_text)
  if #items == 0 then
    return warn("未在 " .. vim.fs.basename(ctx.xaml) .. " 中找到可绑定控件")
  end

  -- 若当前就在 XAML 文件中，把光标所在控件排到最前面方便直接回车
  if current:lower() == ctx.xaml:lower() then
    local row = api.nvim_win_get_cursor(0)[1]
    for idx, item in ipairs(items) do
      if row >= item.start_line and row <= item.end_line then
        if idx > 1 then
          table.remove(items, idx)
          table.insert(items, 1, item)
        end
        break
      end
    end
  end

  if requested and requested ~= "" then
    local q = requested:lower()
    local matched = {}
    for _, item in ipairs(items) do
      if
        (item.name and item.name:lower():find(q, 1, true))
        or (item.label and item.label:lower():find(q, 1, true))
        or item.tag:lower():find(q, 1, true)
      then
        matched[#matched + 1] = item
      end
    end
    if #matched == 1 then
      return choose_target_action(ctx, matched[1])
    end
    if #matched > 1 then
      items = matched
    end
  end

  vim.ui.select(items, {
    prompt = ("1/4 选择控件 · %s"):format(vim.fs.basename(ctx.xaml)),
    format_item = control_label,
  }, function(item)
    if item then
      choose_target_action(ctx, item)
    end
  end)
end

return M
