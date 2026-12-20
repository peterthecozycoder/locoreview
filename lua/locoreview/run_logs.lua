local M = {}
local fs = require("locoreview.fs")
local runs = require("locoreview.runs")
local transcript = require("locoreview.transcript")

-- Plain commands without structured replies use the log tail as their report.
local function preserve_report(dir, run)
  local final = dir .. "/final.txt"
  if next(run.results or {}) or fs.exists(final) then return true end
  local tail = transcript.read(dir .. "/transcript.log", nil, 4096)
  if tail == "" then tail = transcript.read(dir .. "/output.log", nil, 4096) end
  return tail ~= "" and fs.write(final, tail)
end

-- Keep a contiguous window of the newest completed logs. Concurrent workers
-- walk in the same order, so they cannot independently evict different runs
-- to account for the same excess. Active runs have no size limit until exit.
function M.prune(ctx, limit)
  local ids = {}
  for name, kind in vim.fs.dir(ctx.dir .. "/runs") do
    if kind == "directory" and name:match("^[1-9]%d*$") then table.insert(ids, tonumber(name)) end
  end
  table.sort(ids, function(a, b) return a > b end)
  local total = 0
  for _, id in ipairs(ids) do
    local dir = runs.directory(ctx, id)
    local raw, readable = dir .. "/output.log", dir .. "/transcript.log"
    local size = (vim.uv.fs_lstat(raw) or {}).size or 0
    size = size + ((vim.uv.fs_lstat(readable) or {}).size or 0)
    local run = size > 0 and runs.record(dir)
    if run and run.ended and not runs.is_active(run) then
      total = total + size
      if total > limit and preserve_report(dir, run) then
        vim.uv.fs_unlink(raw)
        vim.uv.fs_unlink(readable)
      end
    end
  end
end

return M
