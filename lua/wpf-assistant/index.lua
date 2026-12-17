-- One snapshot per root. Interactive callers share an in-flight search.
local M = { version = 0 }
local cache, pending = {}, {}
local uv = vim.uv or vim.loop
local function now_ms()
  return uv.hrtime() / 1e6
end

local function snapshot(root)
  local entry = cache[root]
  if entry and now_ms() - entry.time < 15000 then
    return entry.files
  end
  cache[root] = nil
end

local function save(root, files)
  table.sort(files)
  if vim.tbl_count(cache) >= 16 then
    cache = {}
  end
  cache[root] = { time = now_ms(), files = files }
  return files
end

--- 只读查询有效缓存快照，不会触发扫描
--- @param root string
--- @return string[]|nil
function M.peek(root)
  return snapshot(root)
end

local extensions = { "csproj", "sln", "slnx" }
function M.files(root)
  local cached = snapshot(root)
  if cached then
    return cached
  end
  local async = require("wpf-assistant.async")
  if async.active() then
    local buf = vim.api.nvim_get_current_buf()
    local files = async.await(function(done)
      M.search(root, done)
    end)
    if buf ~= vim.api.nvim_get_current_buf() or root ~= require("wpf-assistant.core").project_root() then
      error("WPF: 当前项目已切换，请重新执行")
    end
    return files
  end
  return save(root, require("wpf-assistant.core").find_by_extension(root, extensions))
end

function M.clear()
  M.version = M.version + 1
  cache = {}
  local jobs = pending
  pending = {}
  for _, task in pairs(jobs) do
    if task.process then
      pcall(task.process.kill, task.process, 15)
    end
  end
end

function M.search(root, callback, opts)
  opts = opts or {}
  local cached = snapshot(root)
  if cached then
    return callback(cached)
  end
  if pending[root] then
    table.insert(pending[root], callback)
    return
  end
  local task = { callback }
  pending[root] = task
  local core = require("wpf-assistant.core")
  local max_depth = math.max(1, math.floor(tonumber(opts.depth) or 12))
  local max_entries = math.max(1, math.floor(tonumber(opts.max_entries) or 100000))
  local skip_set = core.build_skip_set(core.skip_dirs)
  local function finish(files)
    if pending[root] ~= task then
      return
    end
    pending[root] = nil
    save(root, files)
    for _, cb in ipairs(task) do
      cb(files)
    end
  end
  -- On Windows process creation costs more than a small tree walk. Yield
  -- between batches, handing larger trees to rg. Resume the iterator on error.
  local iter = vim.fs.dir(root, {
    depth = max_depth,
    skip = function(path)
      if skip_set[vim.fs.basename(path):lower()] then
        return false
      end
      return not core.is_system_dir(vim.fs.joinpath(root, path))
    end,
  })
  local matches, partial = core.extension_matcher(extensions), {}
  local count, tried = 0, false
  local threshold = vim.fn.has("win32") == 1 and 4096 or 0
  local use_rg
  local function step()
    if pending[root] ~= task then
      return
    end
    if count >= max_entries then
      return finish(partial)
    end
    if not tried and count >= threshold then
      tried = true
      if vim.fn.executable("rg") == 1 then
        return use_rg()
      end
    end
    local started = uv.hrtime()
    for _ = 1, 128 do
      local name, kind = iter()
      if not name then
        return finish(partial)
      end
      count = count + 1
      if kind == "file" and matches(name) then
        partial[#partial + 1] = vim.fs.joinpath(root, name)
      end
      if count >= max_entries then
        return finish(partial)
      end
      if uv.hrtime() - started >= 2000000 then
        break
      end
    end
    vim.schedule(step)
  end
  use_rg = function()
    local args = { "rg", "--files", "--hidden", "--no-ignore", "--null", "--threads", "2", "--max-depth", tostring(max_depth) }
    for _, ext in ipairs(extensions) do
      vim.list_extend(args, { "--iglob", "*." .. ext })
    end
    for _, dir in ipairs(core.skip_dirs) do
      vim.list_extend(args, { "--iglob", "!" .. dir .. "/" })
    end
    local ok, proc = pcall(
      vim.system,
      args,
      { cwd = root, timeout = 15000 },
      vim.schedule_wrap(function(res)
        if pending[root] ~= task then
          return
        end
        task.process = nil
        if res.code == 124 or (res.signal and res.signal ~= 0) then
          return finish(partial)
        end
        if res.code ~= 0 and res.code ~= 1 then
          return vim.schedule(step)
        end
        local files = {}
        for name in (res.stdout or ""):gmatch("[^%z]+") do
          files[#files + 1] = vim.fs.joinpath(root, name)
        end
        finish(files)
      end)
    )
    if ok then
      task.process = proc
    else
      vim.schedule(step)
    end
  end
  vim.schedule(step)
end

vim.api.nvim_create_autocmd({ "BufWritePost", "BufFilePost", "BufDelete" }, {
  pattern = { "*.csproj", "*.sln", "*.slnx" },
  callback = M.clear,
})
vim.api.nvim_create_autocmd({ "DirChanged", "VimLeavePre" }, { callback = M.clear })
return M
