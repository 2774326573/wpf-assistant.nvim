-- WPF Assistant - 枚举属性下拉选择器（对齐 qt-assistant core/property_dropdown.lua）
-- 枚举属性走下拉菜单（含行内模式与 vim.ui.select 模式），非枚举属性保留手动输入。

local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("wpf_inline_choices")

M.ENUMS = {
  HorizontalAlignment = { "Left", "Center", "Right", "Stretch" },
  VerticalAlignment = { "Top", "Center", "Bottom", "Stretch" },
  HorizontalContentAlignment = { "Left", "Center", "Right", "Stretch" },
  VerticalContentAlignment = { "Top", "Center", "Bottom", "Stretch" },
  Visibility = { "Visible", "Hidden", "Collapsed" },
  Orientation = { "Vertical", "Horizontal" },
  ["DockPanel.Dock"] = { "Left", "Top", "Right", "Bottom" },
  FontWeight = { "Thin", "Light", "Normal", "Medium", "SemiBold", "Bold", "ExtraBold", "Black" },
  TextAlignment = { "Left", "Center", "Right", "Justify" },
  TextWrapping = { "NoWrap", "Wrap", "WrapWithOverflow" },
  SelectionMode = { "Single", "Multiple", "Extended" },
  Stretch = { "None", "Fill", "Uniform", "UniformToFill" },
  ResizeMode = { "NoResize", "CanMinimize", "CanResize", "CanResizeWithGrip" },
  WindowStartupLocation = { "Manual", "CenterScreen", "CenterOwner" },
  IsEnabled = { "True", "False" },
  IsReadOnly = { "True", "False" },
  IsChecked = { "True", "False" },
  IsExpanded = { "True", "False" },
  IsDefault = { "True", "False" },
  IsCancel = { "True", "False" },
  ShowInTaskbar = { "True", "False" },
}

--- @param attr string
--- @return string[]?
function M.get_enum(attr)
  return M.ENUMS[attr]
end

--- 通用选择入口：枚举属性用下拉列表，非枚举属性用文本输入
--- @param attr string
--- @param current? string
--- @param on_done fun(value?: string)
function M.pick(attr, current, on_done)
  local options = M.get_enum(attr)
  if options then
    vim.ui.select(options, {
      prompt = ("%s（当前：%s）："):format(attr, (current and current ~= "") and current or "默认"),
      format_item = function(item)
        return (item == current and "✓ " or "  ") .. item
      end,
    }, function(choice)
      if choice then
        on_done(choice)
      end
    end)
    return
  end

  vim.ui.input({
    prompt = attr .. " 的值：",
    default = current or "",
  }, function(value)
    value = vim.trim(value or "")
    if value ~= "" then
      on_done(value)
    end
  end)
end

--- 行内下拉选择器：在双栏面板当前行下方展开枚举选项，不丢失面板焦点
--- @param win integer
--- @param attr string
--- @param current? string
--- @param on_finish fun(value?: string)
function M.open_inline(win, attr, current, on_finish)
  local items = M.get_enum(attr)
  if not items or not api.nvim_win_is_valid(win) then
    return M.pick(attr, current, on_finish)
  end

  local buf = api.nvim_win_get_buf(win)
  local anchor = api.nvim_win_get_cursor(win)[1]
  local index = 1
  for i, item in ipairs(items) do
    if item == current then
      index = i
      break
    end
  end

  local count = 0
  local closed = false
  local keys = { "j", "k", "<Down>", "<Up>", "<CR>", "<Esc>", "q" }
  local saved_maps = {}
  for _, key in ipairs(keys) do
    local map = vim.fn.maparg(key, "n", false, true)
    if map and next(map) then
      saved_maps[key] = map
    end
  end

  local function render()
    if closed or not api.nvim_buf_is_valid(buf) then
      return
    end
    local width = api.nvim_win_is_valid(win) and api.nvim_win_get_width(win) or 40
    local pad_prefix = "    "
    local lines = {}
    for _, item in ipairs(items) do
      local marker = (item == current) and "✓ " or "  "
      local text = pad_prefix .. marker .. item
      local room = math.max(0, width - vim.fn.strdisplaywidth(text))
      lines[#lines + 1] = text .. string.rep(" ", room)
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    api.nvim_buf_set_lines(buf, anchor, anchor + count, false, lines)
    count = #lines
    vim.bo[buf].modifiable = false
    for i, line in ipairs(lines) do
      local hl = (i == index) and "PmenuSel" or "Pmenu"
      api.nvim_buf_set_extmark(buf, ns, anchor + i - 1, #pad_prefix, {
        end_col = #line,
        hl_group = hl,
        priority = 150,
      })
    end
  end

  local function cleanup(value)
    if closed then
      return
    end
    closed = true
    if api.nvim_buf_is_valid(buf) then
      vim.bo[buf].modifiable = true
      api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      if count > 0 then
        api.nvim_buf_set_lines(buf, anchor, anchor + count, false, {})
      end
      vim.bo[buf].modifiable = false
      for _, key in ipairs(keys) do
        pcall(vim.keymap.del, "n", key, { buffer = buf })
        local prev = saved_maps[key]
        if prev and prev.callback then
          vim.keymap.set("n", key, prev.callback, { buffer = buf, nowait = true, silent = true, desc = prev.desc })
        elseif prev and prev.rhs then
          vim.keymap.set("n", key, prev.rhs, { buffer = buf, nowait = true, silent = true, desc = prev.desc })
        end
      end
    end
    on_finish(value)
  end

  local function move(delta)
    index = ((index - 1 + delta) % #items) + 1
    render()
  end

  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "j", function() move(1) end, opts)
  vim.keymap.set("n", "<Down>", function() move(1) end, opts)
  vim.keymap.set("n", "k", function() move(-1) end, opts)
  vim.keymap.set("n", "<Up>", function() move(-1) end, opts)
  vim.keymap.set("n", "<CR>", function() cleanup(items[index]) end, opts)
  vim.keymap.set("n", "<Esc>", function() cleanup(nil) end, opts)
  vim.keymap.set("n", "q", function() cleanup(nil) end, opts)

  render()
end

return M
