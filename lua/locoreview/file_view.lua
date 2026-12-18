-- Review totals and the file list share the rendered diff's navigation index.
local M = {}
local api = vim.api
local panel = require("locoreview.panel")
local labels = { unreviewed = "○ Unreviewed", reviewed = "✓ Reviewed", changed = "↻ Changed" }
local colors = { reviewed = "DiagnosticOk", changed = "DiagnosticWarn", unreviewed = "LocoReviewSubtle" }
local filters = { "All", "Needs review", "Open comments" }

function M.open(owner, layout, incremental, jump)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local counts, added, removed, remaining = {}, 0, 0, 0
  for _, header in ipairs(layout.files) do
    local file = layout.contexts[header]
    counts[header] = 0
    if file.status ~= "reviewed" then remaining = remaining + 1 end
    added, removed = added + file.added, removed + file.removed
  end
  local outside = layout.open_count
  for _, entry in pairs(layout.positions) do
    local header = layout.file_rows[entry.file]
    if header and entry.item.status == "open" then
      counts[header] = counts[header] + 1
      outside = outside - 1
    end
  end

  local win, visible
  local filter, query = 1, ""
  local function close()
    if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function selected()
    if win then return visible[api.nvim_win_get_cursor(win)[1]] end
    return layout.contexts[api.nvim_win_get_cursor(owner)[1]].file
  end
  local function render()
    local current = selected()
    local width = math.max(1, math.min(100, vim.o.columns - 6))
    local lines, spans = {}, {}
    local function part(text, color)
      local start = #lines[#lines]
      lines[#lines] = lines[#lines] .. text
      if color then table.insert(spans, { #lines, start, start + #text, color }) end
    end
    table.insert(lines, "")
    part(("  %d %s   "):format(#layout.files, #layout.files == 1 and "file" or "files"), "LocoReviewStrong")
    part("+" .. added, "LocoReviewAddCount")
    part("  -" .. removed, "LocoReviewDeleteCount")
    part("    " .. layout.open_count .. " open", "LocoReviewStrong")
    if width >= 61 then
      for _, level in ipairs({ "high", "medium", "low" }) do
        part("  ")
        part(" " .. layout.priorities[level] .. " " .. level .. " ", "LocoReview" .. level:gsub("^%l", string.upper))
      end
    end
    table.insert(lines, "")
    for index, name in ipairs(filters) do
      part("  " .. name .. " ", filter == index and "LocoReviewAction" or "LocoReviewSubtle")
    end
    if query ~= "" then
      part("  /" .. query, "LocoReviewStrong")
    elseif outside > 0 then
      part("  " .. outside .. " open outside file list", "LocoReviewSubtle")
    end
    visible = {}
    local target
    for _, header in ipairs(layout.files) do
      local ctx = layout.contexts[header]
      local count = counts[header]
      local match = filter == 1 or filter == 2 and ctx.status ~= "reviewed" or filter == 3 and count > 0
      if match and ctx.file:lower():find(query:lower(), 1, true) then
        table.insert(lines, "")
        visible[#lines] = ctx.file
        if ctx.file == current then target = #lines end
        local status = labels[ctx.status] or ""
        local compact = width < 64
        if compact then status = vim.fn.strcharpart(status, 0, 1) end
        local plus, minus = ("  +%d"):format(ctx.added), (" -%d"):format(ctx.removed)
        local open = count > 0 and count .. " open" or "–"
        local stats = width >= 43
        local cells =
          math.max(1, width - (compact and 6 or 17) - (stats and (math.max(#plus, 7) + math.max(#minus, 7) + 10) or 0))
        part("  ")
        part(panel.pad(status, compact and 3 or 15), colors[ctx.status])
        part(panel.pad(panel.tail(ctx.file, cells), cells), "LocoReviewStrong")
        if stats then
          part(("%7s"):format(plus), "LocoReviewAddCount")
          part(("%7s"):format(minus), "LocoReviewDeleteCount")
          part(("%9s"):format(open), count > 0 and "LocoReviewAction" or "LocoReviewSubtle")
        end
      end
    end
    if #lines == 2 then table.insert(lines, "  No matching files") end
    local title = incremental and " Since last review " or " Review overview "
    if layout.contexts[layout.files[1]].status then title = title .. "· " .. remaining .. " left " end
    local height = math.min(#lines, math.max(1, vim.o.lines - 6))
    local cfg = {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      title = title,
      footer = panel.footer({ "Enter Jump", "Tab Filter", "/ Path", "q Close" }),
      footer_pos = "center",
      width = width,
      height = height,
      col = math.max(0, math.floor((vim.o.columns - width) / 2) - 1),
      row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    }
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    panel.clear(buf)
    panel.line(buf, 2, "LocoReviewFile")
    for _, span in ipairs(spans) do
      panel.span(buf, unpack(span))
    end
    if not win then
      win = api.nvim_open_win(buf, true, cfg)
      panel.focus(win, true)
      vim.wo[win].wrap, vim.wo[win].cursorline = false, true
    else
      api.nvim_win_set_config(win, cfg)
    end
    api.nvim_win_set_cursor(win, { target or 3, 0 })
  end
  render()
  local function map(key, fn) vim.keymap.set("n", key, fn, { buffer = buf, silent = true }) end
  map("<Tab>", function()
    filter = filter % #filters + 1
    render()
  end)
  map("/", function()
    vim.ui.input({ prompt = "Filter path: ", default = query }, function(path)
      if path and api.nvim_win_is_valid(win) then
        query = path
        render()
      end
    end)
  end)
  map("<CR>", function()
    local file = selected()
    if file then
      close()
      jump(file)
    end
  end)
  map("q", close)
  map("<Esc>", close)
  local group = api.nvim_create_augroup("locoreview_files_" .. buf, {})
  api.nvim_create_autocmd("VimResized", { group = group, callback = render })
  api.nvim_create_autocmd("WinClosed", { group = group, pattern = tostring(owner), callback = close })
  api.nvim_create_autocmd(
    "BufWipeout",
    { buffer = buf, once = true, callback = function() api.nvim_del_augroup_by_id(group) end }
  )
  return win
end

return M
