-- Build the diff and its navigation index without accessing editor state.
local diff_context = require("locoreview.diff_context")
local M = {}

function M.next_row(rows, current, direction)
  local start = direction > 0 and 1 or #rows
  for offset = 0, #rows - 1 do
    local row = rows[start + direction * offset]
    if (row - current) * direction > 0 then return row, false end
  end
  return rows[start], #rows > 1
end

M.labels = { unreviewed = "○ Unreviewed", reviewed = "✓ Reviewed", changed = "↻ Changed since review" }
M.colors = { reviewed = "DiagnosticOk", changed = "DiagnosticWarn", unreviewed = "LocoReviewSubtle" }
local kinds = {
  untracked = { "  ◆ Untracked", "DiagnosticOk" },
  added = { "  ◆ New", "DiagnosticOk" },
  deleted = { "  ✕ Deleted", "DiagnosticError" },
  renamed = { "  Renamed", "DiagnosticInfo" },
  binary = { "  Binary", "LocoReviewSubtle" },
}

-- Use the same chunks for real buffer lines and Neovim's foldtext.
function M.header(ctx, folded)
  local parts = {}
  local function part(text, group) table.insert(parts, { text, group }) end
  if ctx.status then
    part(folded and "▸ " or "▾ ", "LocoReviewSubtle")
    part(M.labels[ctx.status] .. "  ", M.colors[ctx.status])
  end
  if ctx.old_file and ctx.old_file ~= ctx.file then part(ctx.old_file .. " → ", "LocoReviewSubtle") end
  local dir, name = ctx.file:match("^(.*/)(.*)$")
  if dir then part(dir, "LocoReviewSubtle") end
  part(name or ctx.file, "LocoReviewFile")
  if kinds[ctx.kind] then table.insert(parts, kinds[ctx.kind]) end
  if ctx.unchanged then
    part("  Unchanged", "LocoReviewSubtle")
  else
    part("  +" .. ctx.added, "LocoReviewAddCount")
    part(" -" .. ctx.removed, "LocoReviewDeleteCount")
  end
  if ctx.open > 0 then part("  · " .. ctx.open .. " open", "LocoReviewAction") end
  if ctx.high > 0 then part("  " .. ctx.high .. " high priority", "LocoReviewHigh") end
  return parts
end

function M.header_text(ctx)
  return table.concat(vim.tbl_map(function(part) return part[1] end, M.header(ctx)))
end

local function range(first, last)
  if not first then return "—" end
  if first == last then return tostring(first) end
  return first .. "–" .. last
end

local function hunk_title(group, index, count)
  local label = group.first == index and ("Change " .. index) or ("Changes " .. group.first .. "–" .. index)
  local title = ("  %s of %d    Before %s → After %s"):format(
    label,
    count,
    range(group.old, group.old_end),
    range(group.new, group.new_end)
  )
  if group.remove and group.add and group.remove ~= group.add then
    title = title .. "    · " .. group.remove .. " → " .. group.add
  end
  return title
end

