-- A read-only diff with source locations and review comments.
local M = {}
local anchor = require("locoreview.anchor")
local card = require("locoreview.card")
local git = require("locoreview.git")
local git_diff = require("locoreview.git_diff")
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local ui = require("locoreview.ui")

local state = { buf = nil, win = nil, base = nil, rows = {}, files = {}, hunks = {} }
local ns = vim.api.nvim_create_namespace("locoreview.pr")

function M.is_open()
  return state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

local function location()
  return state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
end

local function jump(rows, direction)
  local current = vim.api.nvim_win_get_cursor(state.win)[1]
  if direction > 0 then
    for _, row in ipairs(rows) do
      if row > current then
        vim.api.nvim_win_set_cursor(state.win, { row, 0 })
        return
      end
    end
  else
    for i = #rows, 1, -1 do
      if rows[i] < current then
        vim.api.nvim_win_set_cursor(state.win, { rows[i], 0 })
        return
      end
    end
  end
end

local function show_comments()
  local loc = location()
  if not loc or #loc.comments == 0 then
    ui.notify("no comments on this line")
    return
  end
  local ids = {}
  for _, item in ipairs(loc.comments) do ids[item.id] = state.positions[item.id] end
  require("locoreview.comment_view").open(fs.review_file_path(), {
    file = loc.file, line = loc.line, side = loc.side, ids = ids,
  })
end

local function choose(items, prompt, callback)
  if #items == 1 then return callback(items[1]) end
  if #items == 0 then return ui.notify("No comments to select") end
  vim.ui.select(items, { prompt = prompt, format_item = function(item)
    return item.id .. " · " .. item.issue:match("[^\n]*")
  end }, function(item) if item then callback(item) end end)
end

local function save_action(path, id, operation, value)
  local items, err = store.mutate(path, id, operation, value)
  if not items then ui.notify(err, vim.log.levels.ERROR); return false end
  require("locoreview.commands").refresh(items, path)
  return true
end

local function act(edit)
  local loc, path = location(), fs.review_file_path()
  if not loc then return end
  choose(loc.comments, "Choose comment", function(item)
    if edit then
      ui.edit_comment(item, function(fields) return save_action(path, item.id, store.update, fields) end)
    else
      save_action(path, item.id, store.transition, item.status == "open" and "fixed" or "open")
    end
  end)
end

local function reattach()
  local loc, path = location(), fs.review_file_path()
  if not loc or not loc.content then return ui.notify("Place the cursor on the target diff line") end
  local captured = anchor.capture(loc.content, loc.line)
  choose(state.reattachable, "Reattach comment here", function(item)
    save_action(path, item.id, store.update, {
      file = loc.file, line = loc.line, end_line = loc.line, line_ref = loc.side, anchor = captured,
    })
  end)
end

local card_ns = vim.api.nvim_create_namespace("locoreview.pr.cards")

local function draw_cards()
  if not M.is_open() then return end
  local width = vim.api.nvim_win_get_width(state.win) - vim.fn.getwininfo(state.win)[1].textoff
  vim.api.nvim_buf_clear_namespace(state.buf, card_ns, 0, -1)
  for row, items in pairs(state.cards or {}) do
    local lines = {}
    for _, item in ipairs(items) do card.append(lines, item, width) end
    vim.api.nvim_buf_set_extmark(state.buf, card_ns, row - 1, 0, { virt_lines = lines })
  end
end

local function attach_maps()
  local map
  map, state.help = require("locoreview.help").attach(state.win, "Diff commands")
  map("c", function()
    local loc = location()
    if not loc then return ui.notify("Place the cursor on a diff line or review comment") end
    local commands = require("locoreview.commands")
    if loc.unplaced then
      local original = loc.comments[1]
      commands.add_at(original.file, original.line, original.end_line, original.line_ref, original.anchor)
    else
      commands.add_at(loc.file, loc.line, nil, loc.side, anchor.capture(loc.content, loc.line))
    end
  end, "Add comment")
  map("K", show_comments, "Manage comments")
  map("e", function() act(true) end, "Edit comment")
  map("f", function() act(false) end, "Resolve or reopen comment")
  map("r", reattach, "Reattach comment here")
  map("L", function() vim.cmd("ReviewList") end, "Browse all review comments")
  map("go", function()
    local loc = location()
    if not loc or not loc.line then return end
    if loc.unplaced then return ui.notify("Choose a diff line and press r to reattach") end
    local target = { file = loc.file, line = loc.line, line_ref = loc.side,
      anchor = anchor.capture(loc.content, loc.line) }
    local line, file = anchor.source_resolver()(target)
    if not line and loc.snapshot then
      vim.cmd("tabnew")
      vim.bo.buftype, vim.bo.bufhidden, vim.bo.swapfile = "nofile", "wipe", false
      vim.api.nvim_buf_set_lines(0, 0, -1, false, loc.snapshot)
      vim.bo.modifiable = false
      vim.api.nvim_win_set_cursor(0, { loc.line, 0 })
      return
    end
    if loc.side == "old" then
      ui.notify("removed lines exist only in the base revision")
      return
    end
    local root = git.repo_root()
    if not root then return end
    if not line then return ui.notify("Could not locate this line in the working tree") end
    vim.cmd("tabnew " .. vim.fn.fnameescape(root .. "/" .. file))
    vim.api.nvim_win_set_cursor(0, { line, 0 })
  end, "Open source")
  map("]f", function() jump(state.files, 1) end, "Next file")
  map("[f", function() jump(state.files, -1) end, "Previous file")
  map("]c", function() jump(state.hunks, 1) end, "Next hunk")
  map("[c", function() jump(state.hunks, -1) end, "Previous hunk")
  map("R", M.refresh, "Refresh diff")
  map("q", M.close, "Close review")
