local M = {}

local util = require("locoreview.util")

M.STATUS = {
  open = "open",
  fixed = "fixed",
  blocked = "blocked",
  wontfix = "wontfix",
}

M.SEVERITY_ORDER = { high = 1, medium = 2, low = 3 }
M.SEVERITY = {
  low = "low",
  medium = "medium",
  high = "high",
}

M.INTENTS = { question = "Question", suggestion = "Suggestion", bug = "Bug", nit = "Nit" }

M.VALID_TRANSITIONS = {
  open = {
    fixed = true,
    blocked = true,
    wontfix = true,
  },
  fixed = {
    open = true,
  },
  blocked = {
    open = true,
  },
  wontfix = {
    open = true,
  },
}

local function is_status(value) return type(value) == "string" and M.STATUS[value] ~= nil end

local function is_severity(value) return type(value) == "string" and M.SEVERITY[value] ~= nil end

---@class Locoreview.Comment
---@field id string
---@field thread? string Persistent identity, absent on legacy comments.
---@field commit? string
---@field file string
---@field line integer
---@field end_line? integer
---@field line_ref "old"|"new"
---@field anchor? Locoreview.Anchor
---@field intent? "question"|"suggestion"|"bug"|"nit"
---@field severity "low"|"medium"|"high"
---@field status "open"|"fixed"|"blocked"|"wontfix"
---@field issue string
---@field requested_change string
---@field author? string
---@field assigned_to? string
---@field assigned_run_uid? string
---@field replies? table[]
---@field feedback? table[]
---@field created_at string
---@field updated_at string

---@return Locoreview.Comment? item, string? error
function M.new_item(fields)
  if type(fields) ~= "table" then return nil, "fields must be a table" end

  if type(fields.file) ~= "string" or fields.file == "" then return nil, "missing required field: file" end

  if fields.file:find("[\r\n]") then return nil, "Review paths cannot contain line breaks" end
  if fields.file:match("^%s") or fields.file:match("%s$") then
    return nil, "Review paths cannot start or end with whitespace"
  end

  local line = tonumber(fields.line)
  if not line or line < 1 or line % 1 ~= 0 then return nil, "missing required field: line" end

  if fields.intent ~= nil and not M.INTENTS[fields.intent] then return nil, "invalid comment intent" end
  if not is_severity(fields.severity) then return nil, "missing or invalid required field: severity" end

  if not is_status(fields.status) then return nil, "missing or invalid required field: status" end

  if type(fields.issue) ~= "string" or util.trim(fields.issue) == "" then
    return nil, "missing required field: issue"
  end

  local end_line = tonumber(fields.end_line)
  if fields.end_line ~= nil and (not end_line or end_line < line or end_line % 1 ~= 0) then
    return nil, "end_line must be an integer at or after line"
  end
  if fields.requested_change ~= nil and type(fields.requested_change) ~= "string" then
    return nil, "requested_change must be a string"
  end
  if fields.assigned_to ~= nil and (type(fields.assigned_to) ~= "string" or fields.assigned_to:find("%c")) then
    return nil, "assigned_to must be a single-line name"
  end

  local created_at = fields.created_at or util.now_utc()
  local updated_at = fields.updated_at or created_at

  if fields.anchor ~= nil and not require("locoreview.anchor").valid(fields.anchor) then
    return nil, "invalid content anchor"
  end

  local line_ref = fields.line_ref
  if line_ref ~= "old" then line_ref = "new" end

  return {
    id = fields.id,
    anchor = fields.anchor,
    commit = fields.commit,
    file = fields.file,
    line = line,
    line_ref = line_ref,
    end_line = tonumber(fields.end_line),
    severity = fields.severity,
    intent = fields.intent,
    status = fields.status,
    issue = fields.issue,
    requested_change = fields.requested_change or "",
    author = fields.author,
    thread = fields.thread,
    replies = fields.replies,
    feedback = fields.feedback,
    assigned_run_uid = fields.assigned_run_uid,
    assigned_to = fields.assigned_to ~= "" and fields.assigned_to or nil,
    created_at = created_at,
    updated_at = updated_at,
  }
end

function M.is_valid_transition(from, to)
  return M.VALID_TRANSITIONS[from] ~= nil and M.VALID_TRANSITIONS[from][to] == true
end

return M
