-- A read-only diff with source locations and review comments.
local M = {}
local replies = require("locoreview.replies")
local anchor = require("locoreview.anchor")
local fixes = require("locoreview.fixes")
local card = require("locoreview.card")
local git = require("locoreview.git")
local diff_context = require("locoreview.diff_context")
local style = require("locoreview.diff_style")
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
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then return false end
  if not state.win or not vim.api.nvim_win_is_valid(state.win) or vim.api.nvim_win_get_buf(state.win) ~= state.buf then
    state.win = vim.fn.win_findbuf(state.buf)[1]
  end
  return state.win ~= nil
end

local function location() return state.layout.rows[vim.api.nvim_win_get_cursor(state.win)[1]] end

local function wrapped(direction) ui.notify(direction > 0 and "Wrapped to first" or "Wrapped to last") end

local function jump(rows, direction, kind, current)
  if #rows == 0 then return ui.notify("No " .. kind .. "s in this diff") end
  current = current or vim.api.nvim_win_get_cursor(state.win)[1]
  local start = direction > 0 and 1 or #rows
  local target
  for offset = 0, #rows - 1 do
    local row = rows[start + direction * offset]
    if (row - current) * direction > 0 then
      target = row
      break
    end
  end
  if not target and #rows > 1 then wrapped(direction) end
  vim.api.nvim_win_set_cursor(state.win, { target or rows[start], 0 })
  if kind == "hunk" then vim.cmd("normal! zv") end
end

local function focused()
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  local cards = state.layout.cards[row]
  if cards then return cards[1].id end
  if state.layout.contexts[row].placement then return state.layout.rows[row].comments[1].id end
end

local function matching_review(ctx)
  return M.is_open() and state.ctx.root == ctx.root and state.review_file == ctx.review_file
end

function M.linked_run(ctx, item, transcript, close_browser)
  local reply = replies.latest(item)
  local run = runs.record(runs.directory(ctx, reply.run))
  if not run or run.uid ~= reply.uid or run.review_file ~= ctx.review_file then
    return ui.notify("Linked run unavailable in this checkout")
  end
  local active = matching_review(ctx)
  local win = require("locoreview.run_view").open(
    vim.api.nvim_get_current_win(),
    active and state.ctx or ctx,
    reply.run,
    transcript,
    not active,
    close_browser
  )
  if active then state.runs_win = win end
end

function M.request_changes(ctx, item)
  local options = { selected = { [item.id] = true }, title = "Request changes" }
  if matching_review(ctx) then
    local entry = state.layout.positions[item.id]
    if not entry or not vim.deep_equal(entry.item, item) then
      return ui.notify("Comment changed. Press R to refresh.")
    end
    return M.show_handoff(options)
  end
  local registry, err = runs.registry(ctx)
  if not registry then return ui.notify(err, vim.log.levels.ERROR) end
  local entries = { { file = item.file, item = item } }
  require("locoreview.handoff").open(
    vim.api.nvim_get_current_win(),
    entries,
    ctx.review_file,
    ctx,
    registry.runs,
    function() end,
    options
  )
end

function M.working_tree(incremental, hints)
  if M.is_open() and state.base then ui.notify("Switching to working tree · agent edits may include other changes") end
  if M.open(nil, incremental, hints) then return state.layout end
end

local function current_review()
  local root = git.repo_root()
  if root == state.ctx.root and fs.review_file_path(root) == state.review_file then return true end
  ui.notify("Checkout or review file changed. Press R to refresh.")
  return false
end

local function show_comments()
  if not current_review() then return end
  local loc = location()
  if not loc or #loc.comments == 0 then
    ui.notify("No comments on this line")
    return
  end
  local ids = {}
  for _, item in ipairs(loc.comments) do
    ids[item.id] = state.layout.positions[item.id]
  end
  local _, browser = require("locoreview.comment_view").open(state.review_file, {
    file = loc.file,
    line = loc.line,
    side = loc.side,
    ids = ids,
    focus = focused(),
  })
  state.browser = browser
end

