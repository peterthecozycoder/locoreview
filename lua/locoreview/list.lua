-- Files and comments share the same two-line header, selection and navigation.
local M = {}
local api = vim.api
local panel = require("locoreview.panel")

function M.open(owner, tabs, active, on_close)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local group = api.nvim_create_augroup("locoreview_list_" .. buf, {})
  panel.setup(group)
  local win, visible
  local options
  local combined = #tabs > 1
  local function map(key, fn) vim.keymap.set("n", key, fn, { buffer = buf, silent = true }) end
  local function close()
    if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function selected()
    if win then return visible[api.nvim_win_get_cursor(win)[1]] end
  end
  local detail = api.nvim_create_namespace("locoreview.list.detail")
  local function show_detail()
    api.nvim_buf_clear_namespace(buf, detail, 0, -1)
    local item = selected()
    local width = api.nvim_win_get_width(win)
    local lines = {}
    local function add(text, color)
      panel.wrap(
        text,
        math.max(2, width - 4),
        function(line) table.insert(lines, { { panel.pad("  " .. line, width), color } }) end
      )
    end
    if item and item.location then
      add(item.location, "LocoReviewLabel")
      if item.issue then add(item.issue, "LocoReviewCard") end
    end
    local height = math.min(api.nvim_buf_line_count(buf) + #lines, math.max(1, vim.o.lines - 6))
    if height ~= api.nvim_win_get_height(win) then api.nvim_win_set_height(win, height) end
    if #lines == 0 then return end
    local row = api.nvim_win_get_cursor(win)[1]
    api.nvim_buf_set_extmark(buf, detail, row - 1, 0, { virt_lines = lines })
    -- Virtual rows below the cursor can otherwise disappear at the bottom of a long list.
    local top = math.min(row, row + #lines - height + 1)
    if top > vim.fn.getwininfo(win)[1].topline then
      api.nvim_win_call(win, function() vim.fn.winrestview({ topline = top }) end)
    end
  end
  local function render(tab_index)
    if win then
      if not api.nvim_win_is_valid(win) then return end
      local current = selected()
      options.key = current and current.key
      options.row = api.nvim_win_get_cursor(win)[1]
    end
    if tab_index then
      if options and options.mark then vim.keymap.del("n", "m", { buffer = buf }) end
      active, options = tab_index, tabs[tab_index]
      if options.mark then
        map("m", function()
          local item = selected()
          if item then
            options.mark(item.value)
            render()
          end
        end)
      end
    end
    local filter, query = options.filter or 1, options.query or ""
    local width = panel.preview_width(vim.o.columns, 6)
    local lines, spans, target = { "" }, {}
    visible = {}
    local function part(text, color)
      local start = #lines[#lines]
      lines[#lines] = lines[#lines] .. text
      if color then table.insert(spans, { #lines, start, start + #text, color }) end
    end
    local function row(id, value, location, issue)
      table.insert(lines, "")
      visible[#lines] = { key = id, value = value, location = location, issue = issue }
      if options.key == id then target = #lines end
    end
    for _, tab in ipairs(tabs) do
      part(
        "  " .. tab.name:gsub("^%l", string.upper) .. " ",
        tab == options and "LocoReviewBarMode" or "LocoReviewSubtle"
      )
    end
    local title, priorities, note, draw = options.content(width, part)
    if priorities then
      for _, level in ipairs({ "high", "medium", "low" }) do
        if priorities[level] > 0 then
          local badge = " " .. priorities[level] .. " " .. level .. " "
          if #lines[1] + 2 + #badge > width then break end
          part("  ")
          part(badge, "LocoReview" .. level:gsub("^%l", string.upper))
        end
      end
    end
    table.insert(lines, "")
    if combined then
      part("  f", "LocoReviewAction")
      part(" Filter ", "LocoReviewSubtle")
    end
    for index, name in ipairs(options.filters) do
      part("  " .. name .. " ", filter == index and "LocoReviewAction" or "LocoReviewSubtle")
    end
    if query ~= "" then
      part("  /" .. query, "LocoReviewStrong")
    elseif note then
      part("  " .. note, "LocoReviewSubtle")
    end
    draw(filter, query:lower(), row)
    if #lines == 2 then table.insert(lines, "  No matching " .. options.name) end
    local height = math.min(#lines, math.max(1, vim.o.lines - 6))
    local hints = { "Enter Go", combined and "Tab Switch" or "Tab Filter", "/ Search", "q Close" }
    if options.mark then table.insert(hints, 2, width < 59 and "m Mark" or "m Reviewed") end
    local cfg = {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      title = title,
      footer = panel.footer(hints),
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
    api.nvim_win_set_cursor(win, { target or math.max(3, math.min(options.row or 3, #lines)), 0 })
    show_detail()
  end
  render(active)
  api.nvim_create_autocmd("CursorMoved", { group = group, buffer = buf, callback = show_detail })
  if combined then map("<Tab>", function() render(active % #tabs + 1) end) end
  map(combined and "f" or "<Tab>", function()
    options.filter = (options.filter or 1) % #options.filters + 1
    if options.on_filter then options.on_filter(options.filter) end
    render()
  end)
  map("/", function()
    local tab = options
    vim.ui.input({ prompt = "Search " .. tab.name .. ": ", default = tab.query or "" }, function(text)
      if text and api.nvim_win_is_valid(win) then
        tab.query = text
        render()
      end
    end)
  end)
  map("<CR>", function()
    local item = selected()
    if item then options.jump(item.value, close) end
  end)
  map("q", close)
  map("<Esc>", close)
  api.nvim_create_autocmd("VimResized", { group = group, callback = function() render() end })
  local function cleanup()
    if on_close then on_close() end
    api.nvim_del_augroup_by_id(group)
  end
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = { tostring(owner), tostring(win) },
    callback = function(event)
      cleanup()
      if tonumber(event.match) == owner then close() end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, once = true, callback = cleanup })
  return win, render
end

return M
