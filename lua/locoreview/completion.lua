local M = {}
local api = vim.api
local panel = require("locoreview.panel")

local function draw(win, start, matches, index, source)
  local width = math.min(source.width or 32, vim.o.columns - 2)
  local row = vim.fn.screenpos(0, vim.fn.line("."), vim.fn.col(".")).row
  local below = vim.o.lines - vim.o.cmdheight - row
  local above = row - 1
  local height = math.max(1, math.min(5, #matches, math.max(above, below) - 2))
  local up = below < 7 and above > below
  local col = vim.fn.screenpos(0, start[1], start[2] + 1).col
  local cfg = {
    relative = "editor",
    anchor = up and "SW" or "NW",
    row = up and above or row,
    col = math.max(0, math.min(col - 2, vim.o.columns - width - 2)),
    height = height,
    width = width,
    style = "minimal",
    focusable = false,
    zindex = 53,
    border = "rounded",
    title = (" %s · %d/%d "):format(source.title, index, #matches),
    footer = width >= 30 and panel.footer({ "↑↓", "Enter Select", "Esc Hide" }) or nil,
  }
  local first = math.max(1, math.min(index - math.floor(height / 2), #matches - height + 1))
  local lines = {}
  for i = first, first + height - 1 do
    local prefix = i == index and " › " or "   "
    local item = matches[i].item
    local label = item.name .. (item.preview and "  " .. item.preview or "")
    table.insert(lines, prefix .. panel.clip(label, width - 4))
  end
  if not win then
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    win = api.nvim_open_win(buf, false, cfg)
    panel.focus(win, false)
    vim.wo[win].wrap = false
  else
    api.nvim_win_set_config(win, cfg)
  end
  local buf = api.nvim_win_get_buf(win)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  panel.clear(buf)
  panel.line(buf, index - first + 1, "LocoReviewSelected")
  panel.span(buf, index - first + 1, 1, #" ›", "LocoReviewAction")
  for i, line in ipairs(lines) do
    local match = matches[first + i - 1]
    local offset = first + i - 1 == index and #" › " or 3
    panel.span(buf, i, offset + match.from - 1, math.min(#line, offset + match.to), "LocoReviewAction")
  end
  return win
end

function M.attach(input, sources, group)
  local source, start, win, previous, query, matches, index, tick

  local function hide()
    if previous then
      for key, mapping in pairs(previous) do
        vim.keymap.del("i", key, { buffer = input.buf })
        if mapping.buffer == 1 then vim.fn.mapset("i", false, mapping) end
      end
      previous = nil
    end
    if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    win = nil
  end

  local function dismiss()
    start, query = nil, nil
    hide()
  end

  local function match(items, needle)
    matches, index = {}, 1
    for _, t in ipairs(items) do
      local from, to = vim.fn.tolower(t.name):find(needle, 1, true)
      if from then table.insert(matches, { item = t, from = from, to = to }) end
    end
  end

  -- Typeahead can reach Enter before TextChangedI runs. Match the live token.
  local function filter()
    local row, col = unpack(api.nvim_win_get_cursor(input.win))
    local token = api.nvim_get_current_line():sub(start[2] + 1, col)
    local trigger = token:sub(1, 1)
    if row ~= start[1] or sources[trigger] ~= source or token:find("%s") or token:find(trigger, 2, true) then
      return dismiss()
    end
    if token ~= query then
      -- Moving back through a literal mention shouldn't reopen the menu.
      local changed = api.nvim_buf_get_changedtick(input.buf)
      if changed == tick then return dismiss() end
      tick = changed
      query = token
      match(source.items, vim.fn.tolower(trigger == "/" and token or token:sub(2)))
    end
    if #matches == 0 then return hide() end
    return true
  end

  local function move(delta)
    index = (index - 1 + delta) % #matches + 1
    win = draw(win, start, matches, index, source)
  end

  local function choose()
    local item = matches[index].item
    if item.choices then
      if #item.choices > 1 then
        match(item.choices, "")
        return move(0)
      end
      item = item.choices[1]
    end
    local col = start[2]
    dismiss()
    source.accept(item, input, col)
  end

  -- Borrow navigation keys only for the active query.
  local function bind(key, action)
    previous[key] = vim.fn.maparg(key, "i", false, true)
    vim.keymap.set("i", key, function()
      if filter() then return action() end
      api.nvim_feedkeys(api.nvim_replace_termcodes(key, true, false, true), "im", false)
    end, { buffer = input.buf, silent = true })
  end
  local function activate()
    if previous then return end
    previous = {}
    for _, key in ipairs({ "<Down>", "<C-n>" }) do
      bind(key, function() move(1) end)
    end
    for _, key in ipairs({ "<Up>", "<C-p>" }) do
      bind(key, function() move(-1) end)
    end
    bind("<CR>", choose)
    bind("<Esc>", dismiss)
  end

  local function listen(events, callback)
    api.nvim_create_autocmd(events, { group = group, buffer = input.buf, callback = callback })
  end
  listen("InsertCharPre", function()
    local candidate = sources[vim.v.char]
    if not candidate then return end
    local cursor = api.nvim_win_get_cursor(input.win)
    if cursor[2] == 0 or api.nvim_get_current_line():sub(cursor[2], cursor[2]):match("%s") then
      source, start, query, tick = candidate, cursor, nil, nil
      activate()
    end
  end)
  local function refresh()
    if not start or not filter() then return end
    activate()
    move(0)
  end
  listen({ "TextChangedI", "CursorMovedI" }, refresh)
  api.nvim_create_autocmd("VimResized", { group = group, callback = refresh })
  listen({ "InsertLeave", "BufLeave" }, dismiss)
  -- Neovim locks windows during native completion callbacks.
  listen("CompleteChanged", function()
    local pending = start
    if not pending then return end
    vim.schedule(function()
      if start == pending then dismiss() end
    end)
  end)
  return dismiss
end

return M
