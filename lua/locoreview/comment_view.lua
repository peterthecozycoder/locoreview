-- A focused, read-only comment browser.
local git = require("locoreview.git")
local M = {}
local replies = require("locoreview.replies")
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local ui = require("locoreview.ui")
local api = vim.api
local fix_view = require("locoreview.fix_view")
local pr = require("locoreview.pr_view")
local panel = require("locoreview.panel")
local intents = require("locoreview.types").INTENTS

local function help(labels, more, item, all)
  local rows = {
    { "Navigate" },
    { "[o / ]o", all and "All comments" or "Open comments" },
    { "/", "Search comments" },
    { "a", all and "Show open comments" or "Show all comments" },
    { "Enter", labels["<CR>"] },
    { "Comment" },
    { "e", labels.e },
    { "f", item and (item.status == "open" and "Resolve comment" or "Reopen comment") or labels.f },
    { "d", labels.d },
  }
  local reply = item and replies.latest(item)
  local function add(key) table.insert(rows, { key, labels[key] }) end
  if reply or more then
    table.insert(rows, { reply and "Reply" or "Reply · requires an agent reply" })
    if more or item.status == "open" then add("H") end
    add("A")
    add("P")
    add("T")
    add("D")
    if more or #(reply.locations or {}) > 1 then add("gl") end
    add("gA")
  end
  table.insert(rows, { "View" })
  add("R")
  table.insert(rows, { "q / Esc", labels.q })
  if more then
    table.insert(rows, { "More" })
    add("p")
    add("Q")
    add("O")
    table.insert(rows, { ":ReviewToggleSigns", "Toggle source signs" })
    table.insert(rows, { "Priority", "e Edit · Ctrl-G Priority · Ctrl-S Save" })
  end
  return rows
end

