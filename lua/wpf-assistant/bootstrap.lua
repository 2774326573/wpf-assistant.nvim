-- The setup script runs this isolated host. Only the headless host waits.
local dir = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))
vim.opt.rtp:prepend(vim.fs.dirname(vim.fs.dirname(dir)))
local env = require("wpf-assistant.environment")
local done, success = false, false
assert(env.start({
  path = arg[1],
  bootstrap = true,
  install = arg[4] ~= "check",
  skip_winget = arg[2] == "True",
  skip_mason = arg[3] == "True",
  progress = function(message)
    print(message)
  end,
  done = function(ok, msg)
    print(msg)
    success = ok
    done = true
  end,
}))
if not vim.wait(1810000, function()
  return done
end, 100) then
  env.stop()
  error("WPF setup timeout")
end
assert(success, "Check the WPF environment report above")
