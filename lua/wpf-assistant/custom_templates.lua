-- WPF Assistant - 用户文本模板（WpfTemplatesOpenCustomDir / WpfTemplatesReload）
-- 目录里放纯文本模板文件（如 window.xaml、class.cs、view_model.cs），
-- 新建 XAML / C# 文件时按 kind 查找并做字面占位符替换：
--   {{CLASS}}/{{NAME}} {{NAMESPACE}} {{FILE_NAME}} {{DATE}} {{YEAR}}（及模板自定义变量）
-- 仅做纯文本替换：模板内容不会被解释/执行，未知占位符原样保留，内置模板始终兜底。

local M = {}

local system = require("wpf-assistant.system")

-- kind → 扩展名白名单（避免把目录里任意文件当模板）
local xaml_extensions = { "xaml", "axaml" }
local kind_extensions = {
  window = xaml_extensions,
  usercontrol = xaml_extensions,
  page = xaml_extensions,
  resource_dictionary = xaml_extensions,
  view = xaml_extensions,
  class = { "cs" },
  view_model = { "cs" },
}

--- 全局自定义模板目录（可在 setup 里用 templates.custom_dir 覆盖）
--- @return string
function M.global_dir()
  return require("wpf-assistant.config").get_value("templates.custom_dir")
    or (vim.fn.stdpath("data") .. "/wpf-assistant/templates")
end

--- 项目内模板目录名（可在 setup 里用 templates.project_dirname 覆盖）
--- @return string
function M.project_dirname()
  return require("wpf-assistant.config").get_value("templates.project_dirname", ".wpf-templates")
end

--- 项目内模板目录（当前项目根）
--- @return string
function M.project_dir(root)
  return vim.fs.joinpath(root or require("wpf-assistant.core").project_root(), M.project_dirname())
end

M._cache = {}

--- 重扫模板目录并返回当前已发现的模板数量（WpfTemplatesReload）
--- 查找在每次渲染时实时进行，新增/删除模板文件无需重载即可生效；
--- reload 主要用于刷新 list/统计并给用户明确反馈
--- @return number
function M.reload()
  M._cache = {}
  return #M.list()
end

