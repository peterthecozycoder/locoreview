local M = {}
local panel = require("locoreview.panel")
local replies = require("locoreview.replies")
local intents = require("locoreview.types").INTENTS
local statuses = require("locoreview.ui").statuses

-- Virtual lines ignore 'wrap'. Measure terminal cells so borders also align
-- for wide characters, and expand tabs before computing the padding.
function M.append(lines, item, width, assignment, compact, saved, expanded)
  local labels = item.intent and " · " .. intents[item.intent] or ""
  if saved then labels = labels .. " · ✓ Saved" end
  local badge = " " .. item.severity:upper() .. " "
  local badge_group = "LocoReview" .. item.severity:gsub("^%l", string.upper)
  if compact then
    local reply = replies.latest(item)
    local outcome = reply and (" · " .. replies.label(reply)) or ""
    local summary = item.status == "fixed" and item.issue
      or item.feedback and not item.assigned_to and replies.feedback(item).text
      or reply and reply.summary
      or item.issue
    local prefix = "  ▸ " .. item.id .. "  "
    local status = item.status ~= "open" and " · " .. statuses[item.status] or ""
    local meta = (status .. labels .. outcome .. (assignment or "")):gsub("^ · ", "  ")
    local text = meta .. "  " .. summary:gsub("%s+", " ")
    table.insert(lines, {
      { prefix, "LocoReviewSubtle" },
      { badge, badge_group },
      { panel.clip(text, width - vim.fn.strdisplaywidth(prefix) - #badge), "LocoReviewCard" },
    })
    return
  end
  local inner = math.max(2, math.min(76, width - 6))
  local function row(text, group, priority)
    local padding = inner - vim.fn.strdisplaywidth(text) - (priority and #priority or 0)
    table.insert(lines, {
      { "  ", "Normal" },
      { "│ ", "LocoReviewFocus" },
      { text, group },
      { string.rep(" ", math.max(0, padding)), "LocoReviewCard" },
      { priority or "", badge_group },
      { " │", "LocoReviewFocus" },
    })
  end
  local function body(text, group)
    panel.wrap(text, inner, function(line) row(line, group) end)
  end
  local function border(left, right)
    table.insert(lines, {
      { "  ", "Normal" },
      { left .. string.rep("─", inner + 2) .. right, "LocoReviewFocus" },
    })
  end
  border("╭", "╮")
  local header = statuses[item.status] .. " · " .. item.id .. labels .. (assignment or "")
  if vim.fn.strdisplaywidth(header) + #badge < inner then
    row(header, "LocoReviewLabel", badge)
  else
    body(header .. " · " .. item.severity, "LocoReviewLabel")
  end
  body(item.issue, "LocoReviewCard")
  if item.requested_change and item.requested_change ~= "" then
    body("Suggested change", "LocoReviewLabel")
    body(item.requested_change, "LocoReviewCard")
  end
  local latest = replies.latest(item)
  if latest and latest.locations or expanded and item.anchor then
    row("", "LocoReviewMuted")
    body(("Original · %s:%d"):format(item.file, item.line), "LocoReviewMuted")
    if item.anchor then body(table.concat(item.anchor.selected, "\n"), "LocoReviewMuted") end
  end
  local history = replies.conversation(item)
  local last_note = replies.feedback(item)
  local show_note = last_note and (not item.assigned_to or not latest or last_note.after == latest.uid)
  local earlier = #history - (latest and 1 or 0) - (show_note and 1 or 0)
  if earlier > 0 then
    body(
      expanded and "▾ Hide earlier replies  Enter"
        or ("▸ %d earlier %s  Enter"):format(earlier, earlier == 1 and "reply" or "replies"),
      "LocoReviewMuted"
    )
  end
  for _, message in ipairs(history) do
    if expanded or message == latest or (show_note and message == last_note) then
      row("", "LocoReviewMuted")
      if message.text then
        body("You", "LocoReviewLabel")
        body(message.text, "LocoReviewCard")
      else
        for i, line in ipairs(replies.lines(message)) do
          body(line, i == 1 and "LocoReviewLabel" or "LocoReviewCard")
        end
      end
    end
  end
  if item.status == "open" then body("r Reply    f Resolve", "LocoReviewMuted") end
  border("╰", "╯")
end

return M