end

-- Entry point for the clickable winbar hint.
function M.show_help()
  if M.is_open() then state.help() end
end

function M.refresh(items)
  if not M.is_open() then return end
  local files, err = git_diff.parse(state.base)
  if not files then
    ui.notify(err, vim.log.levels.ERROR)
    return
  end
  if not items then
    local path = fs.review_file_path()
    if path and fs.exists(path) then
      items, err = store.load(path)
      if not items then
        ui.notify(err, vim.log.levels.ERROR)
        return
      end
    else
      items = {}
    end
  end
  local lines, highlights, rows_by_side = {}, {}, {}
  state.rows, state.files, state.hunks = {}, {}, {}
  state.positions, state.reattachable = {}, {}
  local function append(text, hl, loc)
    table.insert(lines, text)
    if hl then table.insert(highlights, { #lines - 1, hl }) end
    state.rows[#lines] = loc
  end
  local function index(file, side, line)
    local key = side .. ":" .. file
    rows_by_side[key] = rows_by_side[key] or {}
    rows_by_side[key][line] = #lines
  end
  for _, file in ipairs(files) do
    local old_text, new_text = {}, {}
    table.insert(state.files, #lines + 1)
    append(string.format("%s  +%d -%d", file.file, file.stats.added, file.stats.removed), "Title")
    if #file.hunks == 0 then append("  " .. file.status .. " (no text hunks)", "Comment") end
    for _, hunk in ipairs(file.hunks) do
      table.insert(state.hunks, #lines + 1)
      append(hunk.header, "DiffChange")
      for _, line in ipairs(hunk.lines) do
        local old = line.type == "remove"
        append(line.text, old and "DiffDelete" or (line.type == "add" and "DiffAdd" or nil), {
          file = old and file.old_file or file.file,
          line = old and line.old_line or line.new_line,
          side = old and "old" or "new", comments = {}, content = old and old_text or new_text,
        })
        if line.old_line then
          old_text[line.old_line] = line.text:sub(2)
          index(file.old_file, "old", line.old_line)
        end
        if line.new_line then
          new_text[line.new_line] = line.text:sub(2)
          index(file.file, "new", line.new_line)
        end
      end
    end
    append("")
  end
  if #lines == 0 then
    lines = { state.base and "  no changes against " .. state.base or "  no uncommitted changes" }
  end
  local resolve = anchor.resolver(state.base, false)
  local read_legacy
  state.cards = {}
  for _, item in ipairs(items) do
    local side = item.line_ref
    local first, file, contents = resolve(item)
    state.positions[item.id] = { file = file, line = first }
    local last_row
    if first then
      local rows = rows_by_side[side .. ":" .. file] or {}
      for line = first, first + (item.end_line or item.line) - item.line do
        local row = rows[line]
        if row then
          table.insert(state.rows[row].comments, item)
          last_row = row
        end
      end
    end
    if last_row then
      state.cards[last_row] = state.cards[last_row] or {}
      table.insert(state.cards[last_row], item)
    else
      -- Older reviews only recorded coordinates. Offer the actual saved row
      -- when it exists, including after the last hunk has been committed.
      if not item.anchor then
        read_legacy = read_legacy or anchor.reader(state.base)
        contents = read_legacy(file, side)
        if not contents or not contents[first] then first = nil end
      end
      local excerpt = item.anchor and item.anchor.selected[1] or (first and contents[first]) or item.issue:match("[^\n]*")
      local label = first and "Outside this diff" or "Needs reattachment"
      local line = first or item.line
      append(string.format("%s · %s · %s:%d · %s", label, item.id, file, line, excerpt),
        "Comment", { file = file, side = side, line = line, comments = { item }, unplaced = not first,
          content = first and contents or nil,
          snapshot = first and (side == "old" or state.base) and contents or nil })
    end
    if not first or not item.anchor then table.insert(state.reattachable, item) end
  end
  local cursor = vim.api.nvim_win_get_cursor(state.win)
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for _, entry in ipairs(highlights) do
    vim.api.nvim_buf_set_extmark(state.buf, ns, entry[1], 0, { line_hl_group = entry[2] })
  end
  draw_cards()
  vim.api.nvim_win_set_cursor(state.win, { math.min(cursor[1], #lines), 0 })
end

function M.open(base)
  state.base = base or nil
  if M.is_open() then
    vim.api.nvim_set_current_win(state.win)
  else
    vim.cmd("tabnew")
    state.win = vim.api.nvim_get_current_win()
    state.buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_name(state.buf, "locoreview://pr-review")
    vim.bo[state.buf].buftype = "nofile"
    vim.bo[state.buf].bufhidden = "wipe"
    vim.bo[state.buf].swapfile = false
    vim.wo[state.win].wrap = false
    vim.api.nvim_create_autocmd("WinResized", { buffer = state.buf, callback = draw_cards })
    attach_maps()
    vim.wo[state.win].winbar = " Diff review  ·  %@v:lua.require'locoreview.pr_view'.show_help@? Commands%T"
  end
  M.refresh()
end

function M.close()
  if M.is_open() then vim.api.nvim_win_close(state.win, true) end
  state = {}
end

return M