--- 当前生效的模板目录列表（存在者优先级：项目内 → 全局）
--- @return string[]
function M.dirs()
  local dirs = {}
  local project_dir = M.project_dir()
  if system.is_dir(project_dir) then
    dirs[#dirs + 1] = project_dir
  end
  local global = M.global_dir()
  if system.is_dir(global) and global ~= project_dir then
    dirs[#dirs + 1] = global
  end
  return dirs
end

local function kind_extensions_for(kind)
  return kind_extensions[kind] or { "txt" }
end

--- 查找 kind 对应的模板文件（项目内优先，同名按字典序取第一个）
--- @param kind string "window"/"usercontrol"/"page"/"resource_dictionary"/"view"/"class"/"view_model"
--- @return string|nil path
function M.find(kind)
  local extensions = kind_extensions_for(kind)
  local lower_kind = kind:lower()
  for _, dir in ipairs(M.dirs()) do
    local matches = {}
    for name, type_ in vim.fs.dir(dir) do
      if type_ == "file" then
        local lower = name:lower()
        local base, ext = lower:match("^(.+)%.(%w+)$")
        if base == lower_kind and vim.tbl_contains(extensions, ext) then
          matches[#matches + 1] = vim.fs.joinpath(dir, name)
        end
      end
    end
    if #matches > 0 then
      table.sort(matches)
      return matches[1]
    end
  end
  return nil
end

--- 全部已发现模板（按 kind 去重，项目内优先）
--- @return { kind: string, path: string }[]
function M.list()
  local found = {}
  for _, dir in ipairs(M.dirs()) do
    for name, type_ in vim.fs.dir(dir) do
      if type_ == "file" then
        local lower = name:lower()
        local base, ext = lower:match("^(.+)%.(%w+)$")
        if base and vim.tbl_contains({ "xaml", "axaml", "cs", "txt" }, ext) then
          if not found[base] then
            found[base] = { kind = base, path = vim.fs.joinpath(dir, name) }
          end
        end
      end
    end
  end
  local entries = {}
  for _, entry in pairs(found) do
    entries[#entries + 1] = entry
  end
  table.sort(entries, function(a, b)
    return a.kind < b.kind
  end)
  return entries
end

--- 字面占位符替换：仅纯文本；未知占位符原样保留；值不经模式解释（用函数替换避免 % 魔法字符）
local function substitute(text, vars)
  return (text:gsub("%{%{%s*(%a[%w_]*)%s*%}%}", function(key)
    local value = vars[key] or vars[key:upper()]
    if value == nil then
      return nil -- 保留原样 {{KEY}}
    end
    return tostring(value)
  end))
end

--- 用 kind 模板渲染内容；找不到用户模板返回 nil（调用方回退内置模板）
--- @param kind string
--- @param class string 类名/文件名
--- @param namespace string
--- @param opts? { extra?: table<string, string> } 额外占位符（如 view_model 的 VIEW_MODEL）
--- @return string|nil content, string|nil used_path
function M.render(kind, class, namespace, opts)
  opts = opts or {}
  local path = M.find(kind)
  if not path or not system.is_file(path) then
    return nil
  end
  local stat = vim.uv.fs_stat(path)
  M._cache[kind] = { path = path, mtime = stat and stat.mtime.sec or 0 }

  local content = table.concat(system.read_lines(path), "\n")
  local vars = {
    CLASS = class,
    NAME = class,
    NAMESPACE = namespace,
    FILE_NAME = (class:gsub("%.[^%.]+$", "")),
    DATE = os.date("%Y-%m-%d"),
    YEAR = os.date("%Y"),
  }
  for key, value in pairs(opts.extra or {}) do
    vars[key] = value
  end
  return substitute(content, vars), path
end

--- 打开自定义模板目录（WpfTemplatesOpenCustomDir）：
--- 项目里有 .wpf-templates 就打开它；否则创建并打开全局目录（空目录会写入占位符说明 README）
--- @return string dir
function M.open_custom_dir()
  local project_dir = M.project_dir()
  local dir
  if system.is_dir(project_dir) then
    dir = project_dir
  else
    dir = M.global_dir()
    if not system.is_dir(dir) then
      pcall(vim.fn.mkdir, dir, "p")
    end
    local readme = vim.fs.joinpath(dir, "README.md")
    if not system.is_file(readme) then
      system.write_file(readme, table.concat({
        "# WPF Assistant 用户文本模板",
        "",
        "纯文本模板，仅做字面占位符替换（模板内容不会被执行）。",
        "内置模板始终可用作兜底：删除对应文件即回退内置。",
        "",
        "## 文件命名（<kind>.<扩展名>）",
        "",
        "- `window.xaml` / `usercontrol.xaml` / `page.xaml` / `resource_dictionary.xaml` / `view.xaml`",
        "- `class.cs`（普通 C# 类）、`view_model.cs`（MVVM ViewModel）",
        "",
        "## 占位符",
        "",
        "- `{{CLASS}}` / `{{NAME}}`：类名（文件名）",
        "- `{{NAMESPACE}}`：按文件位置推断的命名空间",
        "- `{{FILE_NAME}}`：不含扩展名的文件名",
        "- `{{DATE}}` / `{{YEAR}}`：创建日期 / 年份",
        "- 未知占位符（如 `{{FOO}}`）原样保留；项目内 `.wpf-templates/` 优先于本全局目录。",
        "- 修改后运行 `:WpfTemplatesReload` 立即生效。",
        "",
      }, "\n"))
    end
  end
  vim.cmd("edit " .. vim.fn.fnameescape(dir))
  require("wpf-assistant.core").info(("用户模板目录：%s"):format(dir))
  return dir
end

return M
