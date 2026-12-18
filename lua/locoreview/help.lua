local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("locoreview.commands")
local names = {
  ["<C-l>"] = "Ctrl-L",
  ["<C-p>"] = "Ctrl-P",
  ["<Tab>"] = "Tab",
  ["<S-Tab>"] = "Shift-Tab",
  ["<C-g>"] = "Ctrl-G",
  ["<C-s>"] = "Ctrl-S",
  ["<C-t>"] = "Ctrl-T",
  ["<C-c>"] = "Ctrl-C",
  ["<CR>"] = "Enter",
  ["<Esc>"] = "Esc",
}

-- Build the reference from the same keys and descriptions used by the view.
function M.attach(owner, title, builtins, host)
  -- A short pane can use the whole parent window for its help panel.
  host = host or owner
  local pages = type(builtins) == "function" and builtins
  local shortcuts = not pages and builtins or {}
  local owner_buf = api.nvim_win_get_buf(owner)
  local panel

  local function map(key, callback, desc, modes)
    vim.keymap.set(modes or "n", key, callback, { buffer = owner_buf, silent = true, desc = desc })
    if pages then
      shortcuts[key] = desc
    else
      table.insert(shortcuts, { names[key] or key, desc })
    end
  end

  local function toggle()
    if panel and api.nvim_win_is_valid(panel) then
      api.nvim_win_close(panel, true)
      return
    end
    if not api.nvim_win_is_valid(owner) then return end
    api.nvim_set_current_win(owner)
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    local all = false
    local function layout()
      local entries = pages and pages(shortcuts, all) or shortcuts
      local available = math.max(1, api.nvim_win_get_width(host) - 2)
      local measure = vim.fn.strdisplaywidth
      local key_width = 0
      for _, entry in ipairs(entries) do
        if entry[2] and entry[1]:sub(1, 1) ~= ":" then key_width = math.max(key_width, measure(entry[1])) end
      end
      local cells, cell_width = {}, 0
      local split = math.ceil(#entries / 2)
      local best = math.huge
      for i, entry in ipairs(entries) do
        local key, label = unpack(entry)
        local padding = string.rep(" ", math.max(0, key_width - measure(key)) + 2)
        local cell = " " .. key .. (label and padding .. label or "")
        cells[i] = cell
        cell_width = math.max(cell_width, measure(cell))
        if not label and i > 1 then
          local distance = math.abs(i - 1 - #entries / 2)
          if distance < best then
            split, best = i - 1, distance
          end
        end
      end
      local left, right = 0, 0
      for i, cell in ipairs(cells) do
        if i <= split then
          left = math.max(left, measure(cell))
        else
          right = math.max(right, measure(cell))
        end
      end
      local width = left + right + 3
      if width > available then
        split = #entries
        width = math.min(available, cell_width + 1)
      end
      local lines, marks, screen_rows = {}, {}, 0
      for i, cell in ipairs(cells) do
        local row = i <= split and i or i - split
        local prefix = lines[row] or ""
        if i > split then prefix = prefix .. string.rep(" ", left + 2 - measure(prefix)) end
        lines[row] = prefix .. cell
        table.insert(marks, { row, #prefix + 1, entries[i][1], entries[i][2] and "Special" or "Title" })
      end
      for _, line in ipairs(lines) do
        screen_rows = screen_rows + math.ceil(measure(line) / width)
      end
      local parent_height = api.nvim_win_get_height(host) - vim.fn.getwininfo(host)[1].winbar
      local height = math.max(1, math.min(screen_rows, parent_height - 2))
      local heading = type(title) == "function" and title() or title
      local footer = " ? / Esc Close "
      if pages then footer = (all and " Tab Essentials ·" or " Tab All commands ·") .. footer end
      if screen_rows > height and measure(footer) + 13 <= available then
        footer = " j/k Scroll ·" .. footer
        width = math.max(width, measure(footer))
      end
      local cfg = {
        relative = "win",
        win = host,
        anchor = "SW",
        row = parent_height,
        col = math.floor((available - width) / 2),
        width = width,
        height = height,
        style = "minimal",
        border = "rounded",
        title = " " .. heading .. " ",
        title_pos = "center",
        footer = footer,
        footer_pos = "right",
        zindex = (api.nvim_win_get_config(owner).zindex or 50) + 1,
      }
      vim.bo[buf].modifiable = true
      api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
      api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      for _, mark in ipairs(marks) do
        local row, col, key, group = unpack(mark)
        api.nvim_buf_set_extmark(buf, ns, row - 1, col, { end_col = col + #key, hl_group = group })
      end
      return cfg
    end

    panel = api.nvim_open_win(buf, true, layout())
    local win = panel
    vim.wo[win].wrap = true
    vim.wo[win].linebreak = true
    if pages then
      vim.keymap.set("n", "<Tab>", function()
        all = not all
        api.nvim_win_set_config(win, layout())
        api.nvim_win_set_cursor(win, { 1, 0 })
      end, { buffer = buf, silent = true })
    else
      vim.keymap.set("n", "<Tab>", "<Nop>", { buffer = buf, silent = true })
    end
    for _, key in ipairs({ "j", "k" }) do
      vim.keymap.set("n", key, "g" .. key, { buffer = buf, silent = true })
    end
    vim.wo[win].showbreak = ""
    vim.wo[win].breakindent = false
    local function close()
      if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    end
    for _, key in ipairs({ "?", "q", "<Esc>" }) do
      vim.keymap.set("n", key, close, { buffer = buf, silent = true })
    end

    local group = api.nvim_create_augroup("locoreview_help_" .. win, {})
    api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
      group = group,
      callback = function()
        if api.nvim_win_is_valid(owner) and api.nvim_win_is_valid(win) then api.nvim_win_set_config(win, layout()) end
      end,
    })
    api.nvim_create_autocmd("WinClosed", { group = group, pattern = tostring(owner), callback = close })
    api.nvim_create_autocmd(
      "BufWipeout",
      { buffer = buf, once = true, callback = function() api.nvim_del_augroup_by_id(group) end }
    )
  end

  vim.keymap.set("n", "?", toggle, { buffer = owner_buf, silent = true, desc = "Show commands" })
  return map, toggle
end

return M
