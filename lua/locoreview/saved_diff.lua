-- Immutable previews use the same lines, gutters and highlighting as a review.
-- No checkout reads, checkpoint writes or review-buffer keymaps.
local M = {}
local api = vim.api
local preview = require("locoreview.preview")
local render = require("locoreview.diff_render")
local style = require("locoreview.diff_style")
local ns = api.nvim_create_namespace("locoreview.saved_diff")

local function show(files, title, help, focus)
  local rendered = render.build(files, {})
  local layout = rendered.layout
  table.insert(help, { "[f / ]f", "Previous / next file" })
  table.insert(help, { "[c / ]c", "Previous / next change" })
  preview.open(rendered.lines, title, help)
  vim.wo.number, vim.wo.relativenumber, vim.wo.wrap = false, false, false
  style.setup()
  style.paint(0, ns, rendered)
  local function pair(key, rows)
    local function move(direction)
      local row = render.next_row(rows, vim.fn.line("."), direction)
      if row then api.nvim_win_set_cursor(0, { row, 0 }) end
    end
    vim.keymap.set("n", "[" .. key, function() move(-1) end, { buffer = true })
    vim.keymap.set("n", "]" .. key, function() move(1) end, { buffer = true })
  end
  pair("f", layout.files)
  pair("c", layout.hunks)
  if focus then
    local row = layout.file_rows[focus.file]
    if not row then return end
    if focus.start_line then
      for i = row + 1, layout.contexts[row].end_row do
        local loc = layout.rows[i]
        if loc and loc.side == "new" and loc.line >= focus.start_line and loc.line <= focus.end_line then
          row = i
          break
        end
      end
    end
    api.nvim_win_set_cursor(0, { row, 0 })
  end
end

function M.run(ctx, run, id)
  local runs = require("locoreview.runs")
  local ui = require("locoreview.ui")
  if not run then return ui.notify("Select a run") end
  if runs.is_active(run) then return ui.notify("Changes available when the run ends") end
  local dir = runs.directory(ctx, run.id)
  local files, err = require("locoreview.run_patch").read(dir, run)
  local title = ("Changes during %s #%d"):format(run.agent, run.id)
  local result = id and run.results and run.results[id]
  if id then title = title .. " · " .. id end
  if run.overlap then title = title .. " · Overlapping runs" end
  local help = { { "Before / After", "Checkout at run start / finish, including concurrent edits" } }
  if not files or #files == 0 then
    local message = err or "No file changes during this run"
    if not files and not result then return ui.notify(message) end
    local lines = { message }
    if result then vim.list_extend(lines, require("locoreview.replies").details(result)) end
    return preview.open(lines, title, help)
  end
  local focus
  if result and result.outcome then focus = result.locations and result.locations[1] or { file = result.files[1] } end
  show(files, title, help, focus)
end

function M.excerpts(before, after)
  local help = { { "Before", "Earlier excerpt" }, { "After", "Latest saved primary fix" } }
  local file = require("locoreview.git_diff").between(
    { path = before.file, present = true },
    before.text,
    after.file,
    { present = true },
    after.text,
    false
  )
  local labels = { "Before  " .. before.title, "After   " .. after.title }
  if not file or #file.hunks == 0 then
    table.insert(labels, "Identical excerpts")
    return preview.open(labels, "Saved excerpts", help)
  end
  -- xdiff numbers the snippets from one. Display absolute file coordinates.
  for _, hunk in ipairs(file.hunks) do
    for _, line in ipairs(hunk.lines) do
      if line.old_line then line.old_line = line.old_line + before.line - 1 end
      if line.new_line then line.new_line = line.new_line + after.line - 1 end
    end
  end
  -- Different paths in two excerpts do not establish a Git rename.
  file.status = "modified"
  file.metadata = table.concat(labels, "\n")
  show({ file }, "Saved excerpts", help)
end

return M
