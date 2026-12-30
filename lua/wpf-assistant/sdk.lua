-- WPF Assistant - SDK 选择（WpfSelectSdk）
-- 列出 dotnet --list-sdks 的结果，把所选版本写入项目根 global.json 的 sdk.version；
-- 保留既有 rollForward / allowPrerelease 与其它顶层字段，不重排不删除；写入用临时文件原子替换。

local M = {}

local core = require("wpf-assistant.core")
local system = require("wpf-assistant.system")
local ui = require("wpf-assistant.ui")

--- @return string global.json 路径
function M.global_json_path(root)
  return vim.fs.joinpath(root or core.project_root(), "global.json")
end

--- 读取并解析 global.json（存在但解析失败返回 nil, error）
--- @return table|nil data, string|nil error
function M.read_global(root)
  local path = M.global_json_path(root)
  if not system.is_file(path) then
    return nil
  end
  local content = table.concat(system.read_lines(path), "\n")
  if vim.trim(content) == "" then
    return nil
  end
  local ok, decoded = pcall(vim.json.decode, content)
  if not ok or type(decoded) ~= "table" then
    return nil, ("global.json 无法解析（%s）"):format(vim.fs.basename(path))
  end
  return decoded
end

--- 当前 global.json 钉住的 SDK 版本
--- @return string|nil
function M.pin_version(root)
  local data = M.read_global(root)
  if type(data) == "table" and type(data.sdk) == "table" and type(data.sdk.version) == "string" then
    return data.sdk.version
  end
  return nil
end

--- 纯函数：在已解码的 global.json 数据上只更新 sdk.version，其它字段一律保留
--- @param data table|nil 已解码的 global.json（nil 视为新建）
--- @param version string
--- @return table
function M.update_global_json(data, version)
  data = type(data) == "table" and vim.deepcopy(data) or {}
  if type(data.sdk) ~= "table" then
    data.sdk = {}
  end
  data.sdk.version = version
  return data
end

--- 把 global.json 写到磁盘：解析失败时不覆盖（非破坏性），成功后返回提示信息
--- @param root string
--- @param version string
--- @return boolean ok, string message
function M.write_pin(root, version)
  local path = M.global_json_path(root)
  local existing, err = M.read_global(root)
  if err then
    return false, err .. "；为避免破坏内容未做修改"
  end
  local data = M.update_global_json(existing, version)
  local ok, encoded = pcall(vim.json.encode, data)
  if not ok or type(encoded) ~= "string" then
    return false, "global.json 序列化失败"
  end
  local written = system.replace_file_staged(path, encoded .. "\n")
  if not written then
    return false, "global.json 写入失败"
  end
  return true, ("已把 SDK 版本 %s 写入 %s（其它字段保留）"):format(version, system.relpath(root, path))
end

--- WpfSelectSdk 交互入口
function M.select()
  local root = core.project_root()
  local dotnet = system.detect_dotnet()
  if not dotnet then
    core.error("未找到 dotnet CLI，无法列出 SDK")
    return
  end
  local sdks = system.list_sdks(dotnet)
  if #sdks == 0 then
    core.error("dotnet --list-sdks 没有返回任何 SDK")
    return
  end
  local current = M.pin_version(root)
  local labels = {}
  for index, sdk in ipairs(sdks) do
    labels[index] = ("%s   [%s]"):format(sdk.version, sdk.path)
  end
  vim.ui.select(labels, {
    prompt = ("选择 SDK 并写入 global.json（当前 %s）："):format(current or "未钉版本"),
  }, function(_, index)
    if not index then
      return
    end
    local version = sdks[index].version
    local path = M.global_json_path(root)
    local existed = system.is_file(path)
    ui.confirm(
      ("把 %s 写入 %s？%s"):format(version, system.relpath(root, path), existed and "（既有字段全部保留）" or "（将新建）"),
      function(yes)
        if not yes then
          return
        end
        local ok, message = M.write_pin(root, version)
        if ok then
          ui.info(message)
        else
          ui.error(message)
        end
      end
    )
  end)
end

return M
