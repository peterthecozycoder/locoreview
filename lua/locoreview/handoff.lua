local M = {}
local api = vim.api
local ui = require("locoreview.ui")
local runs = require("locoreview.runs")

function M.open(owner, entries, path, ctx, active, on_launch)
  local agents = require("locoreview.config").get().agents
  local rows, previous_file = {}, nil
  for _, entry in ipairs(entries) do
    if entry.file ~= previous_file then
      if previous_file then table.insert(rows, { text = "" }) end
      table.insert(rows, { text = entry.file })
      previous_file = entry.file
    end
    local item = entry.item
    local first = entry.line or item.line
    local location = "L" .. first
    if item.end_line and item.end_line > item.line then
      location = location .. "–" .. (first + item.end_line - item.line)
    end
    if item.line_ref == "old" then location = location .. " (old)" end
    table.insert(rows, {
      id = item.id, item = item, checked = true,
      text = string.format("%s  %s  %-7s", item.id, location, item.status),
      issue = item.issue:match("[^\n]*"),
    })
  end

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local function layout()
    local available_width = api.nvim_win_get_width(owner)
    local available_height = api.nvim_win_get_height(owner) - vim.fn.getwininfo(owner)[1].winbar
    local width = math.max(1, math.min(96, available_width - 4))
    local height = math.max(1, math.min(#rows, available_height - 4))
    local action = #agents > 0 and " · Ctrl-R run" or ""
    local footer = " j/k move · Space toggle · a all/none · Ctrl-S copy" .. action .. " · Ctrl-C cancel "
    if width < vim.fn.strdisplaywidth(footer) then footer = " Space · a all/none · Ctrl-S copy" .. action .. " · q close " end
    return {
      relative = "win", win = owner, style = "minimal", border = "rounded",
      row = math.max(0, math.floor((available_height - height - 2) / 2)),
      col = math.max(0, math.floor((available_width - width - 2) / 2)),
      height = height, width = width, footer = footer, footer_pos = "center",
    }
  end
  local win = api.nvim_open_win(buf, true, layout())
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false

  local ids = {}
  local function render()
    local cursor = api.nvim_win_get_cursor(win)
    local lines = {}
    ids = {}
    for _, row in ipairs(rows) do
      local prefix = ""
      if row.id then prefix = row.checked and "  [x] " or "  [ ] " end
      local run = row.id and active[row.id]
      local assignment = row.item and row.item.assigned_to
      if run then assignment = ("%s #%d running"):format(run.agent, run.id) end
      local badge = assignment and ("  " .. assignment .. " ·") or ""
      table.insert(lines, prefix .. row.text .. badge .. (row.issue and ("  " .. row.issue) or ""))
      if row.checked then table.insert(ids, row.id) end
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    api.nvim_win_set_config(win, { title = string.format(" Agent handoff · %d of %d selected ", #ids, #entries) })
    api.nvim_win_set_cursor(win, cursor)
  end
  local function move(direction)
    local current = api.nvim_win_get_cursor(win)[1]
    local remaining = vim.v.count1
    for i = current + direction, direction > 0 and #rows or 1, direction do
      if rows[i].id then
        api.nvim_win_set_cursor(win, { i, 0 })
        remaining = remaining - 1
        if remaining == 0 then break end
      end
    end
  end
  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function copy()
    if #ids == 0 then return ui.notify("Select at least one comment to copy") end
    if vim.fn.has("clipboard") == 0 then
      return ui.notify("Copy requires a Neovim clipboard provider. See :help clipboard.", vim.log.levels.WARN)
    end
    local ok, result = pcall(vim.fn.setreg, "+", runs.handoff(ids, path), "v")
    if not ok or result ~= 0 then return ui.notify("Could not copy the handoff", vim.log.levels.ERROR) end
    close()
    ui.notify("Copied agent handoff to clipboard")
  end
  local opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set("n", "j", function() move(1) end, opts)
  vim.keymap.set("n", "k", function() move(-1) end, opts)
  vim.keymap.set("n", "<Space>", function()
    local row = rows[api.nvim_win_get_cursor(win)[1]]
    if row.id then row.checked = not row.checked; render() end
  end, opts)
  vim.keymap.set("n", "a", function()
    local select_all = #ids < #entries
    for _, row in ipairs(rows) do
      if row.id then row.checked = select_all end
    end
    render()
  end, opts)
  vim.keymap.set("n", "<C-s>", copy, opts)
  if #agents > 0 then
    vim.keymap.set("n", "<C-r>", function()
      if #ids == 0 then return ui.notify("Select at least one comment to run") end
      local selected, confirmed = vim.deepcopy(ids), {}
      local function launch(agent)
        if not agent or not api.nvim_win_is_valid(win) then return end
        local run, err = runs.launch(ctx, agent, selected, confirmed)
        if not run then
          if type(err) == "table" then
            ui.prompt_confirm("Already assigned to " .. err.message .. ". Launch anyway?", function(yes)
              if yes then
                confirmed = vim.tbl_extend("force", confirmed, err.matches)
                launch(agent)
              end
            end)
          else
            ui.notify(err, vim.log.levels.ERROR)
          end
          return
        end
        close()
        on_launch()
        ui.notify(("Started %s #%d on %s"):format(agent.name, run.id, table.concat(selected, ", ")))
      end
      if #agents == 1 then return launch(agents[1]) end
      vim.ui.select(agents, { prompt = "Run handoff with", format_item = function(agent) return agent.name end }, launch)
    end, opts)
  end
  for _, key in ipairs({ "<C-c>", "<Esc>", "q" }) do vim.keymap.set("n", key, close, opts) end

  local group = api.nvim_create_augroup("locoreview_handoff_" .. win, {})
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, { group = group, callback = function()
    if api.nvim_win_is_valid(owner) and api.nvim_win_is_valid(win) then api.nvim_win_set_config(win, layout()) end
  end })
  api.nvim_create_autocmd("WinClosed", { group = group, pattern = tostring(owner), callback = close })
  api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, once = true, callback = function()
    api.nvim_del_augroup_by_id(group)
  end })
  render()
  api.nvim_win_set_cursor(win, { 2, 0 }) -- The first row is the file heading.
  return win, function(current)
    if api.nvim_win_is_valid(win) then active = current; render() end
  end
end

return M
