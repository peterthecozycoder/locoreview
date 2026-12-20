local M = {}
local replies = require("locoreview.replies")
local uv = vim.uv
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local agents = require("locoreview.agents")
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

local function save_json(path, value) assert(fs.write(path, vim.json.encode(value) .. "\n"), "Could not save " .. path) end

function M.registry(ctx)
  local _, err, code = uv.fs_stat(ctx.registry)
  if code == "ENOENT" then return { last_id = 0, runs = {} } end
  if err then return nil, err end
  local registry, why = read_json(ctx.registry)
  if not registry then return nil, why end
  if
    type(registry) ~= "table"
    or type(registry.runs) ~= "table"
    or not vim.islist(registry.runs)
    or type(registry.last_id) ~= "number"
  then
    return nil, "Invalid run registry in " .. ctx.registry
  end
  return registry
end

function M.directory(ctx, id) return ctx.dir .. "/runs/" .. id end

---@class Locoreview.Run
---@field id integer
---@field uid? string
---@field agent string
---@field provider? string
---@field configured_model? string
---@field model? string Model reported by the CLI.
---@field session_id? string
---@field resumed_from? integer
---@field review_file string
---@field root string
---@field instructions? string
---@field status "starting"|"running"|"stopping"|"finished"|"failed"|"interrupted"|"stopped"
---@field started integer
---@field ended? integer
---@field worker_pid? integer
---@field agent_pid? integer
---@field can_stop? boolean
---@field exit_code? integer
---@field detail? string
---@field overlap? boolean
---@field comments {id: string, file: string, thread: string}[]
---@field results? table<string, table> Indexed by comment ID.

---@return Locoreview.Run? run, string? error
function M.record(dir) return read_json(dir .. "/run.json") end

---@param run Locoreview.Run?
function M.is_active(run) return run and (run.status == "running" or run.status == "stopping") end

-- Only this editor's latest launch can become its next conversation. The
-- detached worker publishes the session ID in that run's final record.
local latest = {}
function M.session(ctx, agent)
  local ref = latest[ctx.root] and latest[ctx.root][agent.name]
  if not ref or ref.provider ~= agents.preset(agent) then return end
  local run = M.record(M.directory(ctx, ref.id))
  if not run or run.uid ~= ref.uid then return end
  if M.is_active(run) or (run.status == "finished" and run.session_id) then return run end
end

local function remove_run(registry, id)
  for index, run in ipairs(registry.runs) do
    if run.id == id then
      table.remove(registry.runs, index)
      return true
    end
  end
end

local function exited(pid)
  if type(pid) ~= "number" or pid < 1 then return true end
  local _, _, code = uv.kill(pid, 0)
  return code == "ESRCH"
end

local function interrupted(run) return exited(run.worker_pid) and exited(run.agent_pid) end

function M.has_interrupted_run(active)
  for _, run in ipairs(active) do
    if interrupted(run) then return true end
  end
  return false
end

-- Both worker exits and interrupted runs are attempts. Persist them in the
-- same order under the registry lock, before removing the active entry.
local function save_attempt(ctx, run, status, detail, attempts)
  run.status, run.ended, run.detail = status, os.time(), detail
  if run.uid then
    run.results = run.results or {}
    local ok, err = fs.with_lock(run.review_file, function()
      local items = assert(store.load(run.review_file))
      if replies.attach(items, run) then return store.save(run.review_file, items) end
      return true
    end, attempts)
    if not ok then run.detail = detail .. " · Could not save replies: " .. tostring(err) end
  end
  save_json(M.directory(ctx, run.id) .. "/run.json", run)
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
      if M.is_active(record) or record.status == "starting" then
        save_attempt(ctx, record, "interrupted", "Worker exited without a result")
      end
      table.remove(registry.runs, i)
      changed = true
    end
  end
  if changed then save_json(ctx.registry, registry) end
  return registry
end

function M.reconcile(ctx)
  return fs.with_lock(ctx.registry, function() return recover(ctx, assert(M.registry(ctx))) end)
end

