local M = {}
local api = vim.api

local ui = require("locoreview.ui")
local util = require("locoreview.util")
local CHANGE_HEADER = "## Requested change (optional)"
local next_priority = { low = "medium", medium = "high", high = "low" }
local next_status = { open = "fixed", fixed = "blocked", blocked = "wontfix", wontfix = "open" }

function M.open(item, on_submit)
  local owner = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  local lines = vim.split(item.issue or "", "\n", { plain = true })
  vim.list_extend(lines, { "", CHANGE_HEADER, "" })
  vim.list_extend(lines, vim.split(item.requested_change or "", "\n", { plain = true }))
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  local severity = item.severity or "medium"
  local status = item.id and item.status or nil
  local range = tostring(item.line)
  if item.end_line and item.end_line > item.line then range = range .. "–" .. item.end_line end
  local function title(width)
    local priority = severity:gsub("^%l", string.upper)
    local suffix = (":%s · %s priority · %s "):format(range, priority, ui.statuses[status or "open"])
    local path = item.file
    if vim.fn.strdisplaywidth(path .. suffix) + 1 > width then
      local available = math.max(0, width - vim.fn.strdisplaywidth(suffix) - 2)
      local start = math.max(0, vim.fn.strchars(path) - available)
      while vim.fn.strdisplaywidth(vim.fn.strcharpart(path, start)) > available do
        start = start + 1
      end
      path = "…" .. vim.fn.strcharpart(path, start)
    end
    return " " .. path .. suffix
  end
  local function layout()
    local width = math.max(1, math.min(80, vim.o.columns - 4))
    local height = math.max(1, math.min(16, vim.o.lines - 6))
    local fields = " · Ctrl-G Priority" .. (status and " · Ctrl-T Status" or "")
    local footer = " Ctrl-S Save" .. fields .. " · Ctrl-C Cancel · Esc ? Help "
    if vim.fn.strdisplaywidth(footer) > width then footer = " Ctrl-S Save · Ctrl-C Cancel · Esc ? Help " end
    return {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      width = width,
      height = height,
      row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
      col = math.max(0, math.floor((vim.o.columns - width) / 2)),
      title = title(width),
      title_pos = "center",
      footer = footer,
      footer_pos = "center",
    }
  end
  local win = api.nvim_open_win(buf, true, layout())
  local resize_id = api.nvim_create_autocmd("VimResized", {
    callback = function()
      if api.nvim_win_is_valid(win) then api.nvim_win_set_config(win, layout()) end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function() api.nvim_del_autocmd(resize_id) end,
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  local function close()
    vim.cmd("stopinsert")
    if api.nvim_get_current_win() == win and api.nvim_win_is_valid(owner) then api.nvim_set_current_win(owner) end
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function submit()
    local content = api.nvim_buf_get_lines(buf, 0, -1, false)
    local issue, change = {}, {}
    local target = issue
    for _, line in ipairs(content) do
      if line == CHANGE_HEADER then
        target = change
      else
        table.insert(target, line)
      end
    end
    local fields = {
      issue = util.trim(table.concat(issue, "\n")),
      requested_change = util.trim(table.concat(change, "\n")),
      severity = severity,
      status = status,
    }
    if fields.issue == "" then
      ui.notify("Describe the issue above the requested change before saving", vim.log.levels.WARN)
      return
    end
    if on_submit(fields) then close() end
  end
  local rows = { { "Both modes" } }
  local map = require("locoreview.help").attach(win, "Comment editor", rows)
  local both = { "n", "i" }
  map("<C-s>", submit, "Save and close", both)
  map("<C-g>", function()
    severity = next_priority[severity]
    api.nvim_win_set_config(win, { title = title(api.nvim_win_get_width(win)) })
  end, "Cycle priority", both)
  if status then
    map("<C-t>", function()
      status = next_status[status]
      api.nvim_win_set_config(win, { title = title(api.nvim_win_get_width(win)) })
    end, "Cycle status", both)
  end
  map("<C-c>", close, "Discard draft", both)
  table.insert(rows, { "Insert mode" })
  table.insert(rows, { "Esc", "Normal mode" })
  table.insert(rows, { "? / q", "Type ? or q" })
  table.insert(rows, { "Normal mode" })
  map("q", close, "Discard draft")
  table.insert(rows, { "?", "Show help" })
  api.nvim_win_set_cursor(win, { 1, 0 })
  vim.cmd("startinsert")
  return buf, win
end

return M
