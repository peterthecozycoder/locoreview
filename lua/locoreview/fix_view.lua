local M = {}
local api = vim.api
local ui = require("locoreview.ui")
local fixes = require("locoreview.fixes")
local anchor = require("locoreview.anchor")

-- Resolve against the current checkout even when reviewing a committed branch.
function M.visit(loc, layout)
  local target = fixes.target(loc)
  local first, file = anchor.resolver(nil, false)(target)
  if first then
    local header = layout.file_rows[file]
    if header then
      for row = header + 1, layout.contexts[header].end_row do
        local line = layout.rows[row]
        if line and line.side == "new" and line.line >= first and line.line < first + #target.anchor.selected then
          api.nvim_win_set_cursor(0, { row, 0 })
          vim.cmd("normal! zvzt")
          return
        end
      end
    end
  end
  first, file = anchor.source_resolver()(target)
  if not first then return ui.notify("Fix location has changed. Use K to inspect the saved attempt.") end
  vim.cmd("tabnew " .. vim.fn.fnameescape(require("locoreview.git").repo_root() .. "/" .. file))
  api.nvim_win_set_cursor(0, { first, 0 })
end

function M.choose(reply, visit)
  local locations = reply.locations or {}
  if #locations == 0 then return ui.notify("No saved fix locations for this attempt") end
  if #locations == 1 then return visit(locations[1]) end
  vim.ui.select(locations, {
    prompt = "Fix locations · checkout",
    format_item = function(loc) return ("%s · %s:%d-%d"):format(loc.role, loc.file, loc.start_line, loc.end_line) end,
  }, function(loc)
    if loc then visit(loc) end
  end)
end

-- Compare immutable excerpts, including when a later attempt moves the fix.
function M.compare(item)
  local versions = {}
  local function add(label, file, line, captured)
    table.insert(versions, {
      title = ("%s · %s:%d"):format(label, file, line),
      text = table.concat(captured.selected, "\n") .. "\n",
    })
  end
  if item.anchor then add("Original", item.file, item.line, item.anchor) end
  for _, reply in ipairs(item.replies) do
    local loc = reply.locations and reply.locations[1]
    if loc and reply.status == "finished" and loc.role == "primary" then
      add(reply.agent .. " #" .. reply.run, loc.file, loc.start_line, loc.anchor)
    end
  end
  if #versions < 2 then return ui.notify("Need two saved excerpts to compare") end
  local latest = table.remove(versions)
  local function show(previous)
    if not previous then return end
    local diff = vim.text and vim.text.diff or vim.diff
    local patch = diff(previous.text, latest.text, { ctxlen = 3 })
    local lines = { "--- " .. previous.title, "+++ " .. latest.title }
    vim.list_extend(lines, vim.split(patch == "" and "Identical excerpts" or patch, "\n", { trimempty = true }))
    vim.cmd("tabnew")
    vim.bo.buftype, vim.bo.bufhidden, vim.bo.swapfile = "nofile", "wipe", false
    api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.bo.filetype, vim.bo.modifiable = "diff", false
    vim.keymap.set("n", "q", "<cmd>close<CR>", { buffer = true })
  end
  if #versions == 1 then return show(versions[1]) end
  vim.ui.select(
    versions,
    { prompt = "Compare with " .. latest.title, format_item = function(v) return v.title end },
    show
  )
end

return M
