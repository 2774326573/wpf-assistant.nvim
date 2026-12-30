-- WPF Assistant - 工程文件备份（WpfBackup）
-- 把项目里的 .csproj / .sln / .slnx / global.json 复制到 <root>/.wpf-backup/<时间戳>/
-- 只新增目录、从不覆盖：同一秒内多次备份会自动追加序号保证唯一；不移动、不删除任何源文件。

local M = {}

local core = require("wpf-assistant.core")
local system = require("wpf-assistant.system")
local ui = require("wpf-assistant.ui")

local BACKUP_DIRNAME = ".wpf-backup"

--- @return string
function M.backup_root(root)
  return vim.fs.joinpath(root or core.project_root(), BACKUP_DIRNAME)
end

--- 待备份文件清单：项目内 .csproj/.sln/.slnx（跳过 bin/obj 与备份目录本身）+ 项目根 global.json
--- @param root? string
--- @return string[]
function M.collect(root)
  root = root or core.project_root()
  local found = core.find_by_extension(root, { "csproj", "sln", "slnx" })
  local global_json = vim.fs.joinpath(root, "global.json")
  if system.is_file(global_json) then
    found[#found + 1] = global_json
    table.sort(found)
  end
  return found
end

--- 生成唯一的备份目录名：<时间戳>[-<序号>]，存在则递增序号（非破坏性：绝不复用/覆盖）
--- @param base_dir string
--- @param stamp string
--- @return string dir, string name
local function unique_dir(base_dir, stamp)
  local name = stamp
  local dir = vim.fs.joinpath(base_dir, name)
  local index = 1
  while system.is_dir(dir) do
    index = index + 1
    name = stamp .. "-" .. index
    dir = vim.fs.joinpath(base_dir, name)
  end
  return dir, name
end

--- 创建一次备份，返回备份目录（失败返回 nil）
--- @param root? string 显式项目根（测试用）
--- @param opts? { quiet?: boolean }
--- @return string|nil dir
function M.create(root, opts)
  opts = opts or {}
  root = root or core.project_root()
  local files = M.collect(root)
  if #files == 0 then
    if not opts.quiet then
      ui.info(("没有可备份的 .csproj/.sln/.slnx/global.json（%s）"):format(system.relpath(vim.fn.getcwd(), root)))
    end
    return nil
  end

  local base = M.backup_root(root)
  local stamp = os.date("%Y%m%d-%H%M%S")
  local dir, name = unique_dir(base, stamp)
  local mkdir_ok = pcall(vim.fn.mkdir, dir, "p")
  if not mkdir_ok or not system.is_dir(dir) then
    if not opts.quiet then
      ui.error(("无法创建备份目录：%s"):format(dir))
    end
    return nil
  end

  local copied, failed = {}, {}
  for _, file in ipairs(files) do
    local rel = system.relpath(root, file):gsub("\\", "/")
    local dest = vim.fs.joinpath(dir, rel)
    vim.fn.mkdir(vim.fs.dirname(dest), "p")
    -- fs_copyfile 失败时返回 false（不抛错），pcall 只兜异常；两者都算复制失败
    local raised, copy_result = pcall(vim.uv.fs_copyfile, file, dest)
    local ok = false
    if raised and copy_result == true and system.is_file(dest) then
      local dstat, sstat = vim.uv.fs_stat(dest), vim.uv.fs_stat(file)
      ok = dstat ~= nil and sstat ~= nil and (dstat.size or 0) == (sstat.size or 0)
    end
    if ok then
      copied[#copied + 1] = rel
    else
      failed[#failed + 1] = rel
      pcall(vim.uv.fs_unlink, dest) -- 清掉半成品，避免留下假备份
    end
  end

  if #copied == 0 then
    -- 一个都没复制成功：删除刚建的空目录，整体按失败处理
    pcall(vim.fn.delete, dir, "rf")
    if not opts.quiet then
      ui.error(("备份失败（0 个文件成功）：%s"):format(failed[1] or dir))
    end
    return nil
  end

  if not opts.quiet then
    if #failed == 0 then
      ui.info(("已备份 %d 个文件 → %s/%s"):format(#copied, BACKUP_DIRNAME, name))
    else
      ui.warn(("已备份 %d 个文件 → %s/%s（失败 %d 个：%s）"):format(#copied, BACKUP_DIRNAME, name, #failed, table.concat(failed, ", ")))
    end
  end
  return dir
end

--- 备份目录列表（新 → 旧）
--- @param root? string
--- @return string[]
function M.list(root)
  local base = M.backup_root(root)
  local dirs = {}
  if system.is_dir(base) then
    for name, type_ in vim.fs.dir(base) do
      if type_ == "directory" then
        dirs[#dirs + 1] = name
      end
    end
  end
  table.sort(dirs, function(a, b)
    return a > b
  end)
  for index, name in ipairs(dirs) do
    dirs[index] = vim.fs.joinpath(base, name)
  end
  return dirs
end

--- 只读报告：列出历史备份及其包含的文件
function M.report()
  local root = core.project_root()
  local dirs = M.list(root)
  local lines = {
    "# WPF Assistant 工程备份",
    "",
    ("- 项目根：`%s`"):format(root),
    ("- 备份位置：`%s`（只读复制，不会覆盖既有备份）"):format(system.relpath(root, M.backup_root(root))),
    "",
  }
  if #dirs == 0 then
    lines[#lines + 1] = "还没有备份（`WpfBackup` 创建）"
  end
  for _, dir in ipairs(dirs) do
    -- 备份可能保留 src/ 布局的相对结构，递归列出
    local files = vim.fs.find(function()
      return true
    end, { path = dir, type = "file", limit = 100 })
    for index, file in ipairs(files) do
      files[index] = system.relpath(dir, file):gsub("\\", "/")
    end
    table.sort(files)
    lines[#lines + 1] = ("## %s（%d 个文件）"):format(vim.fs.basename(dir), #files)
    for _, file in ipairs(files) do
      lines[#lines + 1] = ("- %s"):format(file)
    end
    lines[#lines + 1] = ""
  end
  ui.scratch("WpfAssistant://backup", lines)
end

return M
