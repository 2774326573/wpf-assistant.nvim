-- Pure planning: inputs come from the CLI, never execute strings from project files.
local M = {}
function M.valid_version(s)
  return type(s) == "string"
    and (s:match("^%d%d?$") or s:match("^%d%d?%.0$") or s:match("^%d%d?%.0%.%d+$") or s:match(
      "^%d%d?%.0%.%d+%-[%w%.%-]+$"
    ))
    and tonumber(s:match("^%d+")) >= 5
end
local function major(s)
  return tonumber((s or ""):match("^(%d+)"))
end
function M.plan(report, opts)
  local p, items, issues = report.project, {}, vim.deepcopy(report.project.issues)
  local function add(kind, value)
    table.insert(items, { kind = kind, value = value, label = kind .. " " .. value })
  end
  local highest, runtimes = 0, {}
  for _, tfm in ipairs(p.targets) do
    local n = tonumber(tfm:match("^net(%d+)%.0"))
    if n and n >= 5 then
      highest = math.max(highest, n)
      if p.wpf or tfm:find("-windows", 1, true) then
        runtimes[n] = true
      end
    end
  end
  local requested = opts.version or p.pin
  if not requested and highest == 0 and (major(report.selected) or 0) < (opts.default_sdk or 10) then
    requested = tostring(opts.default_sdk or 10)
  end
  if not requested and not report.selected then
    requested = tostring(math.max(highest, opts.default_sdk or 10))
  end
  if not requested and highest > (major(report.selected) or 0) then
    requested = tostring(highest)
  end
  if opts.bootstrap and not p.pin and (major(report.selected) or 0) < math.max(highest, opts.default_sdk or 10) then
    requested = tostring(math.max(highest, opts.default_sdk or 10))
  end
  if requested then
    local installed = false
    for _, sdk in ipairs(report.sdks) do
      if sdk == requested or (not requested:match("%.0%.") and major(sdk) == major(requested)) then
        installed = true
      end
    end
    if not M.valid_version(requested) then
      table.insert(issues, "Unsupported SDK: " .. requested)
    elseif not installed and (opts.version or not p.pin or not report.selected) then
      add("SDK", requested)
    elseif not opts.version and not report.selected then
      table.insert(issues, "SDK installed but dotnet --version failed; check global.json and PATH")
    end
  end
  if opts.version then
    return items, {}
  end
  if p.pin and (major(report.selected or p.pin) or 0) < highest then
    table.insert(issues, "global.json selects an SDK older than the project target; review the pin")
  end
  local levels = vim.tbl_keys(runtimes)
  table.sort(levels)
  for _, n in ipairs(levels) do
    if not report.desktop[n] then
      add("DesktopRuntime", tostring(n))
    end
  end
  for _, name in ipairs({ "csharpier", "XamlStyler.Console" }) do
    if not report.tools[name] then
      add("Tool", name)
    end
  end
  for _, name in ipairs({ "netcoredbg", "roslyn-language-server" }) do
    if not report.tools[name] then
      add("Mason", name)
    end
  end
  return items, issues
end
function M.winget(item, arch)
  assert(M.valid_version(item.value))
  local args = {
    "winget",
    "install",
    "--id",
    "Microsoft.DotNet." .. item.kind .. "." .. major(item.value),
    "--exact",
    "--source",
    "winget",
    "--accept-source-agreements",
    "--accept-package-agreements",
    "--disable-interactivity",
  }
  if item.value:match("%.0%.") then
    vim.list_extend(args, { "--version", item.value })
  end
  if arch then
    vim.list_extend(args, { "--architecture", arch })
  end
  return args
end
return M