local function pick_comment(items, prompt, focus, callback)
  if #items == 1 then return callback(vim.deepcopy(items[1])) end
  if #items == 0 then return ui.notify("No comments to select") end
  vim.ui.select(vim.deepcopy(items), {
    prompt = prompt,
    format_item = function(item)
      return (item.id == focus and "› " or "  ") .. item.id .. " · " .. item.issue:match("[^\n]*")
    end,
  }, callback)
end

local function choose(items, prompt, callback)
  local owner = state.win
  pick_comment(items, prompt, focused(), function(item)
    if not item or state.win ~= owner or not M.is_open() then return end
    local entry = state.layout.positions[item.id]
    if not entry or not vim.deep_equal(entry.item, item) then
      return ui.notify("Comment changed or disappeared. Press R to refresh.")
    end
    callback(item)
  end)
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

local function with_comment(action)
  if not current_review() then return end
  local loc, path = location(), state.review_file
  if not loc or #loc.comments == 0 then return ui.notify("No comments on this line") end
  choose(loc.comments, "Choose comment", function(item) action(path, item) end)
end

local function reattach()
  if not current_review() then return end
  local loc, path = location(), state.review_file
  if not loc or not loc.content then return ui.notify("Place the cursor on the target diff line") end
  if loc.private then return ui.notify("Snapshot only. Choose a nearby current line.") end
  local captured = anchor.capture(loc.content, loc.line)
  choose(
    state.layout.reattachable,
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
  local base = state.base and state.base .. "...HEAD" or "Working tree"
  local count = #(state.registry_runs or {})
  local active = count > 0 and (" (%d active)"):format(count) or ""
  local function link(action, label)
    return "%@v:lua.require'locoreview.pr_view'.show_" .. action .. "@" .. label .. "%T"
  end
  local right, available = "", width - 3
  local function add(text, action, styled)
    local size = vim.fn.strdisplaywidth(text) + 3
    if available < size then return end
    available = available - size
    if action then styled = "%#LocoReviewAction#" .. link(action, text) .. "%*" end
    right = " · " .. (styled or text:gsub("%%", "%%%%")) .. right
  end
  add((width < 70 or state.incremental) and "?" or "? Commands", "help")
  if state.review then add(("%d/%d reviewed"):format(state.layout.reviewed, #state.review.full)) end
  if state.incremental then add("Since last review") end
  if vim.fn.strdisplaywidth(base) + 3 > available then base = state.base and "Branch" or "Working tree" end
  add(base)
  if state.needs_refresh then add("R refresh") end
  if state.review and (state.review.extra or 0) > 0 then add(state.review.extra .. " outside full diff") end
  if count > 0 then add("A Runs" .. active, "runs") end
  available = available - vim.fn.strdisplaywidth(path)
  if state.pending > 0 then add(state.pending .. " ready", "ready") end
  if count == 0 then add("A Runs", "runs") end
  add("H Assign", "handoff")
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
    local plus, minus = "+" .. ctx.added, "-" .. ctx.removed
    add(plus .. " " .. minus, nil, "%#LocoReviewAddCount#" .. plus .. "%* %#LocoReviewDeleteCount#" .. minus .. "%*")
  end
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
    for i, item in ipairs(items) do
      card.append(opts.virt_lines, item, state.width, assignment(item), compact or (state.compact and i > 1))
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
    if force then
      state.registry_stamp, state.registry_runs = nil, nil
      draw_cards()
    end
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
  local rows = {}
  for _, row in ipairs(layout.files) do
    if layout.contexts[row].status ~= "reviewed" then table.insert(rows, row) end
  end
  if #rows == 0 then return ui.notify("All files reviewed") end
  local header = current.index and layout.files[current.index]
  jump(rows, direction, "file", header)
end

local function collapse_reviewed(unfolded)
  if not state.collapse_reviewed then return end
  for _, win in ipairs(vim.fn.win_findbuf(state.buf)) do
    vim.api.nvim_win_call(win, function()
      local view = vim.fn.winsaveview()
      vim.cmd("normal! zE")
      for _, row in ipairs(state.layout.files) do
        local ctx = state.layout.contexts[row]
        if ctx.status == "reviewed" then
          vim.cmd(("%d,%dfold"):format(row, ctx.end_row))
          if unfolded and unfolded[ctx.file] then
            vim.cmd(("%dfoldopen"):format(row))
          elseif view.lnum > row and view.lnum <= ctx.end_row then
            view.lnum, view.col = row, 0
          end
        end
      end
      vim.fn.winrestview(view)
    end)
  end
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
  if update_review(review.files[ctx.index], ctx.status == "reviewed") then
    if advance then return outstanding(1) end
    if state.layout.reviewed == #review.full then ui.notify("All files reviewed") end
  end
end

local function reset()
  if not M.is_open() or not state.review or vim.api.nvim_get_current_win() ~= state.win then
    return ui.notify("Run ReviewReset in the diff review")
  end
  local review = state.review
  local comparison = state.base and state.base .. "...HEAD" or "HEAD → Working tree"
  ui.prompt_confirm("Clear all file marks and saved snapshots for " .. comparison .. "?", function(yes)
    if yes and M.is_open() and state.review == review then update_review() end
  end)
end

local function front_card(entry)
  -- Virtual cards share a cursor row. Put the chosen one nearest the code.
  local cards = state.layout.cards[entry.row]
  if cards and #cards > 1 then
    for i, card_item in ipairs(cards) do
      if card_item.id == entry.item.id then
        table.insert(cards, 1, table.remove(cards, i))
        return true
      end
    end
  end
end

local function focus_entry(entry)
  local stacked = front_card(entry)
  local top = entry.first_row or entry.row
  -- Keep the start of short ranges in view above the card.
  vim.api.nvim_win_set_cursor(state.win, { math.max(top, entry.row - 6), 0 })
  vim.cmd("normal! zvzt")
  vim.api.nvim_win_set_cursor(state.win, { entry.row, 0 })
  vim.cmd("normal! zv")
  if state.compact or stacked then draw_cards() end
end

local function queue(filter)
  local entries = {}
  for _, entry in pairs(state.layout.positions) do
    if not filter or filter(entry.item) then table.insert(entries, entry) end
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
  for _, entry in ipairs(queue(ready)) do
    table.insert(candidates, entry.item)
  end
  if #candidates == 0 then return ui.notify("No replies ready for review") end
  choose(candidates, "Ready for review", function(item)
    if not M.is_open() then return end
    local entry = state.layout.positions[item.id]
    if entry and ready(entry.item) then return focus_entry(entry) end
    ui.notify("Reply is no longer ready. Press R to refresh.")
  end)
end

local function is_open(item) return item.status == "open" end

local function next_thread(direction, filter)
  if state.needs_refresh and not M.refresh() then return end
  local entries = queue(filter)
  if #entries == 0 then return ui.notify(filter == ready and "No replies ready for review" or "No open comments") end
  local current = vim.api.nvim_win_get_cursor(state.win)[1]
  local focus = focused()
  local order = focus and state.layout.positions[focus].order or 0
  local start = direction == 1 and 1 or #entries
  for offset = 0, #entries - 1 do
    local entry = entries[start + offset * direction]
    if (entry.row - current) * direction > 0 or (entry.row == current and (entry.order - order) * direction > 0) then
      return focus_entry(entry)
    end
  end
  if #entries > 1 then wrapped(direction) end
  focus_entry(entries[start])
end

local function diff_help(labels, all)
  local rows = {}
  local function group(name) table.insert(rows, { name }) end
  local function add(key, label) table.insert(rows, { key, label or labels[key] }) end
  local function pair(key) add("[" .. key .. " / ]" .. key, "Previous / next " .. labels["]" .. key]:gsub("^Next ", "")) end
  group("Review")
  if state.incremental then
    add("m / M", labels.M)
    add("S", "Show full diff")
  else
    add("m")
    add("M")
    add("S")
  end
  group("Comments")
  add("c")
  add("K")
  add("e")
  local loc = location()
  local single = loc and #loc.comments == 1 and loc.comments[1]
  add("f", single and (is_open(single) and "Resolve comment" or "Reopen comment"))
  add("d")
  add("L")
  group("Agents")
  add("H")
  add("A")
  group("Navigate")
  pair("f")
  if all or not state.incremental then pair("u") end
  pair("c")
  pair("o")
  pair("r")
  add("F")
  add("gr")
  add("go")
  group("View")
  add("C")
  add("R")
  add("q")
  if all then
    group("More")
    add("r")
    add("D")
    add("gl")
    add("gA")
    add("T")
    add(":ReviewReset", "Clear marks and snapshots…")
    group("K then A for linked run · K then H to request changes")
    if state.incremental then
      group("Undo a mark with S, F, m, then S to return")
      group("No full diff header? Reset affects the whole comparison.")
    end
  end
  return rows
end

local function build_layout(files)
  local review, incremental = state.review, state.incremental
  local rendered = diff_render.build(
    files,
    state.items,
    state.base,
    state.resolve,
    state.read_legacy,
    review and review.status,
    incremental,
    state.expansions
  )
  state.layout = rendered.layout
  if incremental then
    for _, file in ipairs(review.full) do
      if review.status[file.file] == "reviewed" then state.layout.reviewed = state.layout.reviewed + 1 end
    end
  end
  return rendered
end

local function paint(rendered, target, column, unfolded)
  local lines, digits = rendered.lines, rendered.digits
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for row, hint in pairs(state.layout.hints) do
    vim.api.nvim_buf_set_extmark(state.buf, ns, row - 1, 0, {
      virt_lines = { { { hint, "Comment" } } },
      virt_lines_above = true,
    })
  end
  local columns = "%" .. digits .. "s %" .. digits .. "s │ "
  for row, pair in pairs(rendered.numbers) do
    local gutter = pair[1] == "" and "LocoReviewAddGutter" or pair[2] == "" and "LocoReviewDeleteGutter" or "LineNr"
    vim.api.nvim_buf_set_extmark(state.buf, ns, row - 1, 0, {
      virt_text = { { columns:format(pair[1], pair[2]), gutter } },
      virt_text_pos = "inline",
    })
  end
  for _, entry in ipairs(rendered.highlights) do
    local row, group = entry[1], entry[2]
    if group == "DiffAdd" or group == "DiffDelete" then
      vim.api.nvim_buf_set_extmark(state.buf, ns, row, 0, {
        end_row = row + 1,
        end_col = 0,
        hl_eol = true,
        priority = 50,
        hl_group = "LocoReview" .. group:sub(5),
      })
    else
      vim.api.nvim_buf_set_extmark(state.buf, ns, row, 0, { line_hl_group = group })
      if group == "LocoReviewFile" then
        local ctx = rendered.layout.contexts[row + 1]
        local start = #ctx.file + 2
        for _, kind in ipairs({ "Add", "Delete" }) do
          local count = kind == "Add" and ctx.added or ctx.removed
          local stop = start + 1 + #tostring(count)
          vim.api.nvim_buf_set_extmark(state.buf, ns, row, start, {
            end_col = stop,
            end_right_gravity = false,
            hl_group = "LocoReview" .. kind .. "Count",
          })
          start = stop + 1
        end
      end
    end
  end
  style.replacements(state.buf, ns, rendered)
  style.syntax(state.buf, ns, rendered)
  vim.api.nvim_win_set_cursor(state.win, { target, column or 0 })
  collapse_reviewed(unfolded)
end

local function expand(direction)
  local row, column = unpack(vim.api.nvim_win_get_cursor(state.win))
  local section = state.layout.hunk_at[row]
  if not section then return ui.notify("Place the cursor in a diff hunk") end
  local ctx = state.layout.contexts[row]
  local expansion = state.expansions[ctx.file]
  if not expansion then return end
  local file = state.review.files[ctx.index]
  local unknown_end = expansion.gaps[#file.hunks].last == nil
  if not expansion.lines then
    local lines, err = checkpoints.context_lines(state.review, file)
    if not lines then return ui.notify(err, vim.log.levels.WARN) end
    expansion.lines = lines
    expansion.gaps[#file.hunks].last = #lines
  end
  local count = vim.v.count == 0 and 10 or vim.v.count
  if not diff_context.expand(expansion, section.index, direction, count) and not unknown_end then return end
  local unfolded = {}
  for _, header in ipairs(state.layout.files) do
    if vim.fn.foldclosed(header) == -1 then unfolded[state.layout.contexts[header].file] = true end
  end
  local saved = progress.capture(state)
  local header = row == section.start and not state.layout.rows[row]
  local rendered = build_layout(state.review.files)
  local target = progress.restore(state.layout, saved, rendered.lines)
  if header then target = state.layout.hunks[section.ordinal] end
  paint(rendered, target, column, unfolded)
  draw_cards()
end

local function source_location(loc)
  local buf = vim.fn.bufnr(state.ctx.root .. "/" .. loc.file)
  if buf >= 0 and vim.api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modified then vim.cmd("checktime " .. buf) end

  local target =
    { file = loc.file, line = loc.line, line_ref = loc.side, anchor = anchor.capture(loc.content, loc.line) }
  local line, file, contents = anchor.source_resolver()(target)
  if not contents or line == loc.line or not target.anchor then return line, file end

  -- Nearby edits can make a different copy score higher. Keep the selected
  -- occurrence when the copies in the rendered diff are still in place.
  local text = loc.content[loc.line]
  if contents[loc.line] == text and (not line or loc.content[line] == text) then
    for n, original in pairs(loc.content) do
      if (original == text) ~= (contents[n] == text) then return line, file end
    end
    return loc.line, file
  end
  return line, file
end

local function attach_maps()
  vim.api.nvim_buf_create_user_command(state.buf, "ReviewReset", reset, { desc = "Clear marks for this comparison" })
  local bind
  bind, state.help = require("locoreview.help").attach(
    state.win,
    function()
      return ("Diff commands · %d open · %d assigned · %d ready"):format(
        state.layout.open_count or 0,
        state.assigned or 0,
        state.pending or 0
      )
    end,
    diff_help
  )
  -- The same buffer can be displayed in a split with its own cursor and folds.
  local function map(key, callback, desc)
    bind(key, function(...)
      if vim.api.nvim_get_current_buf() == state.buf then state.win = vim.api.nvim_get_current_win() end
      return callback(...)
    end, desc)
  end
  map("c", function()
    if not current_review() then return end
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
  map("K", show_comments, "View threads on this line")
  map("e", function()
    with_comment(function(path, item)
      ui.edit_comment(item, function(fields) return save_action(path, item, store.update, fields) end)
    end)
  end, "Edit comment")
  map("f", function()
    with_comment(
      function(path, item) save_action(path, item, store.transition, item.status == "open" and "fixed" or "open") end
    )
  end, "Resolve or reopen comment")
  map("d", function()
    with_comment(function(path, item)
      ui.confirm_delete(item, function(confirmed)
        if confirmed then save_action(path, item, store.delete) end
      end)
    end)
  end, "Delete comment…")
  map("r", reattach, "Reattach displaced comment here")
  map("L", function()
    if current_review() then vim.cmd("ReviewList") end
  end, "Browse repository comments")
  local function with_reply(prompt, callback, fallback, eligible)
    local loc, candidates = location(), {}
    for _, item in ipairs(loc and loc.comments or {}) do
      if item.replies and (not eligible or eligible(item)) then table.insert(candidates, item) end
    end
    if #candidates == 0 and fallback then return fallback() end
    if #candidates == 0 then return ui.notify("No agent replies on this line") end
    choose(candidates, prompt, function(item) callback(item, replies.latest(item)) end)
  end
  map("H", M.show_handoff, "Assign comments to an agent")
  map("A", M.show_runs, "View agent runs")
  map("T", function()
    with_reply("Choose linked run", function(item) M.linked_run(state.ctx, item, true) end)
  end, "Open latest reply’s run transcript")
  local fix_view = require("locoreview.fix_view")
  map("gl", function()
    if not current_review() then return end
    local single = false
    with_reply(
      "Fix locations",
      function(_, reply) fix_view.choose(reply, M.working_tree) end,
      function() ui.notify(single and "One location · use D" or "No saved fix locations") end,
      function(item)
        local count = #(replies.latest(item).locations or {})
        if count == 1 then single = true end
        return count > 1
      end
    )
  end, "Choose among multiple fix locations")
  map("gA", function()
    with_reply(
      "Compare attempts",
      fix_view.compare,
      function() ui.notify("Need two saved excerpts to compare") end,
      fix_view.can_compare
    )
  end, "Compare two saved fix excerpts")
  map("D", function()
    if not current_review() then return end
    with_reply(
      "Inspect reported files",
      function(item, reply) fix_view.inspect(item, reply, M.working_tree) end,
      M.working_tree
    )
  end, "Visit reported fix or full working tree diff")
  map("go", function()
    if not current_review() then return end
    local row = vim.api.nvim_win_get_cursor(state.win)[1]
    local layout = state.layout
    local hunk = layout.hunk_at[row]
    local loc = layout.rows[row] or (hunk and hunk.start == row and hunk.source)
    if not loc or not loc.line then return ui.notify("Place the cursor on a source line") end
    if loc.unplaced then return ui.notify("Choose a diff line and press r to reattach") end
    local line, file
    if loc.side ~= "old" then
      line, file = source_location(loc)
    end
    if not line and loc.snapshot then
      local revision = "HEAD"
      if loc.private then
        revision = "Last reviewed"
      elseif loc.side == "old" and state.base then
        revision = "Merge base of " .. state.base .. " and HEAD"
      end
      local title = ("%s · %s:%d"):format(revision, loc.file, loc.line)
      require("locoreview.preview").open(loc.snapshot, title, { { "Saved file · " .. title } })
      vim.api.nvim_win_set_cursor(0, { loc.line, 0 })
      return
    end
    if loc.side == "old" then
      ui.notify("removed lines exist only in the base revision")
      return
    end
    if not line then return ui.notify("Could not locate this line in the working tree") end
    vim.cmd("tabnew " .. vim.fn.fnameescape(state.ctx.root .. "/" .. file))
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    vim.cmd("normal! zvzz")
  end, "Open source at cursor or hunk")
  map("C", function()
    state.compact = not state.compact
    draw_cards()
  end, "Toggle compact comments")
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
  end, "Pick a changed file")
  map("m", function() mark(false) end, "Toggle file reviewed")
  map("M", function() mark(true) end, "Mark reviewed and advance")
  local function pair(key, label, move)
    map("[" .. key, function() move(-1) end, "Previous " .. label)
    map("]" .. key, function() move(1) end, "Next " .. label)
  end
  pair("u", "file needing review", outstanding)
  pair("f", "file header", function(direction) jump(state.layout.files, direction, "file") end)
  pair("r", "reply ready for review", function(direction) next_thread(direction, ready) end)
  map("gr", M.show_ready, "Jump to a reply ready for review")
  pair("o", "open comment", function(direction) next_thread(direction, is_open) end)
  pair("c", "hunk", function(direction) jump(state.layout.hunks, direction, "hunk") end)
  map("[x", function() expand(-1) end, "Expand context above")
  map("]x", function() expand(1) end, "Expand context below")
  map("S", function() M.refresh(nil, not state.incremental) end, "Show changes since last review")
  map("R", M.refresh, "Refresh diff")
  map("q", function() vim.api.nvim_win_close(state.win, true) end, "Close review")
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
  local entries = queue()
  if #entries == 0 then return ui.notify("No review comments to hand off") end
  sync_runs(false)
  state.handoff_win, state.update_handoff = require("locoreview.handoff").open(
    options and options.selected and vim.api.nvim_get_current_win() or state.win,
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

function M.jump_to_run(run, close, target, standalone)
  local ctx = standalone or state.ctx
  local items, err = store.load(ctx.review_file)
  if not items then return ui.notify(err, vim.log.levels.ERROR) end
  local by_id, candidates = {}, {}
  for _, item in ipairs(items) do
    by_id[item.id] = item
  end
  for _, c in ipairs(run.comments) do
    local item = by_id[c.id]
    if item and (not c.thread or item.thread == c.thread) and (not target or target == c.id) then
      table.insert(candidates, item)
    end
  end
  local owner = vim.api.nvim_get_current_win()
  local function jump_to(item)
    if not item or not vim.api.nvim_win_is_valid(owner) then return end
    if standalone then
      if not M.open(ctx.base) then return end
    elseif not matching_review(ctx) or not M.refresh() then
      return
    end
    local entry = state.layout.positions[item.id]
    if not entry or not vim.deep_equal(entry.item, item) then
      return ui.notify("Comment changed or disappeared. Press R to refresh.")
    end
    close()
    vim.api.nvim_set_current_win(state.win)
    focus_entry(entry)
  end
  pick_comment(candidates, ("Comments for %s #%d"):format(run.agent, run.id), nil, jump_to)
end

function M.refresh(items, incremental)
  if incremental == nil then incremental = state.incremental or false end
  if not M.is_open() then return end
  local root = git.repo_root()
  local path = fs.review_file_path(root)
  if items and state.ctx and (root ~= state.ctx.root or path ~= state.review_file) then return end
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
    for _, key in ipairs({ "handoff_win", "runs_win", "browser" }) do
      if state[key] and vim.api.nvim_win_is_valid(state[key]) then vim.api.nvim_win_close(state[key], true) end
    end
    state.update_handoff = nil
  end
  state.review_file = path
  state.ctx = ctx
  state.active, state.frame = {}, 1
  local prior = not switching and not changed_context and state.expansions or {}
  state.expansions = diff_context.prepare(review, prior)
  state.incremental, state.items = incremental, items
  state.resolve, state.read_legacy = anchor.review_resolver(state.base, false), anchor.reader(state.base)
  local rendered = build_layout(files)
  if incremental and #files == 0 and next(review.records) and not vim.tbl_contains(review.status, "changed") then
    rendered.lines[1] = "  All files reviewed · S Show full diff"
  end
  if incremental and review.unavailable > 0 then
    local warning = ("%d missing or damaged snapshots outside the full diff"):format(review.unavailable)
    if #files == 0 then rendered.lines[1] = "  " .. warning .. " · S Show full diff" end
    ui.notify(warning, vim.log.levels.WARN)
  end
  local preference = progress.read(ctx, progress.cursor_key(incremental))
  local target, column, focused_entry
  if switching and not preference then
    target = progress.switch(state.layout, saved, previous)
  else
    target, column, focused_entry =
      progress.restore(state.layout, not switching and saved or preference, rendered.lines)
    if focused_entry then front_card(focused_entry) end
  end
  paint(rendered, target, column)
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
    style.setup()
    vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = style.setup })
    vim.api.nvim_create_autocmd("WinResized", { group = group, callback = draw_cards })
    vim.api.nvim_create_autocmd({ "WinScrolled", "TabEnter" }, { group = group, callback = update_animation })
    vim.api.nvim_create_autocmd("TabLeave", { group = group, callback = stop_animation })
    local poll = vim.fn.timer_start(1000, function() sync_runs(false) end, { ["repeat"] = -1 })
    vim.api.nvim_create_autocmd("BufWipeout", {
      group = group,
      buffer = state.buf,
      once = true,
      callback = function()
        if state.browser and vim.api.nvim_win_is_valid(state.browser) then
          vim.api.nvim_win_close(state.browser, true)
        end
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
        if vim.api.nvim_get_current_buf() ~= state.buf then return end
        state.win = vim.api.nvim_get_current_win()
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
  if M.is_open() then
    for _, win in ipairs(vim.fn.win_findbuf(state.buf)) do
      vim.api.nvim_win_close(win, true)
    end
  end
  state = {}
end

return M
