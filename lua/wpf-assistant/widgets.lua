-- WPF Assistant - 控件分类双栏面板、控件管理器与属性编辑（对齐 qt-assistant core/widgets.lua）
-- 功能：
--   1. 分类双栏插入面板：左栏分类目录 + 搜索，右栏属性草稿（枚举下拉）+ Grid 预览（:WpfInsertWidget / <leader>Wi）；
--   2. 控件管理器：层级树、定位、属性、重命名（同步代码引用）、移动、复制、删除、检查（:WpfWidgets / <leader>WI）；
--   3. 属性编辑：枚举属性下拉选择，其余属性手动输入（:WpfWidgetProperties / <leader>Wv）。
-- 所有编辑仅作用于缓冲区（可撤销，不强行写盘）。

local M = {}
local api = vim.api

local bindings = require("wpf-assistant.bindings")
local core = require("wpf-assistant.core")
local dropdown = require("wpf-assistant.property_dropdown")

local function warn(msg)
  core.warn(msg)
end

local function info(msg)
  core.info(msg)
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

local function extract_attr(attrs, name)
  -- 词边界含 . 和 :：排除 AutomationProperties.Name 等附加属性，也避免命中 x:Name / TargetName
  return attrs:match("%f[%w_.:]" .. name .. '%s*=%s*"([^"]*)"')
    or attrs:match("%f[%w_.:]" .. name .. "%s*=%s*'([^']*)'")
end

local function mask_xml_comments(text)
  return (text:gsub("<!%-%-.-%-%->", function(s)
    return s:gsub("[^\n]", " ")
  end))
end

-- ==================== 控件目录（与 Demo.XamlDesigner 分类一致） ====================

M.CATEGORIES = {
  {
    name = "常用控件",
    items = {
      { kind = "Button", label = "按钮", text_attr = "Content" },
      { kind = "CheckBox", label = "复选框", text_attr = "Content" },
      { kind = "RadioButton", label = "单选框", text_attr = "Content" },
      { kind = "ComboBox", label = "下拉框" },
      { kind = "ToggleButton", label = "开关按钮", text_attr = "Content" },
      { kind = "RepeatButton", label = "连发按钮", text_attr = "Content" },
      { kind = "Slider", label = "滑块" },
      { kind = "ProgressBar", label = "进度条" },
      { kind = "Image", label = "图片" },
    },
  },
  {
    name = "布局容器",
    items = {
      { kind = "Grid", label = "网格布局" },
      { kind = "StackPanel", label = "堆叠布局" },
      { kind = "WrapPanel", label = "自动换行布局" },
      { kind = "DockPanel", label = "停靠布局" },
      { kind = "Canvas", label = "画布" },
      { kind = "Border", label = "边框容器" },
      { kind = "UniformGrid", label = "均匀网格" },
      { kind = "Viewbox", label = "缩放容器" },
      { kind = "ScrollViewer", label = "滚动容器" },
      { kind = "GridSplitter", label = "分割条" },
      { kind = "GroupBox", label = "分组框", text_attr = "Header" },
      { kind = "Expander", label = "折叠面板", text_attr = "Header" },
      { kind = "TabControl", label = "选项卡" },
      { kind = "Separator", label = "分隔线" },
    },
  },
  {
    name = "文本与输入",
    items = {
      { kind = "TextBlock", label = "文本显示", text_attr = "Text" },
      { kind = "TextBox", label = "文本输入框", text_attr = "Text" },
      { kind = "PasswordBox", label = "密码框" },
      { kind = "RichTextBox", label = "富文本框" },
      { kind = "Label", label = "标签", text_attr = "Content" },
      { kind = "AccessText", label = "快捷键文本", text_attr = "Text" },
    },
  },
  {
    name = "列表与数据",
    items = {
      { kind = "ListBox", label = "列表" },
      { kind = "ListView", label = "数据列表" },
      { kind = "DataGrid", label = "表格" },
      { kind = "TreeView", label = "树形控件" },
    },
  },
  {
    name = "导航与菜单",
    items = {
      { kind = "Menu", label = "菜单栏" },
      { kind = "MenuItem", label = "菜单项", text_attr = "Header" },
      { kind = "ContextMenu", label = "右键菜单" },
      { kind = "ToolBar", label = "工具栏" },
      { kind = "StatusBar", label = "状态栏" },
      { kind = "TabItem", label = "选项卡页", text_attr = "Header" },
      { kind = "Frame", label = "页面框架" },
    },
  },
  {
    name = "日期与时间",
    items = {
      { kind = "DatePicker", label = "日期选择" },
      { kind = "Calendar", label = "日历" },
    },
  },
  {
    name = "媒体与图形",
    items = {
      { kind = "MediaElement", label = "媒体播放" },
      { kind = "Viewport3D", label = "3D 视图" },
    },
  },
}

