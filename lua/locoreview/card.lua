local M = {}
local replies = require("locoreview.replies")
local intents = require("locoreview.types").INTENTS
local statuses = require("locoreview.ui").statuses

-- Virtual lines ignore 'wrap'. Measure terminal cells so borders also align
-- for wide characters, and expand tabs before computing the padding.
function M.append(lines, item, width, assignment, compact, saved)
  local labels = item.intent and " · " .. intents[item.intent] or ""
  if saved then labels = labels .. " · ✓ Saved" end
  if compact then
    local reply = replies.latest(item)
    local outcome = reply and (" · " .. replies.label(reply)) or ""
    local summary = reply and reply.summary or item.issue
    local text = ("  ▸ %s · %s · %s%s%s · %s"):format(
      item.id,
      statuses[item.status],
      item.severity .. labels,
      outcome,
      assignment or "",
      summary:gsub("%s+", " ")
    )
    if vim.fn.strdisplaywidth(text) > width then
      local parts, cells = {}, 1
      for _, char in ipairs(vim.fn.split(text, "\\zs")) do
        cells = cells + vim.fn.strdisplaywidth(char)
        if cells > width then break end
        table.insert(parts, char)
      end
      text = table.concat(parts) .. "…"
    end
    table.insert(lines, { { text, "DiagnosticInfo" } })
    return
  end
  local inner = math.max(2, math.min(76, width - 6))
  local badge_group = "LocoReview" .. item.severity:gsub("^%l", string.upper)
  local function row(text, group, badge)
    local padding = inner - vim.fn.strdisplaywidth(text) - (badge and #badge or 0)
    table.insert(lines, {
      { "  ", "Normal" },
      { "│ ", "LocoReviewBorder" },
      { text, group },
      { string.rep(" ", math.max(0, padding)), "LocoReviewCard" },
      { badge or "", badge_group },
      { " │", "LocoReviewBorder" },
    })
  end
  local function body(text, group)
    for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
      line = line:gsub("\t", "    ")
      if vim.fn.strdisplaywidth(line) <= inner then
        row(line, group)
      else
        local part, cells = "", 0
        for _, char in ipairs(vim.fn.split(line, "\\zs")) do
          local size = vim.fn.strdisplaywidth(char)
          if cells + size > inner then
            row(part, group)
            part, cells = "", 0
          end
          part, cells = part .. char, cells + size
        end
        row(part, group)
      end
    end
  end
  local function border(left, right)
    table.insert(lines, {
      { "  ", "Normal" },
      { left .. string.rep("─", inner + 2) .. right, saved and "LocoReviewFocus" or "LocoReviewBorder" },
    })
  end
  border("╭", "╮")
  local header = statuses[item.status] .. " · " .. item.id .. labels .. (assignment or "")
  local badge = " " .. item.severity:upper() .. " "
  if vim.fn.strdisplaywidth(header) + #badge < inner then
    row(header, "LocoReviewLabel", badge)
  else
    body(header .. " · " .. item.severity, "LocoReviewLabel")
  end
  if item.status == "open" or item.status == "blocked" or item.status == "fixed" then
    body(item.issue, "LocoReviewCard")
    if item.requested_change ~= "" then
      body("Suggested change", "LocoReviewLabel")
      body(item.requested_change, "LocoReviewCard")
    end
  end
  if item.replies then
    local count = #item.replies
    row("", "LocoReviewMuted")
    if item.replies[count].locations then
      body(("Original · %s:%d"):format(item.file, item.line), "LocoReviewMuted")
      if item.anchor then body(table.concat(item.anchor.selected, "\n"), "LocoReviewMuted") end
      row("", "LocoReviewMuted")
    end
    for i, line in ipairs(replies.lines(item.replies[count])) do
      body(line, i == 1 and "LocoReviewLabel" or "LocoReviewCard")
    end
    body("K Thread and actions    P Run changes", "LocoReviewLabel")
    if item.status == "open" then body("K then H to request changes", "LocoReviewMuted") end
  end
  border("╰", "╯")
end

return M