---@param files Locoreview.FileDiff[]
---@param items Locoreview.Comment[]
---@param base string?
---@param resolve fun(item: Locoreview.Comment): integer?, string, string[]?
---@param read_legacy fun(file: string, side: string): string[]?
---@param statuses? table<string, string>
function M.build(files, items, base, resolve, read_legacy, statuses, incremental, expansions, unchanged)
  local layout = {
    rows = {},
    contexts = {},
    files = {},
    reviewed = 0,
    hunks = {},
    hunk_at = {},
    hints = {},
    file_rows = {},
    positions = {},
    cards = {},
    open_rows = {},
    open_count = 0,
    priorities = { high = 0, medium = 0, low = 0 },
  }
  local lines, highlights, rows_by_side = {}, {}, {}
  local context
  local numbers, digits = {}, 1
  local function append(text, hl, loc)
    table.insert(lines, text)
    if hl then table.insert(highlights, { #lines - 1, hl }) end
    layout.rows[#lines], layout.contexts[#lines] = loc, context
  end
  local function index(file, side, line)
    local key = side .. ":" .. file
    rows_by_side[key] = rows_by_side[key] or {}
    rows_by_side[key][line] = #lines
  end
  local function hint(count, first, last)
    if count <= 0 then return end
    local keys = first and "[x ↑" or last and "]x ↓" or "]x ↓   [x ↑"
    layout.hints[#lines + 1] = ("  ⋯ %d hidden   %s"):format(count, keys)
  end
  for i, file in ipairs(files) do
    context = { file = file.file, index = i, added = file.stats.added, removed = file.stats.removed }
    context.old_file, context.kind, context.open, context.high =
      file.old_file, file.untracked and "untracked" or file.status, 0, 0
    context.status = statuses and statuses[file.file]
    if context.status == "reviewed" then layout.reviewed = layout.reviewed + 1 end
    local old_text, new_text = {}, {}
    layout.file_rows[file.file], layout.file_rows[file.old_file or file.file] = #lines + 1, #lines + 1
    table.insert(layout.files, #lines + 1)
    append("", "LocoReviewFile")
    if file.metadata then
      for _, line in ipairs(vim.split(file.metadata, "\n")) do
        append("  " .. line, "Comment")
      end
    end
    if #file.hunks == 0 then append("  " .. file.status .. " (no text hunks)", "Comment") end
    local group
    local expansion = expansions and expansions[file.file]
    for j, hunk in ipairs(file.hunks) do
      local visible = diff_context.visible(expansion, hunk, j)
      local above, below = visible.above, visible.below
      local start = #lines + 1
      if above then hint(above, j == 1) end
      local separate = j == 1 or above ~= 0
      if separate then
        group = { row = start, first = j }
        append("", "LocoReviewHunk")
      end
      -- A hunk header opens the first change. For a deletion, prefer
      -- the next surviving line, then the preceding line at EOF.
      local source, before, changed, source_row, before_row
      for k, line in ipairs(visible.lines) do
        if line.type == "marker" then
          append(line.text, "Comment")
        else
          local old = line.type == "remove"
          append(line.text, old and "DiffDelete" or (line.type == "add" and "DiffAdd" or nil), {
            file = old and file.old_file or file.file,
            line = old and line.old_line or line.new_line,
            side = old and "old" or "new",
            comments = {},
            private = old and file.baseline ~= nil,
            snapshot = old and file.baseline or nil,
            content = old and old_text or new_text,
          })
          if line.type ~= "context" then
            changed = true
            -- Git emits a separate marker for a missing final newline.
            local following = visible.lines[k + 1]
            if not following or following.type ~= "marker" then
              local ending = line.crlf and "CRLF" or "LF"
              local prior = group[line.type]
              group[line.type] = prior and prior ~= ending and "mixed" or ending
            end
          end
          if not changed then
            before, before_row = layout.rows[#lines], #lines
          end
          if changed and not old and not source then
            source, source_row = layout.rows[#lines], #lines
          end
          numbers[#lines] = { line.old_line or "", line.new_line or "" }
          digits = math.max(digits, #tostring(line.old_line or ""), #tostring(line.new_line or ""))
          if line.old_line then
            group.old, group.old_end = group.old or line.old_line, line.old_line
            old_text[line.old_line] = line.text:sub(2)
            if not file.baseline then index(file.old_file, "old", line.old_line) end
          end
          if line.new_line then
            group.new, group.new_end = group.new or line.new_line, line.new_line
            new_text[line.new_line] = line.text:sub(2)
            index(file.file, "new", line.new_line)
          end
        end
      end
      lines[group.row] = hunk_title(group, j, #file.hunks)
      -- Joined hunks have no header. Jump directly to the line "go" would open.
      table.insert(layout.hunks, separate and start or source_row or before_row or start)
      local section = { index = j, start = start, ordinal = #layout.hunks, source = source or before }
      for row = start, #lines do
        layout.hunk_at[row] = section
      end
      if expansion and j == #file.hunks then
        if below and below > 0 then
          hint(below, false, true)
        elseif not below and hunk.lines[#hunk.lines].type == "context" then
          layout.hints[#lines + 1] = "  ⋯ ]x ↓ Show more"
        end
      end
    end
    append("")
    context.end_row = #lines
  end
  for path, excerpt in vim.spairs(unchanged or {}) do
    local source, gaps = excerpt.lines, excerpt.gaps
    context = { file = path, unchanged = true, open = 0, high = 0, added = 0, removed = 0 }
    layout.file_rows[path] = #lines + 1
    table.insert(layout.files, #lines + 1)
    append("", "LocoReviewFile")
    for j = 1, #gaps do
      local above, below = gaps[j - 1], gaps[j]
      hint(above.last - above.first + 1, j == 1)
      local section = { index = j }
      for n = above.last + 1, below.first - 1 do
        append(" " .. source[n], nil, {
          file = path,
          line = n,
          side = "new",
          comments = {},
          content = source,
          snapshot = base and source or nil,
        })
        layout.hunk_at[#lines] = section
        numbers[#lines] = { n, n }
        digits = math.max(digits, #tostring(n))
        index(path, "new", n)
      end
    end
    local tail = gaps[#gaps]
    hint(tail.last - tail.first + 1, false, true)
    append("")
    context.end_row = #lines
  end
  if #lines == 0 then
    context = {}
    append(
      incremental and "  No changes since last review · S Show full diff"
        or base and "  no changes against " .. base
        or "  no uncommitted changes"
    )
  end
  for order, item in ipairs(items) do
    local first, file, contents, target = resolve(item)
    target = target or item
    local side = target.line_ref
    if not first and side == "new" and item.anchor and not incremental and rows_by_side["old:" .. file] then
      local old = read_legacy(file, "old")
      local removed =
        require("locoreview.anchor").resolve({ line = item.line, line_ref = "old", anchor = item.anchor }, old)
      local row = removed and rows_by_side["old:" .. file][removed]
      if row and layout.rows[row].side == "old" then
        first, contents, side = removed, old, "old"
      end
    end
    local first_row, last_row
    if first then
      local rows = rows_by_side[side .. ":" .. file] or {}
      for line = first, first + (target.end_line or target.line) - target.line do
        local row = rows[line]
        if row then
          table.insert(layout.rows[row].comments, item)
          first_row = first_row or row
          last_row = row
        end
      end
    end
    local placement
    if last_row then
      layout.cards[last_row] = layout.cards[last_row] or {}
      table.insert(layout.cards[last_row], item)
    else
      -- Older reviews only recorded coordinates. Offer the actual saved row
      -- when it exists, including after the last hunk has been committed.
      if not target.anchor then
        contents = read_legacy(file, side)
        if not contents or not contents[first] then first = nil end
      end
      local excerpt = target.anchor and target.anchor.selected[1]
        or (first and contents[first])
        or item.issue:match("[^\n]*")
      placement = first and "Outside this diff" or "Outdated"
      if incremental and first and statuses[file] == "reviewed" then placement = "Filtered from this diff" end
      context = { file = file, placement = placement }
      local line = first or item.line
      local label = item.status == "fixed" and ("  " .. file .. ":" .. line)
        or string.format("%s · %s · %s:%d · %s", placement, item.id, file, line, excerpt)
      append(label, "Comment", {
        file = file,
        side = side,
        line = line,
        comments = { item },
        unplaced = not first,
        content = first and contents or nil,
        snapshot = first and (side == "old" or base) and contents or nil,
      })
    end
    layout.positions[item.id] = {
      file = file,
      line = first,
      row = last_row or #lines,
      first_row = first_row,
      order = order,
      item = item,
      target = target,
      side = side,
      placement = placement,
    }
  end
  local seen = {}
  for _, entry in pairs(layout.positions) do
    if entry.item.status == "open" then
      layout.open_count = layout.open_count + 1
      local level = entry.item.severity or "medium"
      layout.priorities[level] = layout.priorities[level] + 1
      local ctx = layout.contexts[layout.file_rows[entry.file]]
      if ctx then
        ctx.open = ctx.open + 1
        if level == "high" then ctx.high = ctx.high + 1 end
      end
      if not seen[entry.row] then table.insert(layout.open_rows, entry.row) end
      seen[entry.row] = true
    end
  end
  for _, row in ipairs(layout.files) do
    lines[row] = M.header_text(layout.contexts[row])
  end
  table.sort(layout.open_rows)
  return {
    layout = layout,
    lines = lines,
    highlights = highlights,
    numbers = numbers,
    digits = digits,
  }
end

return M
