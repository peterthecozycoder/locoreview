local M = {}
local api = vim.api
local diff = require("locoreview.diff_style")
local width = vim.fn.strdisplaywidth
local ns = api.nvim_create_namespace("locoreview.panel")
M.ns = ns

function M.setup(group)
  -- A standalone panel can open before the first diff.
  diff.setup()
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = diff.setup })
end

function M.focus(win, focused)
  local border = focused and "LocoReviewFocus" or "LocoReviewFrame"
  local title = focused and "LocoReviewAction" or "LocoReviewSubtle"
  vim.wo[win].winhighlight = "FloatBorder:"
    .. border
    .. ",FloatTitle:"
    .. title
    .. ",CursorLine:LocoReviewSelected,Folded:LocoReviewHunk"
end

function M.preview_width(columns, margin)
  local target = math.max(100, math.floor(columns * 0.85))
  return math.max(1, math.min(target, columns - margin))
end

function M.clip(text, cells)
  if cells <= 0 then return "" end
  if width(text) <= cells then return text end
  local part = vim.fn.strcharpart(text, 0, cells - 1)
  while width(part) + width("…") > cells and part ~= "" do
    part = vim.fn.strcharpart(part, 0, vim.fn.strchars(part) - 1)
  end
  return part .. "…"
end

function M.pad(text, cells) return text .. string.rep(" ", math.max(0, cells - width(text))) end

function M.footer(labels)
  local chunks = {}
  for i, label in ipairs(labels) do
    local key, action = label:match("^(%S+)(.*)")
    if i > 1 then table.insert(chunks, { " · ", "LocoReviewFrame" }) end
    table.insert(chunks, { (i == 1 and " " or "") .. key, "LocoReviewAction" })
    table.insert(chunks, { action, "LocoReviewSubtle" })
  end
  table.insert(chunks, { " " })
  return chunks
end

function M.clear(buf, start)
  if not start or start == 0 then return api.nvim_buf_clear_namespace(buf, ns, 0, -1) end
  -- A full-width highlight on the previous row ends at (start, 0).
  -- Clearing the range would also remove that row's background.
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, { start, 0 }, -1, {})) do
    api.nvim_buf_del_extmark(buf, ns, mark[1])
  end
end

-- Keep the row background below outcome labels and changed-word highlights.
function M.line(buf, row, group)
  api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
    end_row = row,
    end_col = 0,
    end_right_gravity = false,
    hl_eol = true,
    hl_group = group,
    priority = 50,
  })
end

function M.span(buf, row, start, stop, group)
  if stop > start then
    api.nvim_buf_set_extmark(
      buf,
      ns,
      row - 1,
      start,
      { end_col = stop, hl_group = group, end_right_gravity = false, priority = 100 }
    )
  end
end

function M.tail(text, cells)
  if width(text) <= cells then return text end
  local start = math.max(0, vim.fn.strchars(text) - cells + 1)
  while width(vim.fn.strcharpart(text, start)) > math.max(0, cells - 1) do
    start = start + 1
  end
  return "…" .. vim.fn.strcharpart(text, start)
end

-- Keep the start of the path as well as the filename and line number.
function M.path(text, cells)
  if width(text) <= cells then return text end
  local name = text:match("[^/]+$") or text
  local left = math.floor(cells / 2)
  if width(name) + 1 <= cells then left = math.min(left, cells - width(name) - 1) end
  local head = M.clip(text, left + 1):gsub("…$", "")
  local dir = head:match("^.*/")
  if dir then
    local tail = M.tail(text, cells - width(dir)):match("(/.*)$")
    if tail then return dir .. "…" .. tail end
  end
  return head .. M.tail(text, cells - width(head))
end

function M.path_parts(part, text, cells)
  local path = M.path(text, cells)
  local dir = path:match("^.*/") or ""
  part(dir, "LocoReviewSubtle")
  part(path:sub(#dir + 1), "LocoReviewStrong")
  part(string.rep(" ", cells - width(path)))
end

-- Virtual lines ignore 'wrap'. Split at words where possible and measure terminal cells.
function M.wrap(text, inner, row)
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    line = line:gsub("\t", "    ")
    if vim.fn.strdisplaywidth(line) <= inner then
      row(line)
    else
      local part, cells = "", 0
      for _, char in ipairs(vim.fn.split(line, "\\zs")) do
        local size = vim.fn.strdisplaywidth(char)
        if cells + size > inner then
          -- Carry the last word over unless it needs a whole line by itself.
          local head, tail = (part .. char):match("^(.*%S) +([^ ]*)$")
          row(head or part)
          part = tail or char
          cells = vim.fn.strdisplaywidth(part)
        else
          part, cells = part .. char, cells + size
        end
      end
      if part ~= "" then row(part) end
    end
  end
end

return M
