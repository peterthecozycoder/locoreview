local M = {}
local api = vim.api
local style = require("locoreview.agent_style")
local providers = require("locoreview.agents")
local runs = require("locoreview.runs")
local ui = require("locoreview.ui")

local tabs = { "Agents", "Models", "Sessions" }

local function session_label(group)
  local first, last = group.first, group.last
  local parts = {
    runs.is_active(last) and ("#%d busy"):format(last.id) or ("↩ #%d"):format(last.id),
    style.clip(first.subject or first.comments[1].file, 25),
    last.branch or "unknown branch",
    last.model or last.configured_model or "CLI default",
    group.count == 1 and "1 run" or ("%d runs from #%d"):format(group.count, first.id),
    os.date("%b %d %H:%M", last.started),
  }
  return table.concat(parts, " · ")
end

-- The handoff owns both windows. A temporary buffer keeps picker mappings
-- separate from the checklist and is wiped when we switch back.
function M.open(win, ctx, choices, sessions_first, describe, preview, done)
  local branch = runs.branch(ctx)
  local records
  local function history()
    records = records or runs.history(ctx)
    return records
  end
  local tab, index = sessions_first and 3 or 1, 1
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_win_set_buf(win, buf)
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  local rows
  local function selected() return rows[api.nvim_win_get_cursor(win)[1]] end
  local function update()
    local row = selected()
    if tab == 1 then index = row.index end
    local choice = choices[index]
    if tab == 2 and not row.input then choice.model = row.model end
    if tab == 3 and choice.info then choice.session = row.session end
    local session = choice.session
    local warning = session and session.branch and session.branch ~= branch
    local title = {}
    for i, name in ipairs(tabs) do
      table.insert(title, {
        i == tab and (" [" .. name .. "] ") or (" " .. name .. " "),
        i == tab and "LocoReviewAction" or "LocoReviewSubtle",
      })
    end
    table.insert(title, { "  " .. choice.agent.name, "LocoReviewAction" })
    if warning then
      table.insert(title, { "  ⚠ " .. session.branch .. " → " .. (branch or "?"), "DiagnosticWarn" })
    end
    local hints = { "Tab Switch", tab == 1 and "Enter Models" or "Enter Select", "Ctrl-R Run", "q Back" }
    if api.nvim_win_get_width(win) >= 64 then table.insert(hints, 2, "s Sessions") end
    api.nvim_win_set_config(win, { title = title, footer = style.footer(hints) })
    preview(choice)
  end
  local function render()
    local choice = choices[index]
    rows = {}
    local target = 1
    if tab == 1 then
      target = index
      for i, entry in ipairs(choices) do
        local label, warning = describe(entry, api.nvim_win_get_width(win) - 2)
        rows[i] = { label = label, warning = warning, index = i }
      end
    elseif not choice.info then
      rows[1] = { label = "Custom commands use their own model and session settings." }
    elseif tab == 2 then
      rows[1] = { label = "CLI default", model = false }
      choice.models = choice.models or providers.models(choice.info, history())
      for _, model in ipairs(choice.models) do
        local label = model == choice.info.override and model .. " · configured" or model
        table.insert(rows, { label = label, model = model })
        if choice.model == model then target = #rows end
      end
      table.insert(rows, { label = "Enter model name…", input = true })
    else
      rows[1] = { label = "New conversation", session = false }
      for _, conversation in ipairs(runs.conversations(history(), choice.info.provider)) do
        local last = conversation.last
        table.insert(rows, { label = session_label(conversation), session = last })
        local session = choice.session
        if session and (session.uid == last.uid or (last.session_id and session.session_id == last.session_id)) then
          target = #rows
        end
      end
    end
    local lines = {}
    for i, row in ipairs(rows) do
      lines[i] = "  " .. row.label
    end
    style.clear(buf)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    for i, row in ipairs(rows) do
      if row.warning then
        local start = lines[i]:find(row.warning, 1, true) - 1
        style.span(buf, i, start, start + #row.warning, "DiagnosticWarn")
      end
    end
    api.nvim_win_set_cursor(win, { target, 0 })
    update()
  end
  local function switch(next_tab)
    update()
    tab = next_tab
    render()
  end
  local function accept(launch)
    update()
    local choice = choices[index]
    if selected().input then
      return vim.ui.input({ prompt = "Model for " .. choice.agent.name .. ": " }, function(value)
        if not value or not api.nvim_buf_is_valid(buf) then return end
        local model = vim.trim(value)
        if not require("locoreview.config").valid_model(model) then return ui.notify("Invalid model name") end
        if not vim.tbl_contains(choice.models, model) then table.insert(choice.models, model) end
        choice.model, tab = model, 1
        render()
      end)
    end
    if not launch then
      tab = tab == 1 and 2 or 1
      return render()
    end
    if runs.is_active(choice.session) then return ui.notify("Session busy. Press s and choose a new conversation.") end
    choice.branch = branch
    done(choice)
  end
  local function map(keys, callback)
    for _, key in ipairs(keys) do
      vim.keymap.set("n", key, callback, { buffer = buf, nowait = true, silent = true })
    end
  end
  map({ "<Tab>" }, function() switch(tab % #tabs + 1) end)
  map({ "s" }, function() switch(3) end)
  map({ "<CR>" }, function() accept(false) end)
  map({ "<C-r>" }, function() accept(true) end)
  map({ "q", "<Esc>", "<C-c>" }, function() done() end)
  api.nvim_create_autocmd("CursorMoved", { buffer = buf, callback = update })
  render()
  return function(runs_changed)
    if runs_changed then records = nil end
    for _, choice in ipairs(choices) do
      if runs.is_active(choice.session) then
        choice.session = runs.session(ctx, choice.agent, choice.session) or false
      end
    end
    render()
  end
end

return M
