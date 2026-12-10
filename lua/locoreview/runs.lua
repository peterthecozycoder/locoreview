local M = {}
local uv = vim.uv
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local worker = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/run_worker.lua"
worker = vim.fn.fnamemodify(worker, ":p")

function M.context(root, review_file, base)
  if not root then return end
  root = uv.fs_realpath(root) or root
  review_file = vim.fn.simplify(review_file)
  local dir = vim.fn.stdpath("state") .. "/locoreview/" .. vim.fn.sha256(root):sub(1, 24)
  return { root = root, review_file = review_file, base = base, dir = dir, registry = dir .. "/active-runs.json" }
end

local function read_json(path)
  local data, err = fs.read(path)
  if not data then return nil, err or ("Could not read " .. path) end
  local ok, result = pcall(vim.json.decode, data)
  if not ok then return nil, "Invalid JSON in " .. path end
  return result
end

local function save_json(path, value)
  assert(fs.write(path, vim.json.encode(value) .. "\n"), "Could not save " .. path)
end

function M.registry(ctx)
  local _, err, code = uv.fs_stat(ctx.registry)
  if code == "ENOENT" then return { last_id = 0, runs = {} } end
  if err then return nil, err end
  local registry, why = read_json(ctx.registry)
  if not registry then return nil, why end
  if type(registry) ~= "table" or type(registry.runs) ~= "table" or not vim.islist(registry.runs)
      or type(registry.last_id) ~= "number" then
    return nil, "Invalid run registry in " .. ctx.registry
  end
  return registry
end

function M.directory(ctx, id)
  return ctx.dir .. "/runs/" .. id
end

function M.record(dir)
  return read_json(dir .. "/run.json")
end

local function remove_run(registry, id)
  for index, run in ipairs(registry.runs) do
    if run.id == id then table.remove(registry.runs, index); return true end
  end
end

local function exited(pid)
  if type(pid) ~= "number" or pid < 1 then return true end
  local _, _, code = uv.kill(pid, 0)
  return code == "ESRCH"
end

local function interrupted(run)
  return exited(run.worker_pid) and exited(run.agent_pid)
end

function M.has_interrupted_run(active)
  for _, run in ipairs(active) do
    if interrupted(run) then return true end
  end
  return false
end

-- Recheck under the same lock used by worker exits. A machine restart can
-- otherwise leave a run looking active indefinitely.
local function recover(ctx, registry)
  local changed = false
  for i = #registry.runs, 1, -1 do
    local entry = registry.runs[i]
    if interrupted(entry) then
      local dir = M.directory(ctx, entry.id)
      local record = M.record(dir) or entry
      if record.status == "running" or record.status == "starting" then
        record.status, record.ended, record.detail = "interrupted", os.time(), "Worker exited without a result"
        save_json(dir .. "/run.json", record)
      end
      table.remove(registry.runs, i)
      changed = true
    end
  end
  if changed then save_json(ctx.registry, registry) end
  return registry
end

function M.reconcile(ctx)
  return fs.with_lock(ctx.registry, function()
    return recover(ctx, assert(M.registry(ctx)))
  end)
end

-- The worker records the result even if the editor that launched it has exited.
function M.finish(ctx, run, status, detail)
  run.status, run.ended, run.detail = status, os.time(), detail
  save_json(M.directory(ctx, run.id) .. "/run.json", run)
  return fs.with_lock(ctx.registry, function()
    local registry = assert(M.registry(ctx))
    if remove_run(registry, run.id) then save_json(ctx.registry, registry) end
    return true
  end, 500)
end

function M.history(ctx)
  local records = {}
  local published
  if not uv.fs_stat(ctx.dir .. "/runs") then return records end
  for name, kind in vim.fs.dir(ctx.dir .. "/runs") do
    if kind == "directory" and name:match("^%d+$") then
      local run = M.record(M.directory(ctx, name))
      if run and run.status == "starting" then
        -- The registry is published immediately before the worker's stdin
        -- opens. Readers can briefly see the older record during that commit.
        if not published then
          published = {}
          for _, entry in ipairs((M.registry(ctx) or {}).runs or {}) do published[entry.id] = entry end
        end
        run = published[run.id]
      end
      if run then table.insert(records, run) end
    end
  end
  table.sort(records, function(a, b)
    if (a.status == "running") ~= (b.status == "running") then return a.status == "running" end
    return a.id > b.id
  end)
  return records
end

function M.by_comment(active, path)
  local by_id = {}
  for _, run in ipairs(active) do
    if run.review_file == path then
      for _, comment in ipairs(run.comments) do by_id[comment.id] = run end
    end
  end
  return by_id
end

