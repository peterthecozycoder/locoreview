local M = {}
local replies = require("locoreview.replies")
local api = vim.api
local ui = require("locoreview.ui")
local runs = require("locoreview.runs")
local style = require("locoreview.agent_style")
local config = require("locoreview.config")
local providers = require("locoreview.agents")

local access = {
  codex = "Workspace writes · No approval prompts",
  cursor = "Force and trust enabled (--force --trust)",
  claude = "Accepts file edits (acceptEdits)",
}
local compact_access = { codex = "Writes · No approvals", cursor = "--force --trust", claude = "acceptEdits" }

local function session_label(run)
  return runs.is_active(run) and ("#%d busy"):format(run.id) or ("↩ #%d"):format(run.id)
end

local function describe(agent, info, session, width)
  if info then
    local label = agent.name .. (session and " " .. session_label(session) or "")
    local model = info.override or (session and session.model) or info.default or "CLI default"
    local suffix = access[info.provider]
    local effort = info.effort and " · " .. info.effort or ""
    if width then
      local room = width - vim.fn.strdisplaywidth(label .. " ·  · ")
      if vim.fn.strdisplaywidth(model .. suffix) > room then suffix = compact_access[info.provider] end
      local space = room - vim.fn.strdisplaywidth(suffix)
      if vim.fn.strdisplaywidth(model .. effort) > space then effort = "" end
      model = style.clip(model, math.max(8, space))
    end
    return label .. " · " .. model .. effort .. " · " .. suffix, suffix
  end
  local words = {}
  for _, arg in ipairs(agent.command) do
    table.insert(words, arg:match("^[%w_./%-]+$") and arg or vim.json.encode(arg))
  end
  return agent.name .. " · Access unknown · " .. table.concat(words, " "), "Access unknown"
end

local function eligible(row, active)
  return row.item.status == "open" and not (row.placement or active[row.id] or replies.pending(row.item))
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

