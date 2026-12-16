-- WPF Assistant - 事件管理器与绑定导航（对齐 qt-assistant :QtEvents / <leader>QS）
-- 功能：
--   1. 事件管理器：列出 XAML 全部事件 / Command 绑定及处理函数状态；
--   2. 跳转：XAML 绑定 → 处理函数；反向：处理函数 → XAML 控件；
--   3. 检查：找出处理函数缺失的绑定；
--   4. 解除：移除 XAML 上的事件 / Command 属性（默认保留函数实现）。

local M = {}
local api = vim.api

local bindings = require("wpf-assistant.bindings")
local core = require("wpf-assistant.core")

--- 每个管理器缓冲区的条目缓存：bufnr -> { ctx = ctx, entries = entries, first_row = number }
local managers = {}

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

local function attr_value(lines, item, attr)
  for l = item.start_line, item.end_line do
    local line = lines[l] or ""
    local value = line:match("%f[%w_:]" .. attr .. '%s*=%s*"([^"]*)"')
      or line:match("%f[%w_:]" .. attr .. "%s*=%s*'([^']*)'")
    if value then
      return value
    end
  end
  return nil
end

--- 收集当前视图的 XAML 事件 / Command 绑定
--- @param file? string 当前文件（默认当前缓冲区）
--- @return { ctx: table, entries: table[] }|nil
function M.collect_current(file)
  local ctx = bindings.resolve_context(file)
  if not ctx.xaml then
    warn("未找到关联的 .xaml 文件，请先打开目标 XAML")
    return nil
  end
  local xaml_text = read_text(ctx.xaml)
  local xaml_lines = vim.split(xaml_text, "\n", { plain = true })
  local controls = bindings.collect_controls(xaml_text)

  local handler_set = {}
  for _, handler in ipairs(bindings.collect_event_handlers(read_text(ctx.code_behind))) do
    handler_set[handler.name] = true
  end
  local command_set = {}
  for _, command in ipairs(bindings.collect_commands(read_text(ctx.viewmodel))) do
    command_set[command.name] = true
  end

  local entries = {}
  for _, item in ipairs(controls) do
    local names = { "Command" }
    for _, ev in ipairs(bindings.events_for(item.kind)) do
      names[#names + 1] = ev.name
    end
    for _, attr in ipairs(names) do
      local value = attr_value(xaml_lines, item, attr)
      if value and value ~= "" then
        local kind, handler, exists
        if attr == "Command" then
          kind = "command"
          handler = value:match("{%s*Binding%s+([%w_.]+)") or value
          exists = command_set[handler] == true
        else
          kind = "event"
          handler = value
          exists = handler_set[handler] == true
        end
        entries[#entries + 1] = {
          control = item,
          name = item.name or item.tag,
          attr = attr,
          kind = kind,
          handler = handler,
          line = item.start_line,
          exists = exists,
        }
      end
    end
  end
  return { ctx = ctx, entries = entries }
end

--- 在目标文件里搜索处理函数 / 命令定义并跳转
local function open_at(path, pattern, label)
  if not path then
    return false
  end
  local text = read_text(path)
  if text == "" then
    return false
  end
  for i, line in ipairs(vim.split(text, "\n", { plain = true })) do
    if line:match(pattern) then
      vim.cmd("edit " .. vim.fn.fnameescape(path))
      api.nvim_win_set_cursor(0, { i, 0 })
      vim.cmd("normal! zz")
      info(label .. " → " .. vim.fs.basename(path) .. ":" .. i)
      return true
    end
  end
  return false
end

--- 跳转到某条绑定的处理函数
local function jump_entry(ctx, entry)
  local escaped = entry.handler:gsub("%W", "%%0")
  if entry.kind == "command" then
    if not ctx.viewmodel then
      warn("未找到关联 ViewModel")
      return false
    end
    -- SaveCommand → Save / SaveAsync（[RelayCommand] 方法）→ 属性本身
    local base = entry.handler:gsub("Command$", "")
    if open_at(ctx.viewmodel, ("%f[%w_]" .. base:gsub("%W", "%%0") .. "Async%f[^%w_]"), "命令方法 " .. base) then
      return true
    end
    if open_at(ctx.viewmodel, ("%f[%w_]" .. escaped .. "%f[^%w_]"), entry.handler) then
      return true
    end
    warn(("ViewModel 中未找到 %s"):format(entry.handler))
    return false
  end
  local target = ctx.code_behind or ctx.viewmodel
  if not target then
    warn("未找到 Code-behind 文件")
    return false
  end
  if open_at(target, ("void%s+" .. escaped .. "%s*%("), entry.attr .. " → " .. entry.handler) then
    return true
  end
  if open_at(target, ("%f[%w_]" .. escaped .. "%f[^%w_]"), entry.handler) then
    return true
  end
  warn(("处理函数 %s 不存在于 %s"):format(entry.handler, vim.fs.basename(target)))
  return false
end

--- 管理器缓冲区渲染
local function render(bufnr)
  local state = managers[bufnr]
  if not state then
    return
  end
  local entries = state.entries
  local name_width, attr_width, handler_width = 6, 4, 6
  for _, entry in ipairs(entries) do
    name_width = math.max(name_width, #entry.name)
    attr_width = math.max(attr_width, #entry.attr)
    handler_width = math.max(handler_width, #entry.handler)
  end
  local lines = {
    ("事件管理器 · %s"):format(vim.fs.basename(state.ctx.xaml)),
    "",
    ("%-" .. name_width .. "s  %-" .. attr_width .. "s  %-" .. handler_width .. "s  状态"):format("控件", "事件", "处理函数"),
    ("─"):rep(name_width + attr_width + handler_width + 16),
  }
  for index, entry in ipairs(entries) do
    local status = entry.exists and "✓" or "✗ 缺失"
    lines[#lines + 1] = {
      text = ("%-" .. name_width .. "s  %-" .. attr_width .. "s  %-" .. handler_width .. "s  %s"):format(
        entry.name,
        entry.attr,
        entry.handler,
        status
      ),
      index = index,
    }
  end
  local rendered = {}
  for _, line in ipairs(lines) do
    rendered[#rendered + 1] = type(line) == "table" and line.text or line
  end
  rendered[#rendered + 1] = ""
  rendered[#rendered + 1] = "Enter 跳转    a 添加    e 修改    d 解除绑定    r 刷新    c 检查    q 关闭"
  api.nvim_buf_set_lines(bufnr, 0, -1, false, rendered)
  vim.bo[bufnr].modified = false

  -- 行号 → 条目
  local row_map = {}
  local row = 0
  for _, line in ipairs(lines) do
    row = row + 1
    if type(line) == "table" then
      row_map[row] = line.index
    end
  end
  state.row_map = row_map
end

local function entry_at_cursor(bufnr)
  local state = managers[bufnr]
  if not state then
    return nil
  end
  local row = api.nvim_win_get_cursor(0)[1]
  local index = state.row_map and state.row_map[row]
  return index and state.entries[index] or nil
end

local function open_manager(ctx, entries)
  local name = "wpf-events://" .. vim.fs.basename(ctx.xaml)
  local bufnr = vim.fn.bufnr(name)
  if bufnr < 0 then
    bufnr = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(bufnr, name)
  end
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  managers[bufnr] = { ctx = ctx, entries = entries }

  vim.keymap.set("n", "<cr>", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      vim.cmd("close")
      jump_entry(managers[bufnr].ctx, entry)
    end
  end, { buffer = bufnr, desc = "跳转处理函数" })
  vim.keymap.set("n", "a", function()
    vim.cmd("close")
    bindings.pick()
  end, { buffer = bufnr, desc = "添加绑定" })
  vim.keymap.set("n", "e", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      vim.cmd("close")
      bindings.pick(entry.name)
    end
  end, { buffer = bufnr, desc = "修改绑定（重新走向导）" })
  vim.keymap.set("n", "d", function()
    local entry = entry_at_cursor(bufnr)
    if entry then
      M.disconnect_entry(ctx, entry)
      managers[bufnr].entries = M.collect_current(ctx.xaml).entries
      render(bufnr)
    end
  end, { buffer = bufnr, desc = "解除绑定（保留函数实现）" })
  vim.keymap.set("n", "r", function()
    local fresh = M.collect_current(ctx.xaml)
    if fresh then
      managers[bufnr].entries = fresh.entries
      render(bufnr)
    end
  end, { buffer = bufnr, desc = "刷新列表" })
  vim.keymap.set("n", "c", function()
    vim.cmd("close")
    M.check(ctx.xaml)
  end, { buffer = bufnr, desc = "检查绑定完整性" })
  vim.keymap.set("n", "q", function()
    vim.cmd("close")
  end, { buffer = bufnr, desc = "关闭事件管理器" })

  render(bufnr)
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_get_buf(win) == bufnr then
      api.nvim_set_current_win(win)
      return
    end
  end
  vim.cmd("split")
  api.nvim_set_current_buf(bufnr)
  vim.cmd("resize " .. math.min(20, math.max(8, #entries + 6)))
  api.nvim_win_set_cursor(0, { 4, 0 })
end

--- 事件管理器入口（:WpfEvents / <leader>WS）
function M.show(file)
  local data = M.collect_current(file)
  if not data then
    return false
  end
  if #data.entries == 0 then
    info("当前 XAML 还没有任何事件 / Command 绑定，按 a 可添加")
  end
  open_manager(data.ctx, data.entries)
  return true
end

--- XAML 光标处绑定 → 处理函数（:WpfJumpToHandler / <leader>Wj）
function M.jump_to_handler()
  local current = vim.fs.normalize(api.nvim_buf_get_name(0))
  if not current:lower():match("%.xaml$") and not current:lower():match("%.axaml$") then
    warn("请在 .xaml 文件中使用（Code-behind 侧请用 :WpfLocateControl）")
    return false
  end
  local data = M.collect_current(current)
  if not data then
    return false
  end
  local row = api.nvim_win_get_cursor(0)[1]
  local best
  for _, entry in ipairs(data.entries) do
    if row >= entry.line and row <= entry.control.end_line then
      best = entry
      break
    end
  end
  if not best then
    warn("光标处没有事件 / Command 绑定")
    return false
  end
  return jump_entry(data.ctx, best)
end

--- Code-behind / ViewModel 处理函数 → XAML 控件（:WpfLocateControl / <leader>WJ）
function M.locate_control()
  local current = vim.fs.normalize(api.nvim_buf_get_name(0))
  if not current:lower():match("%.cs$") then
    warn("请在 C# 文件中使用")
    return false
  end
  local data = M.collect_current(current)
  if not data then
    return false
  end
  local word = vim.trim(vim.fn.expand("<cword>") or "")
  -- 光标在方法体/签名内时回溯方法名
  local row = api.nvim_win_get_cursor(0)[1]
  local cs_text = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  local lines = vim.split(cs_text, "\n", { plain = true })
  if word == "" or word:lower() == "void" or word:lower() == "private" or word:lower() == "public" then
    for i = row, 1, -1 do
      local method = (lines[i] or ""):match("void%s+([%a_][%w_]*)%s*%(")
      if method then
        word = method
        break
      end
    end
  end
  if word == "" then
    warn("无法确定处理函数名")
    return false
  end
  local base = word:gsub("Async$", "")
  for _, entry in ipairs(data.entries) do
    local matched = entry.handler == word
      or (entry.kind == "command" and (entry.handler == base .. "Command" or base .. "Command" == entry.handler))
    if matched then
      vim.cmd("edit " .. vim.fn.fnameescape(data.ctx.xaml))
      api.nvim_win_set_cursor(0, { entry.line, 0 })
      vim.cmd("normal! zz")
      info(("%s.%s → %s:%d"):format(entry.name, entry.attr, vim.fs.basename(data.ctx.xaml), entry.line))
      return true
    end
  end
  warn(("XAML 中没有引用 %s"):format(word))
  return false
end

--- 检查绑定完整性（:WpfCheckEvents）；返回缺失条目数
function M.check(file)
  local data = M.collect_current(file)
  if not data then
    return -1
  end
  local missing = {}
  for _, entry in ipairs(data.entries) do
    if not entry.exists then
      missing[#missing + 1] = entry
    end
  end
  if #missing == 0 then
    info(("全部 %d 个绑定完整 ✓"):format(#data.entries))
    return 0
  end
  info(("发现 %d 个缺失绑定的处理函数："):format(#missing))
  vim.ui.select(missing, {
    prompt = "缺失处理函数的绑定（回车跳到 XAML）：",
    format_item = function(entry)
      return ("%s  %s → %s  ✗"):format(entry.name, entry.attr, entry.handler)
    end,
  }, function(entry)
    if entry then
      vim.cmd("edit " .. vim.fn.fnameescape(data.ctx.xaml))
      api.nvim_win_set_cursor(0, { entry.line, 0 })
      vim.cmd("normal! zz")
    end
  end)
  return #missing
end

--- 解除一条绑定（供管理器内部调用，写缓冲区）
function M.disconnect_entry(ctx, entry)
  local buf = vim.fn.bufnr(ctx.xaml)
  if buf < 0 or not api.nvim_buf_is_loaded(buf) then
    buf = vim.fn.bufadd(ctx.xaml)
    vim.fn.bufload(buf)
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local updated, start = bindings.remove_xaml_attr(lines, entry.control, entry.attr)
  if not updated then
    warn(("未找到 %s=\"%s\""):format(entry.attr, entry.handler))
    return false
  end
  api.nvim_buf_set_lines(buf, start - 1, entry.control.end_line, false, updated)
  info(("已解除 %s.%s（保留 %s 实现）"):format(entry.name, entry.attr, entry.handler))
  return true
end

--- 当前 XAML 光标处解除绑定（:WpfDisconnect）
function M.disconnect()
  local current = vim.fs.normalize(api.nvim_buf_get_name(0))
  if not current:lower():match("%.xaml$") and not current:lower():match("%.axaml$") then
    warn("请在 .xaml 文件中使用（也可在事件管理器里按 d）")
    return false
  end
  local data = M.collect_current(current)
  if not data then
    return false
  end
  local row = api.nvim_win_get_cursor(0)[1]
  for _, entry in ipairs(data.entries) do
    if row >= entry.line and row <= entry.control.end_line then
      return M.disconnect_entry(data.ctx, entry)
    end
  end
  warn("光标处没有事件 / Command 绑定")
  return false
end

return M
