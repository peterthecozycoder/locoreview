local M = {}
local replies = require("locoreview.replies")
local api, uv = vim.api, vim.uv
local fs = require("locoreview.fs")
local runs = require("locoreview.runs")
local transcript = require("locoreview.transcript")
local ui = require("locoreview.ui")
local ns = api.nvim_create_namespace("locoreview.transcript")

local function duration(run)
  local seconds = math.max(0, (run.ended or os.time()) - run.started)
  if seconds < 60 then return seconds .. "s" end
  return ("%dm %02ds"):format(math.floor(seconds / 60), seconds % 60)
end

local function clean(text) return (text:gsub("\27%[[%d;?]*[ -/]*[@-~]", ""):gsub("\r\n", "\n"):gsub("\r", "\n")) end

local function preview(dir, run)
  if run.results then
    for _, comment in ipairs(run.comments) do
      local result = run.results[comment.id]
      if result and result.summary then return comment.id .. " · " .. result.summary:match("[^\r\n]*") end
    end
  end
  local log
  if uv.fs_stat(dir .. "/transcript.log") then
    log = transcript.read(dir .. "/transcript.log", nil, 4096)
  else
    local data, _, start = transcript.read(dir .. "/output.log", nil, 64 * 1024)
    -- The first bytes of a tail read can belong to a much larger JSON event.
    if start > 0 then data = data:match("^[^\n]*\n(.*)") or "" end
    log = transcript.feed(transcript.new(), data, not runs.is_active(run))
  end
  return clean(log):match("([^\n]+)\n*$") or run.detail or ""
end

local function diff_highlight(line, hunk)
  if line:match("^@@") or line:match("^```diff%s*$") then return "DiffChange", true end
  if line:match("^diff %-%-git ") or line:match("^%-%-%- ") or line:match("^%+%+%+ ") then return "Title", false end
  if hunk then
    local prefix = line:sub(1, 1)
    if prefix == "+" then return "DiffAdd", true end
    if prefix == "-" then return "DiffDelete", true end
    if prefix == " " or prefix == "\\" then return nil, true end
  end
  return nil, false
end

local function retryable(run)
  return run and (run.status == "failed" or run.status == "stopped" or run.status == "interrupted")
end

local function reported(run)
  local files, seen = {}, {}
  for _, comment in ipairs(run.comments) do
    local result = (run.results or {})[comment.id]
    for _, path in ipairs(result and result.files or {}) do
      if not seen[path] then
        table.insert(files, path)
        seen[path] = true
      end
    end
  end
  return files
end

local function groups(ctx, records)
  local active = runs.by_comment(vim.tbl_filter(runs.is_active, records), ctx.review_file)
  local pending = {}
  if fs.exists(ctx.review_file) then
    for _, item in ipairs(require("locoreview.store").load(ctx.review_file) or {}) do
      local id = replies.pending(item)
      if id and not active[item.id] then pending[item.id] = { reply = replies.latest(item), thread = item.thread } end
    end
  end
  local buckets = { {}, {}, {} }
  for _, run in ipairs(records) do
    local count = 0
    for _, comment in ipairs(run.comments) do
      local entry = pending[comment.id]
      if
        entry
        and run.review_file == ctx.review_file
        and entry.reply.run == run.id
        and entry.reply.uid == run.uid
        and entry.thread == comment.thread
      then
        count = count + 1
      end
    end
    local index = runs.is_active(run) and 1 or count > 0 and 2 or 3
    table.insert(buckets[index], { run = run, pending = count })
  end
  return buckets
end

