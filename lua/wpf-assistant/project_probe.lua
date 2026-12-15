-- Invoked with nvim -u NONE -i NONE -n -l. Never source project Lua or evaluate MSBuild.
local path = vim.fs.normalize(arg[1])
local dir = vim.fn.isdirectory(path) == 1 and path or vim.fs.dirname(path)
local function read(p)
  if not p or vim.fn.getfsize(p) > 2097152 then
    return ""
  end
  local ok, lines = pcall(vim.fn.readfile, p)
  return ok and table.concat(lines, "\n") or ""
end
local function nearest(ext)
  return vim.fs.find(function(name)
    return name:lower():match(ext)
  end, { path = dir, upward = true, type = "file", limit = 1 })[1]
end
local project = path:lower():match("%.csproj$") and path or nearest("%.csproj$")
local solution = path:lower():match("%.slnx?$") and path or nearest("%.slnx?$")
local global = vim.fs.find("global.json", { path = dir, upward = true, type = "file" })[1]
if path:lower():match("%.slnx?$") then
  project = nil
end
local info = { cwd = dir, global = global, targets = {}, issues = {}, project = project, solution = solution }
if global then
  local raw = read(global):gsub("^\239\187\191", "")
  local ok_raw = pcall(vim.json.decode, raw)
  if not ok_raw then
    raw = raw:gsub("//[^\n]*", ""):gsub("/%*.-%*/", ""):gsub(",%s*}", "}")
  end
  local ok, data = pcall(vim.json.decode, raw)
  if ok and type(data) == "table" then
    local sdk = type(data.sdk) == "table" and data.sdk or {}
    info.pin, info.roll = sdk.version, sdk.rollForward
    if type(info.roll) ~= "string" then
      info.roll = nil
    end
    if info.pin ~= nil and (type(info.pin) ~= "string" or not info.pin:match("^%d+%.%d+%.%d+[%w%.%-]*$")) then
      info.pin = nil
      table.insert(info.issues, "Invalid SDK version in global.json")
    end
  else
    table.insert(info.issues, "Cannot parse global.json")
  end
end
local files = {}
if project and not path:lower():match("%.slnx?$") then
  files[1] = project
elseif solution then
  for rel in read(solution):gmatch('"([^"\n]+%.[Cc][Ss][Pp][Rr][Oo][Jj])"') do
    if #files >= 256 then
      table.insert(info.issues, "Solution truncated at 256 projects")
      break
    end
    local file = vim.fs.normalize(vim.fs.joinpath(vim.fs.dirname(solution), (rel:gsub("\\", "/"))))
    if vim.fn.filereadable(file) == 1 then
      table.insert(files, file)
    end
  end
  if #files == 0 then
    table.insert(info.issues, "No readable C# projects in solution")
  end
end
local seen = {}
for _, file in ipairs(files) do
  local xml = read(file):gsub("<!%-%-.-%-%->", ""):lower()
  if xml:find("<targetframeworks?%s+condition") then
    table.insert(info.issues, "Conditional target requires MSBuild: " .. vim.fs.basename(file))
  end
  local targets = xml:match("<targetframeworks?%s*>([^<]+)</targetframeworks?>")
  if not targets then
    local props = vim.fs.find("Directory.Build.props", { path = vim.fs.dirname(file), upward = true })[1]
    targets = read(props):lower():match("<targetframeworks?%s*>([^<]+)</targetframeworks?>")
  end
  if not targets or targets:find("$", 1, true) then
    table.insert(info.issues, "Check inherited/legacy target: " .. vim.fs.basename(file))
  else
    for tfm in targets:gmatch("[^;%s]+") do
      if not seen[tfm] then
        seen[tfm] = true
        table.insert(info.targets, tfm)
        if tfm:match("^net4%d") then
          table.insert(info.issues, ".NET Framework targeting pack required: " .. tfm)
        end
      end
    end
  end
  if xml:match("<usewpf>%s*true") or xml:find("windowsdesktop", 1, true) then
    info.wpf = true
  end
end
info.found = project ~= nil or solution ~= nil or global ~= nil
io.stdout:write(vim.json.encode(info))
