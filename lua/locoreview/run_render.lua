local M = {}
local style = require("locoreview.agent_style")
local replies = require("locoreview.replies")
local width = vim.fn.strdisplaywidth

function M.duration(run)
  local seconds = math.max(0, (run.ended or os.time()) - run.started)
  if seconds < 60 then return seconds .. "s" end
  return ("%dm %02ds"):format(math.floor(seconds / 60), seconds % 60)
end

function M.reported(run)
  local files, seen = {}, {}
  for _, comment in ipairs(run.comments) do
    local result = (run.results or {})[comment.id]
    for _, path in ipairs(result and result.files or {}) do
      if not seen[path] then
        table.insert(files, path)
        seen[path] = true
      end
    end
  end
  return files
end

local statuses = {
  running = { "●", "LocoReviewAction" },
  stopping = { "◌", "DiagnosticWarn" },
  stopped = { "–", "LocoReviewSubtle" },
  finished = { "✓", "DiagnosticOk" },
  failed = { "×", "DiagnosticError" },
  interrupted = { "!", "DiagnosticWarn" },
}

local function run_line(entry, cells, agent_width)
  local run = entry.run
  local icon, color = unpack(statuses[run.status] or { "·", "LocoReviewSubtle" })
  local prefix = (" %s  #%-4d "):format(icon, run.id)
  local agent = style.pad(style.clip(run.agent, agent_width), agent_width)
  local left = prefix .. agent .. "  "
  local time = M.duration(run)
  local room = cells - width(time) - 1
  local state = run.status
  if entry.pending > 0 then
    local ready = entry.pending .. " ready"
    state = width(left .. "finished · " .. ready) < room and ("finished · " .. ready) or ready
    color = "LocoReviewAction"
  end
  local text = left .. state
  if width(text) >= room then
    local compact = style.clip(("#%d  %s  %s"):format(run.id, run.agent, state), cells - 1)
    return compact, function(buf, row) style.span(buf, row, 0, #compact, color) end
  end
  local count = #M.reported(run)
  if count > 0 then
    local files = (" · %d reported file%s"):format(count, count == 1 and "" or "s")
    if width(text .. files) + 2 <= room then text = text .. files end
  end
  local ids = {}
  for _, comment in ipairs(run.comments) do
    table.insert(ids, comment.id)
  end
  local comments = table.concat(ids, ", ")
  if width(text .. comments) + 4 > room then comments = ("%d comment%s"):format(#ids, #ids == 1 and "" or "s") end
  if width(text .. comments) + 4 <= room then text = text .. "  " .. comments end
  local line = style.pad(text, room) .. time
  return line,
    function(buf, row)
      style.span(buf, row, 1, 1 + #icon, color)
      style.span(buf, row, #prefix, #prefix + #agent, "LocoReviewStrong")
      style.span(buf, row, #left, #left + #state, color)
      style.span(buf, row, #left + #state, #line, "LocoReviewSubtle")
    end
end

function M.list(buf, cells, buckets, previews, selected, preview_row, set_lines)
  local lines, ids, marks = {}, {}, {}
  local target, agent_width = nil, 6
  for _, bucket in ipairs(buckets) do
    for _, entry in ipairs(bucket) do
      agent_width = math.max(agent_width, width(entry.run.agent))
    end
  end
  agent_width = math.min(agent_width, 18, math.floor(cells / 4))
  for i, bucket in ipairs(buckets) do
    if #bucket > 0 then
      local label = ({ "Active", "Ready for review", "History" })[i]
      table.insert(lines, " " .. label)
      marks[#lines] = function(b, row) style.line(b, row, "LocoReviewFile") end
    end
    for _, entry in ipairs(bucket) do
      local id = entry.run.id
      local row = #lines + 1
      lines[row], marks[row] = run_line(entry, cells, agent_width)
      ids[row] = id
      if not target or id == selected then target = row end
      local preview = previews[id]
      if preview ~= "" then
        table.insert(lines, style.clip((cells >= 42 and "          " or "    ") .. preview:gsub("%s+", " "), cells - 1))
        ids[row + 1] = id
        if id == selected and preview_row then target = row + 1 end
      end
    end
  end
  if #lines == 0 then
    lines = { "", "  No agent runs in this checkout yet.", "  Use H in the diff to assign comments." }
  end
  set_lines(0, lines)
  for row, line in ipairs(lines) do
    if marks[row] then
      marks[row](buf, row)
    else
      style.span(buf, row, 0, #line, "LocoReviewSubtle")
    end
  end
  return ids, target or 2
end

local outcomes = {
  addressed = "DiagnosticOk",
  already_fixed = "DiagnosticOk",
  needs_clarification = "DiagnosticWarn",
  unable_to_address = "DiagnosticError",
}

function M.report_header(run)
  local addressed, fixed, attention = 0, 0, 0
  for _, comment in ipairs(run.comments) do
    local result = (run.results or {})[comment.id]
    if result and result.outcome == "addressed" then
      addressed = addressed + 1
    elseif result and result.outcome == "already_fixed" then
      fixed = fixed + 1
    else
      attention = attention + 1
    end
  end
  local parts = { " Agent report", #run.comments .. (#run.comments == 1 and " comment" or " comments") }
  if addressed > 0 then table.insert(parts, addressed .. " addressed") end
  if fixed > 0 then table.insert(parts, fixed .. " already fixed") end
  if attention > 0 then
    table.insert(parts, attention .. (attention == 1 and " needs attention" or " need attention"))
  end
  local lines = { table.concat(parts, " · "), "" }
  if run.patch then
    local p = run.patch
    lines[2] = (" P Changes during run  ·  %d %s   +%d -%d"):format(
      p.count,
      p.count == 1 and "file" or "files",
      p.added,
      p.removed
    )
    if run.overlap then table.insert(lines, " Overlapping runs · changes can include other agents") end
    table.insert(lines, "")
  elseif run.patch_error then
    table.insert(lines, " " .. run.patch_error)
  end
  local model = run.model or run.configured_model
  if model or run.resumed_from then
    local label = model and ((run.model and "Model  " or "Configured model  ") .. model) or ""
    if run.resumed_from then
      label = label .. (model and " · " or "") .. "Continued from #" .. run.resumed_from
    end
    table.insert(lines, " " .. label)
    table.insert(lines, "")
  end
  return lines
end

function M.report(buf, run, lines, set_lines)
  local ids, headers = {}, {}
  for _, comment in ipairs(run.comments) do
    local result = (run.results or {})[comment.id]
    local label = replies.label(result)
    if result and result.ambiguous then label = "Duplicate ID · " .. label end
    local first = #lines + 1
    table.insert(lines, comment.id .. " · " .. label)
    headers[first] = outcomes[result and result.outcome] or "DiagnosticWarn"
    for _, line in ipairs(replies.details(result)) do
      table.insert(lines, "  " .. line)
    end
    for row = first, #lines do
      ids[row] = comment.id
    end
    table.insert(lines, "")
  end
  set_lines(0, lines)
  style.span(buf, 1, 0, #" Agent report", "LocoReviewAction")
  for row, line in ipairs(lines) do
    if row == 2 and run.patch then
      style.span(buf, row, 1, #" P Changes during run", "LocoReviewAction")
      local first, last = line:find("%+%d+")
      style.span(buf, row, first - 1, last, "LocoReviewAddCount")
      style.span(buf, row, last + 1, #line, "LocoReviewDeleteCount")
    elseif row == 3 and run.overlap and run.patch then
      style.line(buf, row, "DiagnosticWarn")
    elseif headers[row] then
      style.line(buf, row, "LocoReviewFile")
      style.span(buf, row, #ids[row] + #" · ", #line, headers[row])
    elseif ids[row] then
      local prefix = line:match("^  Reported %a+: ")
        or line:match("^  Reported %a+ · ")
        or line:match("^  Inferred %a+ · ")
      if prefix then
        style.span(buf, row, 0, #prefix, "LocoReviewSubtle")
        if prefix ~= "  Reported check: " then style.span(buf, row, #prefix, #line, "Directory") end
      end
    elseif line == "Checks unknown" then
      style.span(buf, row, 0, #line, "DiagnosticWarn")
    end
  end
  return ids
end

return M