function M.handoff(ids, path, ctx, active, run)
  local task = string.format("Please review %s in `%s`. ", table.concat(ids, ", "), path)
    .. "Read each comment and its suggested change, then check the current code. "
    .. "If a line has moved, use the saved code excerpt when available to locate it.\n\n"
    .. "Address each outstanding concern and run the relevant checks. "
    .. "Report the outcome by ID, including anything already fixed or needing my input. "
    .. "Leave the review statuses as they are."
  if not ctx then return task end
  local comparison = ctx.base and ("committed changes in " .. ctx.base .. "...HEAD")
    or "staged and unstaged changes against HEAD (git diff HEAD)"
  local lines = {
    task, "Work directly in " .. ctx.root .. ". Inspect " .. comparison .. " in this checkout.",
    "Before each edit, read the current file and check " .. ctx.registry .. " for other active runs if the registry exists.",
    "Preserve existing changes. If edits overlap on the same lines, report the overlap by comment ID.",
  }
  if run then table.insert(lines, 1, ("You are %s, run #%d."):format(run.agent, run.id)) end
  for _, other in ipairs(active) do
    local comments = {}
    for _, c in ipairs(other.comments) do table.insert(comments, c.id .. " (" .. c.file .. ")") end
    table.insert(lines, ("Active: %s #%d is addressing %s in %s."):format(
      other.agent, other.id, table.concat(comments, ", "), other.review_file))
  end
  return table.concat(lines, "\n\n") .. "\n"
end

-- Confirm only the overlaps the reviewer actually saw, under the launch lock.
local function conflicts(active, path, selected, confirmed)
  local warnings, matches = {}, {}
  for _, run in ipairs(active) do
    local ids = {}
    if run.review_file == path and not (confirmed and confirmed[run.id]) then
      for _, c in ipairs(run.comments) do
        if selected[c.id] then table.insert(ids, c.id) end
      end
    end
    if #ids > 0 then
      matches[run.id] = true
      table.insert(warnings, ("%s #%d (%s)"):format(run.agent, run.id, table.concat(ids, ", ")))
    end
  end
  if #warnings > 0 then return { message = table.concat(warnings, ", "), matches = matches } end
end

local function start_worker(ctx, dir, command)
  local args = { vim.v.progpath, "-u", "NONE", "-i", "NONE", "-n", "-l", worker, dir }
  vim.list_extend(args, command)
  local job = vim.fn.jobstart(args, { cwd = ctx.root, detach = true })
  assert(job > 0, "Could not start background worker")
  -- Only wait for exec, never for the agent's work. The child waits for our
  -- commit before giving the agent its prompt. No editor callbacks run here.
  local ready = dir .. "/ready"
  local deadline = uv.hrtime() + 3e9
  repeat
    local reply = fs.read(ready)
    if reply then
      uv.fs_unlink(ready)
      local result = vim.json.decode(reply)
      if not result.pid then error(result.error, 0) end
      return result.pid, result.agent_pid
    end
    uv.sleep(5)
  until uv.hrtime() > deadline
  error("Background worker did not acknowledge startup")
end

function M.launch(ctx, agent, ids, confirmed)
  if not ctx then return nil, "Open a Git checkout to launch an agent" end
  if #ids == 0 then return nil, "Select at least one comment to run" end
  if not fs.mkdir(ctx.dir, 448) then return nil, "Could not create " .. ctx.dir end
  local selected = {}
  for _, id in ipairs(ids) do selected[id] = true end
  return fs.with_lock(ctx.registry, function()
    local registry = recover(ctx, assert(M.registry(ctx)))
    local overlap = conflicts(registry.runs, ctx.review_file, selected, confirmed)
    if overlap then return nil, overlap end
    return fs.with_lock(ctx.review_file, function()
      local buf = vim.fn.bufnr(ctx.review_file)
      if buf >= 0 and vim.bo[buf].modified then return nil, "Save or discard changes to the review buffer first" end
      local original = assert(store.load(ctx.review_file))
      local items = vim.deepcopy(original)
      local comments = {}
      local now = require("locoreview.util").now_utc()
      for _, item in ipairs(items) do
        if selected[item.id] then
          table.insert(comments, { id = item.id, file = item.file })
          item.assigned_to, item.updated_at = agent.name, now
        end
      end
      if #comments ~= #ids then return nil, "A selected comment was removed. Reopen the handoff to refresh it." end

      local id = registry.last_id + 1
      while uv.fs_stat(M.directory(ctx, id)) do id = id + 1 end
      local dir = M.directory(ctx, id)
      vim.fn.mkdir(dir, "p", 448)
      local run = { id = id, agent = agent.name, review_file = ctx.review_file, root = ctx.root,
        status = "starting", started = os.time(), comments = comments }
      local assigned = false
      local ok, err = pcall(function()
        save_json(dir .. "/run.json", run)
        assert(fs.write(dir .. "/prompt.md", M.handoff(ids, ctx.review_file, ctx, registry.runs, run)), "Could not save handoff")
        run.worker_pid, run.agent_pid = start_worker(ctx, dir, agent.command)
        run.status = "running"
        assert(store.save(ctx.review_file, items))
        assigned = true
        table.insert(registry.runs, run)
        registry.last_id = id
        save_json(ctx.registry, registry)
        save_json(dir .. "/run.json", run) -- Releases the worker's stdin.
      end)
      if not ok then
        if assigned then assert(store.save(ctx.review_file, original)) end
        run.status, run.ended, run.detail = "failed", os.time(), tostring(err)
        save_json(dir .. "/run.json", run)
        remove_run(registry, id)
        registry.last_id = id
        save_json(ctx.registry, registry)
        return nil, run.detail
      end
      return run
    end)
  end, 500)
end

return M
