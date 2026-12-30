-- nvim --headless -u NONE -i NONE -n -l scripts/phase1_settings_test.lua
-- Phase 1（Qt parity）回归：WpfSettings / WpfWizard / WpfBuildPreset / WpfProfiles / WpfSelectSdk / WpfBackup
-- 全部走内存桩（不真正执行 dotnet / shell），断言 argv 数组与 env 直通。
local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
vim.opt.rtp:prepend(plugin_root)

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/state", "p")
vim.env.XDG_STATE_HOME = tmp .. "/state"

-- 假 dotnet：config.setup 后 system.detect_dotnet() 返回它（含路径分隔符时按存在性判断）
local fake_dotnet = tmp .. "/fakedotnet"
vim.fn.writefile({}, fake_dotnet)
local config = require("wpf-assistant.config")
config.setup({ dotnet = { exe = fake_dotnet } })

-- 测试工程：DemoApp.csproj（WPF, net9.0-windows）+ proj.sln + bin 产物
local proj = tmp .. "/proj"
vim.fn.mkdir(proj, "p")
vim.fn.writefile({
  '<Project Sdk="Microsoft.NET.Sdk">',
  "  <PropertyGroup>",
  "    <TargetFramework>net9.0-windows</TargetFramework>",
  "    <UseWPF>true</UseWPF>",
  "  </PropertyGroup>",
  "</Project>",
}, proj .. "/DemoApp.csproj")
vim.fn.writefile({ "Microsoft Visual Studio Solution File" }, proj .. "/proj.sln")

local core = require("wpf-assistant.core")
core.set_project_root(proj)

local presets = require("wpf-assistant.presets")
local system = require("wpf-assistant.system")

