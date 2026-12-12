-- A read-only diff with source locations and review comments.
local M = {}
local replies = require("locoreview.replies")
local anchor = require("locoreview.anchor")
local fixes = require("locoreview.fixes")
local card = require("locoreview.card")
local git = require("locoreview.git")
local diff_render = require("locoreview.diff_render")
local checkpoints = require("locoreview.checkpoints")
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local ui = require("locoreview.ui")
local runs = require("locoreview.runs")
local progress = require("locoreview.progress")

local state = {}
local ns = vim.api.nvim_create_namespace("locoreview.pr")

function M.is_open()
  return state.win ~= nil and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_buf(state.win) == state.buf
end

local function location() return state.layout.rows[vim.api.nvim_win_get_cursor(state.win)[1]] end

local function jump(rows, direction)
  local current = vim.api.nvim_win_get_cursor(state.win)[1]
  if direction > 0 then
    for _, row in ipairs(rows) do
      if row > current then
        vim.api.nvim_win_set_cursor(state.win, { row, 0 })
        return
      end
    end
  else
    for i = #rows, 1, -1 do
      if rows[i] < current then
        vim.api.nvim_win_set_cursor(state.win, { rows[i], 0 })
        return
      end
    end
  end
end

local function show_comments()
  local loc = location()
  if not loc or #loc.comments == 0 then
    ui.notify("no comments on this line")
    return
  end
  local ids = {}
  for _, item in ipairs(loc.comments) do
    ids[item.id] = state.layout.positions[item.id]
  end
  require("locoreview.comment_view").open(fs.review_file_path(), {
    file = loc.file,
    line = loc.line,
    side = loc.side,
    ids = ids,
  })
end

local function choose(items, prompt, callback)
  if #items == 1 then return callback(items[1]) end
  if #items == 0 then return ui.notify("No comments to select") end
  vim.ui.select(
    items,
    { prompt = prompt, format_item = function(item) return item.id .. " · " .. item.issue:match("[^\n]*") end },
    function(item)
      if item then callback(item) end
    end
  )
end

local function save_action(path, item, operation, value)
  local items, err = store.mutate(path, item, operation, value)
  if not items then
    ui.notify(err, vim.log.levels.ERROR)
    return false
  end
  require("locoreview.commands").refresh(items, path)
  return true
end

local function act(edit)
  local loc, path = location(), fs.review_file_path()
  if not loc then return end
  -- Run synchronization can update the displayed tables while a picker is open.
  choose(vim.deepcopy(loc.comments), "Choose comment", function(item)
    if edit then
      ui.edit_comment(item, function(fields) return save_action(path, item, store.update, fields) end)
    else
      save_action(path, item, store.transition, item.status == "open" and "fixed" or "open")
    end
  end)
end

local function reattach()
  local loc, path = location(), fs.review_file_path()
  if not loc or not loc.content then return ui.notify("Place the cursor on the target diff line") end
  if loc.private then return ui.notify("Snapshot only. Choose a nearby current line.") end
  local captured = anchor.capture(loc.content, loc.line)
  choose(
    vim.deepcopy(state.layout.reattachable),
    "Reattach comment here",
    function(item)
      save_action(path, item, store.update, {
        file = loc.file,
        line = loc.line,
        end_line = loc.line,
        line_ref = loc.side,
        anchor = captured,
      })
    end
  )
end

local card_ns = vim.api.nvim_create_namespace("locoreview.pr.cards")

local frames = { "⠋", "⠙", "⠹", "⠸" }

local function ready(item) return not state.active[item.id] and replies.pending(item) end

