-- WPF Assistant - 分类双栏控件插入面板（对齐 qt-assistant core/widget_panel.lua）
-- 左栏：分类控件目录（支持折叠、/ 搜索过滤）
-- 右栏：属性草稿（枚举属性行内下拉、父容器选择、Grid 行/列占用预览、XAML 代码预览）
-- 所有编辑仅在确认插入时写入目标 XAML 缓冲区（可撤销，不强制写盘）。

local M = {}
local api = vim.api

local bindings = require("wpf-assistant.bindings")
local core = require("wpf-assistant.core")
local dropdown = require("wpf-assistant.property_dropdown")

local ns_left = api.nvim_create_namespace("wpf_widget_panel_left")
local ns_right = api.nvim_create_namespace("wpf_widget_panel_right")

local function warn(msg)
  core.warn(msg)
end

local function info(msg)
  core.info(msg)
end

local function extract_attr(attrs, name)
  if not attrs then
    return nil
  end
  return attrs:match("%f[%w_:]" .. name:gsub("%.", "%%.") .. '%s*=%s*"([^"]*)"')
    or attrs:match("%f[%w_:]" .. name:gsub("%.", "%%.") .. "%s*=%s*'([^']*)'")
end

--- 查找包含光标行的最内层容器（depth 最大）
--- @param parents table[]
--- @param cursor_row integer
--- @return table?
function M.innermost_parent(parents, cursor_row)
  local best = nil
  for _, item in ipairs(parents or {}) do
    if cursor_row >= item.start_line and cursor_row <= item.end_line then
      if not best or item.depth > best.depth
        or (item.depth == best.depth and item.start_line > best.start_line) then
        best = item
      end
    end
  end
  return best or (parents and parents[1]) or nil
end

local function fit_cell(text, width)
  local s = tostring(text or "")
  if vim.fn.strdisplaywidth(s) > width then
    while #s > 0 and vim.fn.strdisplaywidth(s) >= width do
      s = vim.fn.strcharpart(s, 0, vim.fn.strchars(s) - 1)
    end
    s = s .. "…"
  end
  local pad = math.max(0, width - vim.fn.strdisplaywidth(s))
  return s .. string.rep(" ", pad)
end