function M.open(owner, ctx, selected_id, transcript_open, standalone, close_browser)
  if transcript_open then
    local dir = runs.directory(ctx, selected_id)
    if vim.fn.filereadable(dir .. "/output.log") == 0 and vim.fn.filereadable(dir .. "/transcript.log") == 0 then
      return ui.notify("Transcript unavailable · missing local log")
    end
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local win, detail, offset, row_ids, registry_text
  local decoder, raw, hunk, report_rows
  local list_view, output_path
  local has_active = false
  local review_stamp, buckets
  local records, previews = {}, {}
  local by_id = {}
  local function selected_run()
    if detail then return detail end
    if win and row_ids then return by_id[row_ids[api.nvim_win_get_cursor(win)[1]]] end
  end
  local function can_retry(run) return retryable(run) and run.review_file == ctx.review_file end
  local function can_stop(run) return run and run.status == "running" and run.can_stop end
  local function screen()
    if not detail then return "Agent runs" end
    if report_rows then return "Agent report" end
    if raw then return "Raw output" end
    return runs.is_active(detail) and "Live output" or "Transcript"
  end
  local function footer(width)
    local run = selected_run()
    local parts = { "? Help", (detail or selected_id) and "q Back" or "q Close" }
    local function add(label)
      if vim.fn.strdisplaywidth(table.concat(parts, " · ") .. " · " .. label) + 2 <= width then
        table.insert(parts, #parts - 1, label)
      end
    end
    if not detail then
      add("Enter Open run")
    elseif report_rows then
      add("Enter Jump to comment")
    end
    if can_stop(run) then add("s Stop") end
    if can_retry(run) then add("gR Retry") end
    if detail and not runs.is_active(detail) then add(report_rows and "t Transcript" or "t Report") end
    if detail then add(raw and "r Formatted" or "r Raw") end
    add("R Refresh")
    add("D Working tree")
    return " " .. table.concat(parts, " · ") .. " "
  end
  local function layout()
    local width = api.nvim_win_get_width(owner)
    local height = api.nvim_win_get_height(owner) - vim.fn.getwininfo(owner)[1].winbar
    local w, h = math.max(1, math.min(100, width - 4)), math.max(1, math.min(26, height - 4))
    local title = " Agent runs "
    if detail then
      title = (" %s #%d · %s · %s "):format(detail.agent, detail.id, detail.status, detail.detail or duration(detail))
    end
    return {
      relative = "win",
      win = owner,
      width = w,
      height = h,
      style = "minimal",
      border = "rounded",
      row = math.max(0, math.floor((height - h) / 2) - 1),
      col = math.max(0, math.floor((width - w) / 2) - 1),
      title = title,
      title_pos = "center",
      footer = footer(w),
      footer_pos = "left",
    }
  end
  win = api.nvim_open_win(buf, true, layout())
  vim.wo[win].cursorline = true
  local function set_lines(start, lines)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, start, -1, false, lines)
    vim.bo[buf].modifiable = false
  end
  local function render_list(selected)
    local registry = fs.read(ctx.registry) or ""
    local stat = uv.fs_stat(ctx.review_file)
    local stamp = stat and table.concat({ stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }, "/") or ""
    if registry ~= registry_text then
      records, previews = runs.history(ctx), {}
      by_id = {}
      for _, run in ipairs(records) do
        by_id[run.id] = run
      end
      has_active = runs.is_active(records[1])
      registry_text = registry
      review_stamp = nil
    elseif not has_active and not selected and stamp == review_stamp then
      return
    end
    if stamp ~= review_stamp then
      buckets = groups(ctx, records)
      review_stamp = stamp
    end
    local current = api.nvim_win_get_cursor(win)[1]
    local preview_row = row_ids and row_ids[current] and row_ids[current] == row_ids[current - 1]
    if list_view then preview_row = list_view.preview end
    selected = selected or (row_ids and row_ids[current])
    local lines, target = {}, 1
    row_ids = {}
    for i, bucket in ipairs(buckets) do
      for _, entry in ipairs(bucket) do
        local run = entry.run
        local group = ({ "Active", entry.pending .. " ready for review", "History" })[i]
        local ids = {}
        for _, c in ipairs(run.comments) do
          table.insert(ids, c.id)
        end
        local count = #reported(run)
        lines[#lines + 1] = ("#%-4d %s · %s · %s"):format(run.id, run.agent, run.status, group)
          .. (count > 0 and (" · %d reported file%s"):format(count, count == 1 and "" or "s") or "")
          .. " · "
          .. duration(run)
          .. "  "
          .. table.concat(ids, ", ")
        row_ids[#lines] = run.id
        if run.id == selected then target = #lines end
        if not previews[run.id] or runs.is_active(run) then
          previews[run.id] = preview(runs.directory(ctx, run.id), run)
        end
        if previews[run.id] ~= "" then
          table.insert(lines, "      " .. previews[run.id])
          row_ids[#lines] = run.id
          if run.id == selected and preview_row then target = #lines end
        end
      end
    end
    if #lines == 0 then lines = { "No agent runs in this checkout yet." } end
    set_lines(0, lines)
    api.nvim_win_set_cursor(win, { target, 0 })
    if list_view then
      local view = list_view.view
      view.topline = math.max(1, view.topline + target - view.lnum)
      view.lnum = target
      vim.fn.winrestview(view)
      list_view = nil
    end
    api.nvim_win_set_config(win, layout())
  end
  local function show_report()
    local dir = runs.directory(ctx, detail.id)
    local lines = { "Agent report · " .. duration(detail), "" }
    report_rows, raw = {}, false
    local results = detail.results or {}
    if not next(results) then
      local message = fs.read(dir .. "/final.txt")
      if not message then
        table.insert(lines, "Last output")
        message = transcript.read(dir .. "/transcript.log", nil, 4096)
        if message == "" then message = preview(dir, detail) end
      end
      vim.list_extend(lines, vim.split(clean(message), "\n", { plain = true }))
      vim.list_extend(lines, { "", "Checks unknown", "" })
    end
    for _, comment in ipairs(detail.comments) do
      local result = results[comment.id]
      local label = replies.label(result)
      if result and result.ambiguous then label = "Duplicate ID · " .. label end
      local first = #lines + 1
      table.insert(lines, comment.id .. " · " .. label)
      vim.list_extend(lines, replies.details(result))
      for row = first, #lines do
        report_rows[row] = comment.id
      end
      table.insert(lines, "")
    end
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    vim.wo[win].wrap = true
    set_lines(0, lines)
    api.nvim_win_set_cursor(win, { 1, 0 })
    api.nvim_win_set_config(win, layout())
  end
  local function render_detail()
    if report_rows then return end
    local dir = runs.directory(ctx, detail.id)
    detail = runs.record(dir) or detail
    local data, at_end = transcript.read(output_path, offset, 256 * 1024)
    offset = offset + #data
    local output = (raw or output_path == dir .. "/transcript.log") and data
      or transcript.feed(decoder, data, at_end and not runs.is_active(detail))
    if output ~= "" then
      local last = api.nvim_buf_line_count(buf)
      local follow = api.nvim_win_get_cursor(win)[1] == last
      local partial = api.nvim_buf_get_lines(buf, last - 1, last, false)[1]
      local rows = vim.split(partial .. clean(output), "\n", { plain = true })
      api.nvim_buf_clear_namespace(buf, ns, last - 1, -1)
      set_lines(last - 1, rows)
      if not raw then
        local in_hunk = hunk
        for i, row in ipairs(rows) do
          if i == #rows then hunk = in_hunk end -- This last line can still grow.
          local group
          group, in_hunk = diff_highlight(row, in_hunk)
          if group then api.nvim_buf_set_extmark(buf, ns, last + i - 2, 0, { line_hl_group = group }) end
        end
      end
      if follow then api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 }) end
    end
    api.nvim_win_set_config(win, layout())
  end
  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function leave_for_diff()
    close()
    if close_browser then close_browser() end
  end
  local function back()
    if selected_id or not detail then return close() end
    local selected = detail.id
    detail, report_rows = nil, nil
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    vim.wo[win].wrap = false
    api.nvim_win_set_config(win, layout())
    render_list(selected)
  end
  local function open_output(as_raw)
    local dir = runs.directory(ctx, detail.id)
    local path = dir .. "/output.log"
    if not runs.is_active(detail) and vim.fn.filereadable(path) == 0 then
      path = dir .. "/transcript.log"
      if as_raw or vim.fn.filereadable(path) == 0 then
        return ui.notify((as_raw and "Raw output" or "Transcript") .. " unavailable · missing local log")
      end
    end
    report_rows, raw, output_path = nil, as_raw, path
    offset, decoder, hunk = 0, transcript.new(), false
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    vim.wo[win].wrap = true
    local lines = { "Started " .. os.date("%Y-%m-%d %H:%M:%S %Z", detail.started), "", "Handoff", "" }
    vim.list_extend(lines, vim.split(fs.read(dir .. "/prompt.md") or "", "\n", { plain = true }))
    vim.list_extend(lines, { "", raw and "Raw output" or "Output", "" })
    set_lines(0, lines)
    api.nvim_win_set_cursor(win, { #lines, 0 })
    render_detail()
  end
  local function help(labels, all)
    local run = selected_run()
    local rows = {}
    local function add(key, display, label) table.insert(rows, { display or key, label or labels[key] }) end
    if not detail then
      add("<CR>", "Enter", "Open live output or report")
    elseif report_rows then
      add("<CR>", "Enter")
    end
    if detail then
      if not runs.is_active(detail) then
        add("t", nil, report_rows and "Open transcript" or "Open report")
      elseif all then
        add("t")
      end
      add("r", nil, raw and "Show formatted output" or "Show raw output")
    end
    if all then add("c") end
    if all or can_stop(run) then add("s") end
    if all or can_retry(run) then add("gR") end
    add("R")
    add("D")
    add("S")
    add("q", "q / Esc", detail and not selected_id and "Return to run list" or "Return to caller")
    return rows
  end
  local map = require("locoreview.help").attach(win, function() return screen() .. " commands" end, help)
  map("q", back, "Go back")
  map("<Esc>", back, "Go back")
  local function review_action(target, retry)
    local id = detail and detail.id or row_ids[api.nvim_win_get_cursor(win)[1]]
    if not id then return end
    local run = runs.record(runs.directory(ctx, id))
    if not run or run.review_file ~= ctx.review_file then return ui.notify("Run unavailable in this review file") end
    local pr = require("locoreview.pr_view")
    if retry then
      if not retryable(run) then return ui.notify("Retry a failed, stopped or interrupted run") end
      if standalone then
        close()
        if not pr.open(ctx.base) then return end
      end
      return pr.retry(run, close)
    end
    pr.jump_to_run(run, leave_for_diff, target, standalone and ctx or nil)
  end
  map("<CR>", function()
    local row = api.nvim_win_get_cursor(win)[1]
    if detail then
      if not report_rows then return end
      if not report_rows[row] then return ui.notify("Select a report entry to jump to its comment") end
      return review_action(report_rows[row])
    end
    local id = row_ids[row]
    if not id then return ui.notify("No run selected") end
    detail = runs.record(runs.directory(ctx, id))
    if not detail then return ui.notify("Run unavailable in this checkout") end
    list_view = { view = vim.fn.winsaveview(), preview = row_ids[row - 1] == id }
    if runs.is_active(detail) then
      open_output(false)
    else
      show_report()
    end
  end, "Jump to comment")
  map("c", function() review_action() end, "Choose run comment")
  map("gR", function() review_action(nil, true) end, "Prepare retry for failed, stopped or interrupted run")
  map("s", function()
    local id = detail and detail.id or row_ids[api.nvim_win_get_cursor(win)[1]]
    if not id then return end
    local run, err = runs.record(runs.directory(ctx, id))
    if not run then return ui.notify(err, vim.log.levels.WARN) end
    if run.status ~= "running" then return ui.notify(("Run #%d is %s"):format(id, run.status)) end
    if not run.can_stop then return ui.notify("This run was launched before Stop was available") end
    ui.prompt_confirm(("Stop %s #%d?"):format(run.agent, id), function(confirmed)
      if not confirmed then return end
      local ok, why = runs.stop(ctx, id)
      if not ok then ui.notify(why, vim.log.levels.WARN) end
      if not api.nvim_win_is_valid(win) then return end
      if detail then
        render_detail()
      else
        render_list(id)
      end
    end)
  end, "Stop running agent if supported")
  map("t", function()
    if not detail then return end
    if runs.is_active(detail) then return ui.notify("Report available when the run ends") end
    if report_rows then
      open_output(false)
    else
      show_report()
    end
  end, "Switch report and transcript after run ends")
  map("r", function()
    if detail then open_output(not raw) end
  end, "Toggle raw and formatted output")
  local function checkout(incremental)
    local run = selected_run()
    local hints = run and reported(run) or {}
    leave_for_diff()
    require("locoreview.pr_view").working_tree(incremental, hints)
  end
  map("D", function() checkout(false) end, "Full working tree diff")
  map("S", function() checkout(true) end, "Working tree since last review")
  local function reconcile()
    if not standalone then return end
    local registry, err = runs.registry(ctx)
    if registry and runs.has_interrupted_run(registry.runs) then
      registry, err = runs.reconcile(ctx)
    end
    if not registry then ui.notify(err, vim.log.levels.WARN) end
  end
  map("R", function()
    reconcile()
    if not detail then
      registry_text = nil
      return render_list()
    end
    local record = runs.record(runs.directory(ctx, detail.id))
    if not record then return ui.notify("Run unavailable in this checkout") end
    detail = record
    if report_rows then
      local view = vim.fn.winsaveview()
      show_report()
      vim.fn.winrestview(view)
    else
      render_detail()
    end
  end, "Refresh")
  reconcile()
  render_list(selected_id)
  if selected_id then
    detail = runs.record(runs.directory(ctx, selected_id))
    if detail then
      if transcript_open or runs.is_active(detail) then
        open_output(false)
      else
        show_report()
      end
    end
  end
  local timer = vim.fn.timer_start(750, function()
    if not api.nvim_win_is_valid(win) or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage() then return end
    reconcile()
    if detail then
      render_detail()
    else
      render_list()
    end
  end, { ["repeat"] = -1 })
  local group = api.nvim_create_augroup("locoreview_runs_" .. win, {})
  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = buf,
    callback = function()
      if not detail and api.nvim_win_is_valid(win) then api.nvim_win_set_config(win, layout()) end
    end,
  })
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = group,
    callback = function()
      if api.nvim_win_is_valid(win) and api.nvim_win_is_valid(owner) then api.nvim_win_set_config(win, layout()) end
    end,
  })
  local function cleanup()
    if not timer then return end
    vim.fn.timer_stop(timer)
    timer = nil
    api.nvim_del_augroup_by_id(group)
  end
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = { tostring(owner), tostring(win) },
    callback = function(event)
      -- Closing the popup inside WinClosed can suppress its BufWipeout event.
      cleanup()
      if tonumber(event.match) == owner then close() end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, once = true, callback = cleanup })
  return win
end

return M
