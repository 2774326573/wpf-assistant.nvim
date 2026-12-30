-- nvim --headless -u NONE -i NONE -n -l scripts/phase2_test.lua
-- Phase 2（Qt parity 收尾）回归：用户文本模板 / 项目脚本 / 依赖诊断 / 指南速查。
-- 全部内存桩，不真正执行 dotnet / shell / 脚本。
local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
vim.opt.rtp:prepend(plugin_root)

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/state", "p")
vim.env.XDG_STATE_HOME = tmp .. "/state"

local fake_dotnet = tmp .. "/fakedotnet"
vim.fn.writefile({}, fake_dotnet)
local config = require("wpf-assistant.config")
config.setup({
  dotnet = { exe = fake_dotnet },
  templates = { custom_dir = tmp .. "/global_templates", project_dirname = ".wpf-templates" },
  scripts = { timeout = 60, extensions = { "ps1", "cmd", "bat", "sh", "py" } },
})

local proj = tmp .. "/proj"
vim.fn.mkdir(proj, "p")
vim.fn.writefile({
  '<Project Sdk="Microsoft.NET.Sdk">',
  "  <PropertyGroup><TargetFramework>net9.0-windows</TargetFramework></PropertyGroup>",
  "</Project>",
}, proj .. "/DemoApp.csproj")

local core = require("wpf-assistant.core")
core.set_project_root(proj)

local custom = require("wpf-assistant.custom_templates")
local scripts_mod = require("wpf-assistant.scripts")
local packages = require("wpf-assistant.packages")

