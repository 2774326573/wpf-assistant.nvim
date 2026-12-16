-- WPF Assistant - 控件插入向导与控件管理器（对齐 qt-assistant core/widgets.lua）
-- 功能：
--   1. 五步插入向导：控件类型 → 属性 → 父容器/布局 → 事件绑定 → 预览确认（:WpfInsertWidget / <leader>Wi）；
--   2. 控件管理器：层级树、定位、属性、重命名（同步代码引用）、移动、复制、删除、检查（:WpfWidgets / <leader>WI）；
--   3. 属性编辑：:WpfWidgetProperties / <leader>Wv。
-- 所有编辑仅作用于缓冲区（可撤销，不强行写盘）。

local M = {}
local api = vim.api

local bindings = require("wpf-assistant.bindings")
local core = require("wpf-assistant.core")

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
  return attrs:match("%f[%w_:]" .. name .. '%s*=%s*"([^"]*)"')
    or attrs:match("%f[%w_:]" .. name .. "%s*=%s*'([^']*)'")
end

local function mask_xml_comments(text)
  return (text:gsub("<!%-%-.-%-%->", function(s)
    return s:gsub("[^\n]", " ")
  end))
end

-- ==================== 控件目录 ====================

-- 常用控件：kind, 中文名, 文本属性（nil 表示没有 Content/Text 类属性）
local CATALOG = {
  { kind = "Button", label = "按钮", text_attr = "Content" },
  { kind = "Label", label = "标签", text_attr = "Content" },
  { kind = "TextBlock", label = "文本显示", text_attr = "Text" },
  { kind = "TextBox", label = "文本输入框", text_attr = "Text" },
  { kind = "CheckBox", label = "复选框", text_attr = "Content" },
  { kind = "RadioButton", label = "单选框", text_attr = "Content" },
  { kind = "ComboBox", label = "下拉框" },
  { kind = "ListBox", label = "列表" },
  { kind = "ListView", label = "数据列表" },
  { kind = "DataGrid", label = "表格" },
  { kind = "TreeView", label = "树形控件" },
  { kind = "ProgressBar", label = "进度条" },
  { kind = "Slider", label = "滑块" },
  { kind = "DatePicker", label = "日期选择" },
}