-- Send the request to the worker that owns this run. An editor may reopen the
-- history long after a PID stored in it has been reused.
function M.stop(ctx, id)
  return fs.with_lock(ctx.registry, function()
    local registry = assert(M.registry(ctx))
    local dir = M.directory(ctx, id)
    local run = assert(M.record(dir))
    if not M.is_active(run) then return nil, ("Run #%d is %s"):format(id, run.status) end
    if not run.can_stop then return nil, "This run was launched before Stop was available" end
    if exited(run.worker_pid) then return nil, "The worker for this run has exited" end
    for _, entry in ipairs(registry.runs) do
      if entry.id == id then
        if run.status ~= "stopping" then
          run.status = "stopping"
          save_json(dir .. "/run.json", run)
        end
        if entry.status ~= "stopping" then
          entry.status = "stopping"
          save_json(ctx.registry, registry)
        end
        return true
      end
    end
    return nil, ("Run #%d is no longer active"):format(id)
  end)
end

-- The worker records the result even if the editor that launched it has exited.
function M.finish(ctx, run, status, detail)
  return fs.with_lock(ctx.registry, function()
    save_attempt(ctx, run, status, detail, 500)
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
          for _, entry in ipairs((M.registry(ctx) or {}).runs or {}) do
            published[entry.id] = entry
          end
        end
        run = published[run.id]
      end
      if run then table.insert(records, run) end
    end
  end
  table.sort(records, function(a, b)
    if M.is_active(a) ~= M.is_active(b) then return M.is_active(a) end
    return a.id > b.id
  end)
  return records
end

function M.by_comment(active, path)
  local by_id = {}
  for _, run in ipairs(active) do
    if run.review_file == path then
      for _, comment in ipairs(run.comments) do
        by_id[comment.id] = run
      end
    end
  end
  return by_id
end

function M.handoff(ids, path, ctx, active, run, options)
  local task = string.format("Please review %s in `%s`. ", table.concat(ids, ", "), path)
    .. "Read each comment, then check the current code. "
    .. "If a line has moved, use the saved code excerpt when available to locate it.\n\n"
    .. "Address only the IDs in this handoff. Answer questions directly without assuming they require edits. "
    .. "Make the smallest changes needed. Skip unrelated refactoring, cleanup and speculative improvements. "
    .. "Preserve manual edits and intentional reversions. Follow the reviewer's latest instructions "
    .. "when they supersede earlier decisions. If the intended behavior is unclear, ask for clarification "
    .. "before changing it. Run relevant checks and report the outcome by ID, including anything already fixed. "
    .. "Leave the review statuses as they are."
  if run and run.resumed_from then
    task = task
      .. ("\n\nContinue from run #%d. "):format(run.resumed_from)
      .. "Use the conversation history to understand earlier decisions and the current files to see what changed. "
      .. "Do not restore your earlier implementation unless the latest feedback calls for it."
  end
  for _, id in ipairs(ids) do
    local item = options and options.requests and options.requests[id]
    if item then
      for _, message in ipairs(replies.conversation(item)) do
        if message.text then
          task = task .. "\n\nReviewer reply for " .. id .. " (" .. message.date .. "):\n" .. message.text
        elseif message == replies.latest(item) then
          task = task .. "\n\nPrevious attempt for " .. id .. ":\n" .. table.concat(replies.lines(message), "\n")
        end
      end
    end
  end
  if options and options.instructions then task = task .. "\n\nReviewer follow-up: " .. options.instructions end
  local contract = replies.prompt
  if not ctx then return task .. "\n\n" .. contract end
  local comparison = ctx.base and ("committed changes in " .. ctx.base .. "...HEAD")
    or "staged and unstaged changes against HEAD (git diff HEAD) and non-ignored untracked files (git ls-files --others --exclude-standard)"
  local lines = {
    task,
    "Work directly in " .. ctx.root .. ". Inspect " .. comparison .. " in this checkout.",
    "For context, look up earlier decisions in the review file or in "
      .. ctx.dir
      .. "/runs/<number>/run.json (results by ID, files and checks). "
      .. "Use the thread identity when IDs have been reused. Verify earlier claims against current code. "
      .. "Only act on selected threads. Preserve resolved decisions unless the reviewer overrides them.",
    "Before each edit, read the current file and check "
      .. ctx.registry
      .. " for other active runs if the registry exists.",
    "Preserve existing changes. If edits overlap on the same lines, report the overlap by comment ID.",
  }
  if run then table.insert(lines, 1, ("You are %s, run #%d."):format(run.agent, run.id)) end
  for _, other in ipairs(active) do
    local comments = {}
    for _, c in ipairs(other.comments) do
      table.insert(comments, c.id .. " (" .. c.file .. ")")
    end
    table.insert(
      lines,
      ("Active: %s #%d is addressing %s in %s."):format(
        other.agent,
        other.id,
        table.concat(comments, ", "),
        other.review_file
      )
    )
  end
  table.insert(lines, contract)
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
      return result.pid, result.agent_pid, result.can_stop
    end
    uv.sleep(5)
  until uv.hrtime() > deadline
  error("Background worker did not acknowledge startup")
end

-- A concurrent assignment is handled by overlap confirmation. A changed
-- request or location needs a new review of the checklist.
local function same_request(before, current)
  for _, key in ipairs({
    "thread",
    "file",
    "line",
    "end_line",
    "line_ref",
    "anchor",
    "severity",
    "issue",
    "requested_change",
    "feedback",
    "replies",
  }) do
    if not vim.deep_equal(before[key], current[key]) then return false end
  end
  return true
end

M.stale = "Handoff changed. Try again."

function M.launch(ctx, agent, ids, confirmed, options)
  if not ctx then return nil, "Open a Git checkout to launch an agent" end
  if #ids == 0 then return nil, "Select at least one comment to run" end
  if not fs.mkdir(ctx.dir, 448) then return nil, "Could not create " .. ctx.dir end
  local selected = {}
  for _, id in ipairs(ids) do
    selected[id] = true
  end
  return fs.with_lock(ctx.registry, function()
    local registry = recover(ctx, assert(M.registry(ctx)))
    local provider = not (options and options.custom) and agents.preset(agent) or nil
    local session = provider and not (options and options.new_session) and M.session(ctx, agent) or nil
    if M.is_active(session) then
      return nil, ("%s #%d is still running. Wait or press n for a new session."):format(agent.name, session.id)
    end
    if options and options.session_uid ~= nil and options.session_uid ~= (session and session.uid or false) then
      return nil, "Agent session changed. Check the handoff and press Ctrl-R again."
    end
    local overlap = conflicts(registry.runs, ctx.review_file, selected, confirmed)
    if overlap then return nil, overlap end
    return fs.with_lock(ctx.review_file, function()
      local buf = vim.fn.bufnr(ctx.review_file)
      if buf >= 0 and vim.bo[buf].modified then return nil, "Save or discard changes to the review buffer first" end
      local original = assert(store.load(ctx.review_file))
      local items = vim.deepcopy(original)
      local comments = {}
      local uid = vim.fn.sha256(ctx.dir .. ":" .. uv.hrtime() .. ":" .. uv.os_getpid()):sub(1, 24)
      local now = require("locoreview.util").now_utc()
      for _, item in ipairs(items) do
        if selected[item.id] then
          local thread = options and options.threads and options.threads[item.id]
          if thread and thread ~= item.thread then return nil, M.stale end
          local expected = options and options.requests and options.requests[item.id]
          if expected and not same_request(expected, item) then return nil, M.stale end
          if item.status ~= "open" then return nil, M.stale end
          item.thread = item.thread or uid .. "-" .. item.id
          table.insert(comments, { id = item.id, file = item.file, thread = item.thread })
          item.assigned_to, item.updated_at = agent.name, now
        end
      end
      if #comments ~= #ids then return nil, M.stale end

      local id = registry.last_id + 1
      while uv.fs_stat(M.directory(ctx, id)) do
        id = id + 1
      end
      local dir = M.directory(ctx, id)
      vim.fn.mkdir(dir, "p", 448)
      local command, model = agents.command(agent, provider, session and session.session_id)
      ---@type Locoreview.Run
      local run = {
        id = id,
        uid = uid,
        agent = agent.name,
        provider = provider,
        session_id = session and session.session_id,
        resumed_from = session and session.id,
        configured_model = model or (provider and agents.defaults(provider, ctx.root)),
        review_file = ctx.review_file,
        root = ctx.root,
        instructions = options and options.instructions,
        status = "starting",
        started = os.time(),
        comments = comments,
      }
      local assigned = false
      local ok, err = pcall(function()
        save_json(dir .. "/run.json", run)
        assert(
          fs.write(dir .. "/prompt.md", M.handoff(ids, ctx.review_file, ctx, registry.runs, run, options)),
          "Could not save handoff"
        )
        run.worker_pid, run.agent_pid, run.can_stop = start_worker(ctx, dir, command)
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
      if provider then
        latest[ctx.root] = latest[ctx.root] or {}
        latest[ctx.root][agent.name] = { id = id, uid = uid, provider = provider }
      end
      return run
    end)
  end, 500)
end

return M
