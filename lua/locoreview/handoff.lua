local M = {}
local replies = require("locoreview.replies")
local api = vim.api
local ui = require("locoreview.ui")
local runs = require("locoreview.runs")
local config = require("locoreview.config")

local access = {
  Codex = "Workspace writes · No approval prompts",
  Cursor = "Force and trust enabled (--force --trust)",
  Claude = "Accepts file edits (acceptEdits)",
}

local function describe(agent)
  for _, preset in ipairs(config.defaults.agents) do
    if vim.deep_equal(agent.command, preset.command) then return agent.name .. " · " .. access[preset.name] end
  end
  local words = {}
  for _, arg in ipairs(agent.command) do
    table.insert(words, arg:match("^[%w_./%-]+$") and arg or vim.json.encode(arg))
  end
  return agent.name .. " · Access unknown · " .. table.concat(words, " ")
end

-- Only legacy assignments without a thread need a local history lookup.
local function pending_reviews(ctx, entries)
  local latest = {}
  local assigned = {}
  for _, entry in ipairs(entries) do
    local item = entry.item
    latest[item.id] = replies.pending(item)
    if not item.thread and item.status == "open" then assigned[item.id] = item.assigned_to end
  end
  if not ctx or not next(assigned) then return latest end
  for _, run in ipairs(runs.history(ctx)) do
    if run.review_file == ctx.review_file and not runs.is_active(run) then
      for _, comment in ipairs(run.comments) do
        if not comment.thread and assigned[comment.id] == run.agent and run.status == "finished" then
          latest[comment.id] = run.id
        end
        assigned[comment.id] = nil
      end
    end
  end
  return latest
end