--- 生成布局预览框图（Grid 绘制带边框行列单元格，其他容器绘制子控件列表）
--- @param tree table[]
--- @param parent table
--- @param state table
--- @return string[]
function M.render_layout_preview(tree, parent, state)
  local lines = {}
  if not parent then
    return lines
  end
  local new_label = "+ " .. ((state.name and state.name ~= "") and state.name or state.kind)
  if parent.kind == "Grid" then
    local occ = M.grid_occupancy(tree, parent)
    local rows_n = math.min(math.max(occ.rows, (state.grid_row or 0) + 1), 6)
    local cols_n = math.min(math.max(occ.cols, (state.grid_col or 0) + 1), 4)
    local cw = 14
    local col_headers = { "     " }
    for c = 0, cols_n - 1 do
      col_headers[#col_headers + 1] = " " .. fit_cell("C" .. c, cw) .. " "
    end
    local function border(left, mid, right, fill)
      local segs = {}
      for _ = 1, cols_n do
        segs[#segs + 1] = string.rep(fill, cw + 2)
      end
      return "     " .. left .. table.concat(segs, mid) .. right
    end
    lines[#lines + 1] = table.concat(col_headers, "")
    lines[#lines + 1] = border("┌", "┬", "┐", "─")
    for r = 0, rows_n - 1 do
      local row_cells = { (" R%-2d │"):format(r) }
      for c = 0, cols_n - 1 do
        local existing = occ.cells[r .. ":" .. c]
        local cell_text
        if r == (state.grid_row or 0) and c == (state.grid_col or 0) then
          cell_text = new_label
        elseif existing then
          cell_text = existing.name or existing.kind
        else
          cell_text = "·"
        end
        row_cells[#row_cells + 1] = " " .. fit_cell(cell_text, cw) .. " │"
      end
      lines[#lines + 1] = table.concat(row_cells, "")
      if r < rows_n - 1 then
        lines[#lines + 1] = border("├", "┼", "┤", "─")
      end
    end
    lines[#lines + 1] = border("└", "┴", "┘", "─")
    return lines
  end

  -- 非 Grid 容器：绘制容器框与直属子元素列表
  local box_w = 42
  local hdr = " " .. (parent.name or parent.kind) .. " (" .. parent.kind .. ") "
  lines[#lines + 1] = "  ┌" .. fit_cell(hdr, box_w) .. "┐"
  local children = {}
  for _, item in ipairs(tree or {}) do
    if item.depth == parent.depth + 1 and item.start_line > parent.start_line and item.end_line <= parent.end_line then
      children[#children + 1] = item
    end
  end
  for _, child in ipairs(children) do
    local nm = child.name and ("#" .. child.name) or child.kind
    lines[#lines + 1] = "  │  " .. fit_cell(nm .. "  (" .. child.kind .. ")", box_w - 2) .. "│"
  end
  lines[#lines + 1] = "  │  " .. fit_cell(new_label .. "  (待插入)", box_w - 2) .. "│"
  lines[#lines + 1] = "  └" .. string.rep("─", box_w) .. "┘"
  return lines
end

--- 计算 Grid 父容器的直接子元素行列占用情况
--- @param tree table[]
--- @param parent table
--- @return table { rows = integer, cols = integer, cells = table<string, table> }
function M.grid_occupancy(tree, parent)
  local cells = {}
  local max_row, max_col = 0, 0
  if not parent or parent.kind ~= "Grid" then
    return { rows = 0, cols = 0, cells = cells }
  end
  for _, item in ipairs(tree or {}) do
    if item.depth == parent.depth + 1 and item.start_line > parent.start_line and item.end_line <= parent.end_line then
      if not item.kind:match("^Grid%.") then
        local r = tonumber(extract_attr(item.attrs, "Grid.Row")) or 0
        local c = tonumber(extract_attr(item.attrs, "Grid.Column")) or 0
        local key = r .. ":" .. c
        cells[key] = item
        if r > max_row then max_row = r end
        if c > max_col then max_col = c end
      end
    end
  end
  return {
    rows = math.max(max_row + 1, 1),
    cols = math.max(max_col + 1, 1),
    cells = cells,
  }
end

--- 过滤分类目录
--- @param groups table[]
--- @param query? string
--- @return table[]
function M.filter_groups(groups, query)
  local q = vim.trim(query or ""):lower()
  if q == "" then
    return groups
  end
  local result = {}
  for _, group in ipairs(groups) do
    local cat_match = group.name:lower():find(q, 1, true) ~= nil
    local matched = {}
    for _, item in ipairs(group.items) do
      local hit = cat_match
        or item.kind:lower():find(q, 1, true) ~= nil
        or (item.label or ""):lower():find(q, 1, true) ~= nil
      if hit then
        matched[#matched + 1] = item
      end
    end
    if #matched > 0 then
      result[#result + 1] = { name = group.name, items = matched }
    end
  end
  return result
end

local function make_props(state)
  local props = {
    name = state.name,
    text = state.text,
    text_attr = state.text_attr,
    width = state.width,
    height = state.height,
    margin = state.margin,
    tooltip = state.tooltip,
    horizontal_alignment = state.horizontal_alignment,
    vertical_alignment = state.vertical_alignment,
    enabled = (state.is_enabled == "False") and false or nil,
    visible = (state.visibility == "Collapsed" or state.visibility == "Hidden") and false or nil,
    visibility = (state.visibility and state.visibility ~= "" and state.visibility ~= "Visible") and state.visibility or nil,
    grid_row = (state.parent and state.parent.kind == "Grid") and state.grid_row or nil,
    grid_col = (state.parent and state.parent.kind == "Grid") and state.grid_col or nil,
  }
  return props
end

local function draft_fields(state)
  local fields = {
    { key = "name", label = "x:Name", value = state.name or "" },
  }
  if state.text_attr then
    fields[#fields + 1] = { key = "text", label = state.text_attr, value = state.text or "" }
  end
  fields[#fields + 1] = { key = "width", label = "Width", value = state.width or "" }
  fields[#fields + 1] = { key = "height", label = "Height", value = state.height or "" }
  fields[#fields + 1] = { key = "margin", label = "Margin", value = state.margin or "" }
  fields[#fields + 1] = { key = "tooltip", label = "ToolTip", value = state.tooltip or "" }
  fields[#fields + 1] = {
    key = "horizontal_alignment",
    label = "HorizontalAlignment",
    value = (state.horizontal_alignment and state.horizontal_alignment ~= "") and state.horizontal_alignment or "（默认）",
    enum = "HorizontalAlignment",
  }
  fields[#fields + 1] = {
    key = "vertical_alignment",
    label = "VerticalAlignment",
    value = (state.vertical_alignment and state.vertical_alignment ~= "") and state.vertical_alignment or "（默认）",
    enum = "VerticalAlignment",
  }
  fields[#fields + 1] = { key = "visibility", label = "Visibility", value = state.visibility or "Visible", enum = "Visibility" }
  fields[#fields + 1] = { key = "is_enabled", label = "IsEnabled", value = state.is_enabled or "True", enum = "IsEnabled" }
  fields[#fields + 1] = {
    key = "parent",
    label = "父容器",
    value = state.parent and ("%s (%s:%d)"):format(state.parent.path, state.parent.kind, state.parent.start_line) or "（无可用容器）",
  }
  if state.parent and state.parent.kind == "Grid" then
    fields[#fields + 1] = { key = "grid_row", label = "Grid.Row", value = tostring(state.grid_row or 0) }
    fields[#fields + 1] = { key = "grid_col", label = "Grid.Column", value = tostring(state.grid_col or 0) }
  end
  fields[#fields + 1] = { key = "confirm", label = "✓ 确认插入", value = "Enter / <C-s>" }
  return fields
end

--- 打开分类双栏控件插入面板
--- @param file? string
function M.open(file)
  local widgets = require("wpf-assistant.widgets")
  local current = vim.fs.normalize(file or api.nvim_buf_get_name(0))
  local ctx = bindings.resolve_context(current)
  if not ctx.xaml then
    return warn("未找到关联的 .xaml 文件，请先打开目标 XAML")
  end

  local xaml_text = widgets.read_text(ctx.xaml)
  local tree = widgets.collect_tree(xaml_text)
  local parents = {}
  for _, item in ipairs(tree) do
    if item.container then
      parents[#parents + 1] = item
    end
  end
  if #parents == 0 then
    return warn("XAML 中没有可用容器，请先用布局容器包裹内容")
  end

  -- 默认父容器优先取包含光标的最内层容器（depth 最大）
  local default_parent = parents[1]
  if vim.fs.normalize(api.nvim_buf_get_name(0)):lower() == ctx.xaml:lower() then
    local cursor_row = api.nvim_win_get_cursor(0)[1]
    default_parent = M.innermost_parent(parents, cursor_row) or parents[1]
  end

  local all_groups = widgets.category_groups(ctx)
  local first_item = all_groups[1] and all_groups[1].items[1]
  local state = {
    ctx = ctx,
    xaml_snapshot = xaml_text,
    tree = tree,
    parents = parents,
    filter = "",
    collapsed = {},
    kind = first_item and first_item.kind or "Button",
    label = first_item and first_item.label or "按钮",
    text_attr = first_item and first_item.text_attr or nil,
    name = "",
    text = "",
    width = "",
    height = "",
    margin = "",
    tooltip = "",
    horizontal_alignment = "",
    vertical_alignment = "",
    visibility = "Visible",
    is_enabled = "True",
    parent = default_parent,
    grid_row = 0,
    grid_col = 0,
    preview_mode = "layout",
  }

  -- 创建左右两个 scratch 缓冲区
  local left_buf = api.nvim_create_buf(false, true)
  local right_buf = api.nvim_create_buf(false, true)
  for _, buf in ipairs({ left_buf, right_buf }) do
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].modifiable = false
  end

  local total_w = math.min(vim.o.columns - 6, 112)
  local total_h = math.min(vim.o.lines - 6, 30)
  local left_w = math.max(32, math.floor(total_w * 0.40))
  local right_w = total_w - left_w - 2
  local row0 = math.max(1, math.floor((vim.o.lines - total_h) / 2) - 1)
  local col0 = math.max(1, math.floor((vim.o.columns - total_w) / 2))

  local left_win = api.nvim_open_win(left_buf, true, {
    relative = "editor",
    row = row0,
    col = col0,
    width = left_w,
    height = total_h,
    style = "minimal",
    border = "rounded",
    title = " WPF 控件分类 ",
    title_pos = "center",
  })
  local right_win = api.nvim_open_win(right_buf, false, {
    relative = "editor",
    row = row0,
    col = col0 + left_w + 2,
    width = right_w,
    height = total_h,
    style = "minimal",
    border = "rounded",
    title = " 属性与预览 · " .. vim.fs.basename(ctx.xaml) .. " ",
    title_pos = "center",
  })
  vim.wo[left_win].cursorline = true
  vim.wo[right_win].cursorline = true

  local left_rows = {}
  local right_rows = {}
  local closing = false

  local function close_panel()
    if closing then
      return
    end
    closing = true
    for _, win in ipairs({ right_win, left_win }) do
      if api.nvim_win_is_valid(win) then
        pcall(api.nvim_win_close, win, true)
      end
    end
  end

  local function render_left()
    if closing or not api.nvim_buf_is_valid(left_buf) then
      return
    end
    local filtered = M.filter_groups(all_groups, state.filter)
    local lines = {
      state.filter ~= "" and ("过滤: " .. state.filter .. "  (c 清空)") or "/ 搜索   Enter 选择   o 折/展   Tab 右栏   q 退出",
      string.rep("─", left_w),
    }
    local hls = {}
    left_rows = {}
    local row = #lines
    if #filtered == 0 then
      lines[#lines + 1] = "  （没有匹配的控件）"
    else
      for _, group in ipairs(filtered) do
        local is_collapsed = state.filter == "" and state.collapsed[group.name]
        local arrow = is_collapsed and "▸ " or "▾ "
        row = row + 1
        lines[#lines + 1] = ("%s%s (%d)"):format(arrow, group.name, #group.items)
        left_rows[row] = { type = "group", name = group.name }
        hls[#hls + 1] = { row - 1, "Title" }
        if not is_collapsed then
          for _, item in ipairs(group.items) do
            row = row + 1
            local mark = (item.kind == state.kind) and "● " or "  "
            local lbl = item.label and item.label ~= "" and ("  " .. item.label) or ""
            lines[#lines + 1] = ("  %s%s%s"):format(mark, item.kind, lbl)
            left_rows[row] = { type = "item", item = item }
            if item.kind == state.kind then
              hls[#hls + 1] = { row - 1, "DiagnosticOk" }
            end
          end
        end
      end
    end
    vim.bo[left_buf].modifiable = true
    api.nvim_buf_set_lines(left_buf, 0, -1, false, lines)
    vim.bo[left_buf].modifiable = false
    api.nvim_buf_clear_namespace(left_buf, ns_left, 0, -1)
    for _, h in ipairs(hls) do
      api.nvim_buf_set_extmark(left_buf, ns_left, h[1], 0, {
        line_hl_group = h[2],
      })
    end
  end

  local function render_right()
    if closing or not api.nvim_buf_is_valid(right_buf) then
      return
    end
    local lines = {
      ("控件: %s  (%s)"):format(state.kind, state.label or ""),
      string.rep("─", right_w),
    }
    local hls = { { 0, "Title" } }
    right_rows = {}
    local row = #lines
    for _, f in ipairs(draft_fields(state)) do
      row = row + 1
      local suffix = f.enum and " ▾" or ""
      local prefix = f.key == "confirm" and "" or ("%-20s │ "):format(f.label)
      lines[#lines + 1] = prefix .. (f.key == "confirm" and (f.label .. "  (" .. f.value .. ")") or (f.value .. suffix))
      right_rows[row] = f
      if f.key == "confirm" then
        hls[#hls + 1] = { row - 1, "DiagnosticOk" }
      end
    end

    -- 布局预览 / XAML 代码预览（按 v 切换）
    lines[#lines + 1] = ""
    if state.preview_mode == "code" then
      lines[#lines + 1] = "XAML 代码预览  (v 切回布局预览)"
      hls[#hls + 1] = { #lines - 1, "Comment" }
      local snippet = widgets.build_widget_lines(state.kind, make_props(state))
      local cur_lines = vim.split(state.xaml_snapshot, "\n", { plain = true })
      local plan = widgets.insert_into_parent(cur_lines, state.parent, snippet)
      for i, s in ipairs(plan.lines) do
        local line_no = plan.replace_start + i - 1
        local added = (line_no >= plan.child_start and line_no <= plan.child_end)
        lines[#lines + 1] = (added and "+ " or "  ") .. s
        if added then
          hls[#hls + 1] = { #lines - 1, "DiagnosticOk" }
        end
      end
    else
      local mode_title = state.parent and state.parent.kind == "Grid"
        and "Grid 布局预览  (v 切换代码预览)"
        or "容器布局预览  (v 切换代码预览)"
      lines[#lines + 1] = mode_title
      hls[#hls + 1] = { #lines - 1, "Comment" }
      for _, pl in ipairs(M.render_layout_preview(state.tree, state.parent, state)) do
        lines[#lines + 1] = pl
      end
    end

    vim.bo[right_buf].modifiable = true
    api.nvim_buf_set_lines(right_buf, 0, -1, false, lines)
    vim.bo[right_buf].modifiable = false
    api.nvim_buf_clear_namespace(right_buf, ns_right, 0, -1)
    for _, h in ipairs(hls) do
      api.nvim_buf_set_extmark(right_buf, ns_right, h[1], 0, {
        line_hl_group = h[2],
      })
    end
  end

  local function confirm_insert()
    if state.name ~= "" and not widgets.identifier_ok(state.name) then
      return warn("x:Name 必须是有效标识符（如 saveButton），或留空")
    end
    local xaml_buf = widgets.editable_buf(ctx.xaml)
    if not xaml_buf then
      return
    end
    local cur_lines = api.nvim_buf_get_lines(xaml_buf, 0, -1, false)
    if table.concat(cur_lines, "\n") ~= state.xaml_snapshot then
      return warn("目标 XAML 已修改，请重新打开 :WpfInsertWidget")
    end
    local widget_lines = widgets.build_widget_lines(state.kind, make_props(state))
    local plan = widgets.insert_into_parent(cur_lines, state.parent, widget_lines)
    close_panel()
    vim.bo[xaml_buf].buflisted = true
    api.nvim_buf_set_lines(xaml_buf, plan.replace_start - 1, plan.replace_end, false, plan.lines)
    info(("已插入 %s 到 %s（%d 行）"):format(state.kind, vim.fs.basename(ctx.xaml), #widget_lines))
    if api.nvim_get_current_buf() ~= xaml_buf then
      vim.cmd("edit " .. vim.fn.fnameescape(ctx.xaml))
    end
    api.nvim_win_set_cursor(0, { plan.child_start, 0 })
    vim.cmd("normal! zz")
  end

  local function select_left_row(move_focus)
    local r = api.nvim_win_get_cursor(left_win)[1]
    local entry = left_rows[r]
    if not entry then
      return
    end
    if entry.type == "group" then
      state.collapsed[entry.name] = not state.collapsed[entry.name]
      render_left()
      return
    end
    state.kind = entry.item.kind
    state.label = entry.item.label or ""
    state.text_attr = entry.item.text_attr
    render_left()
    render_right()
    if move_focus and api.nvim_win_is_valid(right_win) then
      api.nvim_set_current_win(right_win)
      api.nvim_win_set_cursor(right_win, { 3, 0 })
    end
  end

  local function edit_right_field()
    local r = api.nvim_win_get_cursor(right_win)[1]
    local f = right_rows[r]
    if not f then
      return
    end
    if f.key == "confirm" then
      return confirm_insert()
    end
    if f.enum then
      dropdown.open_inline(right_win, f.enum, state[f.key], function(value)
        if value then
          state[f.key] = value
          render_right()
        end
      end)
      return
    end
    if f.key == "parent" then
      vim.ui.select(state.parents, {
        prompt = "选择父容器：",
        format_item = function(item)
          return ("%s%s (%s:%d)"):format(("  "):rep(item.depth), item.path, item.kind, item.start_line)
        end,
      }, function(sel)
        if sel then
          state.parent = sel
          state.grid_row, state.grid_col = 0, 0
          render_right()
        end
      end)
      return
    end
    if f.key == "grid_row" or f.key == "grid_col" then
      vim.ui.input({ prompt = f.label .. "：", default = tostring(state[f.key] or 0) }, function(val)
        local n = tonumber(vim.trim(val or ""))
        if n and n >= 0 and n == math.floor(n) then
          state[f.key] = n
          render_right()
        end
      end)
      return
    end
    vim.ui.input({ prompt = f.label .. "：", default = state[f.key] or "" }, function(val)
      if val ~= nil then
        state[f.key] = vim.trim(val)
        render_right()
      end
    end)
  end

  -- 键位绑定：左栏
  local lopts = { buffer = left_buf, nowait = true, silent = true }
  vim.keymap.set("n", "<CR>", function() select_left_row(true) end, lopts)
  vim.keymap.set("n", "o", function() select_left_row(false) end, lopts)
  vim.keymap.set("n", "za", function() select_left_row(false) end, lopts)
  vim.keymap.set("n", "/", function()
    vim.ui.input({ prompt = "搜索控件或分类：", default = state.filter }, function(val)
      if val ~= nil then
        state.filter = vim.trim(val)
        render_left()
      end
    end)
  end, lopts)
  vim.keymap.set("n", "c", function()
    state.filter = ""
    render_left()
  end, lopts)
  vim.keymap.set("n", "<Tab>", function()
    if api.nvim_win_is_valid(right_win) then
      api.nvim_set_current_win(right_win)
      api.nvim_win_set_cursor(right_win, { 3, 0 })
    end
  end, lopts)
  vim.keymap.set("n", "q", close_panel, lopts)
  vim.keymap.set("n", "<Esc>", close_panel, lopts)

  -- 键位绑定：右栏
  local ropts = { buffer = right_buf, nowait = true, silent = true }
  vim.keymap.set("n", "<CR>", edit_right_field, ropts)
  vim.keymap.set("n", "<C-s>", confirm_insert, ropts)
  vim.keymap.set("n", "v", function()
    state.preview_mode = state.preview_mode == "layout" and "code" or "layout"
    render_right()
  end, ropts)
  vim.keymap.set("n", "<Tab>", function()
    if api.nvim_win_is_valid(left_win) then
      api.nvim_set_current_win(left_win)
    end
  end, ropts)
  vim.keymap.set("n", "q", close_panel, ropts)
  vim.keymap.set("n", "<Esc>", close_panel, ropts)

  -- 任意一栏被关闭时同步关闭另一栏
  api.nvim_create_autocmd("BufWipeout", {
    buffer = left_buf,
    once = true,
    callback = close_panel,
  })
  api.nvim_create_autocmd("BufWipeout", {
    buffer = right_buf,
    once = true,
    callback = close_panel,
  })

  render_left()
  render_right()
  if #left_rows >= 4 then
    api.nvim_win_set_cursor(left_win, { 4, 0 })
  end
end

return M