local function comment_line(row, run, width, location_width)
  local closed = row.item.status ~= "open"
  local box = closed and "[-]" or row.checked and "[x]" or "[ ]"
  local prefix = "  " .. box .. " " .. row.id .. "  " .. style.pad(row.location, location_width) .. "  "
  local room = width - vim.fn.strdisplaywidth(prefix)
  local last = replies.pending(row.item)
  local assignment, color = row.item.assigned_to, "LocoReviewSubtle"
  if run then
    assignment = ("%s #%d %s"):format(run.agent, run.id, run.status)
    color = "LocoReviewAction"
  elseif last then
    assignment = ("%s #%d · Ready for review"):format(assignment, last)
    color = "DiagnosticOk"
  end
  local labels = {}
  if closed then table.insert(labels, ui.statuses[row.item.status]) end
  if row.placement then table.insert(labels, row.placement) end
  if assignment then table.insert(labels, assignment) end
  local badge = table.concat(labels, " · ")
  -- Drop the agent's name before crowding out the issue or its status.
  if vim.fn.strdisplaywidth(badge) + 20 > room then
    badge = closed and ui.statuses[row.item.status] or row.placement or (run and run.status) or (last and "Ready") or ""
  end
  local cells = room - (badge ~= "" and vim.fn.strdisplaywidth(badge) + 2 or 0)
  local issue = style.clip(row.issue:gsub("%s+", " "), cells)
  local body = prefix .. (badge ~= "" and style.pad(issue, cells) .. "  " or issue)
  return body .. badge, { prefix = #prefix, body = #body, color = color, closed = closed }
end

function M.open(owner, entries, path, ctx, active, on_launch, options)
  options = options or {}
  local prompt_options = { instructions = options.instructions, requests = {}, previous = {} }
  local agents = config.get().agents
  local action = #agents == 0 and "Enter command…" or #agents == 1 and ("Run " .. agents[1].name) or "Run with…"
  local info, sessions, new_session = {}, {}, false
  if ctx then
    for _, agent in ipairs(agents) do
      local provider = providers.preset(agent)
      if provider then
        local default, effort = providers.defaults(provider, ctx.root)
        info[agent.name] =
          { provider = provider, default = default, effort = effort, override = config.get().agent_models[provider] }
      end
    end
  end
  local function refresh_sessions()
    sessions = {}
    for _, agent in ipairs(agents) do
      if info[agent.name] then sessions[agent.name] = runs.session(ctx, agent) end
    end
    if not next(sessions) then new_session = false end
  end
  refresh_sessions()
  local review_path = ctx and ctx.review_file or path
  local by_comment = runs.by_comment(active, review_path)
  local rows = { { text = ctx and ("Checkout  " .. vim.fn.strtrans(ctx.root)) or "No Git checkout · Copy only" } }
  if not ctx then
    action = "Unavailable"
  elseif #agents == 1 then
    table.insert(rows, { text = "" })
  elseif #agents == 0 then
    table.insert(rows, { text = "Custom command · Access unknown" })
  end
  local first_comment = #rows + 2
  local section
  local location_width = 0
  for _, entry in ipairs(entries) do
    if not section or entry.file ~= section.text then
      if section then table.insert(rows, { text = "" }) end
      section = { text = entry.file, total = 0 }
      table.insert(rows, section)
    end
    section.total = section.total + 1
    local item = entry.item
    prompt_options.requests[item.id] = item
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
    location_width = math.max(location_width, vim.fn.strdisplaywidth(location))
    local row = {
      id = item.id,
      item = item,
      placement = entry.placement,
      location = location,
      section = section,
      issue = item.issue:match("[^\n]*"),
    }
    if options.selected then
      row.checked = item.status == "open" and options.selected[item.id]
    else
      row.checked = eligible(row, by_comment)
    end
    table.insert(rows, row)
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
    local list = {
      relative = "win",
      win = owner,
      style = "minimal",
      border = "rounded",
      row = top,
      col = math.max(0, math.floor((available_width - width - 2) / 2)),
      height = height,
      width = width,
    }
    local preview = vim.tbl_extend("force", list, {
      row = top + height + 2,
      height = preview_height,
      title = " Prompt preview ",
      footer = style.footer({
        width >= 40 and "i Edit instructions" or "i Instructions",
        width >= 40 and "Tab Switch panes" or "Tab Switch",
        width >= 53 and "j/k Scroll" or nil,
      }),
    })
    return list, preview
  end
  local list_layout, preview_layout = layout()
  local win = api.nvim_open_win(buf, true, list_layout)
  local preview_win = api.nvim_open_win(preview_buf, false, preview_layout)
  local group = api.nvim_create_augroup("locoreview_handoff_" .. win, {})
  style.setup(group)
  local function focus()
    local current = api.nvim_get_current_win()
    style.focus(win, current == win)
    style.focus(preview_win, current == preview_win)
  end
  focus()
  for _, pane in ipairs({ buf, preview_buf }) do
    api.nvim_create_autocmd("WinEnter", { group = group, buffer = pane, callback = focus })
  end
  vim.wo[win].cursorline = true
  -- Keep one row per comment so long issues cannot push the launch details out of view.
  vim.wo[win].wrap = false
  vim.wo[preview_win].wrap = true
  vim.wo[preview_win].linebreak = true

  local function footer(width, count, unchecked)
    local hints = { "Ctrl-R " .. action, "? Help" }
    local function add(hint)
      if vim.fn.strdisplaywidth(table.concat(hints, " · ") .. " · " .. hint) + 2 <= width then
        table.insert(hints, 2, hint)
      end
    end
    if next(sessions) then add(new_session and "n Use previous" or "n New session") end
    if count > 0 then add(unchecked > 0 and "a Select " .. unchecked or "a Clear " .. count) end
    add("Space Select")
    add("y Copy prompt")
    return style.footer(hints)
  end
  local ids, prompt, targets, unchecked
  local function render()
    local cursor = api.nvim_win_get_cursor(win)
    local lines, exceptions = {}, 0
    ids, targets, unchecked = {}, {}, 0
    local width = api.nvim_win_get_width(win) - 1
    if ctx and #agents == 1 then
      local agent = agents[1]
      local text, warning = describe(agent, info[agent.name], not new_session and sessions[agent.name], width - 10)
      rows[2].text, rows[2].warning = "Agent     " .. text, warning
    end
    for _, row in ipairs(rows) do
      if row.total then row.checked_count = 0 end
      if row.id and eligible(row, by_comment) then
        table.insert(targets, row)
        if not row.checked then unchecked = unchecked + 1 end
      elseif row.checked then
        exceptions = exceptions + 1
      end
      if row.checked then
        row.section.checked_count = row.section.checked_count + 1
        table.insert(ids, row.id)
      end
    end
    local marks = {}
    for i, row in ipairs(rows) do
      if row.total then
        local count = ("%d / %d"):format(row.checked_count, row.total)
        local cells = width - #count - 1
        lines[i] = style.pad(style.clip(" " .. row.text, cells - 1), cells) .. count
      elseif row.id then
        lines[i], marks[i] = comment_line(row, by_comment[row.id], width, location_width)
      else
        lines[i] = row.text ~= "" and " " .. row.text or ""
      end
    end
    style.clear(buf)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    for i, row in ipairs(rows) do
      local mark = marks[i]
      if row.total then
        style.line(buf, i, "LocoReviewFile")
      elseif mark then
        style.span(buf, i, 2, 5, row.checked and "LocoReviewAction" or "LocoReviewSubtle")
        style.span(buf, i, 6, mark.closed and mark.body or mark.prefix, "LocoReviewSubtle")
        style.span(buf, i, mark.body, #lines[i], mark.color)
      elseif row.text ~= "" then
        style.span(buf, i, 0, math.min(11, #lines[i]), "LocoReviewSubtle")
        if i == 2 then
          local start = lines[i]:find(row.warning or "Access unknown", 1, true)
          if start then style.span(buf, i, start - 1, #lines[i], "DiagnosticWarn") end
        end
      end
    end
    local title = ("%s · %d of %d selected"):format(options.title or "Agent handoff", #ids, #entries)
    if exceptions > 0 then
      title = title .. " · " .. exceptions .. (exceptions == 1 and " exception" or " exceptions")
    end
    if new_session then
      title = title .. " · New session"
    elseif #agents > 1 and next(sessions) then
      local name, session = next(sessions)
      local label = next(sessions, name) and (vim.tbl_count(sessions) .. " sessions")
        or (name .. " " .. session_label(session))
      title = title .. " · " .. label
    end
    api.nvim_win_set_config(win, { title = " " .. title .. " ", footer = footer(width + 1, #targets, unchecked) })
    api.nvim_win_set_cursor(win, cursor)
    local next_prompt = #ids > 0 and runs.handoff(ids, review_path, ctx, active, nil, prompt_options) or ""
    if next_prompt ~= prompt then
      prompt = next_prompt
      local text = prompt ~= "" and prompt or "Select a comment to preview the handoff."
      vim.bo[preview_buf].modifiable = true
      local preview_lines = vim.split(text, "\n", { plain = true })
      style.clear(preview_buf)
      api.nvim_buf_set_lines(preview_buf, 0, -1, false, preview_lines)
      style.prompt(preview_buf, preview_lines)
      vim.bo[preview_buf].modifiable = false
      local note = prompt_options.instructions and prompt ~= "" and " · Instructions added" or ""
      api.nvim_win_set_config(preview_win, { title = " Prompt preview" .. note .. " " })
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
    local current = api.nvim_get_current_win()
    if (current == win or current == preview_win) and api.nvim_win_is_valid(owner) then
      api.nvim_set_current_win(owner)
    end
    if api.nvim_win_is_valid(preview_win) then api.nvim_win_close(preview_win, true) end
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function copy(legacy)
    if #ids == 0 then return ui.notify("Select at least one comment to copy") end
    if vim.fn.has("clipboard") == 0 then
      return ui.notify("Copy requires a Neovim clipboard provider. See :help clipboard.", vim.log.levels.WARN)
    end
    local ok, result = pcall(vim.fn.setreg, "+", prompt, "v")
    if not ok or result ~= 0 then return ui.notify("Could not copy the handoff", vim.log.levels.ERROR) end
    close()
    ui.notify(legacy and "Copied prompt · use y to copy" or "Copied prompt")
  end
  local function toggle()
    local row = rows[api.nvim_win_get_cursor(win)[1]]
    if not row.id then return ui.notify("Move to a comment with j or k") end
    if row.item.status ~= "open" then return ui.notify("Reopen this comment before selecting it") end
    row.checked = not row.checked
    render()
  end
  local function toggle_eligible()
    if #targets == 0 then
      return ui.notify("No eligible comments. Use Space for other open comments or reopen a closed thread.")
    end
    for _, row in ipairs(targets) do
      row.checked = unchecked > 0
    end
    render()
  end
  local function submit()
    if not ctx then return ui.notify("Open a Git checkout to launch an agent") end
    if #ids == 0 then return ui.notify("Select at least one comment to submit") end
    local selected, confirmed = vim.deepcopy(ids), {}
    local instructions, fresh, shown = prompt_options.instructions, new_session, sessions
    local summary = ("%d selected · %s"):format(#selected, vim.fn.strtrans(ctx.root))
    local function launch(agent, custom)
      if not agent or closing or not api.nvim_win_is_valid(win) then return end
      if not vim.deep_equal(ids, selected) or instructions ~= prompt_options.instructions or fresh ~= new_session then
        return ui.notify("Handoff changed. Check the preview and press Ctrl-R again.")
      end
      local session = not custom and not fresh and shown[agent.name]
      local launch_options = vim.tbl_extend("force", prompt_options, {
        custom = custom,
        new_session = fresh,
        session_uid = session and session.uid or false,
      })
      local run, err = runs.launch(ctx, agent, selected, confirmed, launch_options)
      if not run then
        if type(err) == "table" then
          ui.prompt_confirm(
            "Already assigned to " .. err.message .. ". Launch " .. agent.name .. " anyway?",
            function(yes)
              if yes then
                confirmed = vim.tbl_extend("force", confirmed, err.matches)
                launch(agent, custom)
              end
            end
          )
        else
          refresh_sessions()
          render()
          ui.notify(err, vim.log.levels.ERROR)
        end
        return
      end
      close()
      on_launch()
      ui.notify(("Started %s #%d on %s"):format(agent.name, run.id, table.concat(selected, ", ")))
    end
    local function custom_command()
      vim.ui.input(
        { prompt = summary .. " · Command (access unknown, reads stdin): ", completion = "shellcmd" },
        function(command)
          if not command or vim.trim(command) == "" then return end
          local argv, err = command_args(command)
          if not argv then return ui.notify(err, vim.log.levels.WARN) end
          local agent = { name = vim.fs.basename(argv[1]), command = argv }
          local normalized, invalid = config.normalize({ agents = { agent } })
          if not normalized then return ui.notify(invalid, vim.log.levels.WARN) end
          launch(normalized.agents[1], true)
        end
      )
    end
    if #agents == 0 then
      custom_command()
    elseif #agents == 1 then
      launch(agents[1])
    else
      local custom = { name = "Custom command…" }
      local choices = vim.list_extend(vim.list_slice(agents), { custom })
      vim.ui.select(choices, {
        prompt = "Run handoff · " .. summary,
        format_item = function(agent)
          return agent == custom and "Custom command… · Access unknown"
            or describe(agent, info[agent.name], not fresh and shown[agent.name])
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
  local function instructions()
    vim.ui.input(
      { prompt = "Instructions for selected comments: ", default = prompt_options.instructions or "" },
      function(value)
        if value == nil or closing or not api.nvim_win_is_valid(win) then return end
        prompt_options.instructions = vim.trim(value) ~= "" and value or nil
        render()
      end
    )
  end
  local function switch() api.nvim_set_current_win(api.nvim_get_current_win() == win and preview_win or win) end

  local shortcuts = {}
  local function bind(buffers, label, desc, mappings)
    table.insert(shortcuts, { label, desc })
    for _, pane in ipairs(buffers) do
      for key, callback in pairs(mappings) do
        vim.keymap.set("n", key, callback, { buffer = pane, silent = true, nowait = true, desc = desc })
      end
    end
  end
  local both = { buf, preview_buf }
  table.insert(shortcuts, { "Checklist" })
  bind({ buf }, "j / k", "Next / previous comment", { j = function() move(1) end, k = function() move(-1) end })
  bind({ buf }, "Space", "Toggle one open comment", { ["<Space>"] = toggle })
  bind({ buf }, "a", "Toggle eligible comments", { a = toggle_eligible })
  table.insert(shortcuts, { "Prompt preview" })
  bind({ preview_buf }, "j / k", "Scroll down / up", { j = "gj", k = "gk" })
  table.insert(shortcuts, { "Either pane" })
  bind(both, "Tab", "Switch panes", { ["<Tab>"] = switch })
  bind(both, "i", "Edit instructions", { i = instructions })
  if next(info) then
    bind(both, "n", "Toggle a fresh session when ↩ or busy is shown", {
      n = function()
        if not next(sessions) then return end
        new_session = not new_session
        render()
      end,
    })
  end
  bind(
    both,
    "y / Ctrl-S",
    "Copy prompt and close",
    { y = function() copy(false) end, ["<C-s>"] = function() copy(true) end }
  )
  bind(both, "Ctrl-R", action, { ["<C-r>"] = submit })
  bind(both, "q / Esc / Ctrl-C", "Cancel handoff", { q = close, ["<Esc>"] = close, ["<C-c>"] = close })
  table.insert(shortcuts, { "Eligible comments" })
  table.insert(shortcuts, { "", "Open in this diff, with no active run" })
  table.insert(shortcuts, { "", "and no reply ready for review." })
  table.insert(shortcuts, { "", "a leaves exceptions selected." })
  if ctx then
    if #agents == 1 and info[agents[1].name] then
      local agent = agents[1]
      table.insert(shortcuts, { "Agent", (describe(agent, info[agent.name])) })
    end
    table.insert(shortcuts, { "Checkout", vim.fn.strtrans(ctx.root) })
  end
  for _, pane in ipairs({ win, preview_win }) do
    require("locoreview.help").attach(pane, "Agent handoff", shortcuts, owner)
  end

  api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = group,
    callback = function()
      if closing or not api.nvim_win_is_valid(owner) then return end
      if not api.nvim_win_is_valid(win) or not api.nvim_win_is_valid(preview_win) then return end
      local list, preview = layout()
      api.nvim_win_set_config(win, list)
      preview.title = nil
      api.nvim_win_set_config(preview_win, preview)
      render()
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
        active = current
        by_comment = runs.by_comment(active, review_path)
        refresh_sessions()
        render()
      end
    end
end

return M
