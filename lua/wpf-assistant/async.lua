-- Yield only inside assistant-owned interactive tasks. Public synchronous APIs
-- remain usable by scripts, including calls from foreign coroutines.
local M = {}
local tasks = setmetatable({}, { __mode = "k" })

function M.active()
  return tasks[coroutine.running()]
end

function M.wrap(fn)
  return function(...)
    if M.active() then
      return fn(...)
    end
    local co = coroutine.create(fn)
    tasks[co] = true
    local ok, err = coroutine.resume(co, ...)
    if not ok then
      error(err)
    end
  end
end

function M.await(start)
  local co = coroutine.running()
  start(function(value)
    vim.schedule(function()
      local ok, err = coroutine.resume(co, value)
      if not ok then
        vim.notify(tostring(err), vim.log.levels.ERROR)
      end
    end)
  end)
  return coroutine.yield()
end

return M
