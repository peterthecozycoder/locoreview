local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("locoreview.commands")
local names = { ["<C-g>"] = "Ctrl-G", ["<CR>"] = "Enter", ["<Esc>"] = "Esc" }

-- Build the reference from the same keys and descriptions used by the view.
function M.attach(owner, title, builtins)
  local shortcuts = builtins or {}
  local owner_buf = api.nvim_win_get_buf(owner)
  local panel

  local function map(key, callback, desc)
    vim.keymap.set("n", key, callback, { buffer = owner_buf, silent = true, desc = desc })
    table.insert(shortcuts, { names[key] or key, desc })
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
    local key_width, desc_width = 0, 0
    for _, entry in ipairs(shortcuts) do
      key_width = math.max(key_width, #entry[1])
      desc_width = math.max(desc_width, #entry[2])
    end

    local function layout()
      local available = math.max(1, api.nvim_win_get_width(owner) - 2)
      local cell_width = 1 + key_width + 2 + desc_width
      local two_columns = cell_width * 2 + 3 <= available
      local rows = two_columns and math.ceil(#shortcuts / 2) or #shortcuts
      local width = math.min(available, two_columns and cell_width * 2 + 3 or cell_width + 1)
      local lines, screen_rows = {}, 0
      local function cell(entry) return string.format(" %-" .. key_width .. "s  %s", entry[1], entry[2]) end
      for i = 1, rows do
        local line = cell(shortcuts[i])
        if two_columns and shortcuts[i + rows] then
          line = line .. string.rep(" ", cell_width + 2 - #line) .. cell(shortcuts[i + rows])
        end
        lines[i] = line
        screen_rows = screen_rows + math.ceil(#line / width)
      end
      local parent_height = api.nvim_win_get_height(owner) - vim.fn.getwininfo(owner)[1].winbar
      local height = math.max(1, math.min(screen_rows, parent_height - 2))
      local heading = type(title) == "function" and title() or title
      local cfg = {
        relative = "win",
        win = owner,
        anchor = "SW",
        row = parent_height,
        col = math.floor((available - width) / 2),
        width = width,
        height = height,
        style = "minimal",
        border = "rounded",
        title = " " .. heading .. " ",
        title_pos = "center",
        footer = screen_rows > height and " j/k scroll · ? close " or " ? / Esc close ",
        footer_pos = "right",
        zindex = (api.nvim_win_get_config(owner).zindex or 50) + 1,
      }
      vim.bo[buf].modifiable = true
      api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
      api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      local function highlight(row, col, key)
        api.nvim_buf_set_extmark(buf, ns, row - 1, col, { end_col = col + #key, hl_group = "Special" })
      end
      for i, entry in ipairs(shortcuts) do
        if i <= rows then
          highlight(i, 1, entry[1])
        else
          highlight(i - rows, cell_width + 3, entry[1])
        end
      end
      return cfg
    end

    panel = api.nvim_open_win(buf, true, layout())
    local win = panel
    vim.wo[win].wrap = true
    vim.wo[win].linebreak = false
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
