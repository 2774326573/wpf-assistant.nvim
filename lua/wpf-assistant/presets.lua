-- WPF Assistant - 构建预设与运行配置
-- 每个项目的命名构建预设（WpfBuildPreset）与运行配置（WpfProfiles）：
-- 持久化在历史状态文件（history.get_pref/set_pref，按项目根分组），可创建/选择/删除；
-- 应用时经 build_manager 组装 argv 数组直接交给 jobstart（无 shell），支持额外参数与环境变量。

local M = {}

local core = require("wpf-assistant.core")
local history = require("wpf-assistant.history")
local system = require("wpf-assistant.system")
local ui = require("wpf-assistant.ui")

local PRESET_KEY = "build_presets"
local PROFILE_KEY = "run_profiles"
local ACTIVE_PRESET_KEY = "active_build_preset"
local ACTIVE_PROFILE_KEY = "active_run_profile"

--- 名称合法性（用作状态键与展示，不允许路径分隔符）
--- @return string|nil valid, string|nil message
function M.valid_name(name)
  if type(name) ~= "string" then
    return nil, "名称不能为空"
  end
  name = vim.trim(name)
  if name == "" then
    return nil, "名称不能为空"
  end
  if #name > 64 then
    return nil, "名称过长（最多 64 字符）"
  end
  if name:match("[/\\]") then
    return nil, "名称不能包含路径分隔符"
  end
  return name
end

--- 把 "KEY=VALUE;KEY2=V2" 解析成环境变量表（空串/无等号条目忽略；重复键后者生效）
--- @param text string|nil
--- @return table<string, string>
function M.parse_env(text)
  local env = {}
  if type(text) ~= "string" or vim.trim(text) == "" then
    return env
  end
  for _, pair in ipairs(vim.split(text, ";", { plain = true })) do
    local key, value = pair:match("^%s*([^=;%s]+)%s*=%s*(.-)%s*$")
    if key and key ~= "" then
      env[key] = value or ""
    end
  end
  return env
end

