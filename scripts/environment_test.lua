-- nvim -u NONE -i NONE -n -l scripts/environment_test.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
vim.opt.rtp:prepend(root)
local plan = require("wpf-assistant.env_plan")
local env = require("wpf-assistant.environment")
local tmp = vim.fn.tempname()
local function test()
  vim.fn.mkdir(tmp, "p")
  local file = tmp .. "/demo.csproj"
  vim.fn.writefile(
    { "<Project><TargetFrameworks>net8.0-windows;net10.0-windows</TargetFrameworks><UseWPF>true</UseWPF></Project>" },
    file
  )
  vim.fn.writefile({ "{ // sdk", '"sdk":{"version":"8.0.401","rollForward":"disable",},}' }, tmp .. "/global.json")
  local function probe(opts)
    local finished, ok, message, snapshot = false
    opts.path = file
    opts.done = function(s, msg, r)
      ok, message, snapshot, finished = s, msg, r, true
    end
    assert(env.start(opts))
    assert(not finished, "caller blocked")
    assert(
      vim.wait(15000, function()
        return finished
      end, 10),
      env.status()
    )
    return ok, message, snapshot
  end
  vim.env.NVIM_OFFLINE = "1"
  local ok, msg, r = probe({ install = true })
  assert(not ok and msg:find("已跳过安装"), msg)
  assert(r.project.pin == "8.0.401" and r.project.roll == "disable", msg)
  assert(r.project.wpf and #r.project.targets == 2, msg)
  assert(r.project.targets[2] == "net10.0-windows")
  assert(not plan.valid_version("8 --force") and not plan.valid_version("8.0.1;cmd"))
  assert(plan.valid_version("8.0.401") and plan.valid_version("10"))
  r.sdks = {}
  r.selected = nil
  r.desktop = {}
  r.tools = {}
  local items, issues = plan.plan(r, {})
  assert(items[1].value == "8.0.401" and #issues == 1)
  local args = plan.winget(items[1], "x64")
  assert(vim.tbl_contains(args, "Microsoft.DotNet.SDK.8") and vim.tbl_contains(args, "8.0.401"))
  r.project.pin = nil
  r.sdks = { "8.0.401" }
  r.selected = "8.0.401"
  r.desktop = { [8] = true }
  items = plan.plan(r, {})
  assert(items[1].value == "10" and items[2].value == "10")
  r.sdks = { "10.0.401" }
  r.selected = "10.0.401"
  r.desktop[10] = true
  r.tools = { csharpier = true, ["XamlStyler.Console"] = true, netcoredbg = true, ["roslyn-language-server"] = true }
  assert(#plan.plan(r, {}) == 0)
  r.project.pin = "10.0.100"
  r.project.roll = "latestFeature"
  assert(#plan.plan(r, {}) == 0, "honor SDK resolution by dotnet")
  assert(#plan.plan(r, { version = "9" }) == 1)
  local cancelled = false
  assert(env.start({
    path = file,
    done = function(success)
      cancelled = not success
    end,
  }))
  assert(env.status():match("PID %d+"))
  assert(env.stop())
  assert(vim.wait(5000, function()
    return cancelled
  end, 10))
  assert(not env.stop())
  -- Never start a real installer. Simulate a runtime-only machine and re-probe.
  if vim.fn.has("win32") == 1 then
    local original, exe, pid = vim.fn.jobstart, vim.fn.exepath, vim.fn.jobpid
    local sdk, desktop, tools, installed = false, false, {}, {}
    vim.fn.exepath = function(name)
      if name == "winget" or name == "dotnet" or tools[name] then
        return name
      end
      return ""
    end
    package.loaded["lazy.core.config"] = { plugins = { ["mason.nvim"] = { dir = tmp } } }
    local id = 1000
    vim.fn.jobpid = function(job)
      return job
    end
    vim.fn.jobstart = function(argv, opts)
      id = id + 1
      local output = ""
      local cmd = argv[1]
      if cmd == vim.v.progpath then
        if argv[9]:match("project_probe") then
          output = vim.json.encode({ cwd = tmp, targets = { "net8.0-windows" }, wpf = true, issues = {}, found = true })
        else
          tools[argv[11]] = true
          table.insert(installed, argv[11])
        end
      elseif cmd == "winget" then
        if argv[4]:match("DesktopRuntime") then
          desktop = true
        else
          sdk = true
        end
        table.insert(installed, argv[4])
      elseif cmd == "netcoredbg" or cmd == "csharpier" then
        assert(argv[2] == "--version")
      elseif cmd == "dotnet" then
        if argv[2] == "--list-sdks" and sdk then
          output = "10.0.401 [test]"
        end
        if argv[2] == "--version" and sdk then
          output = "10.0.401"
        end
        if argv[2] == "--list-runtimes" and desktop then
          output = "Microsoft.WindowsDesktop.App 8.0.31 [test]"
        end
        if argv[2] == "tool" then
          tools[argv[5] == "csharpier" and "csharpier" or "xstyler"] = true
          table.insert(installed, argv[5])
        end
      else
        error("unexpected command: " .. vim.inspect(argv))
      end
      opts.on_stdout(id, { output })
      opts.on_exit(id, 0)
      return id
    end
    vim.env.NVIM_OFFLINE = "0"
    local success, detail = probe({ install = true })
    assert(success and #installed == 6, detail .. vim.inspect(installed))
    assert(probe({ install = true }) and #installed == 6, "repeat setup")
    local before = #installed
    tools["roslyn-language-server"] = nil
    local start = vim.fn.jobstart
    vim.fn.jobstart = function(argv, opts)
      if argv[11] == "roslyn-language-server" then
        return -1
      end
      return start(argv, opts)
    end
    local failed, why = probe({ install = true })
    assert(not failed and why:find("exit %-1"), why)
    vim.fn.jobstart = start
    local repaired, report = probe({ install = true, repair = true })
    assert(repaired and #installed == before + 1, report)
    vim.fn.jobstart, vim.fn.exepath, vim.fn.jobpid = original, exe, pid
  end
end
local ok, err = xpcall(test, debug.traceback)
vim.fn.delete(tmp, "rf")
assert(ok, err)
print("WPF environment checks passed")