local LAYOUTS = {
  { kind = "StackPanel", label = "堆叠布局" },
  { kind = "Grid", label = "网格布局" },
  { kind = "DockPanel", label = "停靠布局" },
  { kind = "WrapPanel", label = "自动换行布局" },
  { kind = "UniformGrid", label = "均匀网格" },
  { kind = "Canvas", label = "画布" },
  { kind = "ScrollViewer", label = "滚动容器" },
  { kind = "Border", label = "边框容器" },
  { kind = "GroupBox", label = "分组框", text_attr = "Header" },
  { kind = "TabControl", label = "选项卡" },
  { kind = "Expander", label = "折叠面板", text_attr = "Header" },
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
  if props.name then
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
  if props.enabled == false then
    attrs[#attrs + 1] = { "IsEnabled", "False" }
  end
  if props.visible == false then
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

-- ==================== 五步向导 ====================

local function identifier_ok(name)
  return type(name) == "string" and name:match("^[%a_][%w_]*$") ~= nil
end

-- 前向声明：向导各步骤相互引用（返回上一步）
local choose_props, choose_parent, choose_binding, confirm_and_apply

--- 步骤 1：选择控件类型
local function choose_kind(ctx, state, back)
  local options = {}
  for _, entry in ipairs(CATALOG) do
    options[#options + 1] = {
      kind = entry.kind,
      text_attr = entry.text_attr,
      label = ("%s          %s"):format(entry.kind, entry.label),
      group = "常用",
    }
  end
  for _, entry in ipairs(LAYOUTS) do
    options[#options + 1] = {
      kind = entry.kind,
      text_attr = entry.text_attr,
      label = ("布局容器 · %s  %s"):format(entry.kind, entry.label),
      group = "布局",
    }
  end
  for _, entry in ipairs(custom_controls(ctx)) do
    options[#options + 1] = { kind = entry.kind, label = entry.label, group = "自定义" }
  end
  options[#options + 1] = { manual = true, label = "搜索更多控件…" }
  if back then
    options[#options + 1] = { back = true, label = "← 返回上一步" }
  end

  vim.ui.select(options, {
    prompt = "1/5 添加控件 · 选择控件类型",
    format_item = function(o)
      return o.label
    end,
  }, function(sel)
    if not sel then
      return
    end
    if sel.back then
      return back and back()
    end
    if sel.manual then
      vim.ui.input({ prompt = "1/5 输入控件类型（如 ToggleButton、local:MyButton）：" }, function(kind)
        kind = vim.trim(kind or "")
        if kind == "" then
          return
        end
        state.kind = kind
        state.text_attr = nil
        choose_props(ctx, state, function()
          choose_kind(ctx, state, back)
        end)
      end)
      return
    end
    state.kind = sel.kind
    state.text_attr = sel.text_attr
    choose_props(ctx, state, function()
      choose_kind(ctx, state, back)
    end)
  end)
end

--- 步骤 2：控件属性
function choose_props(ctx, state, back)
  local function after_inputs()
    choose_parent(ctx, state, function()
      choose_props(ctx, state, back)
    end)
  end

  local inputs = {
    { key = "name", prompt = "2/5 控件名称（x:Name，如 saveButton）：" },
    { key = "text", prompt = state.text_attr and ("2/5 %s（直接回车跳过）："):format(state.text_attr) or nil },
    { key = "width", prompt = "2/5 宽度（直接回车跳过）：" },
    { key = "height", prompt = "2/5 高度（直接回车跳过）：" },
    { key = "margin", prompt = "2/5 边距 Margin（直接回车跳过）：" },
    { key = "tooltip", prompt = "2/5 工具提示 ToolTip（直接回车跳过）：" },
  }

  vim.ui.select({ "逐项输入属性", "返回上一步" }, { prompt = "2/5 控件属性" }, function(choice)
    if choice ~= "逐项输入属性" then
      return back and back()
    end
    local index = 0
    local function next_input()
      index = index + 1
      local spec = inputs[index]
      if not spec then
        vim.ui.select({ "是（默认，不写属性）", "否（IsEnabled=False）" }, { prompt = "2/5 是否启用" }, function(enabled)
          state.enabled = enabled ~= "是（默认，不写属性）" and false or nil
          vim.ui.select({ "是（默认，不写属性）", "否（Visibility=Collapsed）" }, { prompt = "2/5 是否可见" }, function(visible)
            state.visible = visible ~= "是（默认，不写属性）" and false or nil
            if not identifier_ok(state.name) then
              return warn("控件名称必须是有效标识符（如 saveButton）")
            end
            return after_inputs()
          end)
        end)
        return
      end
      if not spec.prompt then
        return next_input()
      end
      vim.ui.input({ prompt = spec.prompt, default = state[spec.key] or "" }, function(value)
        state[spec.key] = vim.trim(value or "")
        next_input()
      end)
    end
    next_input()
  end)
end

--- 步骤 3：选择父容器（含 Grid 行列）
function choose_parent(ctx, state, back)
  local xaml_text = read_text(ctx.xaml)
  local tree = M.collect_tree(xaml_text)
  local parents = {}
  for _, item in ipairs(tree) do
    if item.container then
      parents[#parents + 1] = item
    end
  end
  if #parents == 0 then
    return warn("XAML 中没有可用容器，请先用布局容器包裹内容")
  end
  -- 光标所在容器排最前
  if ctx.xaml and vim.fs.normalize(api.nvim_buf_get_name(0)):lower() == ctx.xaml:lower() then
    local row = api.nvim_win_get_cursor(0)[1]
    for idx, item in ipairs(parents) do
      if row >= item.start_line and row <= item.end_line then
        if idx > 1 then
          table.remove(parents, idx)
          table.insert(parents, 1, item)
        end
        break
      end
    end
  end

  local function proceed(parent)
    state.parent = parent
    if parent.kind == "Grid" then
      vim.ui.input({ prompt = "3/5 Grid.Row（默认 0）：", default = state.grid_row or "" }, function(row)
        state.grid_row = tonumber(vim.trim(row or "")) or 0
        vim.ui.input({ prompt = "3/5 Grid.Column（默认 0）：", default = state.grid_col or "" }, function(col)
          state.grid_col = tonumber(vim.trim(col or "")) or 0
          choose_binding(ctx, state, back)
        end)
      end)
      return
    end
    state.grid_row, state.grid_col = nil, nil
    choose_binding(ctx, state, back)
  end

  local options = {}
  for _, item in ipairs(parents) do
    options[#options + 1] = {
      item = item,
      label = ("%s%s  (%s:%d)"):format(("  "):rep(item.depth), item.path, item.kind, item.start_line),
    }
  end
  vim.ui.select(options, {
    prompt = "3/5 选择父容器（光标处容器排最前）",
    format_item = function(o)
      return o.label
    end,
  }, function(sel)
    if sel then
      proceed(sel.item)
    end
  end)
end

--- 步骤 4：事件 / Command 绑定
function choose_binding(ctx, state, back)
  local first_event = "Click"
  local options = {
    { key = "auto", label = ("自动创建 %s 事件（进入向导确认）"):format(first_event) },
    { key = "other", label = "选择其他事件…" },
    { key = "existing", label = "绑定已有处理函数…" },
    { key = "mvvm", label = "绑定 MVVM Command…" },
    { key = "skip", label = "暂不绑定（之后可用 <leader>Ws）" },
  }
  if back then
    options[#options + 1] = { key = "back", label = "← 返回上一步" }
  end
  vim.ui.select(options, {
    prompt = ("4/5 是否绑定事件？· %s"):format(state.kind),
    format_item = function(o)
      return o.label
    end,
  }, function(sel)
    if not sel then
      return
    end
    if sel.key == "back" then
      return back and back()
    end
    if sel.key == "skip" then
      state.binding = nil
    else
      state.binding = sel.key
    end
    confirm_and_apply(ctx, state, function()
      choose_binding(ctx, state, back)
    end)
  end)
end

--- 步骤 5：预览并确认写入
function confirm_and_apply(ctx, state, back)
  local props = {
    name = state.name,
    text = state.text,
    text_attr = state.text_attr,
    width = state.width,
    height = state.height,
    margin = state.margin,
    tooltip = state.tooltip,
    enabled = state.enabled,
    visible = state.visible,
    grid_row = state.grid_row,
    grid_col = state.grid_col,
  }
  local widget_lines = build_widget_lines(state.kind, props)
  local parent = state.parent
  local xaml_buf = editable_buf(ctx.xaml)
  if not xaml_buf then
    return
  end
  local cur_lines = api.nvim_buf_get_lines(xaml_buf, 0, -1, false)
  if ctx.xaml_snapshot and table.concat(cur_lines, "\n") ~= ctx.xaml_snapshot then
    return warn("XAML 已改动，请重新运行 :WpfInsertWidget")
  end
  local plan = insert_into_parent(cur_lines, parent, widget_lines)

  local summary = {
    "控件      " .. state.kind .. (state.name and ("  x:Name=" .. state.name) or ""),
    "父容器    " .. parent.path .. ("  (%s:%d)"):format(parent.kind, parent.start_line),
    state.binding and "绑定      " .. state.binding or "绑定      暂不",
    "修改文件",
    "  " .. vim.fs.basename(ctx.xaml),
  }
  local actions = {
    { key = "confirm", label = "确认插入" },
    { key = "preview", label = "查看代码预览" },
    { key = "back", label = "返回上一步" },
    { key = "cancel", label = "取消" },
  }
  vim.ui.select(actions, {
    prompt = "5/5 预览并确认\n" .. table.concat(summary, "\n"),
    format_item = function(a)
      return a.label
    end,
  }, function(choice)
    if not choice then
      return
    end
    if choice.key == "back" then
      return back and back()
    elseif choice.key == "cancel" then
      return
    elseif choice.key == "preview" then
      local diff = { "--- a/" .. vim.fs.basename(ctx.xaml), "+++ b/" .. vim.fs.basename(ctx.xaml) }
      local child_indent = (cur_lines[parent.start_line] or ""):match("^%s*") .. "    "
      for _, line in ipairs(widget_lines) do
        diff[#diff + 1] = "+" .. child_indent .. line
      end
      local buf = api.nvim_create_buf(false, true)
      vim.bo[buf].bufhidden = "wipe"
      pcall(vim.bo, buf, "filetype", "diff")
      api.nvim_buf_set_lines(buf, 0, -1, false, diff)
      vim.cmd("split")
      api.nvim_set_current_buf(buf)
      vim.cmd("resize " .. math.max(8, math.min(20, #diff)))
      vim.keymap.set("n", "q", function()
        vim.cmd("close")
        confirm_and_apply(ctx, state, back)
      end, { buffer = buf, nowait = true, desc = "返回确认界面" })
      return
    end

    -- 确认插入
    vim.bo[xaml_buf].buflisted = true
    api.nvim_buf_set_lines(xaml_buf, plan.replace_start - 1, plan.replace_end, false, plan.lines)
    info(("已插入 %s 到 %s（%d 行）"):format(state.kind, vim.fs.basename(ctx.xaml), #widget_lines))
    if api.nvim_get_current_buf() ~= xaml_buf then
      vim.cmd("edit " .. vim.fn.fnameescape(ctx.xaml))
    end
    api.nvim_win_set_cursor(0, { plan.child_start, 0 })
    vim.cmd("normal! zz")

    if state.binding and state.binding ~= "skip" then
      local fresh_ctx = bindings.resolve_context(ctx.xaml)
      local item = {
        tag = state.kind,
        kind = state.kind,
        name = state.name,
        label = state.text,
        start_line = plan.child_start,
        end_line = plan.child_end,
        self_closing = true,
        supports_command = vim.tbl_contains({ "Button", "RepeatButton", "ToggleButton", "CheckBox", "RadioButton", "MenuItem", "Hyperlink" }, state.kind),
      }
      bindings.wizard_bind(fresh_ctx, item)
    end
  end)
end

--- 向导入口：:WpfInsertWidget / <leader>Wi
function M.insert()
  local current = vim.fs.normalize(api.nvim_buf_get_name(0))
  local ctx = bindings.resolve_context(current)
  if not ctx.xaml then
    return warn("未找到关联的 .xaml 文件，请先打开目标 XAML")
  end
  local state = { name = "", text = "", width = "", height = "", margin = "", tooltip = "" }
  choose_kind(ctx, state, nil)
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

--- 修改控件 x:Name 并同步项目源码中的 "oldName" 字符串引用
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
  local updated, s, e = bindings.build_xaml_attr_edit(lines, item, "x:Name", new_name)
  if not item.name then
    warn("该控件没有 x:Name，已直接写入")
  end
  write_region(buf, ctx.xaml, s, e, updated)

  -- 同步代码引用（有界：仅项目目录的 .cs）
  local replaced = 0
  if item.name then
    local files = core.find_by_extension(core.project_root(), { "cs" }, { skip = core.skip_dirs })
    local old_pat = '"%s*' .. item.name:gsub("%W", "%%%0") .. '%s*"'
    for _, path in ipairs(files) do
      local cs_buf = vim.fn.bufnr(path)
      local text
      if cs_buf >= 0 and api.nvim_buf_is_loaded(cs_buf) then
        text = table.concat(api.nvim_buf_get_lines(cs_buf, 0, -1, false), "\n")
      elseif vim.fn.filereadable(path) == 1 then
        text = table.concat(vim.fn.readfile(path), "\n")
      else
        text = ""
      end
      local count = 0
      local new_text = text:gsub(old_pat, function()
        count = count + 1
        return '"' .. new_name .. '"'
      end)
      if count > 0 then
        replaced = replaced + count
        if cs_buf >= 0 and api.nvim_buf_is_loaded(cs_buf) then
          api.nvim_buf_set_lines(cs_buf, 0, -1, false, vim.split(new_text, "\n", { plain = true }))
        else
          vim.fn.writefile(vim.split(new_text, "\n", { plain = true }), path)
        end
      end
    end
  end
  info(("已重命名 %s → %s%s"):format(item.name or "（无名称）", new_name,
    replaced > 0 and ("，同步 %d 处代码引用"):format(replaced) or ""))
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

--- 复制控件（x:Name 加后缀保证唯一）
local function copy_widget(ctx, item)
  local buf = editable_buf(ctx.xaml)
  if not buf then
    return
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local block = {}
  for l = item.start_line, item.end_line do
    block[#block + 1] = lines[l] or ""
  end
  local text = table.concat(block, "\n")
  local suffix = "_copy"
  local attempt = 0
  while text:find('x:Name="' .. (item.name or "") .. suffix .. '"') or text:find('Name="' .. (item.name or "") .. suffix .. '"') do
    attempt = attempt + 1
    suffix = "_copy" .. attempt
  end
  if item.name then
    text = text:gsub('(x:Name=")' .. item.name:gsub("%W", "%%%0") .. '"', "%1" .. item.name .. suffix .. '"')
    text = text:gsub('(Name=")' .. item.name:gsub("%W", "%%%0") .. '"', "%1" .. item.name .. suffix .. '"', 1)
  end
  local copies = vim.split(text, "\n", { plain = true })
  local insert_at = item.end_line
  api.nvim_buf_set_lines(buf, insert_at, insert_at, false, copies)
  info(("已复制 %s%s"):format(item.name or item.kind, item.name and (" → " .. item.name .. suffix) or ""))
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
      vim.ui.input({ prompt = "新名称（同步代码引用）：", default = entry.name or "" }, function(value)
        value = vim.trim(value or "")
        if value ~= "" then
          rename_widget(managers[bufnr].ctx, entry, value)
          refresh()
        end
      end)
    end
  end, { buffer = bufnr, desc = "重命名并同步引用" })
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

  -- 解析现有属性
  local existing, order = {}, {}
  for l = target.start_line, target.end_line do
    for attr in (lines[l] or ""):gmatch("([%w_:]+)%s*=") do
      if attr ~= target.tag and not existing[attr] then
        existing[attr] = true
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
    options[#options + 1] = { attr = attr, label = attr .. "（修改）" }
  end
  for _, attr in ipairs(COMMON_PROPS) do
    if not existing[attr] then
      options[#options + 1] = { attr = attr, label = attr .. "（添加）" }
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
    vim.ui.input({ prompt = sel.attr .. " 的值：", default = "" }, function(value)
      value = vim.trim(value or "")
      if value == "" then
        return
      end
      apply(sel.attr, value)
    end)
  end)
end

-- 供测试使用
M.test_build_lines = build_widget_lines
M.test_insert_into_parent = insert_into_parent

return M
