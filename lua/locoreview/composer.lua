local M = {}
local api = vim.api
local ui = require("locoreview.ui")
local util = require("locoreview.util")
local panel = require("locoreview.panel")
local intents = require("locoreview.types").INTENTS
local next_intent = { [""] = "bug", bug = "question", question = "suggestion", suggestion = "nit", nit = "" }
local next_priority = { low = "medium", medium = "high", high = "low" }

local function scratch()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  return buf
end

local function comment_text(item)
  if item.requested_change and item.requested_change ~= "" then return item.issue .. "\n\n" .. item.requested_change end
  return item.issue or ""
end

local function diagnostic_choices(diagnostics, fixes)
  local choices = {}
  for _, d in ipairs(diagnostics) do
    local source = d.source or ""
    local code = d.code and tostring(d.code) or ""
    local label = source ~= "" and source .. " " or ""
    if code ~= "" then label = label .. "[" .. code .. "] " end
    local text = label .. d.message
    table.insert(choices, {
      name = ("%d:%d  %s"):format(d.lnum + 1, d.col + 1, text:gsub("%s+", " ")),
      issue = text,
      requested_change = fixes[source .. ":" .. code],
    })
  end
  return choices
end

local function field(text)
  local buf = scratch()
  vim.b[buf].completion = false -- Keep blink.cmp from covering the completion menu.
  vim.bo[buf].filetype = "markdown"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text or "", "\n", { plain = true }))
  return { buf = buf }
end

