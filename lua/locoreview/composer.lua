local M = {}
local api = vim.api
local ui = require("locoreview.ui")
local util = require("locoreview.util")
local panel = require("locoreview.panel")
local intents = require("locoreview.types").INTENTS
local intent_choices = {}
for _, value in ipairs({ "bug", "question", "suggestion", "nit", "" }) do
  table.insert(intent_choices, { name = intents[value] or "Comment", value = value })
end
local next_priority = { low = "medium", medium = "high", high = "low" }
local next_status = { open = "fixed", fixed = "blocked", blocked = "wontfix", wontfix = "open" }

local function scratch()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  return buf
end

-- Keep the two Markdown fields independent so ordinary edits and undo never
-- consume a separator or move text into the other field.
local function field(text)
  local buf = scratch()
  vim.b[buf].completion = false -- Keep blink.cmp from covering the / and @ menus.
  vim.bo[buf].filetype = "markdown"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text or "", "\n", { plain = true }))
  return { buf = buf }
end

local function value(input) return util.trim(table.concat(api.nvim_buf_get_lines(input.buf, 0, -1, false), "\n")) end

local function append(input, text)
  if not text or text == "" then return end
  local lines = vim.split(text, "\n", { plain = true })
  local empty = value(input) == ""
  if not empty then table.insert(lines, 1, "") end
  api.nvim_buf_set_lines(input.buf, empty and 0 or -1, -1, false, lines)
end

