-- WPF Assistant - 离线 API 文档模块（对齐 qt-assistant :QtDocs / <leader>Qh）
-- 索引本机 .NET Desktop / Core Reference Pack 与当前项目 NuGet 包（如 iNKORE / CommunityToolkit.Mvvm）
-- 自带的官方 XML 文档注释到本地 SQLite，实现零下载、离线秒查。

local M = {}
local api = vim.api

M._python = nil
M._script = nil
M._indexing = false
M._index_waiters = {}
M._history = {}
M._last_assets = nil

local function script_path()
  if M._script then
    return M._script
  end
  local here = debug.getinfo(1, "S").source:sub(2)
  local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(here)))
  M._script = vim.fs.normalize(root .. "/scripts/wpf_docs.py")
  return M._script
end

local function db_path()
  local cfg = require("wpf-assistant.config").get()
  if cfg.docs and cfg.docs.db_path and cfg.docs.db_path ~= "" then
    return vim.fs.normalize(cfg.docs.db_path)
  end
  return vim.fs.normalize(vim.fn.stdpath("data") .. "/wpf-docs/wpf_docs.sqlite")
end

local function find_python()
  if M._python then
    return M._python
  end
  local cfg = require("wpf-assistant.config").get()
  local candidates = {}
  if cfg.docs and cfg.docs.python and cfg.docs.python ~= "" then
    candidates[#candidates + 1] = cfg.docs.python
  end
  local ok_plat, plat = pcall(require, "config.platform")
  if ok_plat and plat.python_host then
    local host = plat.python_host()
    if host and host ~= "" then
      candidates[#candidates + 1] = host
    end
  end
  candidates[#candidates + 1] = vim.fn.exepath("python3")
  candidates[#candidates + 1] = vim.fn.exepath("python")
  for _, c in ipairs(candidates) do
    if c and c ~= "" and vim.fn.executable(c) == 1 then
      M._python = vim.fs.normalize(vim.fn.fnamemodify(c, ":p"))
      return M._python
    end
  end
  return nil
end

local function detect_dotnet_root()
  local dotnet = require("wpf-assistant.system").detect_dotnet()
  if dotnet and dotnet ~= "" then
    return vim.fs.dirname(vim.fs.normalize(dotnet))
  end
  return vim.env.DOTNET_ROOT
end

local function current_assets_path()
  local ok_core, core = pcall(require, "wpf-assistant.core")
  local ok_lsp, lsp = pcall(require, "wpf-assistant.lsp")
  if not ok_core or not ok_lsp then
    return nil
  end
  local startup = core.startup_project(core.project_root())
  local assets = startup and lsp.assets_path(startup) or nil
  if assets and vim.fn.filereadable(assets) == 1 then
    return vim.fs.normalize(assets)
  end
  return nil
end

local function build_args(subcmd, extra)
  local py = find_python()
  if not py then
    return nil, "未找到 Python 3，无法运行离线 WPF 文档索引"
  end
  local args = { py, script_path(), "--db", db_path() }
  local dotnet_root = detect_dotnet_root()
  if dotnet_root and dotnet_root ~= "" then
    args[#args + 1] = "--dotnet-root"
    args[#args + 1] = dotnet_root
  end
  local assets = current_assets_path()
  if assets then
    args[#args + 1] = "--assets"
    args[#args + 1] = assets
  end
  args[#args + 1] = subcmd
  for _, item in ipairs(extra or {}) do
    args[#args + 1] = item
  end
  return args, nil
end

local function finish_index(ok, msg)
  M._indexing = false
  local waiters = M._index_waiters
  M._index_waiters = {}
  for _, fn in ipairs(waiters) do
    pcall(fn, ok, msg)
  end
end

--- 异步确保索引已建立（基于文件指纹增量跳过，已就绪时秒返回）
--- @param opts? { force?: boolean, silent?: boolean }
--- @param cb? fun(ok: boolean, info?: table|string)
function M.ensure_index(opts, cb)
  opts = opts or {}
  if cb then
    M._index_waiters[#M._index_waiters + 1] = cb
  end
  if M._indexing then
    return
  end

  local extra = opts.force and { "--force" } or {}
  local args, err = build_args("index", extra)
  if not args then
    if not opts.silent then
      vim.notify("WPF 文档: " .. err, vim.log.levels.WARN)
    end
    return finish_index(false, err)
  end

  local had_db = vim.fn.filereadable(db_path()) == 1
  if not had_db or opts.force then
    if not opts.silent then
      vim.notify("WPF 文档: 正在索引本机 .NET / WPF / NuGet XML 文档（首次约数秒）…", vim.log.levels.INFO)
    end
  end

  M._indexing = true
  vim.system(args, { text = true }, vim.schedule_wrap(function(res)
    if res.code ~= 0 then
      local msg = vim.trim((res.stderr or "") .. "\n" .. (res.stdout or ""))
      if not opts.silent then
        vim.notify("WPF 文档索引失败：" .. msg, vim.log.levels.ERROR)
      end
      return finish_index(false, msg)
    end
    local ok_json, info = pcall(vim.json.decode, res.stdout or "{}")
    M._last_assets = current_assets_path() or ""
    if ok_json and type(info) == "table" and info.rebuilt and not opts.silent then
      vim.notify(
        ("WPF 文档索引完成：%d 个符号（%d 个 XML 文件）"):format(info.symbols or 0, info.files or 0),
        vim.log.levels.INFO
      )
    end
    finish_index(true, ok_json and info or {})
  end))
end

local function open_doc_window(title, lines, meta)
  local existing_buf = vim.fn.bufnr("WpfDocs://viewer")
  local buf
  if existing_buf ~= -1 and api.nvim_buf_is_valid(existing_buf) then
    buf = existing_buf
  else
    buf = api.nvim_create_buf(false, true)
    pcall(api.nvim_buf_set_name, buf, "WpfDocs://viewer")
  end

  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"

  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    local width = math.max(50, math.min(110, math.floor(vim.o.columns * 0.78)))
    local height = math.max(12, math.min(36, math.floor(vim.o.lines * 0.75)))
    win = api.nvim_open_win(buf, true, {
      relative = "editor",
      width = width,
      height = height,
      row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1),
      col = math.max(0, math.floor((vim.o.columns - width) / 2)),
      style = "minimal",
      border = "rounded",
      title = " WPF Docs · " .. title .. " ",
      title_pos = "center",
    })
  else
    api.nvim_set_current_win(win)
    pcall(api.nvim_win_set_config, win, { title = " WPF Docs · " .. title .. " ", title_pos = "center" })
  end
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].conceallevel = 2
  api.nvim_win_set_cursor(win, { 1, 0 })

  local function close_win()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end

  local map_opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set("n", "q", close_win, map_opts)
  vim.keymap.set("n", "<Esc>", close_win, map_opts)
  vim.keymap.set("n", "s", function()
    vim.ui.input({ prompt = "WPF 文档搜索：" }, function(q)
      if q and vim.trim(q) ~= "" then
        M.show(vim.trim(q))
      end
    end)
  end, map_opts)
  vim.keymap.set("n", "/", function()
    vim.ui.input({ prompt = "WPF 文档搜索：" }, function(q)
      if q and vim.trim(q) ~= "" then
        M.show(vim.trim(q))
      end
    end)
  end, map_opts)
  vim.keymap.set("n", "K", function()
    local word = vim.fn.expand("<cword>")
    if word and word ~= "" then
      M.show(word)
    end
  end, map_opts)
  vim.keymap.set("n", "<CR>", function()
    local word = vim.fn.expand("<cword>")
    if word and word ~= "" then
      M.show(word)
    end
  end, map_opts)
  vim.keymap.set("n", "<BS>", function()
    if #M._history > 1 then
      table.remove(M._history)
      local prev = M._history[#M._history]
      if prev then
        M.show_id(prev.id, prev.short_name, { skip_history = true })
      end
    end
  end, map_opts)
  vim.keymap.set("n", "go", function()
    local term = (meta and meta.full_name) or title
    local url = "https://learn.microsoft.com/en-us/dotnet/api/?term=" .. vim.uri_encode(term)
    if vim.ui.open then
      vim.ui.open(url)
    else
      vim.notify("Microsoft Learn: " .. url, vim.log.levels.INFO)
    end
  end, map_opts)
end

--- 按完整文档 ID 展示条目（如 T:System.Windows.Controls.TabControl）
function M.show_id(id, title, opts)
  opts = opts or {}
  local args, err = build_args("show", { id })
  if not args then
    return vim.notify("WPF 文档: " .. err, vim.log.levels.WARN)
  end
  vim.system(args, { text = true }, vim.schedule_wrap(function(res)
    if res.code ~= 0 then
      return vim.notify("WPF 文档读取失败：" .. vim.trim(res.stdout or res.stderr or ""), vim.log.levels.WARN)
    end
    local lines = vim.split(res.stdout or "", "\r?\n")
    if not opts.skip_history then
      M._history[#M._history + 1] = { id = id, short_name = title or id }
      if #M._history > 30 then
        table.remove(M._history, 1)
      end
    end
    open_doc_window(title or id, lines, { id = id, full_name = id:gsub("^[A-Z]:", "") })
  end))
end

local function extract_query_under_cursor()
  local line = api.nvim_get_current_line()
  local col = api.nvim_win_get_cursor(0)[2] + 1
  -- 允许抓取带命名空间前缀的 XAML 标签如 ui:AppBarButton
  local s, e = col, col
  while s > 1 and line:sub(s - 1, s - 1):match("[%w_:%.-]") do
    s = s - 1
  end
  while e <= #line and line:sub(e, e):match("[%w_:%.-]") do
    e = e + 1
  end
  local token = line:sub(s, e - 1):gsub("^[^%w_]+", ""):gsub("[^%w_]+$", "")
  if token == "" then
    token = vim.fn.expand("<cword>")
  end
  if token:find(":", 1, true) then
    token = token:match(":([^:]+)$") or token
  end
  return vim.trim(token or "")
end

local function run_search(query)
  local args, err = build_args("search", { query, "--limit", "40" })
  if not args then
    return vim.notify("WPF 文档: " .. err, vim.log.levels.WARN)
  end
  vim.system(args, { text = true }, vim.schedule_wrap(function(res)
    if res.code ~= 0 then
      return vim.notify("WPF 文档搜索失败：" .. vim.trim(res.stderr or ""), vim.log.levels.ERROR)
    end
    local ok, items = pcall(vim.json.decode, res.stdout or "[]")
    if not ok or type(items) ~= "table" or #items == 0 then
      vim.ui.input({ prompt = ("未找到「%s」，重新搜索 WPF/.NET API："):format(query), default = query }, function(next_q)
        next_q = vim.trim(next_q or "")
        if next_q ~= "" and next_q ~= query then
          run_search(next_q)
        end
      end)
      return
    end

    -- 仅 1 条结果，或首条为唯一/更高优先级精确 Type 匹配时直接打开
    if #items == 1 then
      return M.show_id(items[1].id, items[1].short_name)
    end
    local q_low = query:lower()
    local first_exact = items[1].kind_code == "T"
      and (items[1].short_name:lower() == q_low or items[1].short_name:lower() == q_low .. "attribute")
    local second_same = items[2].kind_code == "T"
      and items[2].short_name:lower() == items[1].short_name:lower()
      and (items[1].priority or 20) >= (items[2].priority or 20)
    if first_exact and not second_same then
      return M.show_id(items[1].id, items[1].short_name)
    end

    vim.ui.select(items, {
      prompt = ("WPF 文档 · %s（%d 项）"):format(query, #items),
      format_item = function(item)
        local desc = item.summary ~= "" and (" — " .. item.summary) or ""
        return ("[%s] %s  (%s)%s"):format(item.kind, item.full_name, item.assembly, desc)
      end,
    }, function(choice)
      if choice then
        M.show_id(choice.id, choice.short_name)
      end
    end)
  end))
end

--- 主入口：:WpfDocs [query] / <leader>Wh
function M.show(query)
  query = vim.trim(query or "")
  if query == "" then
    query = extract_query_under_cursor()
  end

  local function proceed(q)
    if q == "" then
      vim.ui.input({ prompt = "WPF/.NET 文档搜索（如 TabControl / RelayCommand / Button）：" }, function(input)
        input = vim.trim(input or "")
        if input ~= "" then
          M.show(input)
        end
      end)
      return
    end
    local has_db = vim.fn.filereadable(db_path()) == 1
    local cur_assets = current_assets_path() or ""
    if has_db and (M._last_assets == cur_assets or cur_assets == "") then
      run_search(q)
    else
      -- 首次建库或切换到包含新 project.assets.json 的工程时，先按指纹做增量校验/补齐 NuGet 文档
      M.ensure_index({ silent = has_db }, function(ok)
        if ok or has_db then
          run_search(q)
        end
      end)
    end
  end

  proceed(query)
end

--- 强制重建离线索引（新增 NuGet 包或切换项目后可运行 :WpfDocsRebuild）
function M.rebuild()
  M.ensure_index({ force = true })
end

--- 后台静默预热本地 XML 文档索引（纯离线，不访问网络）
function M.bootstrap()
  local cfg = require("wpf-assistant.config").get()
  if cfg.docs and cfg.docs.auto_bootstrap == false then
    return
  end
  if vim.fn.filereadable(db_path()) == 1 then
    return
  end
  if not find_python() then
    return
  end
  M.ensure_index({ silent = true })
end

--- 快速状态检查（供 :WpfDoctor 使用，不阻塞）
function M.status()
  local path = db_path()
  local py = find_python()
  return {
    db = path,
    ready = vim.fn.filereadable(path) == 1,
    python = py,
  }
end

return M
