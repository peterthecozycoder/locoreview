-- Local UI preferences. Never put cursor positions or source text in review.md.
local M = {}
local fs = require("locoreview.fs")

local function filename(ctx, kind)
  local key = vim.fn.sha256(ctx.review_file .. "\n" .. (ctx.base or ""))
  return ctx.dir .. "/" .. kind .. "-" .. key .. ".json"
end

function M.read(ctx, kind)
  if not ctx then return end
  local data = fs.read(filename(ctx, kind))
  if not data then return end
  local ok, value = pcall(vim.json.decode, data)
  if ok and type(value) == "table" then return value end
end

function M.write(ctx, kind, value)
  if ctx then return fs.write(filename(ctx, kind), vim.json.encode(value) .. "\n") end
end

function M.capture(state)
  local layout = state.layout
  if not state.ctx or not layout.contexts then return end
  local row, column = unpack(vim.api.nvim_win_get_cursor(state.win))
  local context, loc = layout.contexts[row], layout.rows[row]
  if not context or not context.file then return end
  local cards = layout.cards[row] or (context.placement and loc.comments)
  local item = cards and cards[1]
  return {
    row = row,
    column = column,
    file = context.file,
    side = loc and loc.side,
    line = loc and loc.line,
    hash = vim.fn.sha256(vim.api.nvim_buf_get_lines(state.buf, row - 1, row, false)[1]),
    id = item and item.id,
    thread = item and item.thread,
  }
end

function M.restore(layout, saved, lines)
  if not saved or type(saved.row) ~= "number" or type(saved.file) ~= "string" then return 1 end
  if saved.side and type(saved.line) ~= "number" then return 1 end
  local function exact(row)
    local col = tonumber(saved.column) or 0
    return row, math.max(0, math.min(math.floor(col), #lines[row]))
  end
  local entry = layout.positions[saved.id]
  if
    entry
    and (
      saved.thread and saved.thread == entry.item.thread
      or not saved.thread
        and entry.file == saved.file
        and entry.item.line_ref == saved.side
        and entry.item.line == saved.line
    )
  then
    return exact(entry.row)
  end
  local next_row = layout.file_rows[saved.file] or saved.row
  for row, context in ipairs(layout.contexts) do
    if context.file == saved.file then
      local loc = layout.rows[row]
      if
        (loc and loc.side) == saved.side
        and (loc and loc.line) == saved.line
        and vim.fn.sha256(lines[row]) == saved.hash
      then
        return exact(row)
      end
      if loc and loc.side == saved.side and loc.line <= saved.line then next_row = row end
    end
  end
  for _, row in ipairs(layout.open_rows) do
    if row >= next_row then return row end
  end
  return layout.open_rows[1] or layout.file_rows[saved.file] or 1
end

return M
