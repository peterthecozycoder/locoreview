local M = {}
local replies = require("locoreview.replies")

-- Virtual lines ignore 'wrap'. Measure terminal cells so borders also align
-- for wide characters, and expand tabs before computing the padding.
function M.append(lines, item, width, assignment, compact)
  if compact then
    local reply = replies.latest(item)
    local outcome = reply and (" · " .. replies.label(reply)) or ""
    local summary = reply and reply.summary or item.issue
    local text = ("  ▸ %s · %s · %s%s%s · %s"):format(
      item.id,
      item.status,
      item.severity,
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
  local function row(text, group)
    table.insert(lines, {
      { "  │ ", "Comment" },
      { text, group },
      { string.rep(" ", math.max(0, inner - vim.fn.strdisplaywidth(text))) .. " │", "Comment" },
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
  table.insert(lines, { { "  ╭" .. string.rep("─", inner + 2) .. "╮", "Comment" } })
  body(item.id .. " · " .. item.status .. " · " .. item.severity .. (assignment or ""), "DiagnosticInfo")
  if item.status == "open" or item.status == "blocked" then
    body(item.issue, "Normal")
    if item.requested_change ~= "" then body("Requested change: " .. item.requested_change, "Normal") end
  end
  if item.replies then
    local count = #item.replies
    row("", "Comment")
    if item.replies[count].locations then
      body(("Original · %s:%d"):format(item.file, item.line), "Comment")
      if item.anchor then body(table.concat(item.anchor.selected, "\n"), "Comment") end
      row("", "Comment")
    end
    for i, line in ipairs(replies.lines(item.replies[count])) do
      body(line, i == 1 and "DiagnosticInfo" or "Normal")
    end
    local earlier = count > 1 and (" · K Earlier attempts (%d)"):format(count - 1) or ""
    local hint = item.replies[count].outcome and "T Transcript" or "T Open transcript"
    if item.replies[count].locations then body("gl Fix locations · gA Compare attempts", "DiagnosticInfo") end
    body(hint .. earlier, "Comment")
    local action = item.status == "open" and "f Resolve · H Send back · " or ""
    body(action .. "D Checkout diff · A Run", "DiagnosticInfo")
  end
  table.insert(lines, { { "  ╰" .. string.rep("─", inner + 2) .. "╯", "Comment" } })
end

return M
