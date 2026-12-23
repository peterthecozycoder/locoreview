-- A read-only diff with source locations and review comments.
local M = {}
local replies = require("locoreview.replies")
local anchor = require("locoreview.anchor")
local card = require("locoreview.card")
local git = require("locoreview.git")
local diff_context = require("locoreview.diff_context")
local style = require("locoreview.diff_style")
local winbar = require("locoreview.winbar")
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

function M.whitespace()
  if M.is_open() and state.whitespace ~= nil then return state.whitespace end
  return require("locoreview.config").get().ignore_whitespace
end

local function location() return state.layout.rows[vim.api.nvim_win_get_cursor(state.win)[1]] end

local function wrapped(direction) ui.notify(direction > 0 and "Wrapped to first" or "Wrapped to last") end

local function jump(rows, direction, kind, current)
  current = current or vim.api.nvim_win_get_cursor(state.win)[1]
  local target, did_wrap = diff_render.next_row(rows, current, direction)
  if not target then return ui.notify("No " .. kind .. "s in this diff") end
  if did_wrap then wrapped(direction) end
  vim.api.nvim_win_set_cursor(state.win, { target, 0 })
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

local function stale()
  if M.is_open() then M.refresh() end
  ui.notify("Review changed. Try again.")
end

local function current_review()
  local root = git.repo_root()
  if root == state.ctx.root and fs.review_file_path(root) == state.review_file then return true end
  stale()
  return false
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
    if not entry or not vim.deep_equal(entry.item, item) then return stale() end
    callback(item)
  end)
end

local function save_action(path, item, operation, value)
  local items, result = store.mutate(path, item, operation, value)
  if not items then
    if state.review_file == path and M.is_open() then M.refresh() end
    ui.notify(result, vim.log.levels.ERROR)
    return false
  end
  require("locoreview.commands").refresh(items, path)
  if operation == store.update or operation == store.reply then M.saved(result) end
  return true
end

local function with_comment(action)
  if not current_review() then return end
  local loc, path = location(), state.review_file
  if not loc or #loc.comments == 0 then return ui.notify("No comments on this line") end
  choose(loc.comments, "Choose comment", function(item) action(path, item) end)
end

local card_ns = vim.api.nvim_create_namespace("locoreview.pr.cards")

local frames = { "⠋", "⠙", "⠹", "⠸" }

local function ready(item) return not state.active[item.thread or item.id] and replies.pending(item) end

local function update_bar()
  if not M.is_open() or not state.layout.contexts then return end
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  local bar = winbar.render(state, row, vim.api.nvim_win_get_width(state.win))
  if vim.wo[state.win].winbar ~= bar then vim.wo[state.win].winbar = bar end
end

