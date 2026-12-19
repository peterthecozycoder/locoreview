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
for i = 3, #arg do
  table.insert(command, arg[i])
end

local fixes = require("locoreview.fixes")
local ctx = { dir = vim.fs.dirname(vim.fs.dirname(dir)) }
ctx.registry = ctx.dir .. "/active-runs.json"
local initial = runs.registry(ctx)
local starting = runs.record(dir)
local captured, before = pcall(fixes.before, starting)
local recording, finish_patch = pcall(require("locoreview.run_patch").begin, starting)
local input = uv.new_pipe(false)
local child, agent_pid, exit_code, signal
local windows = vim.fn.has("win32") == 1
local ok, err = pcall(function()
  local log = assert(uv.fs_open(dir .. "/output.log", "a", 384))
  local pid_or_error
  -- A separate POSIX process group lets Stop reach shell tools as well as
  -- the agent, while this worker stays alive to flush logs and finish the run.
  child, pid_or_error = uv.spawn(
    arg[2],
    { args = command, stdio = { input, log, log }, detached = not windows },
    function(code, sig)
      exit_code, signal = code, sig
      child:close()
    end
  )
  uv.fs_close(log)
  if not child then error("Could not start " .. arg[2] .. ": " .. tostring(pid_or_error), 0) end
  agent_pid = pid_or_error
end)
local reply = ok and { pid = uv.os_getpid(), agent_pid = agent_pid, can_stop = true } or { error = tostring(err) }
assert(fs.write(dir .. "/ready", vim.json.encode(reply)))
if not ok then
  input:close()
  return
end

local function stop_agent()
  if windows then
    local invoked, result = pcall(
      function() return vim.system({ "taskkill", "/PID", tostring(agent_pid), "/T", "/F" }):wait(3000) end
    )
    if invoked and result.code == 0 then return true end
  elseif uv.kill(-agent_pid, "sigterm") then
    local gone = vim.wait(1500, function() return exit_code ~= nil and not uv.kill(-agent_pid, 0) end, 25)
    if not gone then uv.kill(-agent_pid, "sigkill") end
    return true
  end
  return exit_code == nil and child:kill("sigkill") ~= nil
end

local run
vim.wait(10000, function()
  run = runs.record(dir)
  return run and run.status ~= "starting"
end, 10)
if not runs.is_active(run) then
  if exit_code == nil then stop_agent() end
  input:close()
  return
end

local prompt = assert(fs.read(dir .. "/prompt.md"))
if exit_code == nil and run.status == "running" then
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
local stopped, at_end = false, true
repeat
  if exit_code == nil then
    local latest = runs.record(dir)
    if latest and latest.status == "stopping" and not stopped then stopped = stop_agent() end
    vim.wait(at_end and 200 or 1, function() return exit_code ~= nil end, 50)
  end
  local data
  data, at_end = transcript.read(dir .. "/output.log", offset, 256 * 1024)
  offset = offset + #data
  local formatted = transcript.feed(state, data, exit_code ~= nil and at_end)
  if writer and formatted ~= "" and not (writer:write(formatted) and writer:flush()) then
    writer:close()
    writer = nil
    os.remove(path)
  end
until exit_code ~= nil and at_end
if writer then writer:close() end
run.exit_code, run.signal = exit_code, signal
if run.provider then
  run.session_id = state.session_id or run.session_id
  run.model = state.model
end
-- Publish the patch before the terminal run record. A missing snapshot
-- must never prevent the agent's report or the active registry cleanup.
local saved, patch = recording, finish_patch
if recording then
  saved, patch = pcall(finish_patch, dir)
end
if saved then
  run.patch = patch
else
  run.patch_error = "Changes unavailable · " .. tostring(patch):match("^[^\r\n]*")
end
local success = exit_code == 0 and signal == 0
local detail = signal ~= 0 and ("Signal " .. signal) or ("Exit " .. exit_code)
-- Provider tool output and assistant text share the readable transcript.
-- Only plain commands need the raw tail as their final answer.
local answer = state.last_message or ""
if not state.protocol then answer = transcript.read(dir .. "/output.log", nil, 256 * 1024) end
-- A concurrent run may have edited the same hunk. Keep explicit reports only.
local final = runs.registry(ctx)
run.overlap = not initial or #initial.runs > 0 or not final or final.last_id ~= run.id
if captured and run.overlap then
  for _, snapshot in pairs(before) do
    snapshot.concurrent = true
  end
end
run.results = require("locoreview.replies").parse(answer, run.comments, run.root, captured and before or {})
if state.protocol and answer ~= "" and not next(run.results) then fs.write(dir .. "/final.txt", answer) end
if stopped then
  assert(runs.finish(ctx, run, "stopped", "Stopped by reviewer"))
else
  assert(runs.finish(ctx, run, success and "finished" or "failed", detail))
end