--- 把一行参数拆成 argv 片段：空白分隔；双引号可出现在参数任意位置（引号内空白并入当前参数，
--- `""` 保留为空参数，未闭合引号取到行尾）；反斜杠不转义，Windows 路径原样保留。
--- 例：`-p:X="a b" "" "C:\Program Files\app.exe"` → {"-p:X=a b", "", "C:\Program Files\app.exe"}
--- @param text string|nil
--- @return string[]
function M.split_args(text)
  local args = {}
  if type(text) ~= "string" or vim.trim(text) == "" then
    return args
  end
  local buf, started = {}, false
  local function flush()
    if started then
      args[#args + 1] = table.concat(buf)
    end
    buf, started = {}, false
  end
  local i, n = 1, #text
  while i <= n do
    local ch = text:sub(i, i)
    if ch == '"' then
      started = true
      local closing = text:find('"', i + 1, true)
      if closing then
        buf[#buf + 1] = text:sub(i + 1, closing - 1)
        i = closing + 1
      else
        buf[#buf + 1] = text:sub(i + 1)
        i = n + 1
      end
    elseif ch:match("%s") then
      flush()
      i = i + 1
    else
      started = true
      buf[#buf + 1] = ch
      i = i + 1
    end
  end
  flush()
  return args
end

--- split_args 的逆操作：含空白或空串的参数重新用双引号包裹，保证表单编辑往返无损
--- （限制：参数自身含双引号字符无法表示，会被原样带出）
--- @param args string[]|nil
--- @return string
function M.encode_args(args)
  local parts = {}
  for _, arg in ipairs(args or {}) do
    if type(arg) ~= "string" then
      arg = tostring(arg)
    end
    if arg:find("%s") or arg == "" then
      parts[#parts + 1] = '"' .. arg .. '"'
    else
      parts[#parts + 1] = arg
    end
  end
  return table.concat(parts, " ")
end

--- 环境变量表规范化：字符串按 "KEY=VALUE;…" 解析；表只保留字符串键值对
local function normalize_env(env)
  if type(env) == "string" then
    return M.parse_env(env)
  end
  local result = {}
  if type(env) == "table" then
    for key, value in pairs(env) do
      if type(key) == "string" and key ~= "" and type(value) == "string" then
        result[key] = value
      end
    end
  end
  return result
end

--- 参数字段规范化：字符串按引号规则拆分，数组原样保留（过滤非字符串，保留空参数）
local function normalize_args(value)
  if type(value) == "table" then
    local args = {}
    for _, item in ipairs(value) do
      if type(item) == "string" then
        args[#args + 1] = item
      end
    end
    return args
  end
  return M.split_args(type(value) == "string" and value or nil)
end

--- 预设字段规范化（容忍旧/脏数据）
--- @return table
function M.normalize_preset(preset)
  preset = type(preset) == "table" and preset or {}
  return {
    configuration = type(preset.configuration) == "string" and vim.trim(preset.configuration) ~= ""
      and vim.trim(preset.configuration) or nil,
    target_kind = (preset.target_kind == "project" or preset.target_kind == "solution") and preset.target_kind or nil,
    args = normalize_args(preset.args),
    env = normalize_env(preset.env),
  }
end

--- @return table
function M.normalize_profile(profile)
  profile = type(profile) == "table" and profile or {}
  return {
    configuration = type(profile.configuration) == "string" and vim.trim(profile.configuration) ~= ""
      and vim.trim(profile.configuration) or nil,
    args = normalize_args(profile.args),
    env = normalize_env(profile.env),
  }
end

-- ==================== 存取 ====================

local function get_map(key_name)
  local value = history.get_pref(core.project_root(), key_name)
  return type(value) == "table" and value or {}
end

local function set_map(key_name, map)
  history.set_pref(core.project_root(), key_name, map)
end

local function sorted_names(map)
  local names = {}
  for name in pairs(map) do
    if type(map[name]) == "table" then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

--- @return string[]
function M.list_presets()
  return sorted_names(get_map(PRESET_KEY))
end

--- @return string[]
function M.list_profiles()
  return sorted_names(get_map(PROFILE_KEY))
end

--- @return table|nil
function M.get_preset(name)
  return get_map(PRESET_KEY)[name]
end

--- @return table|nil
function M.get_profile(name)
  return get_map(PROFILE_KEY)[name]
end

--- 创建/覆盖预设（规范化后写回）
--- @return string|nil name, string|nil message
function M.save_preset(name, preset)
  local valid, message = M.valid_name(name)
  if not valid then
    return nil, message
  end
  local map = get_map(PRESET_KEY)
  map[valid] = M.normalize_preset(preset)
  set_map(PRESET_KEY, map)
  return valid
end

--- @return string|nil name, string|nil message
function M.save_profile(name, profile)
  local valid, message = M.valid_name(name)
  if not valid then
    return nil, message
  end
  local map = get_map(PROFILE_KEY)
  map[valid] = M.normalize_profile(profile)
  set_map(PROFILE_KEY, map)
  return valid
end

--- @return boolean
function M.delete_preset(name)
  local map = get_map(PRESET_KEY)
  if map[name] == nil then
    return false
  end
  map[name] = nil
  set_map(PRESET_KEY, map)
  if M.active_preset() == name then
    set_map(ACTIVE_PRESET_KEY, vim.NIL)
  end
  return true
end

--- @return boolean
function M.delete_profile(name)
  local map = get_map(PROFILE_KEY)
  if map[name] == nil then
    return false
  end
  map[name] = nil
  set_map(PROFILE_KEY, map)
  if M.active_profile() == name then
    set_map(ACTIVE_PROFILE_KEY, vim.NIL)
  end
  return true
end

--- @return string|nil
function M.active_preset()
  local value = history.get_pref(core.project_root(), ACTIVE_PRESET_KEY)
  return type(value) == "string" and value or nil
end

--- @return string|nil
function M.active_profile()
  local value = history.get_pref(core.project_root(), ACTIVE_PROFILE_KEY)
  return type(value) == "string" and value or nil
end

--- @return string|nil name
function M.set_active_preset(name)
  if name and not get_map(PRESET_KEY)[name] then
    return nil
  end
  history.set_pref(core.project_root(), ACTIVE_PRESET_KEY, name or vim.NIL)
  return name
end

--- @return string|nil name
function M.set_active_profile(name)
  if name and not get_map(PROFILE_KEY)[name] then
    return nil
  end
  history.set_pref(core.project_root(), ACTIVE_PROFILE_KEY, name or vim.NIL)
  return name
end

-- ==================== 应用到构建 / 运行 ====================

--- 用指定（或活动）预设构建：经 build_manager.build 走 jobstart argv，无 shell
--- @param name? string 缺省用活动预设
--- @param opts? { silent_missing?: boolean }
--- @return boolean handled
function M.apply_build(name, opts)
  opts = opts or {}
  name = name or M.active_preset()
  if not name or not M.get_preset(name) then
    if not opts.silent_missing then
      ui.info("该项目还没有构建预设，可在设置里新建（WpfBuildPreset）")
    end
    return false
  end
  local preset = M.normalize_preset(M.get_preset(name))
  local launched = require("wpf-assistant.build_manager").build(preset.configuration, {
    target_kind = preset.target_kind,
    extra_args = preset.args,
    env = preset.env,
  })
  if not launched then
    return false
  end
  M.set_active_preset(name)
  return true
end

--- 用指定（或活动）运行配置启动：经 build_manager.run 直通参数与环境变量
--- @param name? string 缺省用活动配置
--- @param opts? { silent_missing?: boolean }
--- @return boolean handled
function M.apply_run(name, opts)
  opts = opts or {}
  name = name or M.active_profile()
  if not name or not M.get_profile(name) then
    if not opts.silent_missing then
      ui.info("该项目还没有运行配置，可在设置里新建（WpfProfiles）")
    end
    return false
  end
  local profile = M.normalize_profile(M.get_profile(name))
  local launched = require("wpf-assistant.build_manager").run({
    configuration = profile.configuration,
    args = profile.args,
    env = profile.env,
  })
  if not launched then
    return false
  end
  M.set_active_profile(name)
  return true
end

-- ==================== 标签 / 补全 ====================

local function preset_label(name, preset)
  local bits = { name }
  bits[#bits + 1] = preset.configuration or "默认配置"
  bits[#bits + 1] = preset.target_kind or "跟随当前目标"
  if #preset.args > 0 then
    bits[#bits + 1] = core.format_command(preset.args)
  else
    bits[#bits + 1] = "无附加参数"
  end
  if next(preset.env) then
    bits[#bits + 1] = "env×" .. vim.tbl_count(preset.env)
  end
  return table.concat(bits, "  ·  ")
end

local function profile_label(name, profile)
  local bits = { name }
  bits[#bits + 1] = profile.configuration or "默认配置"
  if #profile.args > 0 then
    bits[#bits + 1] = "参数 " .. core.format_command(profile.args)
  else
    bits[#bits + 1] = "无参数"
  end
  if next(profile.env) then
    bits[#bits + 1] = "env×" .. vim.tbl_count(profile.env)
  end
  return table.concat(bits, "  ·  ")
end

--- 命令行补全：列出当前项目已保存的名称
--- @param kind "presets"|"profiles"
--- @param arg_lead string
--- @return string[]
function M.complete(kind, arg_lead)
  local ok, names = pcall(function()
    return kind == "profiles" and M.list_profiles() or M.list_presets()
  end)
  if not ok or type(names) ~= "table" then
    return {}
  end
  local matches = {}
  for _, name in ipairs(names) do
    if vim.startswith(name, arg_lead or "") then
      matches[#matches + 1] = name
    end
  end
  return matches
end

-- ==================== 交互 ====================

--- 构建预设输入表单（新建与编辑共用）
--- @param name? string 编辑时的初始名
--- @param preset? table 编辑时的初始值
local function preset_form(name, preset)
  preset = M.normalize_preset(preset or {})
  ui.input("预设名称", name or "release-x64", function(valid_name)
    ui.input_optional("构建配置（留空跟随当前）", preset.configuration or "Debug", function(configuration)
      if configuration == nil then
        return
      end
      vim.ui.select({ "跟随当前设置", "solution", "project" }, {
        prompt = "构建目标：",
      }, function(kind_choice)
        if not kind_choice then
          return
        end
        ui.input_optional("附加构建参数（如 -p:Platform=x64；支持 \"带空格 参数\"）", M.encode_args(preset.args), function(args_text)
          if args_text == nil then
            return
          end
          local env_pairs = {}
          for key, value in pairs(preset.env) do
            env_pairs[#env_pairs + 1] = key .. "=" .. value
          end
          table.sort(env_pairs)
          ui.input_optional("环境变量 KEY=VALUE（分号分隔，可留空）", table.concat(env_pairs, ";"), function(env_text)
            if env_text == nil then
              return
            end
            local saved, message = M.save_preset(valid_name, {
              configuration = configuration ~= "" and configuration or nil,
              target_kind = kind_choice ~= "跟随当前设置" and kind_choice or nil,
              args = M.split_args(args_text),
              env = M.parse_env(env_text),
            })
            if saved then
              M.set_active_preset(saved)
              ui.info(("构建预设已保存并设为活动：%s"):format(saved))
            else
              ui.error("预设保存失败：" .. tostring(message))
            end
          end)
        end)
      end)
    end)
  end)
end

--- 运行配置输入表单
--- @param name? string
--- @param profile? table
local function profile_form(name, profile)
  profile = M.normalize_profile(profile or {})
  ui.input("配置名称", name or "default", function(valid_name)
    ui.input_optional("构建配置（留空跟随当前）", profile.configuration or "Debug", function(configuration)
      if configuration == nil then
        return
      end
      ui.input_optional("程序参数（如 --input a.txt；支持 \"带空格 参数\"）", M.encode_args(profile.args), function(args_text)
        if args_text == nil then
          return
        end
        local env_pairs = {}
        for key, value in pairs(profile.env) do
          env_pairs[#env_pairs + 1] = key .. "=" .. value
        end
        table.sort(env_pairs)
        ui.input_optional("环境变量 KEY=VALUE（分号分隔，可留空）", table.concat(env_pairs, ";"), function(env_text)
          if env_text == nil then
            return
          end
          local saved, message = M.save_profile(valid_name, {
            configuration = configuration ~= "" and configuration or nil,
            args = M.split_args(args_text),
            env = M.parse_env(env_text),
          })
          if saved then
            M.set_active_profile(saved)
            ui.info(("运行配置已保存并设为活动：%s"):format(saved))
          else
            ui.error("运行配置保存失败：" .. tostring(message))
          end
        end)
      end)
    end)
  end)
end

local function pick_name(prompt, names, callback)
  vim.ui.select(names, { prompt = prompt }, function(choice)
    if choice and callback then
      callback(choice)
    end
  end)
end

--- 构建预设菜单（WpfBuildPreset 无参数时）
function M.menu()
  local names = M.list_presets()
  local active = M.active_preset()
  local actions = {
    { "用预设构建（先选一个）", function()
      if #names == 0 then
        preset_form(nil, nil)
        return
      end
      pick_name(("选择要应用的构建预设（活动 %s）："):format(active or "无"), names, function(name)
        M.apply_build(name)
      end)
    end },
    { "新建预设…", function()
      preset_form(nil, nil)
    end },
    { "编辑预设…", function()
      if #names == 0 then
        ui.info("该项目还没有构建预设")
        return
      end
      pick_name("选择要编辑的预设：", names, function(name)
        preset_form(name, M.get_preset(name))
      end)
    end },
    { "设为活动预设", function()
      if #names == 0 then
        ui.info("该项目还没有构建预设")
        return
      end
      pick_name(("设为活动（当前 %s）："):format(active or "无"), names, function(name)
        if M.set_active_preset(name) then
          ui.info(("活动构建预设：%s"):format(name))
        end
      end)
    end },
    { "删除预设…", function()
      if #names == 0 then
        ui.info("该项目还没有构建预设")
        return
      end
      pick_name("选择要删除的预设：", names, function(name)
        ui.confirm(("删除构建预设「%s」？"):format(name), function(yes)
          if yes and M.delete_preset(name) then
            ui.info(("已删除构建预设：%s"):format(name))
          end
        end)
      end)
    end },
  }
  local labels = {}
  for _, action in ipairs(actions) do
    labels[#labels + 1] = action[1]
  end
  vim.ui.select(labels, { prompt = "构建预设（WpfBuildPreset）：" }, function(_, index)
    if index then
      require("wpf-assistant.async").wrap(actions[index][2])()
    end
  end)
end

--- 运行配置菜单（WpfProfiles 无参数时）
function M.profiles_menu()
  local names = M.list_profiles()
  local active = M.active_profile()
  local actions = {
    { "用配置运行（先选一个）", function()
      if #names == 0 then
        profile_form(nil, nil)
        return
      end
      pick_name(("选择要应用的运行配置（活动 %s）："):format(active or "无"), names, function(name)
        M.apply_run(name)
      end)
    end },
    { "新建运行配置…", function()
      profile_form(nil, nil)
    end },
    { "编辑运行配置…", function()
      if #names == 0 then
        ui.info("该项目还没有运行配置")
        return
      end
      pick_name("选择要编辑的运行配置：", names, function(name)
        profile_form(name, M.get_profile(name))
      end)
    end },
    { "设为活动运行配置", function()
      if #names == 0 then
        ui.info("该项目还没有运行配置")
        return
      end
      pick_name(("设为活动（当前 %s）："):format(active or "无"), names, function(name)
        if M.set_active_profile(name) then
          ui.info(("活动运行配置：%s"):format(name))
        end
      end)
    end },
    { "删除运行配置…", function()
      if #names == 0 then
        ui.info("该项目还没有运行配置")
        return
      end
      pick_name("选择要删除的运行配置：", names, function(name)
        ui.confirm(("删除运行配置「%s」？"):format(name), function(yes)
          if yes and M.delete_profile(name) then
            ui.info(("已删除运行配置：%s"):format(name))
          end
        end)
      end)
    end },
  }
  local labels = {}
  for _, action in ipairs(actions) do
    labels[#labels + 1] = action[1]
  end
  vim.ui.select(labels, { prompt = "运行配置（WpfProfiles）：" }, function(_, index)
    if index then
      require("wpf-assistant.async").wrap(actions[index][2])()
    end
  end)
end

--- 供测试 / 设置菜单概览
--- @return { name: string, label: string }[]
function M.preset_entries()
  local entries = {}
  for _, name in ipairs(M.list_presets()) do
    entries[#entries + 1] = { name = name, label = preset_label(name, M.normalize_preset(M.get_preset(name))) }
  end
  return entries
end

--- @return { name: string, label: string }[]
function M.profile_entries()
  local entries = {}
  for _, name in ipairs(M.list_profiles()) do
    entries[#entries + 1] = { name = name, label = profile_label(name, M.normalize_profile(M.get_profile(name))) }
  end
  return entries
end

return M