local function update_bar()
  if not M.is_open() or not state.layout.contexts then return end
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  local ctx = state.layout.contexts[row] or {}
  local width = vim.api.nvim_win_get_width(state.win)
  local path = ctx.file or "Diff review"
  local base = state.base and state.base .. "...HEAD" or "HEAD → Working tree"
  local count = #(state.registry_runs or {})
  local active = count > 0 and (" (%d active)"):format(count) or ""
  local function link(action, label)
    return "%@v:lua.require'locoreview.pr_view'.show_" .. action .. "@" .. label .. "%T"
  end
  local right, available = "", width - vim.fn.strdisplaywidth(path) - 2
  local function add(text, action)
    local size = vim.fn.strdisplaywidth(text) + 3
    if available < size then return end
    available = available - size
    right = " · " .. (action and link(action, text) or text:gsub("%%", "%%%%")) .. right
  end
  add("? Commands", "help")
  if state.incremental then add("Since last review") end
  if state.needs_refresh then add("R refresh") end
  if state.review then
    add(("%d/%d reviewed"):format(state.layout.reviewed, #state.review.full))
    if (state.review.extra or 0) > 0 then add(state.review.extra .. " outside full diff") end
  end
  if count > 0 then add("A Runs" .. active, "runs") end
  add(base)
  add("H Agent handoff", "handoff")
  if count == 0 then add("A Runs", "runs") end
  if ctx.placement then
    if not state.layout.rows[row].unplaced then
      add("go Open source")
    elseif ctx.placement == "Needs reattachment" then
      add("On replacement line press r")
    else
      add("D Checkout diff")
    end
    add(ctx.placement)
  elseif ctx.index then
    add(("%d/%d"):format(ctx.index, #state.layout.files))
    add(("+%d -%d"):format(ctx.added, ctx.removed))
  end
  if state.pending > 0 then add(state.pending .. " ready", "ready") end
  add(state.layout.open_count .. " open")
  local bar = " %<" .. path:gsub("%%", "%%%%") .. "%=" .. right
  if vim.wo[state.win].winbar ~= bar then vim.wo[state.win].winbar = bar end
end

local function assignment(item)
  local label = item.assigned_to or ""
  local run = state.active[item.id]
  if run then
    if label ~= "" and label ~= run.agent then
      label = label .. " · " .. run.agent
    else
      label = run.agent
    end
    label = ("%s · %s #%d %s"):format(label, frames[state.frame], run.id, run.status)
  end
  if ready(item) then label = "Ready for review" end
  return label ~= "" and (" · " .. label) or ""
end

local function draw_row(row)
  local cache = state.row_frames[row]
  if cache and cache[state.frame] then
    vim.api.nvim_buf_set_extmark(state.buf, card_ns, row - 1, 0, cache[state.frame])
    return
  end
  local items = state.layout.cards[row]
  local opts = { id = row }
  if items then
    opts.virt_lines = {}
    local compact = state.compact and state.expanded ~= row
    for _, item in ipairs(items) do
      card.append(opts.virt_lines, item, state.width, assignment(item), compact)
    end
  else
    local label = assignment(state.layout.rows[row].comments[1])
    if label == "" then
      vim.api.nvim_buf_del_extmark(state.buf, card_ns, row)
      return
    end
    opts.virt_text = { { label, "DiagnosticInfo" } }
  end
  if cache then cache[state.frame] = opts end
  vim.api.nvim_buf_set_extmark(state.buf, card_ns, row - 1, 0, opts)
end

local function stop_animation()
  if state.animation then
    vim.fn.timer_stop(state.animation)
    state.animation = nil
  end
end

local function visible_active()
  local visible = {}
  if M.is_open() and vim.api.nvim_win_get_tabpage(state.win) == vim.api.nvim_get_current_tabpage() then
    local view = vim.fn.getwininfo(state.win)[1]
    for row in pairs(state.row_frames or {}) do
      if row >= view.topline and row <= view.botline then table.insert(visible, row) end
    end
  end
  return visible
end

local function update_animation()
  if #visible_active() == 0 then return stop_animation() end
  if state.animation then return end
  state.animation = vim.fn.timer_start(250, function()
    local rows = visible_active()
    if #rows == 0 then return stop_animation() end
    state.frame = state.frame % #frames + 1
    for _, row in ipairs(rows) do
      draw_row(row)
    end
  end, { ["repeat"] = -1 })
end

local function draw_cards()
  if not M.is_open() or not state.layout.positions then return end
  state.width = vim.api.nvim_win_get_width(state.win) - vim.fn.getwininfo(state.win)[1].textoff
  vim.api.nvim_buf_clear_namespace(state.buf, card_ns, 0, -1)
  state.expanded = vim.api.nvim_win_get_cursor(state.win)[1]
  state.row_frames = {}
  local rows = {}
  state.pending, state.assigned = 0, 0
  for id, entry in pairs(state.layout.positions) do
    if ready(entry.item) then state.pending = state.pending + 1 end
    if entry.item.status == "open" and (state.active[id] or entry.item.assigned_to) then
      state.assigned = state.assigned + 1
    end
    -- Outside-diff rows gain a card when their first reply arrives.
    if entry.placement then state.layout.cards[entry.row] = entry.item.replies and { entry.item } or nil end
    rows[entry.row] = true
    if state.active[id] then state.row_frames[entry.row] = {} end
  end
  for row in pairs(rows) do
    draw_row(row)
  end
  update_bar()
  update_animation()
end

-- Compare registry snapshots so polling and manual refresh share one notification
-- path. A short run may start and finish entirely between two polls.
local function notify_completed(ctx, registry, refreshed)
  local previous = state.observed
  state.observed = { dir = ctx.dir, last_id = registry.last_id, runs = registry.runs }
  if not previous or previous.dir ~= ctx.dir then return end
  local ended = {}
  for _, run in ipairs(previous.runs) do
    ended[run.id] = true
  end
  if registry.last_id > previous.last_id + 100 then
    -- Avoid iterating a sparse or manually edited registry by ID.
    for _, run in ipairs(runs.history(ctx)) do
      if run.id > previous.last_id then ended[run.id] = true end
    end
  else
    for id = previous.last_id + 1, registry.last_id do
      ended[id] = true
    end
  end
  for _, run in ipairs(registry.runs) do
    ended[run.id] = nil
  end
  for id in pairs(ended) do
    local run = runs.record(runs.directory(ctx, id))
    if run and not runs.is_active(run) and run.status ~= "starting" then
      if not refreshed then state.needs_refresh = true end
      local count = 0
      for _, result in pairs(run.results or {}) do
        if result.outcome then count = count + 1 end
      end
      ui.notify(
        ("%s #%d %s · %d %s · R refresh · S switch diff · A Runs"):format(
          run.agent,
          id,
          run.status,
          count,
          count == 1 and "reply" or "replies"
        )
      )
    end
  end
end

local function sync_runs(force)
  local ctx = state.ctx
  if not M.is_open() or not ctx then return end
  local stat = vim.uv.fs_stat(ctx.registry)
  local stamp = stat and table.concat({ stat.ino, stat.mtime.sec, stat.mtime.nsec, stat.size }, "/") or ""
  if not force and state.registry_stamp == stamp and not runs.has_interrupted_run(state.registry_runs or {}) then
    return
  end
  local registry, err = runs.registry(ctx)
  local interrupted = registry and runs.has_interrupted_run(registry.runs)
  if interrupted then
    registry, err = runs.reconcile(ctx)
  end
  if not registry then
    ui.notify(err, vim.log.levels.ERROR)
    return
  end
  notify_completed(ctx, registry, force)
  state.registry_stamp, state.registry_runs = stamp, registry.runs
  state.active = runs.by_comment(registry.runs, ctx.review_file)
  local relocated = false
  if not force or interrupted then
    -- A worker or recovery can change the latest attempt without changing the diff.
    for _, item in ipairs(store.load(ctx.review_file) or {}) do
      local entry = state.layout.positions[item.id]
      if entry and entry.item.thread == item.thread then
        if not vim.deep_equal(fixes.latest(item), fixes.latest(entry.item)) then relocated = true end
        entry.item.assigned_to, entry.item.replies = item.assigned_to, item.replies
        if state.layout.rows[entry.row].unplaced then
          local label = diff_render.unplaced_label(item)
          if label ~= entry.placement then
            local row = entry.row - 1
            vim.bo[state.buf].modifiable = true
            vim.api.nvim_buf_set_text(state.buf, row, 0, row, #entry.placement, { label })
            vim.bo[state.buf].modifiable = false
            entry.placement, state.layout.contexts[entry.row].placement = label, label
          end
        end
      end
    end
  end
  if state.update_handoff then state.update_handoff(registry.runs) end
  if relocated and not force and vim.api.nvim_get_current_win() == state.win and M.refresh() then return end
  draw_cards()
end

local function outstanding(direction)
  local layout = state.layout
  if not state.review or #layout.files == 0 then return ui.notify("No reviewable files") end
  local current = layout.contexts[vim.api.nvim_win_get_cursor(state.win)[1]]
  local index = current.index or (direction == 1 and 0 or 1)
  for step = 1, #layout.files do
    local row = layout.files[(index - 1 + direction * step) % #layout.files + 1]
    if layout.contexts[row].status ~= "reviewed" then
      vim.api.nvim_win_set_cursor(state.win, { row, 0 })
      return
    end
  end
  ui.notify("All files reviewed")
end

local function collapse_reviewed()
  if not state.collapse_reviewed then return end
  vim.api.nvim_win_call(state.win, function()
    local view = vim.fn.winsaveview()
    vim.cmd("normal! zE")
    for _, row in ipairs(state.layout.files) do
      local ctx = state.layout.contexts[row]
      if ctx.status == "reviewed" then
        vim.cmd(("%d,%dfold"):format(row, ctx.end_row))
        if view.lnum > row and view.lnum <= ctx.end_row then
          view.lnum, view.col = row, 0
        end
      end
    end
    vim.fn.winrestview(view)
  end)
end

local function update_review(file, undo)
  local root = git.repo_root()
  local ctx_now = runs.context(root, fs.review_file_path(root), state.base)
  if not vim.deep_equal(ctx_now, state.review.ctx) then return ui.notify("Comparison changed. Press R to refresh.") end
  local operation = file and checkpoints.update or checkpoints.reset
  local ok, err = operation(state.review, file, undo)
  if not ok then return ui.notify(err, vim.log.levels.ERROR) end
  if state.incremental then
    local saved = progress.capture(state)
    local previous = state.layout
    if M.refresh() and file then
      vim.api.nvim_win_set_cursor(state.win, { progress.switch(state.layout, saved, previous), 0 })
    end
    return
  end
  local layout = state.layout
  layout.reviewed = 0
  vim.bo[state.buf].modifiable = true
  for _, row in ipairs(layout.files) do
    local ctx = layout.contexts[row]
    local status = state.review.status[ctx.file]
    if status == "reviewed" then layout.reviewed = layout.reviewed + 1 end
    if status ~= ctx.status then
      ctx.status = status
      local line = vim.api.nvim_buf_get_lines(state.buf, row - 1, row, false)[1]
      vim.api.nvim_buf_set_text(
        state.buf,
        row - 1,
        #diff_render.header(ctx),
        row - 1,
        #line,
        { diff_render.label(status) }
      )
    end
  end
  vim.bo[state.buf].modifiable = false
  collapse_reviewed()
  update_bar()
  return true
end

local function mark(advance)
  local review = state.review
  if not review then return ui.notify("Review tracking unavailable. Press R to refresh.") end
  local ctx = state.layout.contexts[vim.api.nvim_win_get_cursor(state.win)[1]]
  if not ctx.index then return ui.notify("Place the cursor in a file section") end
  if advance and ctx.status == "reviewed" then return outstanding(1) end
  if update_review(review.files[ctx.index], ctx.status == "reviewed") and advance then outstanding(1) end
end

local function reset()
  if not M.is_open() or not state.review or vim.api.nvim_get_current_win() ~= state.win then
    return ui.notify("Run ReviewReset in the diff review")
  end
  local review = state.review
  ui.prompt_confirm("Clear all file marks for this comparison?", function(yes)
    if yes and M.is_open() and state.review == review then update_review() end
  end)
end

local function focus_entry(entry)
  -- Virtual cards share a cursor row. Put the chosen one nearest the code.
  local cards = state.layout.cards[entry.row]
  if cards and #cards > 1 then
    for i, card_item in ipairs(cards) do
      if card_item.id == entry.item.id then
        table.insert(cards, 1, table.remove(cards, i))
        draw_cards()
        break
      end
    end
  end
  local top = entry.first_row or entry.row
  -- Keep the start of short ranges in view above the card.
  vim.api.nvim_win_set_cursor(state.win, { math.max(top, entry.row - 6), 0 })
  vim.cmd("normal! zvzt")
  vim.api.nvim_win_set_cursor(state.win, { entry.row, 0 })
end

local function ready_queue()
  local entries = {}
  for _, entry in pairs(state.layout.positions) do
    if ready(entry.item) then table.insert(entries, entry) end
  end
  table.sort(entries, function(a, b)
    if a.row == b.row then return a.order < b.order end
    return a.row < b.row
  end)
  return entries
end

function M.show_ready()
  if not M.is_open() then return end
  vim.api.nvim_set_current_win(state.win)
  if state.needs_refresh and not M.refresh() then return end
  local candidates = {}
  for _, entry in ipairs(ready_queue()) do
    table.insert(candidates, entry.item)
  end
  choose(candidates, "Ready for review", function(item)
    if not M.is_open() then return end
    local entry = state.layout.positions[item.id]
    if entry and entry.item.thread == item.thread and ready(entry.item) then focus_entry(entry) end
  end)
end

local function next_ready(direction)
  if state.needs_refresh and not M.refresh() then return end
  local entries = ready_queue()
  if #entries == 0 then return ui.notify("No comments ready for review") end
  local current = vim.api.nvim_win_get_cursor(state.win)[1]
  local cards = state.layout.cards[current]
  local start = direction == 1 and 1 or #entries
  for offset = 0, #entries - 1 do
    local i = start + offset * direction
    local entry = entries[i]
    if entry.row == current and cards and cards[1] == entry.item then
      return focus_entry(entries[(i - 1 + direction) % #entries + 1])
    end
    if (entry.row - current) * direction > 0 then return focus_entry(entry) end
  end
  focus_entry(entries[start])
end

local function attach_maps()
  vim.api.nvim_buf_create_user_command(state.buf, "ReviewReset", reset, { desc = "Clear marks for this comparison" })
  local map
  map, state.help = require("locoreview.help").attach(
    state.win,
    function()
      return ("Diff commands · %d open · %d assigned · %d ready"):format(
        state.layout.open_count or 0,
        state.assigned or 0,
        state.pending or 0
      )
    end,
    { { "", ":ReviewReset clears marks" } }
  )
  map("c", function()
    local loc = location()
    if not loc then return ui.notify("Place the cursor on a diff line or review comment") end
    if loc.private then return ui.notify("Snapshot only. Comment on a nearby current line.") end
    local commands = require("locoreview.commands")
    if loc.unplaced then
      local original = loc.comments[1]
      commands.add_at(original.file, original.line, original.end_line, original.line_ref, original.anchor)
    else
      commands.add_at(loc.file, loc.line, nil, loc.side, anchor.capture(loc.content, loc.line))
    end
  end, "Add comment")
  map("K", show_comments, "Manage comments")
  map("e", function() act(true) end, "Edit comment")
  map("f", function() act(false) end, "Resolve or reopen comment")
  map("r", reattach, "Reattach comment here")
  map("L", function() vim.cmd("ReviewList") end, "Browse all review comments")
  local function with_reply(prompt, callback, fallback)
    local loc, candidates = location(), {}
    for _, item in ipairs(loc and loc.comments or {}) do
      if item.replies then table.insert(candidates, item) end
    end
    if #candidates == 0 and fallback then return fallback() end
    choose(candidates, prompt, function(item) callback(item, replies.latest(item)) end)
  end
  map("H", function()
    with_reply(
      "Send back",
      function(item) M.show_handoff({ selected = { [item.id] = true }, title = "Send back · i Instructions" }) end,
      M.show_handoff
    )
  end, "Agent handoff or send back")
  local function linked_run(transcript)
    with_reply("Choose linked run", function(_, reply)
      local run = state.ctx and runs.record(runs.directory(state.ctx, reply.run))
      if not run or run.uid ~= reply.uid or run.review_file ~= state.ctx.review_file then
        return ui.notify("Transcript unavailable in this checkout")
      end
      state.runs_win = require("locoreview.run_view").open(state.win, state.ctx, reply.run, transcript)
    end, not transcript and M.show_runs)
  end
  map("A", function() linked_run(false) end, "Agent runs")
  map("T", function() linked_run(true) end, "Open latest comment transcript")
  local fix_view = require("locoreview.fix_view")
  local function visit(reply)
    fix_view.choose(reply, function(loc)
      if M.open() then fix_view.visit(loc, state.layout) end
    end)
  end
  map("gl", function()
    with_reply("Fix locations", function(_, reply) visit(reply) end)
  end, "Choose fix location")
  map("gA", function() with_reply("Compare attempts", fix_view.compare) end, "Compare saved fix excerpts")
  map("D", function()
    with_reply("Inspect reported files", function(item, reply)
      if reply.locations and reply.locations[1] then
        if M.open() then fix_view.visit(reply.locations[1], state.layout) end
        return
      end
      local function inspect(file)
        M.open()
        local row = state.layout.file_rows[file]
        if row then
          vim.api.nvim_win_set_cursor(state.win, { row, 0 })
          vim.cmd("normal! zt")
        else
          ui.notify("No tracked checkout changes for " .. file)
        end
      end
      local files = reply.files or {}
      if #files < 2 then return inspect(files[1] or item.file) end
      vim.ui.select(files, { prompt = "Reported files · view in checkout diff" }, function(file)
        if file then inspect(file) end
      end)
    end, function() M.open() end)
  end, "Checkout diff at reported file")
  map("go", function()
    local loc = location()
    if not loc or not loc.line then return end
    if loc.unplaced then return ui.notify("Choose a diff line and press r to reattach") end
    local target =
      { file = loc.file, line = loc.line, line_ref = loc.side, anchor = anchor.capture(loc.content, loc.line) }
    local line, file
    if not loc.private then
      line, file = anchor.source_resolver()(target)
    end
    if not line and loc.snapshot then
      vim.cmd("tabnew")
      vim.bo.buftype, vim.bo.bufhidden, vim.bo.swapfile = "nofile", "wipe", false
      vim.api.nvim_buf_set_lines(0, 0, -1, false, loc.snapshot)
      vim.bo.modifiable = false
      vim.api.nvim_win_set_cursor(0, { loc.line, 0 })
      return
    end
    if loc.side == "old" then
      ui.notify("removed lines exist only in the base revision")
      return
    end
    local root = git.repo_root()
    if not root then return end
    if not line then return ui.notify("Could not locate this line in the working tree") end
    vim.cmd("tabnew " .. vim.fn.fnameescape(root .. "/" .. file))
    vim.api.nvim_win_set_cursor(0, { line, 0 })
  end, "Open source")
  map("C", function()
    state.compact = not state.compact
    draw_cards()
  end, "Toggle compact cards")
  map("F", function()
    if #state.layout.files == 0 then return ui.notify("No changed files") end
    local contexts = state.layout.contexts
    local counts = {}
    for _, entry in pairs(state.layout.positions) do
      local header = state.layout.file_rows[entry.file]
      if header and entry.item.status == "open" then counts[header] = (counts[header] or 0) + 1 end
    end
    vim.ui.select(state.layout.files, {
      prompt = "Changed files",
      format_item = function(row)
        local file = contexts[row]
        return diff_render.header(file) .. (" · %d open"):format(counts[row] or 0) .. diff_render.label(file.status)
      end,
    }, function(row)
      if not row or not M.is_open() then return end
      local target = state.layout.file_rows[contexts[row].file]
      if target then vim.api.nvim_win_set_cursor(state.win, { target, 0 }) end
    end)
  end, "Choose changed file")
  map("m", function() mark(false) end, "Mark file reviewed or undo mark")
  map("M", function() mark(true) end, "Mark and go to next outstanding")
  map("]u", function() outstanding(1) end, "Next outstanding file")
  map("[u", function() outstanding(-1) end, "Previous outstanding file")
  map("]f", function() jump(state.layout.files, 1) end, "Next file")
  map("[f", function() jump(state.layout.files, -1) end, "Previous file")
  local function open_comment(direction)
    local rows = state.layout.open_rows
    if #rows == 0 then return ui.notify("No open comments") end
    local current = vim.api.nvim_win_get_cursor(state.win)[1]
    if direction > 0 and current >= rows[#rows] or direction < 0 and current <= rows[1] then
      vim.api.nvim_win_set_cursor(state.win, { direction > 0 and rows[1] or rows[#rows], 0 })
    else
      jump(rows, direction)
    end
    vim.cmd("normal! zt")
  end
  map("]r", function() next_ready(1) end, "Next ready comment")
  map("[r", function() next_ready(-1) end, "Previous ready comment")
  map("gr", M.show_ready, "Choose ready comment")
  map("]o", function() open_comment(1) end, "Next open comment")
  map("[o", function() open_comment(-1) end, "Previous open comment")
  map("]c", function() jump(state.layout.hunks, 1) end, "Next hunk")
  map("[c", function() jump(state.layout.hunks, -1) end, "Previous hunk")
  map("S", function() M.refresh(nil, not state.incremental) end, "Full diff / since last review")
  map("R", M.refresh, "Refresh diff")
  map("q", M.close, "Close review")
end

-- Entry point for the clickable winbar hint.
function M.show_help()
  if M.is_open() then state.help() end
end

function M.show_handoff(options)
  -- Winbar clicks supply a numeric minwid.
  if type(options) ~= "table" then options = nil end
  if not M.is_open() then return end
  if state.handoff_win and vim.api.nvim_win_is_valid(state.handoff_win) then
    vim.api.nvim_set_current_win(state.handoff_win)
    return
  end
  local entries = vim.tbl_values(state.layout.positions or {})
  if #entries == 0 then return ui.notify("No review comments to hand off") end
  table.sort(entries, function(a, b)
    if a.row == b.row then return a.order < b.order end
    return a.row < b.row
  end)
  sync_runs(false)
  state.handoff_win, state.update_handoff = require("locoreview.handoff").open(
    state.win,
    entries,
    state.review_file,
    state.ctx,
    state.registry_runs or {},
    function() sync_runs(false) end,
    options
  )
end

function M.open_agents(ctx)
  local owner = vim.api.nvim_get_current_win()
  if owner == state.win and M.is_open() and state.ctx and state.ctx.review_file == ctx.review_file then
    return M.show_runs()
  end
  return require("locoreview.run_view").open(owner, ctx, nil, nil, true)
end

function M.show_runs()
  if not M.is_open() or not state.ctx then return end
  if state.runs_win and vim.api.nvim_win_is_valid(state.runs_win) then
    return vim.api.nvim_set_current_win(state.runs_win)
  end
  state.runs_win = require("locoreview.run_view").open(state.win, state.ctx)
end

function M.retry(run, close)
  if not M.refresh() or run.review_file ~= state.review_file then return end
  local selected = {}
  for _, c in ipairs(run.comments) do
    local entry = state.layout.positions[c.id]
    if entry and (not c.thread or c.thread == entry.item.thread) and entry.item.status == "open" then
      selected[c.id] = true
    end
  end
  if not next(selected) then return ui.notify("No open comments remain for this run") end
  close()
  M.show_handoff({ selected = selected, instructions = run.instructions, title = "Retry #" .. run.id })
end

function M.jump_to_run(run, close, target)
  local ctx = state.ctx
  local function matches(c)
    local entry = state.layout.positions[c.id]
    return entry and (not c.thread or entry.item.thread == c.thread) and entry
  end
  if not M.refresh() or ctx.review_file ~= state.review_file then return end
  local candidates = {}
  for _, c in ipairs(run.comments) do
    local entry = matches(c)
    if entry and (not target or target == c.id) then table.insert(candidates, entry.item) end
  end
  choose(candidates, ("Comments for %s #%d"):format(run.agent, run.id), function(item)
    if not M.is_open() or state.review_file ~= ctx.review_file then return end
    local entry = matches(item)
    if not entry then return ui.notify("Comment no longer available") end
    close()
    vim.api.nvim_set_current_win(state.win)
    focus_entry(entry)
  end)
end

function M.refresh(items, incremental)
  if incremental == nil then incremental = state.incremental or false end
  if not M.is_open() then return end
  local root = git.repo_root()
  local path = fs.review_file_path(root)
  local ctx = runs.context(root, path, state.base)
  if not ctx then return ui.notify("Open a review in a Git checkout", vim.log.levels.ERROR) end
  local files, err, review = checkpoints.capture(ctx, state.review)
  if files and err then ui.notify(err, vim.log.levels.WARN) end
  if not files then
    ui.notify(err, vim.log.levels.ERROR)
    return
  end
  if not items then
    if path and fs.exists(path) then
      items, err = store.load(path)
      if not items then
        ui.notify(err, vim.log.levels.ERROR)
        return
      end
    else
      items = {}
    end
  end
  if incremental then
    if not review then return end
    files, err = checkpoints.incremental(review)
    if not files then return ui.notify(err, vim.log.levels.ERROR) end
    review.files = files
    if not next(review.records) and #files > 0 and not state.incremental then
      ui.notify("No checkpoints yet. Showing the full diff until you mark files with m.")
    end
  end
  local switching = state.incremental ~= incremental
  local previous, saved = state.layout, progress.capture(state)
  local changed_context = state.ctx and not vim.deep_equal(state.ctx, ctx)
  if (switching or changed_context) and saved then
    progress.write(state.ctx, progress.cursor_key(state.incremental), saved)
  end
  state.review, state.needs_refresh = review, false
  if changed_context then
    saved = nil
    for _, key in ipairs({ "handoff_win", "runs_win" }) do
      if state[key] and vim.api.nvim_win_is_valid(state[key]) then vim.api.nvim_win_close(state[key], true) end
    end
    state.update_handoff = nil
  end
  state.review_file = path
  state.ctx = ctx
  state.active, state.frame = {}, 1
  local rendered = diff_render.build(
    files,
    items,
    state.base,
    anchor.review_resolver(state.base, false),
    anchor.reader(state.base),
    review and review.status,
    incremental
  )
  if incremental and review.unavailable > 0 then
    local warning = ("%d missing or damaged snapshots outside the full diff"):format(review.unavailable)
    if #files == 0 then rendered.lines[1] = "  " .. warning .. " · S full diff" end
    ui.notify(warning, vim.log.levels.WARN)
  end
  state.layout = rendered.layout
  local lines, digits = rendered.lines, rendered.digits
  if incremental then
    for _, file in ipairs(review.full) do
      if review.status[file.file] == "reviewed" then state.layout.reviewed = state.layout.reviewed + 1 end
    end
  end
  state.incremental = incremental
  local preference = progress.read(ctx, progress.cursor_key(incremental))
  local target, column
  if switching and not preference then
    target = progress.switch(state.layout, saved, previous)
  else
    target, column = progress.restore(state.layout, not switching and saved or preference, lines)
  end
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  local columns = "%" .. digits .. "s %" .. digits .. "s │ "
  for row, pair in pairs(rendered.numbers) do
    vim.api.nvim_buf_set_extmark(state.buf, ns, row - 1, 0, {
      virt_text = { { columns:format(pair[1], pair[2]), "LineNr" } },
      virt_text_pos = "inline",
    })
  end
  for _, entry in ipairs(rendered.highlights) do
    vim.api.nvim_buf_set_extmark(state.buf, ns, entry[1], 0, { line_hl_group = entry[2] })
  end
  vim.api.nvim_win_set_cursor(state.win, { target, column or 0 })
  collapse_reviewed()
  if state.ctx then
    sync_runs(true)
  else
    draw_cards()
  end
  return true
end

function M.open(base, incremental, hints)
  local existing, previous_base = M.is_open(), state.base
  if existing then
    state.base = base or nil
    vim.api.nvim_set_current_win(state.win)
  else
    state = { base = base or nil, layout = {} }
    vim.cmd("tabnew")
    state.win = vim.api.nvim_get_current_win()
    state.buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_name(state.buf, "locoreview://pr-review")
    vim.bo[state.buf].buftype = "nofile"
    vim.bo[state.buf].bufhidden = "wipe"
    vim.bo[state.buf].swapfile = false
    vim.wo[state.win].wrap = false
    state.collapse_reviewed = require("locoreview.config").get().collapse_reviewed
    if state.collapse_reviewed then
      local win = vim.wo[state.win]
      win.foldmethod, win.foldtext, win.foldminlines = "manual", "getline(v:foldstart)", 0
    end
    vim.wo[state.win].number, vim.wo[state.win].relativenumber = false, false
    local group = vim.api.nvim_create_augroup("locoreview_run_status", { clear = true })
    vim.api.nvim_create_autocmd("WinResized", { group = group, callback = draw_cards })
    vim.api.nvim_create_autocmd({ "WinScrolled", "TabEnter" }, { group = group, callback = update_animation })
    vim.api.nvim_create_autocmd("TabLeave", { group = group, callback = stop_animation })
    local poll = vim.fn.timer_start(1000, function() sync_runs(false) end, { ["repeat"] = -1 })
    vim.api.nvim_create_autocmd("BufWipeout", {
      group = group,
      buffer = state.buf,
      once = true,
      callback = function()
        vim.fn.timer_stop(poll)
        stop_animation()
        vim.api.nvim_del_augroup_by_id(group)
      end,
    })
    attach_maps()
    vim.api.nvim_create_autocmd("CursorMoved", {
      group = group,
      buffer = state.buf,
      callback = function()
        update_bar()
        local row = vim.api.nvim_win_get_cursor(state.win)[1]
        if state.compact and row ~= state.expanded then
          local previous = state.expanded
          state.expanded = row
          for _, changed in ipairs({ previous, row }) do
            if state.layout.cards[changed] then
              if state.row_frames[changed] then state.row_frames[changed] = {} end
              draw_row(changed)
            end
          end
        end
      end,
    })
    vim.api.nvim_create_autocmd({ "BufWinLeave", "VimLeavePre" }, {
      group = group,
      callback = function(event)
        if M.is_open() and (event.event == "VimLeavePre" or event.buf == state.buf) then
          local saved = progress.capture(state)
          if saved then progress.write(state.ctx, progress.cursor_key(state.incremental), saved) end
        end
      end,
    })
  end
  if not M.refresh(nil, incremental or false) then
    if existing then
      state.base = previous_base
    else
      M.close()
    end
    return
  end
  for _, path in ipairs(hints or {}) do
    local row = state.layout.file_rows[path]
    if row then
      vim.api.nvim_win_set_cursor(state.win, { row, 0 })
      break
    end
  end
  return true
end

function M.close()
  if M.is_open() then vim.api.nvim_win_close(state.win, true) end
  state = {}
end

return M