local function assignment(item)
  local label = item.assigned_to or ""
  local run = state.active[item.thread or item.id]
  if run then
    if label ~= "" and label ~= run.agent then
      label = label .. " · " .. run.agent
    else
      label = run.agent
    end
    label = ("%s · %s #%d %s"):format(label, frames[state.frame], run.id, run.status)
  end
  if ready(item) then label = "Ready for review" end
  if item.status == "open" and item.feedback and not run and not item.assigned_to then label = "Awaiting agent" end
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
    local hidden = 0
    local focused_line = state.layout.rows[state.expanded]
    for i, item in ipairs(items) do
      if item.status == "fixed" and not (focused_line and vim.tbl_contains(focused_line.comments, item)) then
        hidden = hidden + 1
      else
        local expanded = state.history == (item.thread or item.id)
        local compact = not expanded and (item.status == "fixed" or state.expanded ~= row or i > 1)
        card.append(opts.virt_lines, item, state.width, assignment(item), compact, state.saved == item, expanded)
        if state.reply and state.reply.id == item.id then
          -- Leave room for input even on a long agent response.
          local available = math.max(1, vim.api.nvim_win_get_height(state.win) - state.reply.height - 2)
          if #opts.virt_lines > available then
            opts.virt_lines = vim.list_slice(opts.virt_lines, #opts.virt_lines - available + 1)
          end
          state.reply.offset = #opts.virt_lines
          for _ = 1, state.reply.height do
            table.insert(opts.virt_lines, { { "" } })
          end
        end
      end
    end
    if hidden > 0 then
      opts.virt_text = { { "  ✓ " .. hidden, "DiagnosticOk" } }
      opts.hl_mode = "combine"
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
    if entry.item.status == "open" and (state.active[entry.item.thread or id] or entry.item.assigned_to) then
      state.assigned = state.assigned + 1
    end
    if entry.placement then state.layout.cards[entry.row] = { entry.item } end
    rows[entry.row] = true
    if state.active[entry.item.thread or id] then state.row_frames[entry.row] = {} end
  end
  for row in pairs(rows) do
    draw_row(row)
  end
  update_bar()
  update_animation()
end

-- Compare registry snapshots so polling and refresh share one notification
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
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.startswith(vim.api.nvim_buf_get_name(buf), ctx.root .. "/") then anchor.refresh_buffer(buf) end
      end
      local count = 0
      for _, result in pairs(run.results or {}) do
        if result.outcome then count = count + 1 end
      end
      if run.reply_error then
        ui.notify("Reply save pending for run #" .. id .. " · Will retry automatically", vim.log.levels.WARN)
      end
      ui.notify(
        ("%s #%d %s · %d %s · A Runs"):format(run.agent, id, run.status, count, count == 1 and "reply" or "replies")
      )
    end
  end
end

local function sync_runs(force)
  local ctx = state.ctx
  if not M.is_open() or not ctx then return end
  local stamp = fs.stamp(ctx.registry)
  if not force and state.registry_stamp == stamp and not runs.needs_reconciliation(state.registry) then return end
  local registry, err = runs.registry(ctx)
  local reconcile = registry and runs.needs_reconciliation(registry)
  if reconcile then
    registry, err = runs.reconcile(ctx)
  end
  if not registry then
    if force then
      state.registry_stamp, state.registry = nil, nil
      draw_cards()
    end
    ui.notify(err, vim.log.levels.ERROR)
    return
  end
  notify_completed(ctx, registry, force)
  state.registry_stamp, state.registry = stamp, registry
  state.active = runs.by_comment(registry.runs, ctx.review_file)
  if not force or reconcile then
    -- A worker or recovery can change the latest attempt without changing the diff.
    for _, item in ipairs(store.load(ctx.review_file) or {}) do
      local entry = state.layout.positions[item.id]
      if entry and entry.item.thread == item.thread then
        entry.item.assigned_to, entry.item.replies = item.assigned_to, item.replies
        entry.item.assigned_run_uid = item.assigned_run_uid
      end
    end
  end
  if state.update_handoff then state.update_handoff(registry.runs) end
  if state.needs_refresh and not force and vim.api.nvim_get_current_win() == state.win and M.refresh() then return end
  draw_cards()
end

local function outstanding(direction)
  local layout = state.layout
  if not state.review or #state.review.files == 0 then return ui.notify("No reviewable files") end
  local current = layout.contexts[vim.api.nvim_win_get_cursor(state.win)[1]]
  local rows = {}
  for _, row in ipairs(layout.files) do
    local ctx = layout.contexts[row]
    if ctx.index and ctx.status ~= "reviewed" then table.insert(rows, row) end
  end
  if #rows == 0 then return ui.notify("All files reviewed") end
  local header = current.index and layout.files[current.index]
  jump(rows, direction, "file", header)
end

function M.foldtext()
  local context = state.layout.contexts[vim.v.foldstart]
  if context and context.index then return diff_render.header(context, true) end
  return vim.fn.getline(vim.v.foldstart)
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
  if not vim.deep_equal(ctx_now, state.review.ctx) then return stale() end
  local operation = file and checkpoints.update or checkpoints.reset
  local ok, err = operation(state.review, file, undo)
  if err == checkpoints.stale then return stale() end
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
    local status = ctx.index and state.review.status[ctx.file]
    if status == "reviewed" then layout.reviewed = layout.reviewed + 1 end
    if status ~= ctx.status then
      ctx.status = status
      vim.api.nvim_buf_clear_namespace(state.buf, ns, row - 1, row)
      vim.api.nvim_buf_set_lines(state.buf, row - 1, row, false, { diff_render.header_text(ctx) })
      style.header(state.buf, ns, row - 1, ctx)
    end
  end
  vim.bo[state.buf].modifiable = false
  collapse_reviewed()
  update_bar()
  return true
end

local function mark(header)
  local review = state.review
  if not review then return stale() end
  local ctx = state.layout.contexts[header or vim.api.nvim_win_get_cursor(state.win)[1]]
  if ctx.unchanged then return ui.notify("Unchanged files don't count toward review progress") end
  if not ctx.index then return ui.notify("Place the cursor in a file section") end
  if update_review(review.files[ctx.index], ctx.status == "reviewed") and state.layout.reviewed == #review.full then
    ui.notify("All files reviewed")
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
        return
      end
    end
  end
end

function M.saved(item)
  if not M.is_open() then return end
  local entry = state.layout.positions[item.id]
  if not entry or entry.item ~= item or not state.layout.cards[entry.row] then return end
  front_card(entry)
  state.saved = item
  draw_cards()
  vim.defer_fn(function()
    if state.saved == item then
      state.saved = nil
      draw_cards()
    end
  end, 900)
end

local function focus_entry(entry)
  front_card(entry)
  local top = entry.first_row or entry.row
  -- Keep the start of short ranges in view above the card.
  vim.api.nvim_win_set_cursor(state.win, { math.max(top, entry.row - 6), 0 })
  vim.cmd("normal! zvzt")
  vim.api.nvim_win_set_cursor(state.win, { entry.row, 0 })
  vim.cmd("normal! zv")
  state.history = entry.item.status == "fixed" and (entry.item.thread or entry.item.id) or nil
  draw_cards()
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
    stale()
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
  add("m")
  add("S", state.incremental and "Show full diff" or labels.S)
  group("Comments")
  add("c")
  add("r")
  add("Enter", labels["<CR>"])
  add("e")
  local loc = location()
  local single = loc and #loc.comments == 1 and loc.comments[1]
  add("f", single and (is_open(single) and "Resolve comment" or "Reopen comment"))
  add("d")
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
  add("W")
  add("q")
  if all then
    group("More")
    add(":ReviewReset", "Clear marks and snapshots…")
    group("Comment editor")
    add("Tab", "Switch comment type")
    add("p / Ctrl-P", "Priority (Normal / Insert)")
    add("@", "Template")
    add("/diagnostic", "Insert a source diagnostic")
    add("Ctrl-S / Ctrl-C", "Save / discard")
    group("Handoff")
    add("Space / a", "Select one / all")
    add("i / n", "Instructions / new session")
    add("Tab / y", "Switch panes / copy prompt")
    add("Ctrl-R", "Choose agent / run from picker")
    add("Tab / s", "Cycle choices / sessions")
    group("Runs")
    add("Enter", "Open run or jump to comment")
    add("t / s", "Transcript or report / stop")
    add("H", "Toggle handoff in transcript")
    if state.incremental then
      group("Undo a mark with S, F, m, then S to return")
      group("No full diff header? Reset affects the whole comparison.")
    end
  end
  return rows
end

local function build_layout()
  local review, incremental = state.review, state.incremental
  local rendered = diff_render.build(
    state.files,
    state.items,
    state.base,
    state.resolve,
    state.read_legacy,
    review and review.status,
    incremental,
    state.expansions,
    state.unchanged
  )
  state.layout = rendered.layout
  if incremental then
    for _, file in ipairs(review.full) do
      if review.status[file.file] == "reviewed" then state.layout.reviewed = state.layout.reviewed + 1 end
    end
  end
  return rendered
end

local function paint_visible()
  if not state.paint_visible or not M.is_open() then return end
  for _, win in ipairs(vim.fn.win_findbuf(state.buf)) do
    if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then
      vim.api.nvim_win_call(win, state.paint_visible)
    end
  end
end

local function paint(rendered, target, column, unfolded)
  local lines = rendered.lines
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  state.paint_visible = style.paint(state.buf, ns, rendered)
  vim.api.nvim_win_set_cursor(state.win, { target, column or 0 })
  collapse_reviewed(unfolded)
  paint_visible()
end

local function unfolded_files()
  local unfolded = {}
  for _, header in ipairs(state.layout.files) do
    if vim.fn.foldclosed(header) == -1 then unfolded[state.layout.contexts[header].file] = true end
  end
  return unfolded
end

local function expand(direction)
  local row, column = unpack(vim.api.nvim_win_get_cursor(state.win))
  local section = state.layout.hunk_at[row]
  if not section then return ui.notify("Place the cursor in a diff hunk") end
  local ctx = state.layout.contexts[row]
  local expansion = state.expansions[ctx.file] or state.unchanged[ctx.file]
  if not expansion then return end
  local tail = expansion.gaps[#expansion.gaps]
  local unknown_end = tail.last == nil
  if not expansion.lines then
    local file = state.review.files[ctx.index]
    local lines, err = checkpoints.context_lines(state.review, file)
    if err == checkpoints.stale then return stale() end
    if not lines then return ui.notify(err, vim.log.levels.WARN) end
    expansion.lines = lines
    tail.last = #lines
  end
  local count = vim.v.count == 0 and 10 or vim.v.count
  if not diff_context.expand(expansion, section.index, direction, count) and not unknown_end then return end
  local unfolded = unfolded_files()
  local saved = progress.capture(state)
  local header = row == section.start and not state.layout.rows[row]
  local rendered = build_layout()
  local target = progress.restore(state.layout, saved, rendered.lines)
  if header then target = state.layout.hunks[section.ordinal] end
  paint(rendered, target, column, unfolded)
  draw_cards()
end

local function source_location(loc)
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

local function show_list(index)
  if not M.is_open() or not current_review() then return end
  if fs.stamp(state.review_file) ~= state.review_stamp and not M.refresh() then return end
  if state.list_win and vim.api.nvim_win_is_valid(state.list_win) then
    vim.api.nvim_set_current_win(state.list_win)
    return state.render_list(index)
  end
  local owner = state.win
  local files = require("locoreview.file_view").tab(
    owner,
    function() return state.layout end,
    state.incremental,
    function(file)
      local target = state.layout.file_rows[file]
      if target and vim.api.nvim_win_is_valid(owner) then
        vim.api.nvim_set_current_win(owner)
        vim.api.nvim_win_set_cursor(owner, { target, 0 })
        update_bar()
      end
    end,
    function(file)
      local header = state.layout.file_rows[file]
      if header then mark(header) end
    end
  )

  local entry = state.layout.positions[focused()]
  local comments = require("locoreview.comment_view").tab(
    state.ctx,
    function() return vim.tbl_filter(state.include_comment, state.items) end,
    entry and (entry.item.thread or entry.item.id)
  )
  state.list_win, state.render_list = require("locoreview.list").open(owner, { files, comments }, index)
end

function M.show_files() show_list(1) end
function M.show_comments() show_list(2) end

function M.show_mode()
  if M.is_open() then M.refresh(nil, not state.incremental) end
end

local function attach_maps()
  vim.api.nvim_buf_create_user_command(state.buf, "ReviewList", M.show_comments, { desc = "Browse review comments" })
  vim.api.nvim_buf_create_user_command(state.buf, "ReviewReset", reset, { desc = "Clear marks for this comparison" })
  local bind
  bind, state.help = require("locoreview.help").attach(
    state.win,
    function()
      return ("Diff help · %d open · %d assigned · %d ready"):format(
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
      local source
      if loc.side == "new" then
        local buf = vim.fn.bufnr(state.ctx.root .. "/" .. loc.file)
        if
          vim.api.nvim_buf_is_loaded(buf)
          and vim.api.nvim_buf_get_lines(buf, loc.line - 1, loc.line, false)[1] == loc.content[loc.line]
        then
          source = buf
        end
      end
      commands.add_at(loc.file, loc.line, nil, loc.side, anchor.capture(loc.content, loc.line), source)
    end
  end, "Add comment")
  map("<CR>", function()
    local loc = location()
    if not loc or #loc.comments == 0 then return end
    local function toggle(item)
      local entry = state.layout.positions[item.id]
      local key = item.thread or item.id
      local show = state.history ~= key
      focus_entry(entry)
      state.history = show and key or nil
      draw_cards()
    end
    for _, item in ipairs(loc.comments) do
      if item.id == focused() then return toggle(item) end
    end
    choose(loc.comments, "Choose comment", toggle)
  end, "Expand or collapse discussion")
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
  map("r", function()
    if not current_review() then return end
    local loc, path = location(), state.review_file
    if not loc or #loc.comments == 0 then return ui.notify("No comments on this line") end
    local function reply(item)
      local entry = state.layout.positions[item.id]
      require("locoreview.reply_editor").open(
        item,
        function(text) return save_action(path, item, store.reply, text) end,
        entry.row,
        function(height)
          if not M.is_open() then return end
          state.reply = height and { id = item.id, height = height } or nil
          draw_cards()
          return state.reply and state.reply.offset
        end
      )
    end
    choose(loc.comments, "Reply to thread", reply)
  end, "Reply inline")
  map("H", M.show_handoff, "Open agent handoff")
  map("A", M.show_runs, "View agent runs")
  map("go", function()
    if not current_review() then return end
    local row = vim.api.nvim_win_get_cursor(state.win)[1]
    local layout = state.layout
    local hunk = layout.hunk_at[row]
    local loc = layout.rows[row] or (hunk and hunk.start == row and hunk.source)
    if not loc or not loc.line then return ui.notify("Place the cursor on a source line") end
    if loc.unplaced then return ui.notify("Outdated thread · r to reply") end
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
      require("locoreview.preview").open(loc.snapshot, title)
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
  map("W", M.show_whitespace, "Whitespace · hide trailing / show all / ignore all")
  map("F", M.show_files, "Browse files and comments")
  map("m", function() mark() end, "Mark / unmark reviewed")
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
  map("S", M.show_mode, "Show changes since last review")
  map("q", function() vim.api.nvim_win_close(state.win, true) end, "Close review")
end

-- Entry point for the clickable winbar hint.
function M.show_whitespace()
  if not M.is_open() then return end
  local cycle = { trailing = false, [false] = true, [true] = "trailing" }
  local previous = state.whitespace
  state.whitespace = cycle[M.whitespace()]
  if not M.refresh() then state.whitespace = previous end
end

function M.show_help()
  if M.is_open() then state.help() end
end

local function handoff_entries()
  local entries = queue(
    function(item)
      return state.include_comment(item)
        and item.status == "open"
        and not state.active[item.thread or item.id]
        and not replies.pending(item)
    end
  )
  -- Keep each file together, breaking priority ties in diff order.
  local rank = require("locoreview.types").SEVERITY_ORDER
  local first, priority = {}, {}
  for i, entry in ipairs(entries) do
    local file = entry.file
    first[file] = first[file] or i
    priority[file] = math.min(priority[file] or math.huge, rank[entry.item.severity])
  end
  table.sort(entries, function(a, b)
    if priority[a.file] ~= priority[b.file] then return priority[a.file] < priority[b.file] end
    if a.file ~= b.file then return first[a.file] < first[b.file] end
    if a.item.severity ~= b.item.severity then return rank[a.item.severity] < rank[b.item.severity] end
    if a.row ~= b.row then return a.row < b.row end
    return a.order < b.order
  end)
  return entries
end

function M.show_handoff()
  if not M.is_open() then return end
  if state.handoff_win and vim.api.nvim_win_is_valid(state.handoff_win) then
    vim.api.nvim_set_current_win(state.handoff_win)
    return
  end
  sync_runs(false)
  local entries = handoff_entries()
  if #entries == 0 then return ui.notify("No outstanding comments to hand off") end
  state.handoff_win, state.update_handoff = require("locoreview.handoff").open(
    state.win,
    entries,
    state.ctx,
    state.registry and state.registry.runs or {},
    function()
      if M.refresh() then return handoff_entries() end
    end
  )
end

function M.open_agents(ctx)
  local owner = vim.api.nvim_get_current_win()
  if owner == state.win and M.is_open() and state.ctx and state.ctx.review_file == ctx.review_file then
    return M.show_runs()
  end
  return require("locoreview.run_view").open(owner, ctx, true)
end

function M.show_runs()
  if not M.is_open() or not state.ctx then return end
  if state.runs_win and vim.api.nvim_win_is_valid(state.runs_win) then
    return vim.api.nvim_set_current_win(state.runs_win)
  end
  state.runs_win = require("locoreview.run_view").open(state.win, state.ctx)
end

-- A list, a source line and a run report all target the same thread.
-- Reuse the active comparison, including its since-last-review filter.
function M.jump_to_comment(ctx, item, close)
  if fs.review_file_path() ~= ctx.review_file then return ui.notify("Review changed. Try again.") end
  if matching_review(ctx) then
    if not M.refresh() then return end
  elseif not M.open(ctx.base) then
    return
  end
  local entry = state.layout.positions[item.id]
  -- Source and run history can explicitly request a thread older than the diff.
  if not entry and item.commit then
    state.revealed = item.thread or item.id
    if not M.refresh() then return end
    entry = state.layout.positions[item.id]
  end
  if not entry or item.thread and item.thread ~= entry.item.thread then
    return ui.notify("This comment is no longer available.")
  end
  if close then close() end
  vim.api.nvim_set_current_win(state.win)
  focus_entry(entry)
end

-- Reuse ancestry checks across threads and redraws of the same comparison.
local function comment_filter(rev)
  local cutoff
  local older = {}
  return function(item)
    local commit = item.commit
    if not commit or commit == rev.head then return true end
    if not rev.base then
      cutoff = rev.head
    elseif not cutoff then
      local base = git.run({ "git", "merge-base", rev.base, rev.head })
      cutoff = base and base[1]
    end
    -- A comment on uncommitted work records the commit it started from.
    if not cutoff or vim.startswith(cutoff, commit) then return true end
    if older[commit] == nil then
      older[commit] = git.run({ "git", "merge-base", "--is-ancestor", commit, cutoff }) ~= nil
    end
    return not older[commit]
  end
end

function M.refresh(items, incremental)
  if incremental == nil then incremental = state.incremental or false end
  if not M.is_open() then return end
  local root = git.repo_root()
  local path = fs.review_file_path(root)
  if items and state.ctx and (root ~= state.ctx.root or path ~= state.review_file) then return end
  local ctx = runs.context(root, path, state.base)
  if not ctx then return ui.notify("Open a review in a Git checkout", vim.log.levels.ERROR) end
  local whitespace = M.whitespace()
  local files, err, review = checkpoints.capture(ctx, state.review, whitespace)
  if err == checkpoints.stale then
    files, err, review = checkpoints.capture(ctx, nil, whitespace)
  end
  if files and err then ui.notify(err, vim.log.levels.WARN) end
  if not files then
    ui.notify(err, vim.log.levels.ERROR)
    return
  end
  local review_stamp = fs.stamp(path)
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
  local unfolded = previous.files
      and not switching
      and not changed_context
      and vim.api.nvim_win_call(state.win, unfolded_files)
    or nil
  if changed_context or not review or not state.review or not vim.deep_equal(state.review.rev, review.rev) then
    state.include_comment = comment_filter(review and review.rev or { head = git.head(), base = ctx.base })
  end
  state.review, state.needs_refresh, state.filter = review, false, whitespace
  if changed_context then
    saved = nil
    state.revealed = nil
    for _, key in ipairs({ "handoff_win", "runs_win", "list_win" }) do
      if state[key] and vim.api.nvim_win_is_valid(state[key]) then vim.api.nvim_win_close(state[key], true) end
    end
    state.update_handoff = nil
  end
  state.review_file = path
  state.review_stamp = review_stamp
  state.ctx = ctx
  state.active, state.frame = {}, 1
  local reuse_context = not switching and not changed_context
  state.expansions = diff_context.prepare(review, reuse_context and state.expansions or {})
  -- A history jump reveals one extra card only in the diff.
  items = vim.tbl_filter(
    function(item) return state.include_comment(item) or (item.thread or item.id) == state.revealed end,
    items
  )
  state.incremental, state.items, state.files = incremental, items, files
  local resolve, positions = anchor.review_resolver(state.base, false), {}
  state.read_legacy = anchor.reader(state.base)
  state.resolve = function(item)
    if not positions[item] then positions[item] = { resolve(item) } end
    return unpack(positions[item], 1, 4)
  end
  state.unchanged = diff_context.comments(
    files,
    items,
    state.resolve,
    state.read_legacy,
    state.expansions,
    reuse_context and state.unchanged or {},
    incremental and review.status
  )
  local rendered = build_layout()
  local empty = #state.layout.files == 0
  if not incremental and empty and whitespace then
    rendered.lines[1] = "  No visible changes · W Cycle whitespace filter"
  end
  if incremental and empty and review.hidden then
    rendered.lines[1] = "  No changes since last review · Whitespace hidden · W Cycle filter"
  elseif incremental and empty and next(review.records) and not vim.tbl_contains(review.status, "changed") then
    rendered.lines[1] = "  All files reviewed · S Show full diff"
  end
  if incremental and review.unavailable > 0 then
    local warning = ("%d missing or damaged snapshots outside the full diff"):format(review.unavailable)
    if empty then rendered.lines[1] = "  " .. warning .. " · S Show full diff" end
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
  paint(rendered, target, column, unfolded)
  sync_runs(true)
  if state.list_win and vim.api.nvim_win_is_valid(state.list_win) then state.render_list() end
  return true
end

function M.open(base, incremental)
  local existing, previous_base = M.is_open(), state.base
  if existing then
    state.revealed = nil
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
      win.foldmethod, win.foldtext, win.foldminlines = "manual", "v:lua.require'locoreview.pr_view'.foldtext()", 0
      vim.opt_local.fillchars:append({ fold = " " })
    end
    vim.wo[state.win].number, vim.wo[state.win].relativenumber = false, false
    local group = vim.api.nvim_create_augroup("locoreview_run_status", { clear = true })
    style.setup()
    vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = style.setup })
    vim.api.nvim_create_autocmd("WinResized", { group = group, callback = draw_cards })
    vim.api.nvim_create_autocmd({ "WinScrolled", "TabEnter" }, { group = group, callback = update_animation })
    vim.api.nvim_create_autocmd("TabLeave", { group = group, callback = stop_animation })
    local review = state
    -- Folds can reveal new pages without a scroll or cursor event. Wait for
    -- the redraw to finish so each split has its final visible range.
    vim.api.nvim_set_decoration_provider(ns, {
      on_win = function(_, _, buf)
        if buf ~= review.buf or review.paint_pending then return false end
        review.paint_pending = true
        vim.schedule(function()
          review.paint_pending = nil
          if state == review then paint_visible() end
        end)
        return false
      end,
    })
    local function refresh_visible()
      if state ~= review or not state.needs_refresh or not M.is_open() then return end
      local current = vim.api.nvim_get_current_win()
      if current ~= state.win and current ~= state.list_win then return end
      state.needs_refresh = false
      M.refresh()
    end
    local function invalidate()
      state.needs_refresh = true
      if state.refresh_pending then return end
      state.refresh_pending = true
      vim.defer_fn(function()
        review.refresh_pending = nil
        refresh_visible()
      end, 100)
    end
    vim.api.nvim_create_autocmd({ "FocusGained", "TabEnter", "BufWritePost", "ShellCmdPost", "TermClose" }, {
      group = group,
      callback = function(event)
        if not state.ctx then return end
        if event.event == "BufWritePost" then
          local name = vim.api.nvim_buf_get_name(event.buf)
          if name ~= state.review_file and not vim.startswith(name, state.ctx.root .. "/") then return end
        elseif event.event == "TabEnter" and vim.api.nvim_get_current_buf() ~= state.buf then
          return
        end
        invalidate()
      end,
    })
    local poll = vim.fn.timer_start(1000, function()
      if state ~= review or not state.ctx then return end
      sync_runs(false)
      local stamp = fs.stamp(state.review_file)
      if stamp ~= state.review_stamp then
        state.review_stamp = stamp
        state.needs_refresh = true
      end
      refresh_visible()
    end, { ["repeat"] = -1 })
    local reveal
    vim.api.nvim_create_autocmd("BufWipeout", {
      group = group,
      buffer = state.buf,
      once = true,
      callback = function()
        if reveal then vim.fn.timer_stop(reveal) end
        vim.api.nvim_set_decoration_provider(ns, {})
        vim.fn.timer_stop(poll)
        stop_animation()
        vim.api.nvim_del_augroup_by_id(group)
      end,
    })
    attach_maps()
    vim.api.nvim_create_autocmd("WinEnter", {
      group = group,
      buffer = state.buf,
      callback = function()
        state.win = vim.api.nvim_get_current_win()
        vim.schedule(refresh_visible)
      end,
    })
    vim.api.nvim_create_autocmd("CursorMoved", {
      group = group,
      buffer = state.buf,
      callback = function()
        if vim.api.nvim_get_current_buf() ~= state.buf then return end
        state.win = vim.api.nvim_get_current_win()
        update_bar()
        local row = vim.api.nvim_win_get_cursor(state.win)[1]
        if reveal then
          vim.fn.timer_stop(reveal)
          reveal = nil
        end
        if row == state.expanded then return end
        local redraw = {}
        for _, cursor in ipairs({ state.expanded, row }) do
          local loc = state.layout.rows[cursor]
          for _, item in ipairs(loc and loc.comments or {}) do
            local target = state.layout.positions[item.id].row
            if target == cursor or item.status == "fixed" then redraw[target] = true end
          end
        end
        if not next(redraw) then
          state.expanded = row
          return
        end
        local layout, win = state.layout, state.win
        reveal = vim.fn.timer_start(180, function()
          reveal = nil
          if
            state ~= review
            or state.layout ~= layout
            or state.expanded == row
            or not M.is_open()
            or state.win ~= win
            or vim.api.nvim_win_get_cursor(win)[1] ~= row
          then
            return
          end
          state.expanded, state.history = row, nil
          vim.api.nvim_win_call(win, function()
            local view = vim.fn.winsaveview()
            for changed in pairs(redraw) do
              if state.row_frames[changed] then state.row_frames[changed] = {} end
              draw_row(changed)
            end
            vim.fn.winrestview(view)
          end)
        end)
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
