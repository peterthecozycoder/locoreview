local markdown = require("locoreview.markdown")
local M = {}

local function id_number(id)
  local n = tostring(id or ""):match("^RV%-(%d+)$")
  return tonumber(n) or 0
end

local function append_block(lines, key, text)
  table.insert(lines, key .. ":")
  local value = tostring(text or "")
  if value ~= "" then
    for line in (value .. "\n"):gmatch("([^\n]*)\n") do
      table.insert(lines, markdown.escape_line(line))
    end
  end
end

function M.format(items)
  local sorted = {}
  for _, item in ipairs(items or {}) do
    table.insert(sorted, item)
  end
  table.sort(sorted, function(a, b) return id_number(a.id) < id_number(b.id) end)

  -- Keep legacy comments at the top. Revisiting a commit reuses its section.
  local sections, groups = { "" }, { [""] = {} }
  for _, item in ipairs(sorted) do
    local key = item.commit or ""
    if not groups[key] then
      groups[key] = {}
      table.insert(sections, key)
    end
    table.insert(groups[key], item)
  end
  local lines = { "# Review Comments", "" }
  local function append_item(item)
    table.insert(lines, (item.commit and "### " or "## ") .. item.id)
    table.insert(lines, "file: " .. tostring(item.file or ""))
    table.insert(lines, "line: " .. tostring(item.line or ""))
    table.insert(lines, "end_line: " .. (item.end_line and tostring(item.end_line) or ""))
    if item.anchor then table.insert(lines, "anchor: " .. vim.json.encode(item.anchor)) end
    if item.line_ref == "old" then table.insert(lines, "line_ref: old") end
    if item.intent then table.insert(lines, "intent: " .. item.intent) end
    table.insert(lines, "severity: " .. tostring(item.severity or ""))
    table.insert(lines, "status: " .. tostring(item.status or ""))
    table.insert(lines, "author: " .. (item.author or ""))
    if item.thread then table.insert(lines, "thread: " .. item.thread) end
    if item.assigned_to then table.insert(lines, "assigned_to: " .. item.assigned_to) end
    if item.assigned_run_uid then table.insert(lines, "assigned_run_uid: " .. item.assigned_run_uid) end
    table.insert(lines, "created_at: " .. tostring(item.created_at or ""))
    table.insert(lines, "updated_at: " .. tostring(item.updated_at or ""))
    table.insert(lines, "")
    append_block(lines, "issue", item.issue or "")
    table.insert(lines, "")
    if item.requested_change and item.requested_change ~= "" then
      append_block(lines, "requested_change", item.requested_change)
      table.insert(lines, "")
    end
    for _, note in ipairs(item.feedback or {}) do
      table.insert(lines, "reviewer_reply: " .. vim.json.encode(note))
    end
    for _, reply in ipairs(item.replies or {}) do
      table.insert(lines, "agent_reply: " .. vim.json.encode(reply))
    end
    table.insert(lines, "---")
    table.insert(lines, "")
  end

  for _, key in ipairs(sections) do
    if key ~= "" then
      table.insert(lines, "## Commit " .. key)
      table.insert(lines, "")
    end
    for _, item in ipairs(groups[key]) do
      append_item(item)
    end
  end
  return table.concat(lines, "\n")
end

return M
