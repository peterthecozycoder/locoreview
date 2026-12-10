local M = {}
local api, uv = vim.api, vim.uv
local fs = require("locoreview.fs")
local runs = require("locoreview.runs")

local function duration(run)
  local seconds = math.max(0, (run.ended or os.time()) - run.started)
  if seconds < 60 then return seconds .. "s" end
  return ("%dm %02ds"):format(math.floor(seconds / 60), seconds % 60)
end

local function read_log(path, offset, limit)
  local fd = uv.fs_open(path, "r", 0)
  if not fd then return "" end
  local size = uv.fs_fstat(fd).size
  offset = offset or math.max(0, size - limit)
  local data = uv.fs_read(fd, math.min(limit, math.max(size - offset, 0)), offset)
  uv.fs_close(fd)
  return data or ""
end

local function clean(text)
  return (text:gsub("\27%[[%d;?]*[ -/]*[@-~]", ""):gsub("\r\n", "\n"):gsub("\r", "\n"))
end

function M.open(owner, ctx)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local win, detail, offset, row_ids, registry_text
  local has_active = false
  local records, previews = {}, {}
  local function layout()
    local width = api.nvim_win_get_width(owner)
    local height = api.nvim_win_get_height(owner) - vim.fn.getwininfo(owner)[1].winbar
    local w, h = math.max(1, math.min(100, width - 4)), math.max(1, math.min(26, height - 4))
    local title = " Agent runs "
    if detail then
      title = (" %s #%d · %s · %s "):format(detail.agent, detail.id, detail.status, detail.detail or duration(detail))
    end
    return { relative = "win", win = owner, width = w, height = h, style = "minimal", border = "rounded",
      row = math.max(0, math.floor((height - h) / 2) - 1), col = math.max(0, math.floor((width - w) / 2) - 1),
      title = title, title_pos = "center", footer = detail and " q back " or " Enter open · q close ", footer_pos = "right" }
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
    if registry ~= registry_text then
      records, previews = runs.history(ctx), {}
      has_active = records[1] and records[1].status == "running"
      registry_text = registry
    elseif not has_active and not selected then
      return
    end
    local current = api.nvim_win_get_cursor(win)[1]
    selected = selected or (row_ids and row_ids[current])
    local lines, target = {}, 1
    row_ids = {}
    for _, run in ipairs(records) do
      local ids = {}
      for _, c in ipairs(run.comments) do table.insert(ids, c.id) end
      table.insert(lines, ("#%-4d %-12s %-9s %7s  %s"):format(
        run.id, run.agent, run.status, duration(run), table.concat(ids, ", ")))
      row_ids[#lines] = run.id
      if run.id == selected then target = #lines end
      if not previews[run.id] or run.status == "running" then
        local log = clean(read_log(runs.directory(ctx, run.id) .. "/output.log", nil, 4096))
        previews[run.id] = log:match("([^\n]+)\n*$") or run.detail or ""
      end
      if previews[run.id] ~= "" then
        table.insert(lines, "      " .. previews[run.id])
        row_ids[#lines] = run.id
        if run.id == selected and current == #lines then target = #lines end
      end
    end
    if #lines == 0 then lines = { "No agent runs in this checkout yet." } end
    set_lines(0, lines)
    api.nvim_win_set_cursor(win, { target, 0 })
  end
  local function render_detail()
    local dir = runs.directory(ctx, detail.id)
    detail = runs.record(dir) or detail
    local data = read_log(dir .. "/output.log", offset, 256 * 1024)
    if data ~= "" then
      local last = api.nvim_buf_line_count(buf)
      local follow = api.nvim_win_get_cursor(win)[1] == last
      local partial = api.nvim_buf_get_lines(buf, last - 1, last, false)[1]
      set_lines(last - 1, vim.split(partial .. clean(data), "\n", { plain = true }))
      offset = offset + #data
      if follow then api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 }) end
    end
    api.nvim_win_set_config(win, layout())
  end
  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  local function back()
    if not detail then return close() end
    local selected = detail.id
    detail = nil
    vim.wo[win].wrap = false
    api.nvim_win_set_config(win, layout())
    render_list(selected)
  end
  local opts = { buffer = buf, silent = true, nowait = true }
  for _, key in ipairs({ "q", "<Esc>" }) do vim.keymap.set("n", key, back, opts) end
  vim.keymap.set("n", "<CR>", function()
    if detail then return end
    local id = row_ids[api.nvim_win_get_cursor(win)[1]]
    if not id then return end
    local dir = runs.directory(ctx, id)
    detail = runs.record(dir)
    if not detail then return end
    offset = 0
    vim.wo[win].wrap = true
    local lines = { "Started " .. os.date("%Y-%m-%d %H:%M:%S %Z", detail.started), "", "Handoff", "" }
    vim.list_extend(lines, vim.split(fs.read(dir .. "/prompt.md") or "", "\n", { plain = true }))
    vim.list_extend(lines, { "", "Output", "" })
    set_lines(0, lines)
    api.nvim_win_set_cursor(win, { #lines, 0 })
    render_detail()
  end, opts)
  render_list()
  local timer = vim.fn.timer_start(750, function()
    if not api.nvim_win_is_valid(win) or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage() then return end
    if detail then render_detail() else render_list() end
  end, { ["repeat"] = -1 })
  local group = api.nvim_create_augroup("locoreview_runs_" .. win, {})
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, { group = group, callback = function()
    if api.nvim_win_is_valid(win) and api.nvim_win_is_valid(owner) then api.nvim_win_set_config(win, layout()) end
  end })
  api.nvim_create_autocmd("WinClosed", { group = group, pattern = tostring(owner), callback = close })
  api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, once = true, callback = function()
    vim.fn.timer_stop(timer)
    api.nvim_del_augroup_by_id(group)
  end })
  return win
end

return M
