local M = {}

-- Virtual lines ignore 'wrap'. Measure terminal cells so borders also align
-- for wide characters, and expand tabs before computing the padding.
function M.append(lines, item, width, assignment)
  local inner = math.max(2, math.min(76, width - 6))
  local function row(text, group)
    table.insert(lines, { { "  │ ", "Comment" }, { text, group },
      { string.rep(" ", math.max(0, inner - vim.fn.strdisplaywidth(text))) .. " │", "Comment" } })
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
  table.insert(lines, { { "  ╰" .. string.rep("─", inner + 2) .. "╯", "Comment" } })
end

return M
