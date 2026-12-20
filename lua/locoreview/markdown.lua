-- Review file syntax shared by the parser and formatter.
local M = {}

M.LEGACY_HEADER = "^##%s+RV%-%d+%s*$"
M.GROUPED_HEADER = "^###%s+RV%-%d+%s*$"
M.ITEM_ID_PATTERN = "^###?%s+(RV%-%d+)%s*$"
M.SEPARATOR_PATTERN = "^%-%-%-%s*$"

M.REQUESTED_CHANGE = "^requested_change:%s*$"
M.REVIEWER_REPLY = "^reviewer_reply: (.*)"
M.AGENT_REPLY = "^agent_reply: (.*)"

local function needs_escape(line)
  return line:sub(1, 1) == "\\"
    or line:match(M.SEPARATOR_PATTERN)
    or line:match(M.ITEM_ID_PATTERN)
    or line:match(M.REQUESTED_CHANGE)
    or line:match(M.REVIEWER_REPLY)
    or line:match(M.AGENT_REPLY)
end

function M.escape_line(line)
  if needs_escape(line) then return "\\" .. line end
  return line
end

function M.unescape_line(line)
  if line:sub(1, 1) == "\\" and needs_escape(line:sub(2)) then return line:sub(2) end
  return line
end

return M