local function run_tests()
  -- 1. 参数/环境变量解析（无 shell：全部拆成 argv 数组）
  assert(vim.deep_equal(presets.split_args('-p:X=1 "two  words" trailing'), { "-p:X=1", "two  words", "trailing" }),
    "split_args 引号保留失败")
  assert(vim.deep_equal(presets.split_args("   "), {}), "split_args 空串应为空表")
  assert(vim.deep_equal(presets.split_args('-p:X="a b"'), { "-p:X=a b" }), "引号内空白应并入同一参数: " .. vim.inspect(presets.split_args('-p:X="a b"')))
  assert(vim.deep_equal(presets.split_args('--x "" y'), { "--x", "", "y" }), "空参数应保留")
  assert(vim.deep_equal(presets.split_args('"C:\\Program Files\\app.exe" -v'), { "C:\\Program Files\\app.exe", "-v" }),
    "Windows 带空格路径应整体成为一个参数")
  local saved_args = { "-p:X=a b", "", "C:\\Program Files\\app.exe" }
  local roundtrip = presets.split_args(presets.encode_args(saved_args))
  assert(vim.deep_equal(roundtrip, saved_args), "argv 引号往返应无损: " .. vim.inspect(roundtrip))
  local env = presets.parse_env("A=1; B =2;=x;C;D=")
  assert(env.A == "1" and env.B == "2" and env.D == "", "parse_env 解析错误: " .. vim.inspect(env))
  assert(env.C == nil and env.x == nil, "parse_env 应跳过无键/无等号条目")

  -- 2. 预设 CRUD + 规范化 + 名称校验
  assert(presets.save_preset("../bad", {}) == nil, "含路径分隔符的名称应被拒绝")
  assert(presets.save_preset("release-x64", {
    configuration = "Release", target_kind = "solution", args = "-p:Platform=x64", env = "A=1;B=2",
  }) == "release-x64")
  local preset = presets.get_preset("release-x64")
  assert(preset.configuration == "Release" and preset.target_kind == "solution")
  assert(vim.deep_equal(preset.args, { "-p:Platform=x64" }) and preset.env.A == "1" and preset.env.B == "2")
  assert(presets.active_preset() == nil, "仅保存不应自动设活动")
  assert(presets.set_active_preset("release-x64") == "release-x64", "set_active_preset 应返回名称")
  assert(presets.active_preset() == "release-x64", "set_active_preset 后应为活动")
  assert(presets.set_active_preset("ghost") == nil, "不存在的预设不能设为活动")
  presets.save_preset("quick", { args = "a" })
  assert(vim.tbl_contains(presets.list_presets(), "quick"))
  presets.delete_preset("quick")
  assert(presets.get_preset("quick") == nil and not vim.tbl_contains(presets.list_presets(), "quick"))
  assert(presets.save_preset("", {}) == nil, "空名称应被拒绝")

  -- 3. 运行配置 CRUD
  assert(presets.save_profile("default", { args = "--input a.txt --flag", env = "Z=9" }) == "default")
  local profile = presets.get_profile("default")
  assert(vim.deep_equal(profile.args, { "--input", "a.txt", "--flag" }) and profile.env.Z == "9")
  assert(presets.active_profile() == nil, "仅保存不应自动设活动")
  assert(presets.set_active_profile("default") == "default", "set_active_profile 应返回名称")
  assert(presets.active_profile() == "default", "set_active_profile 后应为活动")
  assert(vim.deep_equal(presets.complete("profiles", "def"), { "default" }), "补全应返回已存名称")

  -- 4. 预设 → build_manager：argv 数组、无 shell、extra_args/env 直通
  local captured
  local orig_rit = core.run_in_terminal
  core.run_in_terminal = function(args, title, root_, opts)
    captured = { args = args, title = title, root = root_, opts = opts }
    return 1
  end
  assert(presets.apply_build("nope", { silent_missing = true }) == false, "不存在的预设应返回 false")
  assert(presets.apply_build("release-x64") == true, "apply_build 应经 build_manager")
  core.run_in_terminal = orig_rit
  assert(captured, "run_in_terminal 未被调用")
  local argv = captured.args
  assert(vim.islist(argv) and argv[1] == fake_dotnet and argv[2] == "build", "应为 argv 数组且不经过 shell: " .. vim.inspect(argv))
  assert(argv[3]:lower():match("%.sln$"), "target_kind=solution 应选中 .sln")
  assert(argv[4] == "-c" and argv[5] == "Release", "预设配置应写入 -c Release")
  assert(argv[6] == "-p:Platform=x64", "附加参数应原样追加")
  assert(captured.opts.env and captured.opts.env.A == "1" and captured.opts.env.B == "2", "环境变量应直通 jobstart")
  assert(captured.opts.kind == "build" and captured.opts.configuration == "Release")

  -- 5. 运行配置 → build_manager.launch_program → run_output.start：参数追加 + env 直通
  local fake_exe = vim.fs.joinpath(proj, "bin", "Debug", "net9.0-windows", "DemoApp.exe")
  vim.fn.mkdir(vim.fs.dirname(fake_exe), "p")
  vim.fn.writefile({ "MZ" }, fake_exe)
  local run_output = require("wpf-assistant.run_output")
  local run_captured
  local orig_start = run_output.start
  run_output.start = function(argv2, cwd, gui, env_extra)
    run_captured = { argv = argv2, cwd = cwd, gui = gui, env = env_extra }
  end
  assert(presets.apply_run("nope", { silent_missing = true }) == false, "不存在的运行配置应返回 false")
  assert(presets.apply_run("default") == true, "apply_run 应经 build_manager.run")
  run_output.start = orig_start
  assert(run_captured, "run_output.start 未被调用")
  assert(run_captured.argv[1] == fake_exe, "已有产物时应直接启动 exe")
  assert(run_captured.argv[2] == "--input" and run_captured.argv[3] == "a.txt" and run_captured.argv[4] == "--flag",
    "程序参数应追加到 argv: " .. vim.inspect(run_captured.argv))
  assert(run_captured.env and run_captured.env.Z == "9", "环境变量应传给 run_output.start")
  assert(run_captured.cwd == vim.fs.dirname(fake_exe))

  -- 6. WpfSelectSdk：global.json 只改 sdk.version，其余字段全保留；解析失败不覆盖
  local sdk = require("wpf-assistant.sdk")
  local data = { sdk = { version = "8.0.100", rollForward = "latestFeature" }, custom = { keep = true } }
  local updated = sdk.update_global_json(data, "10.0.100")
  assert(updated.sdk.version == "10.0.100" and updated.sdk.rollForward == "latestFeature" and updated.custom.keep == true,
    "update_global_json 应保留其它字段")
  assert(data.sdk.version == "8.0.100", "不得修改传入的表（deepcopy）")
  assert(sdk.update_global_json(nil, "9.0.100").sdk.version == "9.0.100", "无 global.json 时应新建 sdk 段")

  local global_path = sdk.global_json_path(proj)
  vim.fn.writefile({ '{"sdk":{"version":"8.0.100","rollForward":"latestFeature"},"custom":42}' }, global_path)
  assert(sdk.pin_version(proj) == "8.0.100", "pin_version 应读取现有钉版")
  local ok_pin, pin_msg = sdk.write_pin(proj, "10.0.200")
  assert(ok_pin, pin_msg)
  local decoded = vim.json.decode(table.concat(vim.fn.readfile(global_path), "\n"))
  assert(decoded.sdk.version == "10.0.200" and decoded.sdk.rollForward == "latestFeature" and decoded.custom == 42,
    "write_pin 破坏了既有字段: " .. vim.inspect(decoded))
  vim.fn.writefile({ "{ not json" }, global_path)
  assert(sdk.write_pin(proj, "11.0.0") == false, "global.json 解析失败时不得覆盖")

  -- 7. WpfBackup：时间戳唯一目录、内容正确、只增不改；全失败按失败处理
  local backup = require("wpf-assistant.backup")
  vim.fn.mkdir(proj .. "/obj", "p")
  vim.fn.writefile({ "<Project></Project>" }, proj .. "/obj/skip_me.csproj")
  local d1 = backup.create(proj, { quiet = true })
  assert(d1 and vim.fs.basename(d1):match("^%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d$"), "备份目录应为时间戳: " .. tostring(d1))
  local copied = {}
  for name, type_ in vim.fs.dir(d1) do
    copied[name] = type_
  end
  assert(copied["DemoApp.csproj"] == "file" and copied["proj.sln"] == "file" and copied["global.json"] == "file",
    "应复制 csproj/sln/global.json: " .. vim.inspect(copied))
  assert(copied["obj"] == nil and copied[".wpf-backup"] == nil, "不应包含 obj 与备份目录本身")
  assert(vim.fn.filereadable(vim.fs.joinpath(d1, "skip_me.csproj")) == 0, "obj 里的 csproj 不应被备份")
  -- 源文件未被改动/移动
  assert(vim.fn.filereadable(proj .. "/DemoApp.csproj") == 1 and vim.fn.filereadable(proj .. "/proj.sln") == 1)
  -- 同一秒再次备份：目录名必须唯一，不得覆盖第一个
  local d2 = backup.create(proj, { quiet = true })
  assert(d2 and d2 ~= d1, "重复备份应生成唯一目录")
  assert(#backup.list(proj) == 2, "list 应返回两个备份")
  -- 全部复制失败 → 返回 nil，且不留空目录
  local orig_collect = backup.collect
  backup.collect = function(root)
    return { vim.fs.joinpath(root, "missing.csproj") }
  end
  local d3 = backup.create(proj, { quiet = true })
  backup.collect = orig_collect
  assert(d3 == nil, "0 个文件复制成功时应按失败处理")
  assert(#backup.list(proj) == 2, "失败的备份不应残留目录")

  -- 8. 命令接线 + 键位不破坏
  dofile(plugin_root .. "/plugin/wpf-assistant.lua")
  for _, name in ipairs({ "WpfSettings", "WpfWizard", "WpfBuildPreset", "WpfProfiles", "WpfSelectSdk", "WpfBackup",
    "WpfAssistant", "WpfBuild", "WpfRun", "WpfOpenProject" }) do
    assert(vim.fn.exists(":" .. name) == 2, "缺少命令 :" .. name)
  end
  require("wpf-assistant").setup({ enable_default_keymaps = true })
  local wg = vim.fn.maparg("<leader>wg", "n", false, true)
  assert(type(wg) == "table" and next(wg) ~= nil and type(wg.desc) == "string"
    and wg.desc:find("项目设置", 1, true), "compact 预设应把 <leader>wg 绑到项目设置")
  for _, key in ipairs({ "<leader>wa", "<leader>wb", "<leader>wr", "<leader>wp", "<leader>wo", "<leader>wtl", "<leader>wdb" }) do
    local m = vim.fn.maparg(key, "n", false, true)
    assert(type(m) == "table" and next(m) ~= nil, "既有键位不得被破坏: " .. key)
  end

  -- 9. 设置菜单概览（scratch 缓冲区内容）
  local settings = require("wpf-assistant.settings")
  local buf = settings.overview()
  assert(vim.api.nvim_buf_is_valid(buf), "overview 应返回报告缓冲区")
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  assert(text:find("构建预设", 1, true) and text:find("release-x64", 1, true)
    and text:find("运行配置", 1, true) and text:find("default", 1, true)
    and text:find("工程备份", 1, true), "概览缺关键内容")

  -- 10. WpfWizard 后半段：预设/运行配置应落在向导的新根（root, choice 两参签名）
  local project_manager = require("wpf-assistant.project_manager")
  local proj2 = tmp .. "/proj2"
  vim.fn.mkdir(proj2, "p")
  vim.fn.writefile({
    '<Project Sdk="Microsoft.NET.Sdk">',
    "  <PropertyGroup><TargetFramework>net9.0-windows</TargetFramework></PropertyGroup>",
    "</Project>",
  }, proj2 .. "/Other.csproj")
  vim.fn.writefile({ "Microsoft Visual Studio Solution File" }, proj2 .. "/Other.sln")
  project_manager.wizard_followup(proj2, "默认预设 + 运行配置")
  assert(core.project_root():lower() == vim.fs.normalize(proj2):lower(), "wizard_followup 应切换活动项目根")
  local default_preset = presets.get_preset("default")
  assert(default_preset and default_preset.target_kind == "solution", "向导预设应按 sln 选 solution 目标")
  assert(presets.get_profile("default"), "向导应创建默认运行配置")
  assert(presets.active_preset() == "default" and presets.active_profile() == "default")
  -- 选择/取消路径不触碰其它参数位：choice 传 nil 应安全
  project_manager.wizard_followup(proj2, nil)
  core.set_project_root(proj)

  -- 11. 清空项目偏好（预设/活动项一并清掉）
  local history = require("wpf-assistant.history")
  assert(history.clear_prefs(proj) ~= nil, "clear_prefs 应返回条目")
  assert(history.get_pref(proj, "build_presets") == nil and history.get_pref(proj, "active_build_preset") == nil,
    "clear_prefs 应清空预设")
  -- 跨模块持久化校验（重读状态文件）
  package.loaded["wpf-assistant.history"] = nil
  local history2 = require("wpf-assistant.history")
  assert(history2.get_pref(proj, "build_presets") == nil, "清空应已落盘")
end

local ok, err = xpcall(run_tests, debug.traceback)
core.clear_project_root()
vim.fn.delete(tmp, "rf")
assert(ok, err)
print("WPF phase1 settings tests passed")