function M.open(path, location)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local group = api.nvim_create_augroup("locoreview_comments_" .. buf, {})
  panel.setup(group)
  local function layout()
    local width = math.max(1, math.min(96, vim.o.columns - 4))
    local height = math.max(1, math.min(26, vim.o.lines - 6))
    return {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      width = width,
      height = height,
      row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
      col = math.max(0, math.floor((vim.o.columns - width) / 2)),
      footer = panel.footer(
        width >= 72 and { "Enter Source", "e Edit", "a Filter", "f Resolve/reopen", "? Help", "q Close" }
          or { "Enter Source", "? Help", "q Close" }
      ),
      footer_pos = "center",
    }
  end
  local win = api.nvim_open_win(buf, true, layout())
  panel.focus(win, true)
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].cursorline = true
  local progress = require("locoreview.progress")
  local ctx = require("locoreview.runs").context(git.repo_root(), path)
  local all = location ~= nil or (progress.read(ctx, "filter") or {}).all == true
  local items
  local initial = location and location.focus
  local rows, starts, visible = {}, {}, {}

  local function selected()
    if api.nvim_win_is_valid(win) then return rows[api.nvim_win_get_cursor(win)[1]] end
  end
  local function visible_position(item, resolve)
    if not all and item.status ~= "open" then return end
    if location and location.ids then
      local position = location.ids[item.id]
      if position and (not position.item or position.item.thread == item.thread) then
        return position.file, position.line or item.line, position.target or item, position.side
      end
      return
    end
    local line, file, _, target = resolve(item)
    if location and target.line_ref ~= location.side then return end
    if target.line_ref == "old" then line = target.line end
    if not location then return file, line or item.line, target end
    if
      file == location.file
      and line
      and location.line >= line
      and location.line <= line + (target.end_line or target.line) - target.line
    then
      return file, line, target
    end
  end
  local function load()
    if not fs.exists(path) then return {} end
    local loaded_items, err = store.load(path)
    if not loaded_items then ui.notify(err, vim.log.levels.ERROR) end
    return loaded_items
  end
  local function resize()
    if not api.nvim_win_is_valid(win) then return end
    local cfg = layout()
    local content_height = api.nvim_win_text_height(win, {}).all
    cfg.height = math.min(cfg.height, math.max(5, content_height))
    cfg.row = math.max(0, math.floor((vim.o.lines - cfg.height) / 2) - 1)
    local scope = location and string.format("%s:%d", location.file, location.line) or "Repository"
    local suffix = (" · %s · %d comment%s "):format(all and "All" or "Open", #visible, #visible == 1 and "" or "s")
    scope = panel.tail(scope, cfg.width - vim.fn.strdisplaywidth(suffix) - 1)
    cfg.title, cfg.title_pos = " " .. scope .. suffix, "left"
    api.nvim_win_set_config(win, cfg)
  end
  -- Help can have focus when the editor resizes.
  api.nvim_create_autocmd("VimResized", { group = group, callback = resize })
  api.nvim_create_autocmd(
    "BufWipeout",
    { buffer = buf, once = true, callback = function() api.nvim_del_augroup_by_id(group) end }
  )
  local function render()
    if not api.nvim_win_is_valid(win) then return end
    local current = selected()
    local cursor, next_row
    rows, starts, visible = {}, {}, {}
    local lines, highlights, badges = {}, {}, {}
    local resolve = require("locoreview.anchor").source_resolver()
    for _, item in ipairs(items) do
      local file, line, target, side = visible_position(item, resolve)
      if file then
        table.insert(visible, item)
        local first = #lines + 1
        table.insert(starts, first)
        highlights[first] = "LocoReviewFile"
        highlights[first + 1] = "LocoReviewSubtle"
        badges[first + 1] = item.severity
        if initial == item.id or current and current.id == item.id and current.thread == item.thread then
          cursor = first
        end
        if current and not next_row and tonumber(item.id:sub(4)) > tonumber(current.id:sub(4)) then next_row = first end
        local range = tostring(line)
          .. (
            target.end_line and target.end_line > target.line and "–" .. (line + target.end_line - target.line) or ""
          )
        table.insert(
          lines,
          string.format("%s   %s:%s%s", item.id, file, range, (side or target.line_ref) == "old" and " (removed)" or "")
        )
        local intent = item.intent and "  ·  " .. intents[item.intent] or ""
        table.insert(lines, " " .. item.severity:upper() .. "   " .. ui.statuses[item.status] .. intent)
        table.insert(lines, "")
        vim.list_extend(lines, vim.split(item.issue, "\n", { plain = true }))
        if item.requested_change ~= "" then
          vim.list_extend(lines, { "", "Requested change" })
          highlights[#lines] = "LocoReviewAction"
          vim.list_extend(lines, vim.split(item.requested_change, "\n", { plain = true }))
        end
        for index = #(item.replies or {}), 1, -1 do
          local reply = item.replies[index]
          local label = index == #item.replies and "Latest reply" or "Earlier reply"
          vim.list_extend(lines, { "", label .. " · " .. reply.date })
          highlights[#lines] = index == #item.replies and "LocoReviewHunk" or "LocoReviewSubtle"
          for _, reply_line in ipairs(replies.lines(reply)) do
            vim.list_extend(lines, vim.split(reply_line, "\n", { plain = true }))
          end
        end
        table.insert(lines, "")
        for row = first, #lines do
          rows[row] = item
        end
      end
    end
    initial = nil
    if #lines == 0 then
      lines = {
        all and "No comments. Press q to close and add a comment in source or the diff."
          or "No open comments. Press a to show all or q to close.",
      }
    end
    vim.bo[buf].modifiable = true
    for i, line in ipairs(lines) do
      if line ~= "" then lines[i] = "  " .. line end
    end
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    panel.clear(buf)
    for row, hl in pairs(highlights) do
      panel.line(buf, row, hl)
    end
    for row, severity in pairs(badges) do
      panel.span(buf, row - 1, 2, 2 + #rows[row].id, "LocoReviewAction")
      panel.span(buf, row, 2, 4 + #severity, "LocoReview" .. severity:gsub("^%l", string.upper))
    end
    resize()
    api.nvim_win_set_cursor(win, { cursor or next_row or (current and starts[#starts]) or 1, 0 })
  end
  local function refresh()
    local loaded = load()
    if loaded then
      items = loaded
      render()
      require("locoreview.commands").refresh(items, path)
    end
  end
  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  -- Reload for every mutation, including after an editor or confirmation dialog.
  local function mutate(item, operation, value)
    local next_items, err = store.mutate(path, item, operation, value)
    if not next_items then
      ui.notify(err, vim.log.levels.ERROR)
      return false
    end
    items = next_items
    render()
    require("locoreview.commands").refresh(items, path)
    return true
  end
  local map = require("locoreview.help").attach(
    win,
    "Comment commands",
    function(labels, more) return help(labels, more, selected(), all) end
  )
  local function on_item(key, callback, desc)
    map(key, function()
      local item = selected()
      if not item then return ui.notify(all and "No comments" or "No open comments") end
      callback(item)
    end, desc)
  end
  local function unchanged(item)
    if not api.nvim_win_is_valid(win) then return false end
    local latest = load()
    if not latest then return false end
    for _, candidate in ipairs(latest) do
      if candidate.id == item.id and vim.deep_equal(item, candidate) then return true end
    end
    ui.notify("Comment changed or disappeared. Press R to refresh.")
    return false
  end
  local function on_reply(key, callback, desc)
    on_item(key, function(item)
      local reply = replies.latest(item)
      if not reply then return ui.notify("No agent reply on this thread") end
      if key ~= "gA" and (not ctx or fs.review_file_path() ~= path) then
        return ui.notify("Open the review in its Git checkout")
      end
      callback(item, reply)
    end, desc)
  end
  local function working_tree(item)
    return function()
      if not unchanged(item) then return end
      local result = pr.working_tree()
      if result then close() end
      return result
    end
  end
  on_reply("A", function(item) pr.linked_run(ctx, item, "report", close) end, "Open linked run")
  on_reply("P", function(item) pr.linked_run(ctx, item, "changes") end, "View saved run changes")
  on_reply("T", function(item) pr.linked_run(ctx, item, "transcript", close) end, "Open linked transcript")
  on_reply("H", function(item)
    if item.status ~= "open" then return ui.notify("Reopen the comment before requesting changes") end
    if unchanged(item) then pr.request_changes(ctx, item) end
  end, "Request changes on open thread")
  on_reply(
    "D",
    function(item, reply) fix_view.inspect(item, reply, working_tree(item)) end,
    "Visit fix in working tree"
  )
  on_reply(
    "gl",
    function(item, reply) fix_view.choose(reply, working_tree(item)) end,
    "Choose among multiple fix locations"
  )
  on_reply("gA", fix_view.compare, "Compare two saved excerpts")
  on_item("e", function(item)
    ui.edit_comment(item, function(fields) return mutate(item, store.update, fields) end)
  end, "Edit comment, intent and priority")
  on_item(
    "f",
    function(item) mutate(item, store.transition, item.status == "open" and "fixed" or "open") end,
    "Resolve or reopen comment"
  )
  map("<C-g>", function() ui.notify("e Edit · Ctrl-G Priority · Ctrl-S Save") end, "Change priority in the editor")
  on_item("d", function(item)
    ui.confirm_delete(item, function(confirmed)
      if confirmed then mutate(item, store.delete) end
    end)
  end, "Delete comment…")
  local function open_source(item)
    local line, file = require("locoreview.anchor").source_resolver()(item)
    if not line and item.line_ref == "old" then
      ui.notify("removed lines exist only in the base revision; use the diff view")
      return
    end
    local root = ctx and ctx.root
    if not root then return end
    if not line then
      ui.notify("Comment needs reattachment in the working tree")
      return
    end
    close()
    if vim.bo.buftype ~= "" then vim.cmd("tabnew") end
    vim.cmd("edit " .. vim.fn.fnameescape(root .. "/" .. file))
    api.nvim_win_set_cursor(0, { math.min(line, api.nvim_buf_line_count(0)), 0 })
  end
  on_item("<CR>", open_source, "Open source at comment")
  local function jump(direction)
    local item = selected()
    if not item then return ui.notify(all and "No comments" or "No open comments") end
    for i, first in ipairs(starts) do
      if rows[first] == item then
        local index = (i - 1 + direction) % #starts + 1
        if #starts > 1 and index ~= i + direction then
          ui.notify(direction > 0 and "Wrapped to first" or "Wrapped to last")
        end
        api.nvim_win_set_cursor(win, { starts[index], 0 })
        return
      end
    end
  end
  -- Keep the old browser keys for the transition release.
  for _, suffix in ipairs({ "o", "c" }) do
    map("]" .. suffix, function() jump(1) end, "Next visible comment")
    map("[" .. suffix, function() jump(-1) end, "Previous visible comment")
  end
  map("a", function()
    all = not all
    if not location then progress.write(ctx, "filter", { all = all }) end
    render()
  end, "Toggle open/all comments")
  map("R", refresh, "Refresh comments")
  map("O", function()
    if not fs.ensure_file(path, "# Review Comments\n\n") then
      ui.notify("failed to create review file", vim.log.levels.ERROR)
      return
    end
    close()
    if vim.bo.buftype ~= "" then vim.cmd("tabnew") end
    vim.cmd("edit " .. vim.fn.fnameescape(path))
  end, "Open review Markdown")
  map("Q", function()
    -- Capture this view's filters so later quickfix refreshes use the same scope.
    local included = {}
    for _, item in ipairs(visible) do
      included[item.id] = true
    end
    local entries = require("locoreview.qf").populate(
      visible,
      function(item) return included[item.id] == true end,
      path
    )
    if not entries then return end
    close()
    vim.cmd("copen")
  end, "Send visible comments to quickfix")
  map("p", function()
    require("locoreview.picker").open(visible, function(item)
      if unchanged(item) then open_source(item) end
    end)
  end, "Pick a visible comment")
  map("S", function() ui.notify("Use :ReviewToggleSigns to toggle source signs") end, "Use :ReviewToggleSigns")
  map("q", close, "Close comments")
  map("<Esc>", close, "Close comments")
  items = load()
  if not items then
    close()
    return
  end
  render()
  return buf, win
end

return M