local function value(input) return util.trim(table.concat(api.nvim_buf_get_lines(input.buf, 0, -1, false), "\n")) end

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
  local initial = comment_text(item)
  local issue = field(initial)
  local severity = item.severity or "medium"
  local priority_key = "p"
  local intent = item.intent or ""
  local config = require("locoreview.config").get()
  local templates = config.comment_templates
  local diagnostics = item.diagnostics or {}
  local range = tostring(item.line)
  if item.end_line and item.end_line > item.line then range = range .. "–" .. item.end_line end
  local location = item.file .. ":" .. range .. (item.line_ref == "old" and " (removed)" or "")
  local selected = item.anchor and item.anchor.selected or {}
  local frame
  local function close()
    if not frame then return end
    if issue.dismiss then issue.dismiss() end
    api.nvim_del_augroup_by_id(group)
    vim.cmd("stopinsert")
    if api.nvim_win_is_valid(owner) then api.nvim_set_current_win(owner) end
    for _, win in ipairs({ issue.win, frame }) do
      if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    end
    frame = nil
  end

  local last_layout
  local function layout()
    if frame and (not api.nvim_win_is_valid(frame) or not api.nvim_win_is_valid(issue.win)) then return end
    local width = math.max(6, math.min(#diagnostics > 0 and 90 or 84, vim.o.columns - 4))
    local limit = math.max(5, vim.o.lines - 6)
    local preview = math.min(#selected, 3, math.max(0, limit - 5))
    local height = api.nvim_buf_line_count(issue.buf)
    if issue.win then
      if api.nvim_win_get_width(issue.win) ~= width - 4 then api.nvim_win_set_width(issue.win, width - 4) end
      height = api.nvim_win_text_height(issue.win, {}).all
    end
    height = math.min(limit - 2 - preview, math.max(3, height))
    local total = 2 + height + preview
    local row, col = math.floor((vim.o.lines - total) / 2) - 1, math.floor((vim.o.columns - width) / 2) - 1
    local dimensions = { width, row, col, height, preview, severity, intent, priority_key }
    if vim.deep_equal(dimensions, last_layout) then return end
    last_layout = dimensions
    local title = item.id and "Edit " .. item.id or "New comment"
    local hints = { "Ctrl-S Save", "Ctrl-C Discard" }
    local function add(label)
      if api.nvim_strwidth(table.concat(hints, " · ") .. " · " .. label) + 2 <= width then
        table.insert(hints, #hints, label)
      end
    end
    add("Tab Switch")
    add(priority_key .. " Priority")
    if #diagnostics > 0 then add("/ Diagnostic") end
    if #templates > 0 then add("@ Template") end
    if width < 30 then table.remove(hints) end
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
    local intent_label = intents[intent] or "Comment"
    lines[1] = panel.pad("  " .. intent_label, width - #priority - 2) .. priority .. "  "
    local code = {}
    for i = 1, preview do
      code[i] = selected[i]
      lines[i + 1] = " " .. selected[i]
    end
    local first = preview + 2
    lines[first] = "  Comment"
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    panel.clear(buf)
    panel.line(buf, 1, "LocoReviewFile")
    panel.span(buf, 1, 2, 2 + #intent_label, "LocoReviewAction")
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
    local opts = {
      relative = "editor",
      row = row + first + 1,
      col = col + 3,
      width = width - 4,
      height = height,
      style = "minimal",
      zindex = 52,
      border = "none",
    }
    if issue.win then
      api.nvim_win_set_config(issue.win, opts)
    else
      issue.win = api.nvim_open_win(issue.buf, false, opts)
      vim.wo[issue.win].wrap = true
      vim.wo[issue.win].linebreak = true
    end
  end

  local function submit()
    local fields = { issue = value(issue), severity = severity }
    if item.requested_change and item.requested_change ~= "" then
      if fields.issue == initial then
        fields.issue = item.issue
      else
        fields.requested_change = ""
      end
    end
    if intent ~= "" or item.intent then fields.intent = intent end
    if fields.issue == "" then
      api.nvim_set_current_win(issue.win)
      return ui.notify("Write a comment before saving", vim.log.levels.WARN)
    end
    if on_submit(fields) then close() end
  end
  local function apply_template(t, active, start)
    replace_query(active, start, comment_text(t))
    if intent == "" and t.intent then intent = t.intent end
    layout()
  end

  layout()
  api.nvim_set_current_win(issue.win)
  layout()
  api.nvim_create_autocmd("VimResized", { group = group, callback = layout })
  api.nvim_create_autocmd({ "InsertEnter", "InsertLeave" }, {
    group = group,
    buffer = issue.buf,
    callback = function(event)
      priority_key = event.event == "InsertEnter" and "Ctrl-P" or "p"
      layout()
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = { tostring(frame), tostring(issue.win) },
    callback = function() vim.schedule(close) end,
  })
  local function map(key, action, desc, mode)
    vim.keymap.set(mode or { "n", "i" }, key, action, { buffer = issue.buf, silent = true, desc = desc })
  end
  map("<C-s>", submit, "Save comment")
  map("<Tab>", function()
    intent = next_intent[intent]
    layout()
  end, "Switch comment type")
  local function cycle_priority()
    severity = next_priority[severity]
    layout()
  end
  map("p", cycle_priority, "Cycle priority", "n")
  map("<C-p>", cycle_priority, "Cycle priority", "i")
  map("<C-c>", close, "Discard draft")
  map("q", close, "Discard draft", "n")
  local sources = {}
  if #templates > 0 then sources["@"] = { title = "Templates", items = templates, accept = apply_template } end
  if #diagnostics > 0 then
    local choices = diagnostic_choices(diagnostics, config.diagnostic_fixes)
    local preview = #choices == 1 and choices[1].name or ("Choose from %d diagnostics"):format(#choices)
    sources["/"] = {
      title = "Diagnostics",
      width = 72,
      items = { { name = "/diagnostic", preview = preview, choices = choices } },
      accept = apply_template,
    }
  end
  if next(sources) then issue.dismiss = require("locoreview.completion").attach(issue, sources, group) end
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { group = group, buffer = issue.buf, callback = layout })
  vim.cmd("startinsert")
  return issue.buf, issue.win, frame
end

return M