local function run_tests()
  -- 1. 用户文本模板：查找 / 渲染 / 未知占位符保留 / 项目内优先 / 重载
  assert(#custom.dirs() == 0, "尚无模板目录")
  assert(custom.render("class", "A", "N") == nil, "无模板时应返回 nil 以回退内置")
  vim.fn.mkdir(tmp .. "/global_templates", "p")
  vim.fn.writefile({
    "namespace {{NAMESPACE}};",
    "public class {{CLASS}}",
    "{",
    "    // {{FOO}} {{DATE}}",
    "}",
  }, tmp .. "/global_templates/class.cs")
  assert(custom.reload() >= 1, "reload 应统计到模板")
  local rendered, used = custom.render("class", "CustomCls", "App.Views")
  assert(rendered and used:find("global_templates", 1, true), "应使用全局模板")
  assert(rendered:find("namespace App%.Views;") and rendered:find("public class CustomCls"),
    "占位符应被字面替换: " .. rendered)
  assert(rendered:find("{{FOO}}", 1, true), "未知占位符应原样保留")
  assert(#rendered:match("// (.*)") >= 10, "DATE 占位符应被替换")
  -- 项目内优先
  vim.fn.mkdir(proj .. "/.wpf-templates", "p")
  vim.fn.writefile({ "// project-local {{CLASS}}" }, proj .. "/.wpf-templates/class.cs")
  custom.reload()
  local rendered2 = custom.render("class", "B", "N")
  assert(rendered2:find("project%-local B"), "项目内模板应优先: " .. rendered2)
  assert(custom.dirs()[1]:find("%.wpf%-templates$"), "项目目录应排在首位")
  -- XAML kind 模板
  vim.fn.writefile({ "<Window x:Class=\"{{NAMESPACE}}.{{CLASS}}\">" }, proj .. "/.wpf-templates/window.xaml")
  custom.reload()
  local rendered3 = custom.render("window", "MyWin", "App")
  assert(rendered3 and rendered3:find('x:Class="App%.MyWin"'), "window 模板应生效")

  -- 2. 模板实际用于创建（内置兜底）
  local file_manager = require("wpf-assistant.file_manager")
  local class_path = file_manager.new_class("TemplatedCls", { open = false, force = true })
  assert(class_path and vim.fn.filereadable(class_path) == 1)
  local class_text = table.concat(vim.fn.readfile(class_path), "\n")
  assert(class_text:find("project-local TemplatedCls", 1, true), "new_class 应使用用户模板: " .. class_text)
  local xaml_path = file_manager.new_xaml("usercontrol", "BuiltinCtl", { open = false, force = true })
  assert(xaml_path and vim.fn.filereadable(xaml_path) == 1)
  local xaml_text = table.concat(vim.fn.readfile(xaml_path), "\n")
  assert(xaml_text:find("<UserControl") and xaml_text:find("BuiltinCtl"), "无用户模板时应回退内置")

  -- 3. 项目脚本：发现（跳过 bin）+ argv 组装 + 状态/停止
  vim.fn.mkdir(proj .. "/scripts", "p")
  vim.fn.mkdir(proj .. "/bin", "p")
  vim.fn.writefile({ "Write-Host hi" }, proj .. "/scripts/tools.ps1")
  vim.fn.writefile({ "@echo off" }, proj .. "/scripts/run.bat")
  vim.fn.writefile({ "print('hi')" }, proj .. "/scripts/helper.py")
  vim.fn.writefile({ "echo hi" }, proj .. "/scripts/sub.sh")
  vim.fn.writefile({ "decoy" }, proj .. "/bin/decoy.ps1")
  local found = scripts_mod.discover(proj)
  local basenames, tools_path = {}, nil
  for _, path in ipairs(found) do
    basenames[vim.fs.basename(path)] = true
    if vim.fs.basename(path) == "tools.ps1" then
      tools_path = path
    end
  end
  assert(basenames["tools.ps1"] and basenames["run.bat"] and basenames["helper.py"] and basenames["sub.sh"],
    "应发现四类脚本: " .. vim.inspect(found))
  assert(basenames["decoy.ps1"] == nil, "bin 目录应被跳过")

  local ps1 = scripts_mod.build_argv(tools_path)
  assert(type(ps1) == "table" and ps1[1] == "powershell" and ps1[#ps1]:find("%.ps1$"),
    "ps1 应走 powershell -File: " .. vim.inspect(ps1))
  assert(not vim.tbl_contains(ps1, "-ExecutionPolicy") and not vim.tbl_contains(ps1, "Bypass"),
    "不得附加 -ExecutionPolicy Bypass: " .. vim.inspect(ps1))
  for _, path in ipairs(found) do
    local ext = vim.fs.basename(path):match("%.([%w]+)$")
    if ext == "bat" then
      local argv = scripts_mod.build_argv(path)
      assert(argv and argv[1] == "cmd.exe" and argv[2] == "/d" and argv[3] == "/c", "bat 应走 cmd /c")
    elseif ext == "sh" then
      assert(vim.deep_equal(scripts_mod.build_argv(path), { "sh", path }), "sh 应走 sh 解释器")
    elseif ext == "py" then
      assert(scripts_mod.build_argv(path)[1] == "python", "py 应走 python")
    end
  end
  -- 批处理路径安全守卫：空格 / cmd 元字符一律拒绝
  vim.fn.writefile({ "@echo off" }, proj .. "/scripts/my tool.bat")
  vim.fn.writefile({ "@echo off" }, proj .. "/scripts/bad&name.bat")
  local unsafe1, reason1 = scripts_mod.build_argv(proj .. "/scripts/my tool.bat")
  local unsafe2, reason2 = scripts_mod.build_argv(proj .. "/scripts/bad&name.bat")
  assert(unsafe1 == nil and type(reason1) == "string", "含空格的批处理路径应拒绝")
  assert(unsafe2 == nil and type(reason2) == "string", "含 & 的批处理路径应拒绝")
  vim.fn.writefile({ "rb script" }, proj .. "/scripts/other.rb")
  local unknown_argv, unknown_reason = scripts_mod.build_argv(proj .. "/scripts/other.rb")
  assert(unknown_argv == nil and type(unknown_reason) == "string", "未知扩展名应拒绝")
  assert(scripts_mod.status():find("无运行中", 1, true), "空闲状态")
  assert(scripts_mod.stop({ quiet = true }) == false, "空闲时 stop 返回 false")

  -- 4. 脚本执行链路（桩）：_execute → core.run_in_terminal；stop = 有界等待 taskkill /T 后 jobstop
  local captured
  local orig_rit = core.run_in_terminal
  core.run_in_terminal = function(argv, title, root_, opts)
    captured = { argv = argv, title = title, opts = opts }
    return 99
  end
  local orig_jobpid = vim.fn.jobpid
  vim.fn.jobpid = function()
    return 4242
  end
  -- taskkill 走 system.run_sync（有界等待、非 detach），且必须先于 jobstop
  local system_mod = require("wpf-assistant.system")
  local orig_run_sync = system_mod.run_sync
  local sequence = {}
  system_mod.run_sync = function(argv2, opts2)
    sequence[#sequence + 1] = { op = "taskkill", argv = argv2, opts = opts2 }
    assert(argv2[1] == "taskkill" and opts2 and opts2.timeout and opts2.timeout > 0, "taskkill 应有界等待")
    return { code = 0, stdout = "", stderr = "", ok = true }
  end
  local orig_jobstop = vim.fn.jobstop
  vim.fn.jobstop = function(job)
    sequence[#sequence + 1] = { op = "jobstop", job = job }
    return 1
  end
  -- 超时校验：非正数/小数/无穷拒绝，不启动
  assert(scripts_mod._execute(tools_path, { timeout = 0 }) == false, "超时 0 应拒绝")
  assert(scripts_mod._execute(tools_path, { timeout = -5 }) == false, "负超时应拒绝")
  assert(scripts_mod._execute(tools_path, { timeout = 0.5 }) == false, "小数超时应拒绝")
  assert(scripts_mod._execute(tools_path, { timeout = math.huge }) == false, "无穷超时应拒绝")
  assert(scripts_mod._active == nil, "拒绝时不应留下活动脚本")
  assert(scripts_mod._execute(tools_path) == true, "确认后执行应启动")
  assert(captured and captured.argv[1] == "powershell", "执行应经 run_in_terminal 走 argv")
  assert(not vim.tbl_contains(captured.argv, "Bypass"), "执行 argv 不得含 ExecutionPolicy Bypass")
  assert(captured.opts.kind == "script" and captured.opts.target:find("%.ps1$"))
  local status_text = scripts_mod.status()
  assert(status_text:find("tools%.ps1") and status_text:find("4242"), "状态应含脚本与 PID: " .. status_text)
  assert(scripts_mod._execute(proj .. "/scripts/helper.py") == false, "同一时间只允许一个脚本")
  assert(scripts_mod.stop() == true, "应停止运行中的脚本")
  assert(sequence[1] and sequence[1].op == "taskkill" and vim.tbl_contains(sequence[1].argv, "/T")
    and vim.tbl_contains(sequence[1].argv, "4242"), "停止应先 taskkill /T 清理进程树: " .. vim.inspect(sequence))
  assert(sequence[2] and sequence[2].op == "jobstop" and sequence[2].job == 99, "taskkill 之后才 jobstop")
  assert(scripts_mod.status():find("无运行中", 1, true), "停止后状态应空闲")
  -- 回归：自然退出（on_exit）应按 job id 清理活动脚本——闭包必须看到局部 job 而非全局
  assert(scripts_mod._execute(tools_path) == true, "重新启动用于自然退出测试")
  captured.opts.on_exit(0)
  assert(scripts_mod.status():find("无运行中", 1, true), "自然退出应清理活动脚本")
  -- 跨 job 陈旧回调：活动脚本 job=777 时，job=99 的旧 on_exit 不得误清
  local fake_active = { job = 777, pid = 0, argv = { "x" }, path = tools_path, started_at = os.time(), timeout_ms = 60000 }
  scripts_mod._active = fake_active
  captured.opts.on_exit(0)
  assert(scripts_mod._active == fake_active, "陈旧 on_exit 不得清除 job id 不匹配的活动脚本")
  scripts_mod._active = nil
  core.run_in_terminal = orig_rit
  vim.fn.jobpid = orig_jobpid
  system_mod.run_sync = orig_run_sync
  vim.fn.jobstop = orig_jobstop

  -- 5. 依赖诊断：引用解析（完整标签、属性顺序无关）/ 精确对照 / 报告（dotnet list 走桩）
  local refs = packages.parse_references(
    '<PackageReference Include="A.B" Version="1.2.3" /><PackageReference Version="9.0" Include="C" />')
  assert(#refs == 2 and refs[1].name == "A.B" and refs[1].version == "1.2.3" and refs[2].name == "C"
    and refs[2].version == "9.0", "Include/Version 应与属性顺序无关地完整解析: " .. vim.inspect(refs))
  -- 精确（大小写不敏感）ID 对照，而非子串
  local missing = packages.diff_references(refs, "> A.B   1.2.3")
  assert(#missing == 1 and missing[1].name == "C", "list 输出里没有的引用应报缺失")
  assert(#packages.diff_references(refs, "> a.b   1.2.3") == 1, "ID 对照应大小写不敏感")
  assert(#packages.diff_references({ { name = "A.B" } }, "> XA.BY 9.9") == 1, "子串命中不得算作已列出")
  local listed = packages.parse_listed_packages("> A.B   1.2.3\n> C   9.0\nheader line")
  assert(listed["a.b"] and listed["c"] and not listed["header"], "应从 > 行解析包 ID")

  -- doctor：list 成功 → 对照报告；list 失败 → 跳过对照（不误报）
  local orig_run_sync = packages_diff_run_sync_stub("> A.B   1.2.3")
  packages.doctor()
  restore_run_sync(orig_run_sync)
  local doctor_text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false), "\n")
  assert(doctor_text:find("依赖诊断", 1, true) and doctor_text:find("未还原", 1, true)
    and doctor_text:find("DemoApp.csproj", 1, true), "诊断报告缺关键内容")

  local fail_stub = packages_diff_run_sync_stub(nil)
  packages.doctor()
  restore_run_sync(fail_stub)
  local doctor_text2 = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false), "\n")
  assert(doctor_text2:find("已跳过引用对照", 1, true), "list 失败时应跳过对照")
  assert(not doctor_text2:find("退出码", 1, true), "未知 list 失败不应当作问题上报")

  -- 6. 指南 / 速查：返回缓冲区、内容与排版（无重复键位后缀、无裸 %s、WpfWizard/真实键位）
  local guide = require("wpf-assistant.guide")
  local guide_buf = guide.guide()
  local guide_text = table.concat(vim.api.nvim_buf_get_lines(guide_buf, 0, -1, false), "\n")
  assert(guide_text:find("工作流指南", 1, true) and guide_text:find("安全边界", 1, true)
    and guide_text:find("WpfScripts", 1, true) and guide_text:find("WpfTemplatesOpenCustomDir", 1, true),
    "指南缺关键内容")
  assert(not guide_text:find("%s", 1, true), "指南不得残留裸 %s: " .. (guide_text:find("%s", 1, true) or ""))
  for _, bad in ipairs({ "wbb", "wss", "wjj", "wuu", "wtata", "wdbdb" }) do
    assert(not guide_text:find(bad, 1, true), "指南不得出现重复键位后缀 " .. bad)
  end
  assert(guide_text:find(":WpfWizard", 1, true), "创建向导应引用 :WpfWizard 命令")
  assert(guide_text:find("<leader>wb", 1, true), "指南应展示真实键位（默认前缀）")
  assert(not guide_text:find("应用活动运行配置", 1, true), "命名配置执行描述应准确（wr 不应用预设）")
  local ref_buf = guide.reference()
  local ref_text = table.concat(vim.api.nvim_buf_get_lines(ref_buf, 0, -1, false), "\n")
  assert(ref_text:find("事件 / Command 检查", 1, true) and ref_text:find("调试菜单", 1, true)
    and ref_text:find(":WpfPackageDoctor", 1, true) and ref_text:find(":WpfWizard", 1, true),
    "速查应包含专项入口与命令总表")
  assert(not ref_text:find("%s", 1, true), "速查不得残留裸 %s")
  assert(not ref_text:find("wbb", 1, true) and not ref_text:find("wSS", 1, true), "速查不得出现重复键位后缀")

  -- 7. 命令注册
  dofile(plugin_root .. "/plugin/wpf-assistant.lua")
  for _, name in ipairs({ "WpfGuide", "WpfReference", "WpfTemplatesOpenCustomDir", "WpfTemplatesReload",
    "WpfScripts", "WpfScriptsStop", "WpfScriptsStatus", "WpfPackageDoctor", "WpfPackageSync",
    "WpfSettings", "WpfAssistant" }) do
    assert(vim.fn.exists(":" .. name) == 2, "缺少命令 :" .. name)
  end

  -- 8. core.run_in_terminal：新分栏 + 任务专用 scratch（不重命名/不占用源缓冲区）；jobstart 数值失败
  local orig_jobstart = vim.fn.jobstart
  local jobstart_seen
  vim.fn.jobstart = function(args2, job_opts2)
    jobstart_seen = { args = args2, opts = job_opts2 }
    return 7
  end
  local src_buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(src_buf, tmp .. "/Phase2KeptSource.lua")
  local source_name = vim.api.nvim_buf_get_name(src_buf)
  vim.api.nvim_buf_set_lines(src_buf, 0, -1, false, { "local kept = true" }) -- 置 modified
  vim.api.nvim_set_current_buf(src_buf)
  local wins_before = #vim.api.nvim_list_wins()
  local job_id = core.run_in_terminal({ "echo", "hi" }, "phase2-term", proj, { record = false })
  assert(job_id == 7, "应返回 jobstart 的任务句柄")
  assert(jobstart_seen and jobstart_seen.opts.term == true, "应走 term 作业")
  assert(#vim.api.nvim_list_wins() == wins_before + 1, "应新开分栏")
  assert(vim.api.nvim_buf_get_name(src_buf) == source_name, "源缓冲区不得被改名")
  assert(vim.api.nvim_buf_get_lines(src_buf, 0, -1, false)[1] == "local kept = true", "源缓冲区内容应保留")
  assert(vim.bo[src_buf].modified == true, "源缓冲区的未保存修改应保留")
  local term_buf = vim.api.nvim_get_current_buf()
  assert(term_buf ~= src_buf, "任务缓冲区应为新建 scratch，不得复用源缓冲区")
  assert(vim.api.nvim_buf_get_name(term_buf) == "WpfAssistant://phase2-term", "任务缓冲区应被命名")
  assert(vim.bo[term_buf].buflisted == false, "任务缓冲区应不在缓冲区列表")
  assert(vim.bo[term_buf].modified == false, "任务缓冲区必须未修改（term 作业要求）")
  assert(vim.b[term_buf].wpf_assistant_root == proj, "任务缓冲区应记录项目根")
  -- 第二次运行：term 作业要求未修改缓冲区，每次都应是全新 scratch
  local second_term = select(1, (function()
    core.run_in_terminal({ "echo", "hi" }, "phase2-term2", proj, { record = false })
    return vim.api.nvim_get_current_buf()
  end)())
  assert(second_term ~= term_buf and second_term ~= src_buf, "每次运行应新建任务缓冲区")
  -- 数值失败：jobstart 返回 0 → 返回 nil（且不留孤儿分栏）
  vim.fn.jobstart = function()
    return 0
  end
  local fails_before = #vim.api.nvim_list_wins()
  assert(core.run_in_terminal({ "echo", "hi" }, "phase2-term-fail", proj, { record = false }) == nil,
    "jobstart <= 0 应返回 nil")
  assert(#vim.api.nvim_list_wins() == fails_before, "jobstart 失败时应关闭刚开的任务分栏")
  -- 恢复并清理测试开出的分栏窗口（保留源缓冲区所在窗口）
  vim.fn.jobstart = orig_jobstart
  local src_win = vim.fn.bufwinid(src_buf)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if win ~= src_win and vim.api.nvim_win_get_buf(win) ~= src_buf then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
end

-- doctor 内部调用 system.run_sync；用桩替换避免真实 dotnet 调用（output=nil 模拟 list 失败）
function packages_diff_run_sync_stub(output)
  local system = require("wpf-assistant.system")
  local orig = system.run_sync
  system.run_sync = function(argv, opts)
    assert(argv[2] == "list" and argv[4] == "package" and argv[5] == "--no-restore",
      "doctor 应调用 dotnet list package --no-restore: " .. vim.inspect(argv))
    if output == nil then
      return { code = 1, stdout = "", stderr = "boom", ok = false }
    end
    return { code = 0, stdout = output, stderr = "", ok = true }
  end
  return orig
end

function restore_run_sync(orig)
  require("wpf-assistant.system").run_sync = orig
end

local ok, err = xpcall(run_tests, debug.traceback)
core.clear_project_root()
vim.fn.delete(tmp, "rf")
assert(ok, err)
print("WPF phase2 tests passed")