local function replace_query(input, start, text)
  local row, col = unpack(api.nvim_win_get_cursor(input.win))
  local lines = vim.split(text or "", "\n", { plain = true })
  api.nvim_buf_set_text(input.buf, row - 1, start, row - 1, col, lines)
  local last = (#lines == 1 and start or 0) + #lines[#lines]
  api.nvim_win_set_cursor(input.win, { row + #lines - 1, last })
end

function M.open(item, on_submit)
  local owner = api.nvim_get_current_win()
  local buf = scratch()
  local group = api.nvim_create_augroup("locoreview_editor_" .. buf, {})
  panel.setup(group)
  local issue, change = field(item.issue), field(item.requested_change)
  local severity = item.severity or "medium"
  local status = item.id and item.status or nil
  local intent = item.intent or ""
  local templates = require("locoreview.config").get().comment_templates
  local range = tostring(item.line)
  if item.end_line and item.end_line > item.line then range = range .. "–" .. item.end_line end
  local location = item.file .. ":" .. range .. (item.line_ref == "old" and " (removed)" or "")
  local selected = item.anchor and item.anchor.selected or {}
  local frame
  local function close()
    if not frame then return end
    for _, input in ipairs({ issue, change }) do
      if input.dismiss then input.dismiss() end
    end
    api.nvim_del_augroup_by_id(group)
    vim.cmd("stopinsert")
    if api.nvim_win_is_valid(owner) then api.nvim_set_current_win(owner) end
    for _, win in ipairs({ issue.win, change.win, frame }) do
      if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    end
    frame = nil
  end

  local last_layout
  local function layout()
    if
      frame
      and (
        not api.nvim_win_is_valid(frame)
        or not api.nvim_win_is_valid(issue.win)
        or not api.nvim_win_is_valid(change.win)
      )
    then
      return
    end
    local width = math.max(6, math.min(84, vim.o.columns - 4))
    local limit = math.max(5, vim.o.lines - 6)
    local preview = math.min(#selected, 3, math.max(0, limit - 9))
    local space = limit - 3 - preview
    local function height(input)
      if not input.win then return math.max(2, api.nvim_buf_line_count(input.buf)) end
      if api.nvim_win_get_width(input.win) ~= width - 4 then api.nvim_win_set_width(input.win, width - 4) end
      return math.max(2, api.nvim_win_text_height(input.win, {}).all)
    end
    local a, b = height(issue), height(change)
    a = math.min(a, math.max(math.floor(space / 2), space - b))
    b = math.min(b, space - a)
    local total = 3 + a + b + preview
    local row, col = math.floor((vim.o.lines - total) / 2) - 1, math.floor((vim.o.columns - width) / 2) - 1
    local dimensions = { width, row, col, a, b, preview, severity, intent, status }
    if vim.deep_equal(dimensions, last_layout) then return end
    last_layout = dimensions
    local title = item.id and "Edit " .. item.id or "New comment"
    local hints = { "Ctrl-S Save" }
    if width >= 60 then table.insert(hints, "Tab Next field") end
    if #templates > 0 and width >= 73 then table.insert(hints, "@ Template") end
    if width >= 44 then table.insert(hints, "Ctrl-C Discard") end
    table.insert(hints, "Esc ? Help")
    local cfg = {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      focusable = false,
      width = width,
      height = total,
      row = row,
      col = col,
      zindex = 51,
      title = {
        { " " .. title .. " ", "LocoReviewAction" },
        { " " .. panel.tail(location, width - #title - 6) .. " ", "LocoReviewSubtle" },
      },
      footer = panel.footer(hints),
      footer_pos = "center",
    }
    if not frame then
      frame = api.nvim_open_win(buf, false, cfg)
      panel.focus(frame, true)
      vim.wo[frame].wrap = false
    else
      api.nvim_win_set_config(frame, cfg)
    end
    local lines = {}
    for i = 1, total do
      lines[i] = ""
    end
    local priority = " " .. severity:upper() .. " "
    local full = width >= 80 or not status and width >= 58
    local intent_label = intents[intent] or "Comment"
    local meta = "  " .. intent_label .. (full and "  / Type" or width >= 44 and "  /" or "")
    if status then
      meta = meta .. "    " .. ui.statuses[status] .. (full and "  Ctrl-T Status" or width >= 44 and "  ^T" or "")
    end
    local suffix = (full and "Ctrl-G Priority " or width >= 44 and "^G " or "") .. priority .. "  "
    lines[1] = panel.pad(meta, width - #suffix) .. suffix
    local code = {}
    for i = 1, preview do
      code[i] = selected[i]
      lines[i + 1] = " " .. selected[i]
    end
    local first, second = preview + 2, preview + 3 + a
    lines[first], lines[second] = "  Comment", "  Suggested change  ·  optional"
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    panel.clear(buf)
    panel.line(buf, 1, "LocoReviewFile")
    panel.span(buf, 1, 2, 2 + #intent_label, "LocoReviewAction")
    local slash = lines[1]:find("/", 1, true)
    if slash then panel.span(buf, 1, slash - 1, slash + (full and #" Type" or 0), "LocoReviewSubtle") end
    for start, stop in lines[1]:gmatch("()Ctrl%-%u %a+()") do
      panel.span(buf, 1, start - 1, stop - 1, "LocoReviewSubtle")
    end
    panel.span(buf, 1, #lines[1] - #priority - 2, #lines[1] - 2, "LocoReview" .. severity:gsub("^%l", string.upper))
    for i = 1, preview do
      local number = "  " .. (item.line + i - 1) .. " │"
      if i == preview and preview < #selected then number = number .. " ⋯" end
      api.nvim_buf_set_extmark(
        buf,
        panel.ns,
        i,
        0,
        { virt_text = { { number, "LocoReviewSubtle" } }, virt_text_pos = "inline" }
      )
    end
    require("locoreview.diff_style").excerpt(buf, panel.ns, item.file, code)
    panel.line(buf, first, "LocoReviewHunk")
    panel.line(buf, second, "LocoReviewHunk")
    panel.span(buf, second, #"  Suggested change", #lines[second], "LocoReviewSubtle")
    local function place(input, label, size)
      local opts = {
        relative = "editor",
        row = row + label + 1,
        col = col + 3,
        width = width - 4,
        height = size,
        style = "minimal",
        zindex = 52,
        border = "none",
      }
      if input.win then
        api.nvim_win_set_config(input.win, opts)
      else
        input.win = api.nvim_open_win(input.buf, false, opts)
        vim.wo[input.win].wrap = true
        vim.wo[input.win].linebreak = true
      end
    end
    place(issue, first, a)
    place(change, second, b)
  end

  local function submit()
    local fields = { issue = value(issue), requested_change = value(change), severity = severity, status = status }
    if intent ~= "" or item.intent then fields.intent = intent end
    if fields.issue == "" then
      api.nvim_set_current_win(issue.win)
      return ui.notify("Write a comment before saving", vim.log.levels.WARN)
    end
    if on_submit(fields) then close() end
  end
  local function apply_template(t, active, start)
    local function fill(input, text)
      if input ~= active then return append(input, text) end
      replace_query(input, start, text)
    end
    fill(issue, t.issue)
    fill(change, t.requested_change)
    if intent == "" and t.intent then intent = t.intent end
    layout()
  end
  local function template()
    local current = api.nvim_get_current_win()
    local insert = vim.fn.mode() == "i"
    vim.ui.select(templates, {
      prompt = "Insert comment template",
      format_item = function(t) return t.name .. "  ·  " .. t.issue:match("^[^\n]*") end,
    }, function(t)
      if not frame or not api.nvim_win_is_valid(current) then return end
      if t then apply_template(t) end
      api.nvim_set_current_win(current)
      if insert then vim.cmd("startinsert") end
    end)
  end

  local function apply_intent(choice, input, start)
    replace_query(input, start)
    intent = choice.value
    layout()
  end
  local sources = { ["/"] = { title = "Type", items = intent_choices, accept = apply_intent } }
  if #templates > 0 then sources["@"] = { title = "Templates", items = templates, accept = apply_template } end

  layout()
  api.nvim_set_current_win(issue.win)
  layout()
  api.nvim_create_autocmd("VimResized", { group = group, callback = layout })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = { tostring(frame), tostring(issue.win), tostring(change.win) },
    callback = function() vim.schedule(close) end,
  })
  for _, input in ipairs({ issue, change }) do
    local other = input == issue and change or issue
    local function switch() api.nvim_set_current_win(other.win) end
    local rows = { { "Both modes" } }
    local map = require("locoreview.help").attach(input.win, "Comment editor", rows, frame)
    local both = { "n", "i" }
    map("<C-s>", submit, "Save and close", both)
    map("<Tab>", switch, "Next field", both)
    map("<S-Tab>", switch, "Previous field", both)
    if #templates > 0 then map("<C-p>", template, "Insert template", both) end
    map("<C-g>", function()
      severity = next_priority[severity]
      layout()
    end, "Cycle priority", both)
    if status then
      map("<C-t>", function()
        status = next_status[status]
        layout()
      end, "Cycle status", both)
    end
    map("<C-c>", close, "Discard draft", both)
    table.insert(rows, { "Insert mode" })
    table.insert(rows, { "/", "Set comment type" })
    if sources["@"] then table.insert(rows, { "@", "Find template" }) end
    input.dismiss = require("locoreview.completion").attach(input, sources, group)
    table.insert(rows, { "Esc", "Normal mode" })
    table.insert(rows, { "? / q", "Type ? or q" })
    table.insert(rows, { "Normal mode" })
    map("q", close, "Discard draft")
    table.insert(rows, { "?", "Show help" })
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { group = group, buffer = input.buf, callback = layout })
  end
  vim.cmd("startinsert")
  return issue.buf, issue.win, frame
end

return M
