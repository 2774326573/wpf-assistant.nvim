-- Isolated headless worker. No editor config or user keymaps loaded.
vim.opt.rtp:prepend(arg[1])
require("mason").setup({ max_concurrent_installers = 3 })
local registry = require("mason-registry")
local ready = false
registry.refresh(function()
  ready = true
end)
assert(
  vim.wait(90000, function()
    return ready
  end, 100),
  "Mason registry timeout"
)
local errors, pending, handles = {}, 0, {}
for _, name in ipairs(vim.split(arg[2], ",", { plain = true })) do
  local counted = false
  local ok, err = pcall(function()
    local pkg = registry.get_package(name)
    if pkg:is_installed() and arg[3] ~= "repair" then
      return
    end
    pending = pending + 1
    counted = true
    local handle = pkg:install({ force = arg[3] == "repair" }, function(success, reason)
      pending = pending - 1
      counted = false
      if not success then
        table.insert(errors, name .. ": " .. tostring(reason))
      end
    end)
    table.insert(handles, handle)
  end)
  if not ok then
    table.insert(errors, name .. ": " .. tostring(err))
    if counted then
      pending = pending - 1
    end
  end
end
if not vim.wait(480000, function()
  return pending == 0
end, 150) then
  for _, handle in ipairs(handles) do
    pcall(handle.terminate, handle)
  end
  error("Mason install timeout")
end
assert(#errors == 0, table.concat(errors, "\n"))
