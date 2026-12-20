-- Files and comments share the same two-line header, selection and navigation.
local M = {}
local api = vim.api
local panel = require("locoreview.panel")

function M.open(owner, options)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local group = api.nvim_create_augroup("locoreview_list_" .. buf, {})
  panel.setup(group)
  local win, visible
  local filter, query = options.filter or 1, ""
  local function close()
    if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function selected()
    if win then return visible[api.nvim_win_get_cursor(win)[1]] end
  end
  local function render()
    if win and not api.nvim_win_is_valid(win) then return end
    local current = selected()
    local key = current and current.key or not win and options.initial
    local previous = win and api.nvim_win_get_cursor(win)[1] or 3
    local width = options.wide and panel.preview_width(vim.o.columns, 6)
      or math.max(1, math.min(100, vim.o.columns - 6))
    local lines, spans, target = { "" }, {}
    visible = {}
    local function part(text, color)
      local start = #lines[#lines]
      lines[#lines] = lines[#lines] .. text
      if color then table.insert(spans, { #lines, start, start + #text, color }) end
    end
    local function row(id, value)
      table.insert(lines, "")
      visible[#lines] = { key = id, value = value }
      if key == id then target = #lines end
    end
    local title, note, draw = options.content(width, part)
    table.insert(lines, "")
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
    local hints = { "Enter Jump", "Tab Filter", "/ Search", "q Close" }
    if options.mark then table.insert(hints, 2, "m Reviewed") end
    local cfg = {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      title = " " .. title .. " ",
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
    api.nvim_win_set_cursor(win, { target or math.max(3, math.min(previous, #lines)), 0 })
  end
  render()
  local function map(key, fn) vim.keymap.set("n", key, fn, { buffer = buf, silent = true }) end
  map("<Tab>", function()
    filter = filter % #options.filters + 1
    if options.on_filter then options.on_filter(filter) end
    render()
  end)
  map("/", function()
    vim.ui.input({ prompt = "Search " .. options.name .. ": ", default = query }, function(text)
      if text and api.nvim_win_is_valid(win) then
        query = text
        render()
      end
    end)
  end)
  map("<CR>", function()
    local item = selected()
    if item then options.jump(item.value, close) end
  end)
  if options.mark then
    map("m", function()
      local item = selected()
      if item then
        options.mark(item.value)
        render()
      end
    end)
  end
  map("q", close)
  map("<Esc>", close)
  api.nvim_create_autocmd("VimResized", { group = group, callback = render })
  local function cleanup()
    if options.on_close then options.on_close() end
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