local CONTAINER_KINDS = {
  Grid = true, StackPanel = true, DockPanel = true, WrapPanel = true, UniformGrid = true,
  Canvas = true, ScrollViewer = true, Border = true, GroupBox = true, TabControl = true,
  TabItem = true, Expander = true, Window = true, UserControl = true, Page = true,
  ContentControl = true, Viewbox = true, Frame = true, Menu = true, StatusBar = true,
}

local COMMON_PROPS = {
  "Margin", "Padding", "HorizontalAlignment", "VerticalAlignment", "Background", "Foreground",
  "FontSize", "FontWeight", "MinWidth", "MaxWidth", "MinHeight", "MaxHeight",
  "IsEnabled", "Visibility", "ToolTip", "Opacity",
}

-- ==================== XAML 树解析 ====================

--- 收集 XAML 全部元素（含容器与未命名元素），带深度与路径；行号与原文对齐
--- @param xaml_text string
--- @return table[]
function M.collect_tree(xaml_text)
  local clean = mask_xml_comments(xaml_text or "")
  local items = {}
  local stack = {}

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

  local i = 1
  local len = #clean
  while i <= len do
    local lt = clean:find("<", i, true)
    if not lt then
      break
    end
    local ch = clean:sub(lt + 1, lt + 1)
    if ch == "/" then
      -- 闭合标签：出栈并记录元素结束行
      local gt = clean:find(">", lt + 1, true)
      local top = #stack > 0 and table.remove(stack) or nil
      if top then
        items[top].end_line = line_of(lt)
      end
      i = gt and (gt + 1) or (len + 1)
    elseif ch == "?" or ch == "!" then
      local gt = clean:find(">", lt + 1, true)
      i = gt and (gt + 1) or (len + 1)
    else
      -- 开标签：扫描到引号外的 '>'
      local j = lt + 1
      local quote = nil
      while j <= len do
        local c = clean:sub(j, j)
        if quote then
          if c == quote then
            quote = nil
          end
        else
          if c == '"' or c == "'" then
            quote = c
          elseif c == ">" then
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
        local name = extract_attr(attrs, "x:Name") or extract_attr(attrs, "Name")
        local label = extract_attr(attrs, "Label")
          or extract_attr(attrs, "Content")
          or extract_attr(attrs, "Header")
          or extract_attr(attrs, "Text")
        local path_parts = {}
        for _, idx in ipairs(stack) do
          local ancestor = items[idx]
          path_parts[#path_parts + 1] = ancestor and (ancestor.name or ancestor.kind) or "?"
        end
        local display = name or kind
        path_parts[#path_parts + 1] = display
        items[#items + 1] = {
          tag = tag,
          kind = kind,
          name = name,
          label = label,
          attrs = attrs,
          depth = #stack,
          path = table.concat(path_parts, " └ "),
          start_line = line_of(lt),
          end_line = line_of(j),
          self_closing = self_closing,
          container = CONTAINER_KINDS[kind] == true or name ~= nil,
        }
        if not self_closing then
          table.insert(stack, #items)
        end
      end
      i = j + 1
    end
  end
  return items
end

--- 收集项目里的 UserControl / 自定义控件（供向导「自定义控件」分组）
local function custom_controls(ctx)
  local found = {}
  local seen = {}
  local search_root = core.project_root()
  local xamls = core.find_by_extension(search_root, { "xaml", "axaml" }, { skip = core.skip_dirs })
  for _, path in ipairs(xamls) do
    if path ~= ctx.xaml then
      local head = table.concat(vim.list_slice(vim.fn.readfile(path), 1, 6), "\n")
      local cls = head:match('<%w+%s+[^>]-x:Class%s*=%s*"([^"]+)"')
      local stem = vim.fn.fnamemodify(path, ":t:r")
      if cls or head:find("<UserControl", 1, true) then
        if not seen[stem] then
          seen[stem] = true
          found[#found + 1] = { tag = "local:" .. stem, kind = stem, label = "自定义控件 · " .. (cls and vim.split(cls, "%.")[#vim.split(cls, "%.")] or stem) }
        end
      end
    end
  end
  return found
end

-- ==================== 代码生成与插入 ====================

--- 生成控件 XAML 行
--- @param kind string 控件类型
--- @param props table { name, text, width, height, tooltip, enabled, visible, margin, grid_row, grid_col, text_attr }
--- @return string[]
local function build_widget_lines(kind, props)
  local attrs = {}
  if props.name and props.name ~= "" then
    attrs[#attrs + 1] = { "x:Name", props.name }
  end
  if props.text and props.text ~= "" and props.text_attr then
    attrs[#attrs + 1] = { props.text_attr, props.text }
  end
  if props.width and props.width ~= "" then
    attrs[#attrs + 1] = { "Width", props.width }
  end
  if props.height and props.height ~= "" then
    attrs[#attrs + 1] = { "Height", props.height }
  end
  if props.margin and props.margin ~= "" then
    attrs[#attrs + 1] = { "Margin", props.margin }
  end
  if props.horizontal_alignment and props.horizontal_alignment ~= "" then
    attrs[#attrs + 1] = { "HorizontalAlignment", props.horizontal_alignment }
  end
  if props.vertical_alignment and props.vertical_alignment ~= "" then
    attrs[#attrs + 1] = { "VerticalAlignment", props.vertical_alignment }
  end
  if props.enabled == false then
    attrs[#attrs + 1] = { "IsEnabled", "False" }
  end
  if props.visibility and props.visibility ~= "" then
    attrs[#attrs + 1] = { "Visibility", props.visibility }
  elseif props.visible == false then
    attrs[#attrs + 1] = { "Visibility", "Collapsed" }
  end
  if props.tooltip and props.tooltip ~= "" then
    attrs[#attrs + 1] = { "ToolTip", props.tooltip }
  end
  if props.grid_row then
    attrs[#attrs + 1] = { "Grid.Row", tostring(props.grid_row) }
  end
  if props.grid_col then
    attrs[#attrs + 1] = { "Grid.Column", tostring(props.grid_col) }
  end

  if #attrs == 0 then
    return { ("<%s />"):format(kind) }
  end
  if #attrs <= 2 then
    local parts = {}
    for _, pair in ipairs(attrs) do
      parts[#parts + 1] = ('%s="%s"'):format(pair[1], pair[2])
    end
    return { ("<%s %s />"):format(kind, table.concat(parts, " ")) }
  end
  -- 属性较多时多行排版
  local out = { ("<%s"):format(kind) }
  for _, pair in ipairs(attrs) do
    out[#out + 1] = ('    %s="%s"'):format(pair[1], pair[2])
  end
  out[#out + 1] = " />"
  return out
end

--- 把子控件行插入父容器区域；返回 { lines, replace_start, replace_end, child_start, child_end }
--- @param lines string[] 当前 XAML 全部行
--- @param parent table collect_tree 的容器条目
--- @param child_lines string[]
local function insert_into_parent(lines, parent, child_lines)
  local slice = {}
  for l = parent.start_line, parent.end_line do
    slice[#slice + 1] = lines[l] or ""
  end
  local parent_indent = slice[1]:match("^(%s*)") or ""
  local child_indent = parent_indent .. "    "
  local indented = {}
  for _, line in ipairs(child_lines) do
    indented[#indented + 1] = child_indent .. line
  end

  if parent.self_closing then
    -- <Grid /> → 展开为三段
    local open_line = slice[1]:gsub("%s*/>%s*$", ">")
    local out = { open_line }
    vim.list_extend(out, indented)
    out[#out + 1] = parent_indent .. ("</%s>"):format(parent.tag)
    return { lines = out, replace_start = parent.start_line, replace_end = parent.end_line,
      child_start = parent.start_line + 1, child_end = parent.start_line + #indented }
  end

  if parent.end_line == parent.start_line then
    -- 单行 <Grid><Button/></Grid>：拆开
    local line = slice[1]
    local close_pos = line:match(".*()</%s*" .. parent.tag .. "%s*>")
      or line:match(".*()</%s*[^>]+>%s*$")
    if close_pos then
      local head = line:sub(1, close_pos - 1):gsub("%s*$", "")
      local close_tag = line:sub(close_pos)
      local out = { head .. ">" }
      vim.list_extend(out, indented)
      out[#out + 1] = parent_indent .. close_tag:gsub("^%s*", "")
      return { lines = out, replace_start = parent.start_line, replace_end = parent.end_line,
        child_start = parent.start_line + 1, child_end = parent.start_line + #indented }
    end
  end

  -- 闭合标签独立成行（或最后一行）：插在它之前
  local last = slice[#slice]
  if last:match("^%s*</") then
    local out = {}
    for idx = 1, #slice - 1 do
      out[#out + 1] = slice[idx]
    end
    vim.list_extend(out, indented)
    out[#out + 1] = last
    return { lines = out, replace_start = parent.start_line, replace_end = parent.end_line,
      child_start = parent.start_line + #slice, child_end = parent.start_line + #slice - 1 + #indented }
  end

  -- 兜底：整段替换为 原内容 + 子控件（闭合在行内的情况）
  local out = {}
  vim.list_extend(out, slice)
  vim.list_extend(out, indented)
  return { lines = out, replace_start = parent.start_line, replace_end = parent.end_line,
    child_start = parent.start_line + #slice, child_end = parent.start_line + #slice - 1 + #indented }
end

-- ==================== 插入入口（分类双栏面板） ====================

local function identifier_ok(name)
  return type(name) == "string" and name:match("^[%a_][%w_]*$") ~= nil
end

--- 返回供双栏面板使用的完整分类列表（含当前项目自定义控件）
--- @param ctx? table
--- @return table[]
function M.category_groups(ctx)
  local groups = {}
  for _, cat in ipairs(M.CATEGORIES) do
    groups[#groups + 1] = { name = cat.name, items = cat.items }
  end
  local custom = ctx and custom_controls(ctx) or {}
  if #custom > 0 then
    local items = {}
    for _, entry in ipairs(custom) do
      items[#items + 1] = { kind = entry.kind, label = entry.label or "自定义控件" }
    end
    groups[#groups + 1] = { name = "自定义控件", items = items }
  end
  return groups
end

--- 插入控件入口：:WpfInsertWidget / <leader>Wi（分类双栏面板）
--- @param file? string
function M.insert(file)
  return require("wpf-assistant.widget_panel").open(file)
end

-- ==================== 控件管理器 ====================

local managers = {}

local function render_manager(bufnr)
  local state = managers[bufnr]
  if not state then
    return
  end
  local lines = {
    ("控件管理器 · %s"):format(vim.fs.basename(state.ctx.xaml)),
    "",
  }
  local row_map = {}
  local row = #lines
  for index, item in ipairs(state.tree) do
    row = row + 1
    row_map[row] = index
    local display = item.name and ("#" .. item.name) or item.kind
    local extra = item.label and item.label ~= "" and ('  "' .. item.label .. '"') or ""
    lines[#lines + 1] = ("%s%s%s  (%s:%d)"):format(("  "):rep(item.depth), display, extra, item.kind, item.start_line)
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Enter 定位   a 添加   e 属性   r 重命名   m 移动   c 复制   d 删除   b 绑定   k 检查   q 关闭"
  api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modified = false
  state.row_map = row_map
end

local function entry_at_cursor(bufnr)
  local state = managers[bufnr]
  if not state then
    return nil
  end
  local row = api.nvim_win_get_cursor(0)[1]
  local index = state.row_map and state.row_map[row]
  return index and state.tree[index] or nil
end

local function write_region(bufnr, path, replace_start, replace_end, new_lines)
  vim.bo[bufnr].buflisted = true
  api.nvim_buf_set_lines(bufnr, replace_start - 1, replace_end, false, new_lines)
end

-- ==================== 名称引用工具（重命名 / 复制共用） ====================

--- 名称属性模式：x:Name="..." / x:Name='...' 与 Name="..." / Name='...'
--- （裸 Name 的词边界含 . 和 :：排除 AutomationProperties.Name、x:Name、TargetName 等）
local NAME_ATTR_PATTERNS = {
  '(x%:Name%s*=%s*")([^"]*)(")',
  "(x%:Name%s*=%s*')([^']*)(')",
  '(%f[%w_.:]Name%s*=%s*")([^"]*)(")',
  "(%f[%w_.:]Name%s*=%s*')([^']*)(')",
}

--- 按出现顺序收集行内的控件名（含子级，去重）
local function scan_names(lines)
  local seen, order = {}, {}
  for _, line in ipairs(lines) do
    for _, pattern in ipairs(NAME_ATTR_PATTERNS) do
      for _, name in line:gmatch(pattern) do
        if name ~= "" and not seen[name] then
          seen[name] = true
          order[#order + 1] = name
        end
      end
    end
  end
  return order
end

--- 收集已占用的控件名集合
local function collect_names(lines)
  local taken = {}
  for _, name in ipairs(scan_names(lines)) do
    taken[name] = true
  end
  return taken
end

--- 在 taken 集合内为 base 分配唯一新名（_copy / _copy1 / _copy2 …），并登记占用
local function allocate_unique(base, taken)
  base = (base and base ~= "") and base or "Element"
  local suffix = "_copy"
  local attempt = 0
  while taken[base .. suffix] do
    attempt = attempt + 1
    suffix = "_copy" .. attempt
  end
  local candidate = base .. suffix
  taken[candidate] = true
  return candidate
end

--- 将行内 x:Name/Name 的值按 map 重写（值不在 map 中则保持原样）
local function remap_name_attrs(line, map)
  for _, pattern in ipairs(NAME_ATTR_PATTERNS) do
    line = line:gsub(pattern, function(head, value, tail)
      if map[value] then
        return head .. map[value] .. tail
      end
    end)
  end
  return line
end

--- 词边界替换行内名称引用（head_pat 后紧跟 old，且后续不是标识符/点号）
--- tail_pat 提供时以捕获组约束结尾（x:Reference 位置形式要求后随可选空白 + }），
--- 替换时原样保留该结尾（包括 = 前的空白）
--- @return string, integer 新行文本, 替换次数
local function replace_ref(line, head_pat, old, new, tail_pat)
  if not line:find(old, 1, true) then
    return line, 0
  end
  local esc_old = old:gsub("%W", "%%%0")
  local esc_new = new:gsub("%%", "%%%%")
  if tail_pat then
    return line:gsub("(" .. head_pat .. ")(" .. esc_old .. ")(" .. tail_pat .. ")", "%1" .. esc_new .. "%3")
  end
  -- 行尾补哨兵，使 %f 词边界在行尾也能命中；边界含 =：防止裸 x:Reference 误改 {x:Reference Name=x} 的 Name= 头
  local out, count = (line .. "\1"):gsub("(" .. head_pat .. ")(" .. esc_old .. ")%f[^%w_.=]", "%1" .. esc_new)
  return out:sub(1, #out - 1), count
end

--- 行内同步三种名称引用：ElementName=x、{x:Reference Name=x}（= 前后可有空白）、{x:Reference x}（仅位置形式）
local function remap_refs(line, map)
  local refs = 0
  for old, new in pairs(map) do
    local count
    line, count = replace_ref(line, "x:Reference%s+Name%s*=%s*", old, new)
    refs = refs + count
    line, count = replace_ref(line, "x:Reference%s+", old, new, "%s*%}")
    refs = refs + count
    line, count = replace_ref(line, "ElementName%s*=%s*", old, new)
    refs = refs + count
  end
  return line, refs
end

--- 修改控件名称（仅当前 XAML 缓冲区；同步缓冲区内 ElementName / x:Reference 引用，
--- 绝不改写 .cs 等其他文件里的任意字符串）
local function rename_widget(ctx, item, new_name)
  if not identifier_ok(new_name) then
    return warn("新名称必须是有效标识符")
  end
  if item.name == new_name then
    return
  end
  local buf = editable_buf(ctx.xaml)
  if not buf then
    return
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  -- 新名不得与文件内其他控件重名（未命名控件同样受限）
  if collect_names(lines)[new_name] then
    return warn(("新名称 %s 已被文件内其他控件占用"):format(new_name))
  end
  -- 控件用裸 Name= 时更新 Name 而不是追加 x:Name；仅在起始标签（首个 > 之前）检测，
  -- 不命中子级元素，也不把 AutomationProperties.Name 当作控件名
  local slice = {}
  for l = item.start_line, item.end_line do
    slice[#slice + 1] = lines[l] or ""
  end
  local slice_text = table.concat(slice, "\n")
  local gt = slice_text:find(">", 1, true)
  local open_text = gt and slice_text:sub(1, gt) or slice_text
  local attr = "x:Name"
  if not open_text:match("%f[%w_.:]x:Name%s*=") and open_text:match("%f[%w_.:]Name%s*=") then
    attr = "Name"
  end
  -- 缓冲区内名称引用同步（不改其他文件）
  local refs = 0
  if item.name then
    for index, old_line in ipairs(lines) do
      local new_line, count = remap_refs(old_line, { [item.name] = new_name })
      refs = refs + count
      lines[index] = new_line
    end
  end
  local line_count = #lines
  local updated, s, e = bindings.build_xaml_attr_edit(lines, item, attr, new_name)
  if not s then
    return
  end
  if not item.name then
    warn("该控件没有名称，已直接写入")
  end
  -- 原子改写：移除原 s..e 行，在 s 处插入 updated（插入路径会多一行），保留首尾；
  -- 一次性写回缓冲区（其他行的引用改动不丢，也不会覆盖后续行）
  local result = {}
  for index = 1, s - 1 do
    result[#result + 1] = lines[index]
  end
  for _, line in ipairs(updated) do
    result[#result + 1] = line
  end
  for index = e + 1, #lines do
    result[#result + 1] = lines[index]
  end
  write_region(buf, ctx.xaml, 1, line_count, result)
  info(("已重命名 %s → %s%s"):format(item.name or "（无名称）", new_name,
    refs > 0 and ("，同步 %d 处 XAML 引用"):format(refs) or ""))
end

--- 移动控件到另一个父容器（不能移进自己子树）
local function move_widget(ctx, item, target)
  if item.start_line >= target.start_line and item.end_line <= target.end_line then
    return warn("不能把控件移动到它自己的子树内")
  end
  if item.start_line == target.start_line then
    return warn("目标就是当前父容器")
  end
  local buf = editable_buf(ctx.xaml)
  if not buf then
    return
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  -- 先取出块（含缩进重排）
  local block = {}
  for l = item.start_line, item.end_line do
    block[#block + 1] = (lines[l] or ""):gsub("^%s*", "")
  end
  -- 删除原位置
  api.nvim_buf_set_lines(buf, item.start_line - 1, item.end_line, false, {})
  lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  -- 目标行号可能因删除而偏移
  local delta = item.end_line - item.start_line + 1
  local target_entry = target
  if target.start_line > item.end_line then
    target_entry = vim.deepcopy(target)
    target_entry.start_line = target.start_line - delta
    target_entry.end_line = target.end_line - delta
  end
  local plan = insert_into_parent(lines, target_entry, block)
  write_region(buf, ctx.xaml, plan.replace_start, plan.replace_end, plan.lines)
  info(("已移动 %s → %s"):format(item.name or item.kind, target.path))
end

--- 复制控件：整文件范围内为块内每个带名元素（含子级）分配唯一新名，
--- 并同步块内的 ElementName / x:Reference 引用
local function copy_widget(ctx, item)
  local buf = editable_buf(ctx.xaml)
  if not buf then
    return
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local taken = collect_names(lines)
  local block = {}
  for l = item.start_line, item.end_line do
    block[#block + 1] = lines[l] or ""
  end

  -- 块内每个名称（含子级）按 XAML 出现顺序分配新唯一名
  local map = {}
  for _, old in ipairs(scan_names(block)) do
    map[old] = allocate_unique(old, taken)
  end

  local copies = {}
  for _, line in ipairs(block) do
    line = remap_name_attrs(line, map)
    line = select(1, remap_refs(line, map))
    copies[#copies + 1] = line
  end
  api.nvim_buf_set_lines(buf, item.end_line, item.end_line, false, copies)

  if next(map) then
    local renames = {}
    for old, new in pairs(map) do
      renames[#renames + 1] = old .. " → " .. new
    end
    table.sort(renames)
    info(("已复制 %s（%s）"):format(item.name or item.kind, table.concat(renames, "、")))
  else
    info(("已复制 %s"):format(item.name or item.kind))
  end
end

--- 删除控件（保留事件处理函数实现）
local function delete_widget(ctx, item)
  local buf = editable_buf(ctx.xaml)
  if not buf then
    return
  end
  -- 删除前检查绑定，提示用户处理函数会保留
  local data = require("wpf-assistant.events").collect_current(ctx.xaml)
  if data then
    for _, entry in ipairs(data.entries) do
      if entry.control.start_line == item.start_line then
        info(("注意：解除 %s.%s（处理函数 %s 已保留）"):format(entry.name, entry.attr, entry.handler))
      end
    end
  end
  api.nvim_buf_set_lines(buf, item.start_line - 1, item.end_line, false, {})
  info(("已删除 %s"):format(item.name or item.kind))
end

--- 打开目标文件并定位行
local function locate(ctx, item)
  vim.cmd("edit " .. vim.fn.fnameescape(ctx.xaml))
  api.nvim_win_set_cursor(0, { item.start_line, 0 })
  vim.cmd("normal! zz")
end

--- 控件管理器入口：:WpfWidgets / <leader>WI
function M.show(file)
  local ctx = bindings.resolve_context(file)
  if not ctx.xaml then
    return warn("未找到关联的 .xaml 文件，请先打开目标 XAML")
  end
  local tree = M.collect_tree(read_text(ctx.xaml))
  if #tree == 0 then
    return warn("XAML 中没有可管理的元素")
  end
  local name = "wpf-widgets://" .. vim.fs.basename(ctx.xaml)
  local bufnr = vim.fn.bufnr(name)
  if bufnr < 0 then
    bufnr = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(bufnr, name)
  end
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  managers[bufnr] = { ctx = ctx, tree = tree }

  local function refresh()
    local fresh = M.collect_tree(read_text(managers[bufnr].ctx.xaml))
    managers[bufnr].tree = fresh
    render_manager(bufnr)
  end

  vim.keymap.set("n", "<cr>", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      vim.cmd("close")
      locate(managers[bufnr].ctx, entry)
    end
  end, { buffer = bufnr, desc = "定位控件" })
  vim.keymap.set("n", "a", function()
    vim.cmd("close")
    M.insert()
  end, { buffer = bufnr, desc = "插入控件（向导）" })
  vim.keymap.set("n", "e", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      vim.cmd("close")
      M.properties(managers[bufnr].ctx.xaml, entry)
    end
  end, { buffer = bufnr, desc = "编辑控件属性" })
  vim.keymap.set("n", "r", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      vim.ui.input({ prompt = "新名称：", default = entry.name or "" }, function(value)
        value = vim.trim(value or "")
        if value ~= "" then
          rename_widget(managers[bufnr].ctx, entry, value)
          refresh()
        end
      end)
    end
  end, { buffer = bufnr, desc = "重命名（仅 XAML 内引用）" })
  vim.keymap.set("n", "m", function()
    local state = managers[bufnr]
    local entry = entry_at_cursor(bufnr)
    if not entry then
      return
    end
    local parents = {}
    for _, cand in ipairs(state.tree) do
      if cand ~= entry and cand.container
        and not (cand.start_line >= entry.start_line and cand.end_line <= entry.end_line) then
        parents[#parents + 1] = cand
      end
    end
    vim.ui.select(parents, {
      prompt = "移动到哪个父容器：",
      format_item = function(cand)
        return ("%s%s  (%s:%d)"):format(("  "):rep(cand.depth), cand.path, cand.kind, cand.start_line)
      end,
    }, function(target)
      if target then
        move_widget(state.ctx, entry, target)
        refresh()
      end
    end)
  end, { buffer = bufnr, desc = "移动控件" })
  vim.keymap.set("n", "c", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      copy_widget(managers[bufnr].ctx, entry)
      refresh()
    end
  end, { buffer = bufnr, desc = "复制控件" })
  vim.keymap.set("n", "d", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      delete_widget(managers[bufnr].ctx, entry)
      refresh()
    end
  end, { buffer = bufnr, desc = "删除控件（保留处理函数）" })
  vim.keymap.set("n", "b", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      vim.cmd("close")
      local data = require("wpf-assistant.events").collect_current(managers[bufnr].ctx.xaml)
      if not data then
        return
      end
      local bound = {}
      for _, e in ipairs(data.entries) do
        if e.control.start_line == entry.start_line then
          bound[#bound + 1] = e
        end
      end
      if #bound == 0 then
        return info(("%s 还没有绑定事件 / Command"):format(entry.name or entry.kind))
      end
      vim.ui.select(bound, {
        prompt = "已绑定（回车跳转处理函数）：",
        format_item = function(e)
          return ("%s → %s  %s"):format(e.attr, e.handler, e.exists and "✓" or "✗ 缺失")
        end,
      }, function(e)
        if e then
          require("wpf-assistant.events").jump_to_handler()
        end
      end)
    end
  end, { buffer = bufnr, desc = "查看已绑定事件" })
  vim.keymap.set("n", "k", function()
    local state = managers[bufnr]
    local seen, dup = {}, {}
    for _, item in ipairs(state.tree) do
      if item.name then
        if seen[item.name] then
          dup[#dup + 1] = item.name
        end
        seen[item.name] = true
      end
    end
    local missing = 0
    local data = require("wpf-assistant.events").collect_current(state.ctx.xaml)
    if data then
      for _, e in ipairs(data.entries) do
        if not e.exists then
          missing = missing + 1
        end
      end
    end
    if #dup == 0 and missing == 0 then
      info(("检查通过 ✓（%d 个元素，无重复名称，绑定完整）"):format(#state.tree))
    else
      local parts = {}
      if #dup > 0 then
        parts[#parts + 1] = "重复名称: " .. table.concat(dup, ", ")
      end
      if missing > 0 then
        parts[#parts + 1] = missing .. " 个处理函数缺失（:WpfCheckEvents 查看）"
      end
      vim.notify("WPF 控件检查：\n" .. table.concat(parts, "\n"), vim.log.levels.WARN)
    end
  end, { buffer = bufnr, desc = "检查重复名称与失效引用" })
  vim.keymap.set("n", "q", function()
    vim.cmd("close")
  end, { buffer = bufnr, desc = "关闭控件管理器" })

  render_manager(bufnr)
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_get_buf(win) == bufnr then
      api.nvim_set_current_win(win)
      return true
    end
  end
  vim.cmd("split")
  api.nvim_set_current_buf(bufnr)
  vim.cmd("resize " .. math.min(24, math.max(10, #tree + 5)))
  api.nvim_win_set_cursor(0, { 4, 0 })
  return true
end

--- 属性编辑：:WpfWidgetProperties / <leader>Wv
--- @param file? string XAML 路径（默认当前缓冲区）
--- @param item? table 控件条目（管理器传入；否则取光标处控件）
function M.properties(file, item)
  local current = vim.fs.normalize(file or api.nvim_buf_get_name(0))
  if not current:lower():match("%.xaml$") and not current:lower():match("%.axaml$") then
    return warn("请在 .xaml 文件中使用（也可在控件管理器里按 e）")
  end
  local lines = api.nvim_buf_get_lines(0, 0, -1, false)
  local row = api.nvim_win_get_cursor(0)[1]
  local controls = bindings.collect_controls(table.concat(lines, "\n"))
  local target = item
  if not target then
    for _, cand in ipairs(controls) do
      if row >= cand.start_line and row <= cand.end_line then
        target = cand
        break
      end
    end
  end
  if not target then
    return warn("光标处没有控件，请把光标放到控件标签上")
  end

  -- 解析现有属性及当前值
  local existing, values, order = {}, {}, {}
  for l = target.start_line, target.end_line do
    local line = lines[l] or ""
    for attr, val in line:gmatch('([%w_.:]+)%s*=%s*"([^"]*)"') do
      if attr ~= target.tag and not existing[attr] then
        existing[attr] = true
        values[attr] = val
        order[#order + 1] = attr
      end
    end
    for attr, val in line:gmatch("([%w_.:]+)%s*=%s*'([^']*)'") do
      if attr ~= target.tag and not existing[attr] then
        existing[attr] = true
        values[attr] = val
        order[#order + 1] = attr
      end
    end
  end

  local function apply(attr, value)
    local buf = editable_buf(current)
    if not buf then
      return
    end
    local cur = api.nvim_buf_get_lines(buf, 0, -1, false)
    local updated, s, e = bindings.build_xaml_attr_edit(cur, target, attr, value)
    write_region(buf, current, s, e, updated)
    info(('%s.%s="%s" 已写入（请检查并保存）'):format(target.name or target.kind, attr, value))
  end

  local options = {}
  for _, attr in ipairs(order) do
    local tag = dropdown.get_enum(attr) and "（下拉修改）" or "（修改）"
    options[#options + 1] = { attr = attr, label = ("%s = %s  %s"):format(attr, values[attr], tag) }
  end
  for _, attr in ipairs(COMMON_PROPS) do
    if not existing[attr] then
      local tag = dropdown.get_enum(attr) and "（下拉添加）" or "（添加）"
      options[#options + 1] = { attr = attr, label = attr .. "  " .. tag }
    end
  end
  vim.ui.select(options, {
    prompt = ("编辑属性 · %s"):format(target.name or target.kind),
    format_item = function(o)
      return o.label
    end,
  }, function(sel)
    if not sel then
      return
    end
    dropdown.pick(sel.attr, values[sel.attr], function(value)
      apply(sel.attr, value)
    end)
  end)
end

-- 导出给双栏面板与测试复用
M.read_text = read_text
M.editable_buf = editable_buf
M.identifier_ok = identifier_ok
-- 测试钩子：headless 回归直接驱动内部实现
M._rename_widget = rename_widget
M._copy_widget = copy_widget
M.build_widget_lines = build_widget_lines
M.insert_into_parent = insert_into_parent
M.write_region = write_region
M.custom_controls = custom_controls
M.test_build_lines = build_widget_lines
M.test_insert_into_parent = insert_into_parent

return M
