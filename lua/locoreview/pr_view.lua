-- A read-only diff with source locations and review comments.
local M = {}
local replies = require("locoreview.replies")
local anchor = require("locoreview.anchor")
local card = require("locoreview.card")
local git = require("locoreview.git")
local git_diff = require("locoreview.git_diff")
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local ui = require("locoreview.ui")
local runs = require("locoreview.runs")
local progress = require("locoreview.progress")

local state = { buf = nil, win = nil, base = nil, rows = {}, files = {}, hunks = {} }
local ns = vim.api.nvim_create_namespace("locoreview.pr")

function M.is_open() return state.win ~= nil and vim.api.nvim_win_is_valid(state.win) end

local function location() return state.rows[vim.api.nvim_win_get_cursor(state.win)[1]] end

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
    ids[item.id] = state.positions[item.id]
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
  local captured = anchor.capture(loc.content, loc.line)
  choose(
    vim.deepcopy(state.reattachable),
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
  if not M.is_open() or not state.contexts then return end
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  local ctx = state.contexts[row] or {}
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
  add(base)
  add("A Runs" .. active, "runs")
  add("H Agent handoff", "handoff")
  if ctx.placement then
    add(ctx.placement == "Needs reattachment" and "On replacement line press r" or "go Open source")
    add(ctx.placement)
  elseif ctx.index then
    add(("%d/%d"):format(ctx.index, #state.files))
    add(("+%d -%d"):format(ctx.added, ctx.removed))
  end
  if state.pending > 0 then add(state.pending .. " ready") end
  add(state.open_count .. " open")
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
  local items = state.cards[row]
  local opts = { id = row }
  if items then
    opts.virt_lines = {}
    local compact = state.compact and state.expanded ~= row
    for _, item in ipairs(items) do
      card.append(opts.virt_lines, item, state.width, assignment(item), compact)
    end
  else
    local label = assignment(state.rows[row].comments[1])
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
  if not M.is_open() or not state.positions then return end
  state.width = vim.api.nvim_win_get_width(state.win) - vim.fn.getwininfo(state.win)[1].textoff
  vim.api.nvim_buf_clear_namespace(state.buf, card_ns, 0, -1)
  state.expanded = vim.api.nvim_win_get_cursor(state.win)[1]
  state.row_frames = {}
  local rows = {}
  state.pending, state.assigned = 0, 0
  for id, entry in pairs(state.positions) do
    if ready(entry.item) then state.pending = state.pending + 1 end
    if entry.item.status == "open" and (state.active[id] or entry.item.assigned_to) then
      state.assigned = state.assigned + 1
    end
    -- Outside-diff rows gain a card when their first reply arrives.
    if entry.placement then state.cards[entry.row] = entry.item.replies and { entry.item } or nil end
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
local function notify_completed(ctx, registry)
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
      local count = 0
      for _, result in pairs(run.results or {}) do
        if result.outcome then count = count + 1 end
      end
      ui.notify(
        ("%s #%d %s · %d %s · A Runs in diff"):format(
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
  notify_completed(ctx, registry)
  state.registry_stamp, state.registry_runs = stamp, registry.runs
  state.active = runs.by_comment(registry.runs, ctx.review_file)
  if not force or interrupted then
    -- A worker or recovery can change the latest attempt without changing the diff.
    for _, item in ipairs(store.load(ctx.review_file) or {}) do
      local entry = state.positions[item.id]
      if entry and entry.item.thread == item.thread then
        entry.item.assigned_to, entry.item.replies = item.assigned_to, item.replies
      end
    end
  end
  if state.update_handoff then state.update_handoff(registry.runs) end
  draw_cards()
end

local function attach_maps()
  local map
  map, state.help = require("locoreview.help").attach(
    state.win,
    function()
      return ("Diff commands · %d open · %d assigned · %d ready"):format(
        state.open_count or 0,
        state.assigned or 0,
        state.pending or 0
      )
    end
  )
  map("c", function()
    local loc = location()
    if not loc then return ui.notify("Place the cursor on a diff line or review comment") end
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
  map("D", function()
    with_reply("Inspect reported files", function(item, reply)
      local function inspect(file)
        M.open()
        local row = state.file_rows[file]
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
    local line, file = anchor.source_resolver()(target)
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
    if #state.files == 0 then return ui.notify("No changed files") end
    local contexts = state.contexts
    local counts = {}
    for _, entry in pairs(state.positions) do
      local header = state.file_rows[entry.file]
      if header and entry.item.status == "open" then counts[header] = (counts[header] or 0) + 1 end
    end
    vim.ui.select(state.files, {
      prompt = "Changed files",
      format_item = function(row)
        local file = contexts[row]
        return ("%s  +%d -%d · %d open"):format(file.file, file.added, file.removed, counts[row] or 0)
      end,
    }, function(row)
      if not row or not M.is_open() then return end
      local target = state.file_rows[contexts[row].file]
      if target then vim.api.nvim_win_set_cursor(state.win, { target, 0 }) end
    end)
  end, "Choose changed file")
  map("]f", function() jump(state.files, 1) end, "Next file")
  map("[f", function() jump(state.files, -1) end, "Previous file")
  local function open_comment(direction)
    local rows = state.open_rows
    if #rows == 0 then return ui.notify("No open comments") end
    local current = vim.api.nvim_win_get_cursor(state.win)[1]
    if direction > 0 and current >= rows[#rows] or direction < 0 and current <= rows[1] then
      vim.api.nvim_win_set_cursor(state.win, { direction > 0 and rows[1] or rows[#rows], 0 })
    else
      jump(rows, direction)
    end
    vim.cmd("normal! zt")
  end
  map("]o", function() open_comment(1) end, "Next open comment")
  map("[o", function() open_comment(-1) end, "Previous open comment")
  map("]c", function() jump(state.hunks, 1) end, "Next hunk")
  map("[c", function() jump(state.hunks, -1) end, "Previous hunk")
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
  local entries = vim.tbl_values(state.positions or {})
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
    local entry = state.positions[c.id]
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
    local entry = state.positions[c.id]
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
    -- Virtual cards share a cursor row. Put the chosen one nearest the code.
    local cards = state.cards[entry.row]
    if cards and #cards > 1 then
      for i, card_item in ipairs(cards) do
        if card_item.id == item.id then
          table.insert(cards, 1, table.remove(cards, i))
          draw_cards()
          break
        end
      end
    end
    vim.api.nvim_win_set_cursor(state.win, { entry.row, 0 })
    vim.cmd("normal! zt")
  end)
end

function M.refresh(items)
  if not M.is_open() then return end
  local files, err = git_diff.parse(state.base)
  if not files then
    ui.notify(err, vim.log.levels.ERROR)
    return
  end
  local root = fs.repo_root()
  local path = fs.review_file_path(root)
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
  local lines, highlights, rows_by_side = {}, {}, {}
  local ctx = runs.context(root, path, state.base)
  local saved = progress.capture(state)
  if state.ctx and not vim.deep_equal(state.ctx, ctx) then
    if saved then progress.write(state.ctx, "cursor", saved) end
    saved = nil
    for _, key in ipairs({ "handoff_win", "runs_win" }) do
      if state[key] and vim.api.nvim_win_is_valid(state[key]) then vim.api.nvim_win_close(state[key], true) end
    end
    state.update_handoff = nil
  end
  state.rows, state.files, state.hunks = {}, {}, {}
  state.positions, state.reattachable = {}, {}
  state.review_file = path
  state.ctx = ctx
  state.active, state.frame = {}, 1
  state.file_rows, state.contexts, state.open_rows, state.open_count = {}, {}, {}, 0
  local context, numbers, digits = nil, {}, 1
  local function append(text, hl, loc)
    table.insert(lines, text)
    if hl then table.insert(highlights, { #lines - 1, hl }) end
    state.rows[#lines], state.contexts[#lines] = loc, context
  end
  local function index(file, side, line)
    local key = side .. ":" .. file
    rows_by_side[key] = rows_by_side[key] or {}
    rows_by_side[key][line] = #lines
  end
  for i, file in ipairs(files) do
    context = { file = file.file, index = i, added = file.stats.added, removed = file.stats.removed }
    local old_text, new_text = {}, {}
    state.file_rows[file.file], state.file_rows[file.old_file or file.file] = #lines + 1, #lines + 1
    table.insert(state.files, #lines + 1)
    append(string.format("%s  +%d -%d", file.file, file.stats.added, file.stats.removed), "Title")
    if #file.hunks == 0 then append("  " .. file.status .. " (no text hunks)", "Comment") end
    for _, hunk in ipairs(file.hunks) do
      table.insert(state.hunks, #lines + 1)
      append(hunk.header, "DiffChange")
      for _, line in ipairs(hunk.lines) do
        local old = line.type == "remove"
        append(line.text, old and "DiffDelete" or (line.type == "add" and "DiffAdd" or nil), {
          file = old and file.old_file or file.file,
          line = old and line.old_line or line.new_line,
          side = old and "old" or "new",
          comments = {},
          content = old and old_text or new_text,
        })
        numbers[#lines] = { line.old_line or "", line.new_line or "" }
        digits = math.max(digits, #tostring(line.old_line or ""), #tostring(line.new_line or ""))
        if line.old_line then
          old_text[line.old_line] = line.text:sub(2)
          index(file.old_file, "old", line.old_line)
        end
        if line.new_line then
          new_text[line.new_line] = line.text:sub(2)
          index(file.file, "new", line.new_line)
        end
      end
    end
    append("")
  end
  if #lines == 0 then
    context = {}
    append(state.base and "  no changes against " .. state.base or "  no uncommitted changes")
  end
  local resolve = anchor.resolver(state.base, false)
  local read_legacy
  state.cards = {}
  for order, item in ipairs(items) do
    local side = item.line_ref
    local first, file, contents = resolve(item)
    local last_row
    if first then
      local rows = rows_by_side[side .. ":" .. file] or {}
      for line = first, first + (item.end_line or item.line) - item.line do
        local row = rows[line]
        if row then
          table.insert(state.rows[row].comments, item)
          last_row = row
        end
      end
    end
    local placement
    if last_row then
      state.cards[last_row] = state.cards[last_row] or {}
      table.insert(state.cards[last_row], item)
    else
      -- Older reviews only recorded coordinates. Offer the actual saved row
      -- when it exists, including after the last hunk has been committed.
      if not item.anchor then
        read_legacy = read_legacy or anchor.reader(state.base)
        contents = read_legacy(file, side)
        if not contents or not contents[first] then first = nil end
      end
      local excerpt = item.anchor and item.anchor.selected[1]
        or (first and contents[first])
        or item.issue:match("[^\n]*")
      placement = first and "Outside this diff" or "Needs reattachment"
      context = { file = file, placement = placement }
      local line = first or item.line
      append(string.format("%s · %s · %s:%d · %s", placement, item.id, file, line, excerpt), "Comment", {
        file = file,
        side = side,
        line = line,
        comments = { item },
        unplaced = not first,
        content = first and contents or nil,
        snapshot = first and (side == "old" or state.base) and contents or nil,
      })
    end
    state.positions[item.id] =
      { file = file, line = first, row = last_row or #lines, order = order, item = item, placement = placement }
    if not first or not item.anchor then table.insert(state.reattachable, item) end
  end
  local seen = {}
  for _, entry in pairs(state.positions) do
    if entry.item.status == "open" then
      state.open_count = state.open_count + 1
      if not seen[entry.row] then table.insert(state.open_rows, entry.row) end
      seen[entry.row] = true
    end
  end
  table.sort(state.open_rows)
  local target, column = progress.restore(state, saved or progress.read(ctx, "cursor"), lines)
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  local columns = "%" .. digits .. "s %" .. digits .. "s │ "
  for row, pair in pairs(numbers) do
    vim.api.nvim_buf_set_extmark(state.buf, ns, row - 1, 0, {
      virt_text = { { columns:format(pair[1], pair[2]), "LineNr" } },
      virt_text_pos = "inline",
    })
  end
  for _, entry in ipairs(highlights) do
    vim.api.nvim_buf_set_extmark(state.buf, ns, entry[1], 0, { line_hl_group = entry[2] })
  end
  vim.api.nvim_win_set_cursor(state.win, { target, column or 0 })
  if state.ctx then
    sync_runs(true)
  else
    draw_cards()
  end
  return true
end

function M.open(base)
  if M.is_open() then
    state.base = base or nil
    vim.api.nvim_set_current_win(state.win)
  else
    state = { base = base or nil }
    vim.cmd("tabnew")
    state.win = vim.api.nvim_get_current_win()
    state.buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_name(state.buf, "locoreview://pr-review")
    vim.bo[state.buf].buftype = "nofile"
    vim.bo[state.buf].bufhidden = "wipe"
    vim.bo[state.buf].swapfile = false
    vim.wo[state.win].wrap = false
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
            if state.cards[changed] then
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
          if saved then progress.write(state.ctx, "cursor", saved) end
        end
      end,
    })
  end
  M.refresh()
end

function M.close()
  if M.is_open() then vim.api.nvim_win_close(state.win, true) end
  state = {}
end

return M
