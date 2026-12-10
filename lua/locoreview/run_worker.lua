-- Invoked as "nvim -l" in the checkout. This process owns the agent and its
-- output file, so neither streaming nor exit reporting depends on a UI session.
local uv = vim.uv
local dir = arg[1]
local plugin = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(arg[0], ":p"))))
vim.opt.runtimepath:prepend(plugin)
local fs = require("locoreview.fs")
local runs = require("locoreview.runs")
local transcript = require("locoreview.transcript")
local command = {}
for i = 3, #arg do table.insert(command, arg[i]) end

local input = uv.new_pipe(false)
local child, agent_pid, exit_code, signal
local ok, err = pcall(function()
  local log = assert(uv.fs_open(dir .. "/output.log", "a", 384))
  local pid_or_error
  child, pid_or_error = uv.spawn(arg[2], { args = command, stdio = { input, log, log } }, function(code, sig)
    exit_code, signal = code, sig
    child:close()
  end)
  uv.fs_close(log)
  if not child then error("Could not start " .. arg[2] .. ": " .. tostring(pid_or_error), 0) end
  agent_pid = pid_or_error
end)
local reply = ok and { pid = uv.os_getpid(), agent_pid = agent_pid } or { error = tostring(err) }
assert(fs.write(dir .. "/ready", vim.json.encode(reply)))
if not ok then input:close(); return end

local run
vim.wait(10000, function()
  run = runs.record(dir)
  return run and run.status ~= "starting"
end, 10)
if not run or run.status ~= "running" then
  if exit_code == nil then child:kill("sigkill") end
  input:close()
  return
end

local prompt = assert(fs.read(dir .. "/prompt.md"))
if exit_code == nil then
  input:write(prompt, function()
    if not input:is_closing() then input:close() end
  end)
else
  input:close()
end
-- stdout and stderr still go directly to the original log, even if the
-- optional human-readable copy cannot be written.
local path = dir .. "/transcript.log"
local writer = io.open(path, "wb")
local state, offset = transcript.new(), 0
repeat
  if exit_code == nil then vim.wait(200, function() return exit_code ~= nil end, 50) end
  if writer then
    local at_end
    repeat
      local data
      data, at_end = transcript.read(dir .. "/output.log", offset, 256 * 1024)
      offset = offset + #data
      local formatted = transcript.feed(state, data, exit_code ~= nil and at_end)
      if formatted ~= "" and not (writer:write(formatted) and writer:flush()) then
        writer:close()
        writer = nil
        os.remove(path)
        break
      end
    until at_end
  end
until exit_code ~= nil
if writer then writer:close() end
local ctx = { dir = vim.fs.dirname(vim.fs.dirname(dir)) }
ctx.registry = ctx.dir .. "/active-runs.json"
run.exit_code, run.signal = exit_code, signal
local success = exit_code == 0 and signal == 0
local detail = signal ~= 0 and ("Signal " .. signal) or ("Exit " .. exit_code)
assert(runs.finish(ctx, run, success and "finished" or "failed", detail))