-- One-off commands use the same executable/argument contract as Lua config.
local function command_args(command)
  local argv, word, quote = {}, nil, nil
  local i = 1
  while i <= #command do
    local char = command:sub(i, i)
    local following = command:sub(i + 1, i + 1)
    if char == "\\" and quote ~= "'" and following:match([[^[%s'"\\]$]]) then
      word = (word or "") .. following
      i = i + 1
    elseif quote then
      if char == quote then
        quote = nil
      else
        word = word .. char
      end
    elseif char == '"' or char == "'" then
      word, quote = word or "", char
    elseif char:match("%s") then
      if word then
        table.insert(argv, word)
        word = nil
      end
    else
      word = (word or "") .. char
    end
    i = i + 1
  end
  if quote then return nil, "Close the quoted argument in the agent command" end
  if word then table.insert(argv, word) end
  if not argv[1] or argv[1] == "" then return nil, "Enter an agent executable" end
  return argv
end

function M.open(owner, entries, path, ctx, active, on_launch, options)
  options = options or {}
  local prompt_options = { instructions = options.instructions, threads = {}, previous = {} }
  local agents = config.get().agents
  local action = #agents == 0 and "Enter command…" or #agents == 1 and ("Run " .. agents[1].name) or "Choose agent…"
  local review_path = ctx and ctx.review_file or path
  local initial = runs.by_comment(active, review_path)
  local pending = pending_reviews(ctx, entries)
  local rows = { { text = ctx and ("Checkout  " .. vim.fn.strtrans(ctx.root)) or "No Git checkout · Copy only" } }
  if not ctx then
    action = "Unavailable"
  elseif #agents == 1 then
    table.insert(rows, { text = "Agent     " .. describe(agents[1]) })
  elseif #agents == 0 then
    table.insert(rows, { text = "Custom command · Access unknown" })
  end
  local first_comment = #rows + 2
  local previous_file
  for _, entry in ipairs(entries) do
    if entry.file ~= previous_file then
      if previous_file then table.insert(rows, { text = "" }) end
      table.insert(rows, { text = entry.file })
      previous_file = entry.file
    end
    local item = entry.item
    prompt_options.threads[item.id] = item.thread
    if options.selected and options.selected[item.id] and item.replies then
      prompt_options.previous[item.id] = replies.latest(item)
    end
    local first = entry.line or item.line
    local location = "L" .. first
    local target = entry.target or item
    if target.end_line and target.end_line > target.line then
      location = location .. "–" .. (first + target.end_line - target.line)
    end
    if (entry.side or item.line_ref) == "old" then location = location .. " (old)" end
    local checked = item.status == "open" and not (entry.placement or initial[item.id] or pending[item.id])
    if options.selected then checked = options.selected[item.id] end
    table.insert(rows, {
      id = item.id,
      item = item,
      placement = entry.placement,
      checked = checked,
      text = string.format("%s  %s  %-7s", item.id, location, item.status),
      issue = item.issue:match("[^\n]*"),
    })
  end

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local preview_buf = api.nvim_create_buf(false, true)
  vim.bo[preview_buf].bufhidden = "wipe"
  local function layout()
    local available_width = api.nvim_win_get_width(owner)
    local available_height = api.nvim_win_get_height(owner) - vim.fn.getwininfo(owner)[1].winbar
    local width = math.max(1, math.min(96, available_width - 4))
    local content_height = math.max(2, available_height - 6)
    local height = math.min(#rows, content_height - 1, math.max(first_comment, math.ceil(content_height / 2)))
    local preview_height = math.max(1, math.min(12, content_height - height))
    local top = math.max(0, math.floor((available_height - height - preview_height - 4) / 2))
    local launch_hint = " Ctrl-R " .. action
    local footer = launch_hint .. " "
    for _, hint in ipairs({
      " · j/k move · Space toggle · a all/none · Ctrl-C cancel",
      " · Space toggle · a all/none",
      " · Space toggle",
      "",
    }) do
      local candidate = launch_hint .. " · Ctrl-S Copy" .. hint .. " "
      if vim.fn.strdisplaywidth(candidate) <= width then
        footer = candidate
        break
      end
    end
    local list = {
      relative = "win",
      win = owner,
      style = "minimal",
      border = "rounded",
      row = top,
      col = math.max(0, math.floor((available_width - width - 2) / 2)),
      height = height,
      width = width,
      footer = footer,
      footer_pos = "left",
    }
    local preview = vim.tbl_extend("force", list, {
      row = top + height + 2,
      height = preview_height,
      title = " Prompt preview ",
      footer = width >= 48 and " i Instructions · Tab switch · j/k scroll preview " or " i Instructions · Tab ",
    })
    return list, preview
  end
  local list_layout, preview_layout = layout()
  local win = api.nvim_open_win(buf, true, list_layout)
  local preview_win = api.nvim_open_win(preview_buf, false, preview_layout)
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  vim.wo[preview_win].wrap = true
  vim.wo[preview_win].linebreak = true

  local ids, prompt = {}, nil
  local function render()
    local by_comment = runs.by_comment(active, review_path)
    local cursor = api.nvim_win_get_cursor(win)
    local lines = {}
    ids = {}
    for _, row in ipairs(rows) do
      local prefix = ""
      if row.id then prefix = row.checked and "  [x] " or "  [ ] " end
      local run = row.id and by_comment[row.id]
      local assignment = row.item and row.item.assigned_to
      local last = pending[row.id]
      if run then
        assignment = ("%s #%d %s"):format(run.agent, run.id, run.status)
      elseif last then
        assignment = ("%s #%d · Awaiting review"):format(assignment, last)
      end
      local badge = assignment and ("  " .. assignment .. " ·") or ""
      local placement = row.placement and ("  " .. row.placement) or ""
      table.insert(lines, prefix .. row.text .. placement .. badge .. (row.issue and ("  " .. row.issue) or ""))
      if row.checked then table.insert(ids, row.id) end
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    api.nvim_win_set_config(
      win,
      { title = string.format(" %s · %d of %d selected ", options.title or "Agent handoff", #ids, #entries) }
    )
    api.nvim_win_set_cursor(win, cursor)
    local next_prompt = #ids > 0 and runs.handoff(ids, review_path, ctx, active, nil, prompt_options) or ""
    if next_prompt ~= prompt then
      prompt = next_prompt
      local text = prompt ~= "" and prompt or "Select a comment to preview the handoff."
      vim.bo[preview_buf].modifiable = true
      api.nvim_buf_set_lines(preview_buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
      vim.bo[preview_buf].modifiable = false
      api.nvim_win_set_cursor(preview_win, { 1, 0 })
    end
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
  local closing = false
  local function close()
    if closing then return end
    closing = true
    if api.nvim_win_is_valid(preview_win) then api.nvim_win_close(preview_win, true) end
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function copy()
    if #ids == 0 then return ui.notify("Select at least one comment to copy") end
    if vim.fn.has("clipboard") == 0 then
      return ui.notify("Copy requires a Neovim clipboard provider. See :help clipboard.", vim.log.levels.WARN)
    end
    local ok, result = pcall(vim.fn.setreg, "+", prompt, "v")
    if not ok or result ~= 0 then return ui.notify("Could not copy the handoff", vim.log.levels.ERROR) end
    close()
    ui.notify("Copied agent handoff to clipboard")
  end
  local opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set("n", "j", function() move(1) end, opts)
  vim.keymap.set("n", "k", function() move(-1) end, opts)
  vim.keymap.set("n", "<Space>", function()
    local row = rows[api.nvim_win_get_cursor(win)[1]]
    if row.id then
      row.checked = not row.checked
      render()
    end
  end, opts)
  vim.keymap.set("n", "a", function()
    local select_all = #ids < #entries
    for _, row in ipairs(rows) do
      if row.id then row.checked = select_all end
    end
    render()
  end, opts)
  local function submit()
    if not ctx then return ui.notify("Open a Git checkout to launch an agent") end
    if #ids == 0 then return ui.notify("Select at least one comment to submit") end
    local selected, confirmed = vim.deepcopy(ids), {}
    local function launch(agent)
      if not agent or closing or not api.nvim_win_is_valid(win) then return end
      local run, err = runs.launch(ctx, agent, selected, confirmed, prompt_options)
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
    local function custom_command()
      vim.ui.input({ prompt = "Command (access unknown, reads stdin): ", completion = "shellcmd" }, function(command)
        if not command or vim.trim(command) == "" then return end
        local argv, err = command_args(command)
        if not argv then return ui.notify(err, vim.log.levels.WARN) end
        local agent = { name = vim.fs.basename(argv[1]), command = argv }
        local normalized, invalid = config.normalize({ agents = { agent } })
        if not normalized then return ui.notify(invalid, vim.log.levels.WARN) end
        launch(normalized.agents[1])
      end)
    end
    if #agents == 0 then
      custom_command()
    elseif #agents == 1 then
      launch(agents[1])
    else
      local custom = { name = "Custom command…" }
      local choices = vim.list_extend(vim.list_slice(agents), { custom })
      vim.ui.select(choices, {
        prompt = "Run handoff with",
        format_item = function(agent)
          return agent == custom and "Custom command… · Access unknown" or describe(agent)
        end,
      }, function(agent)
        if agent == custom then
          custom_command()
        else
          launch(agent)
        end
      end)
    end
  end
  for _, pane in ipairs({ buf, preview_buf }) do
    local maps = { buffer = pane, silent = true, nowait = true }
    vim.keymap.set("n", "i", function()
      vim.ui.input(
        { prompt = "Instructions for selected comments: ", default = prompt_options.instructions or "" },
        function(value)
          if value == nil or closing or not api.nvim_win_is_valid(win) then return end
          prompt_options.instructions = vim.trim(value) ~= "" and value or nil
          render()
        end
      )
    end, maps)
    vim.keymap.set("n", "<C-r>", submit, maps)
    vim.keymap.set("n", "<C-s>", copy, maps)
    vim.keymap.set(
      "n",
      "<Tab>",
      function() api.nvim_set_current_win(api.nvim_get_current_win() == win and preview_win or win) end,
      maps
    )
    for _, key in ipairs({ "<C-c>", "<Esc>", "q" }) do
      vim.keymap.set("n", key, close, maps)
    end
  end
  for _, key in ipairs({ "j", "k" }) do
    vim.keymap.set("n", key, "g" .. key, { buffer = preview_buf, silent = true })
  end

  local group = api.nvim_create_augroup("locoreview_handoff_" .. win, {})
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = group,
    callback = function()
      if closing or not api.nvim_win_is_valid(owner) then return end
      if not api.nvim_win_is_valid(win) or not api.nvim_win_is_valid(preview_win) then return end
      local list, preview = layout()
      api.nvim_win_set_config(win, list)
      api.nvim_win_set_config(preview_win, preview)
    end,
  })
  api.nvim_create_autocmd("WinClosed", { group = group, pattern = tostring(owner), callback = close })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = { tostring(win), tostring(preview_win) },
    callback = function()
      if not closing then vim.schedule(close) end
    end,
  })
  api.nvim_create_autocmd(
    "BufWipeout",
    { group = group, buffer = buf, once = true, callback = function() api.nvim_del_augroup_by_id(group) end }
  )
  render()
  if options.selected then
    for i, row in ipairs(rows) do
      if row.checked then
        first_comment = i
        break
      end
    end
  end
  api.nvim_win_set_cursor(win, { first_comment, 0 })
  return win,
    function(current)
      if not closing and api.nvim_win_is_valid(win) and api.nvim_win_is_valid(preview_win) then
        active, pending = current, pending_reviews(ctx, entries)
        render()
      end
    end
end

return M
