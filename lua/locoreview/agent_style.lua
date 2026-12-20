local M = vim.tbl_extend("force", {}, require("locoreview.panel"))
local api = vim.api
local diff = require("locoreview.diff_style")
local ns = M.ns

function M.prompt(buf, lines, offset)
  local contract = false
  for i, line in ipairs(lines) do
    local row = i + (offset or 0)
    if line:match("^End your final response") then contract = true end
    if
      line:match("^Reviewer reply for ")
      or line:match("^Reviewer follow%-up:")
      or line:match("^Previous attempt for ")
    then
      M.line(buf, row, "LocoReviewHunk")
    elseif line:match("^Active:") then
      M.span(buf, row, 0, #line, "DiagnosticWarn")
    elseif contract then
      M.span(buf, row, 0, #line, "LocoReviewSubtle")
    else
      for start, stop in line:gmatch("()RV%-%d+()") do
        M.span(buf, row, start - 1, stop - 1, "LocoReviewAction")
      end
      for start, stop in line:gmatch("()`[^`]+`()") do
        M.span(buf, row, start - 1, stop - 1, "Directory")
      end
    end
  end
end

function M.waiting(buf, row, active)
  M.clear(buf, row - 1)
  api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
    virt_text = { { active and " Waiting for output…" or " No output recorded.", "LocoReviewSubtle" } },
    virt_text_pos = "overlay",
  })
end

local operations =
  { Updated = true, Added = true, Deleted = true, Edit = true, Read = true, Write = true, Search = true }

-- Style only formatted output. The last line is provisional until its newline
-- arrives, so retain the parsing state immediately before it.
function M.output(buf, first, lines, state)
  -- A refresh can split a replacement block between the old and new lines.
  -- Repaint just that unfinished block when more of the patch arrives.
  if state.block and lines[1]:match("^[+-]") then
    local previous = api.nvim_buf_get_lines(buf, state.block - 1, first - 1, false)
    first, lines = state.block, vim.list_extend(previous, lines)
    M.clear(buf, first - 1)
  end
  local hunk, command, space = state.hunk, state.command, state.space
  local block
  local numbers = {}
  for i, text in ipairs(lines) do
    local row = first + i - 1
    if i == #lines then state = { hunk = hunk, command = command, space = space, block = block } end
    local prefix = text:sub(1, 1)
    local operation = operations[text:match("^(%a+)  ")]
    if text:match("^@@") or text:match("^```diff%s*$") then
      hunk = true
      M.line(buf, row, "LocoReviewHunk")
    elseif text:match("^diff %-%-git ") or text:match("^%-%-%- ") or text:match("^%+%+%+ ") then
      hunk = false
      M.line(buf, row, "LocoReviewFile")
    elseif hunk and (prefix == "+" or prefix == "-") then
      block = block or row
      local add = prefix == "+"
      numbers[i] = add and { "", 1 } or { 1, "" }
      M.line(buf, row, add and "LocoReviewAdd" or "LocoReviewDelete")
    elseif not hunk or (prefix ~= " " and prefix ~= "\\") then
      hunk = false
      if text:match("^%$ ") or operation then
        command = not operation
        if space then
          api.nvim_buf_set_extmark(buf, ns, row - 1, 0, { virt_lines = { { { " " } } }, virt_lines_above = true })
        end
        if operation then
          M.line(buf, row, "LocoReviewFile")
        else
          M.span(buf, row, 0, #text, "LocoReviewAction")
        end
      elseif text:match("^Exit ") or text:match("^Error · ") then
        command = false
        M.span(buf, row, 0, #text, text == "Exit 0" and "LocoReviewSubtle" or "DiagnosticError")
      elseif command or text == "Session started" then
        M.span(buf, row, 0, #text, "LocoReviewSubtle")
        if command and text ~= "" then
          api.nvim_buf_set_extmark(buf, ns, row - 1, 0, { virt_text = { { "  " } }, virt_text_pos = "inline" })
        end
      end
    end
    if not numbers[i] then block = nil end
    space = text ~= ""
  end
  diff.replacements(buf, ns, { lines = lines, numbers = numbers }, first - 1)
  return state
end

return M
