local M = {}
local fixes = require("locoreview.fixes")

M.prompt = [[End your final response with one fenced JSON block in this format:
```json
{"results":[{"id":"<assigned ID>","outcome":"<outcome>","summary":"<short summary>","files":[],"checks":[],"locations":[{"file":"relative/path","start_line":1,"end_line":3,"role":"primary"}]}]}
```
Include exactly one entry per assigned ID. Use addressed, already_fixed, needs_clarification, or unable_to_address.
For each fix give one primary implementation range, then related and test ranges as needed (roles primary, related, test).
Use final checkout paths relative to the repo and inclusive 1-based lines. Re-read before reporting. Limit each range to 200 lines and each result to 12 locations. Use [] if deleted or uncertain.
Write each JSON summary as a self-contained reply in the review thread. Answer any question directly, give your judgment, and explain why using the code. Use addressed for a fully answered question.
For changes, briefly explain what changed and where, what you tested and the results. State anything incomplete or unverified. For existing implementations, point to the relevant code. List only files you changed and checks you ran with their results as strings. Use [] when none. Leave the review file untouched.]]

local labels = {
  addressed = "Addressed",
  already_fixed = "Already fixed",
  needs_clarification = "Needs clarification",
  unable_to_address = "Unable to address",
}

function M.label(result) return result and labels[result.outcome] or "No structured reply" end

function M.latest(item) return item.replies and item.replies[#item.replies] end

function M.feedback(item) return item.feedback and item.feedback[#item.feedback] end

-- Keep each reviewer message next to the attempt it responds to.
function M.conversation(item)
  local history = {}
  local function notes(uid)
    for _, note in ipairs(item.feedback or {}) do
      if note.after == uid then table.insert(history, note) end
    end
  end
  notes(nil)
  for _, reply in ipairs(item.replies or {}) do
    table.insert(history, reply)
    notes(reply.uid)
  end
  return history
end

-- The review file travels with the checkout. Local history may be missing.
function M.pending(item)
  local reply = M.latest(item)
  -- Older review files only recorded an agent name.
  if
    item.status == "open"
    and reply
    and reply.status == "finished"
    and item.assigned_to == reply.agent
    and (not item.assigned_run_uid or item.assigned_run_uid == reply.uid)
  then
    return reply.run
  end
end

local function short(value)
  return type(value) == "string" and #value <= 2048 and value:find("%S") and not value:find("%z")
end

local function strings(values)
  if type(values) ~= "table" or not vim.islist(values) then return false end
  for _, value in ipairs(values) do
    if not short(value) then return false end
  end
  return true
end

local function valid(result)
  return labels[result.outcome] and short(result.summary) and strings(result.files) and strings(result.checks)
end

-- Only the final fence can be a report. Never search backwards for a valid
-- example when the actual response is malformed.
function M.parse(text, comments, root, before)
  local assigned, seen, results = {}, {}, {}
  for _, comment in ipairs(comments) do
    assigned[comment.id] = true
  end
  local body
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    if line:match("^%s*```[Jj][Ss][Oo][Nn]%s*$") then
      body = {}
    elseif body then
      table.insert(body, line)
    end
  end
  if not body then return results end
  while #body > 0 and body[#body]:match("^%s*$") do
    table.remove(body)
  end
  if #body == 0 or not table.remove(body):match("^%s*```%s*$") then return results end
  local ok, report = pcall(vim.json.decode, table.concat(body, "\n"))
  if not ok or type(report) ~= "table" or type(report.results) ~= "table" or not vim.islist(report.results) then
    return results
  end
  local read = root and fixes.checkout(root)
  for _, result in ipairs(report.results) do
    if type(result) == "table" and assigned[result.id] then
      local id = result.id
      if seen[id] then
        results[id] = { ambiguous = true }
      elseif valid(result) then
        results[id] =
          { outcome = result.outcome, summary = result.summary, files = result.files, checks = result.checks }
        if read then
          local captured, locations = pcall(fixes.capture, read, results[id], before and before[id], result.locations)
          if captured then results[id].locations = locations end
        end
      end
      seen[id] = true
    end
  end
  return results
end

local function natural(value) return type(value) == "number" and value >= 0 and value % 1 == 0 end

function M.decode(json)
  local ok, r = pcall(vim.json.decode, json)
  if
    ok
    and type(r) == "table"
    and short(r.agent)
    and short(r.uid)
    and short(r.date)
    and natural(r.run)
    and natural(r.started)
    and natural(r.elapsed)
    and (not r.instructions or type(r.instructions) == "string")
    and short(r.status)
  then
    if r.locations ~= nil and not fixes.saved(r.locations) then return end
    if r.outcome ~= nil then
      if valid(r) then return r end
    elseif r.summary == nil and r.files == nil and r.checks == nil then
      return r
    end
  end
end

function M.attach(items, run)
  local assigned, changed = {}, false
  for _, c in ipairs(run.comments) do
    assigned[c.id] = c.thread
  end
  for _, item in ipairs(items) do
    if item.thread and assigned[item.id] == item.thread then
      local history = item.replies or {}
      local exists = false
      for _, r in ipairs(history) do
        if r.uid == run.uid then exists = true end
      end
      if not exists then
        local r = vim.deepcopy(run.results[item.id] or {})
        r.uid, r.agent, r.run, r.status = run.uid, run.agent, run.id, run.status
        r.instructions = run.instructions
        r.date = os.date("!%Y-%m-%dT%H:%M:%SZ", run.ended)
        r.started, r.elapsed = run.started, math.max(0, run.ended - run.started)
        table.insert(history, r)
        table.sort(history, function(a, b)
          if a.started == b.started then return a.run < b.run end
          return a.started < b.started
        end)
        item.replies, changed = history, true
      end
    end
  end
  return changed
end

-- Reports, cards and follow-up prompts use the same wording and line breaks.
function M.details(result)
  local lines = {}
  local function append(text) vim.list_extend(lines, vim.split(text, "\n", { plain = true })) end
  if result and result.outcome then
    append(result.summary)
    local covered, extra = {}, {}
    for _, loc in ipairs(result.locations or {}) do
      covered[loc.file] = true
      append(
        ("%s %s · %s:%d-%d"):format(
          loc.inferred and "Inferred" or "Reported",
          loc.role,
          loc.file,
          loc.start_line,
          loc.end_line
        )
      )
    end
    for _, file in ipairs(result.files) do
      if not covered[file] then table.insert(extra, file) end
    end
    if #extra > 0 then append("Reported files: " .. table.concat(extra, ", ")) end
    for _, check in ipairs(result.checks) do
      append("Reported check: " .. check)
    end
  end
  return lines
end

function M.lines(r)
  local status = r.status == "finished" and "" or " · " .. r.status .. (r.outcome and " · Partial" or "")
  local lines = { ("%s #%d · %ds%s"):format(r.agent, r.run, r.elapsed, status) }
  if r.instructions then table.insert(lines, "Run instructions: " .. r.instructions) end
  if not r.outcome then
    table.insert(lines, (r.ambiguous and "Duplicate ID · " or "") .. "No structured reply")
  else
    lines[1] = lines[1] .. " · Reported " .. labels[r.outcome]
    vim.list_extend(lines, M.details(r))
  end
  return lines
end

return M
