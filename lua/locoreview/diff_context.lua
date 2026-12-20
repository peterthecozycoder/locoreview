-- Gaps are indexed by the hunk above them. Gap zero precedes the first
-- hunk. Both neighbors consume the same interval, so lines never overlap.
local M = {}

local function prepare(file, target, previous)
  local identity = target.oid or target.digest
  if previous and previous.hash == file.diff_hash and previous.target == identity then return previous end
  local gaps, first = {}, 1
  for i, hunk in ipairs(file.hunks) do
    gaps[i - 1] = { first = first, last = hunk.new_start - 1 }
    first = hunk.new_start + hunk.new_count
  end
  -- Committed blobs are loaded lazily. A short run of trailing context
  -- already tells us Git reached EOF.
  local last = target.line_count
  if not last then
    local lines = file.hunks[#file.hunks].lines
    for i = #lines, #lines - require("locoreview.git_diff").context_size + 1, -1 do
      if not lines[i] or lines[i].type ~= "context" then
        last = first - 1
        break
      end
    end
  end
  gaps[#file.hunks] = { first = first, last = last }
  return { gaps = gaps, hash = file.diff_hash, target = identity }
end

function M.prepare(review, previous)
  local expansions = {}
  if not review then return expansions end
  for _, file in ipairs(review.files) do
    local target = review.targets[file.file]
    -- Git uses +0,0 for an emptied file, even when the path still exists.
    if target.present and file.hunks[1] and file.hunks[1].new_start > 0 then
      expansions[file.file] = prepare(file, target, previous[file.file])
    end
  end
  return expansions
end

-- An unchanged file has no Git hunks. Its visible spans are the intervals
-- between gaps, so expansion uses the same rules as a patch.
local function comment_gaps(context, previous)
  local ranges, length = context.ranges, #context.lines
  local padding = require("locoreview.git_diff").context_size
  table.sort(ranges, function(a, b) return a.first < b.first end)
  if previous and vim.deep_equal(previous.ranges, ranges) and #previous.lines == length then return previous.gaps end
  local gaps, first = {}, 1
  for i, range in ipairs(ranges) do
    local last = math.max(0, range.first - padding - 1)
    if i == 1 then
      gaps[0] = { first = 1, last = last }
    elseif first <= last then
      table.insert(gaps, { first = first, last = last })
    end
    first = math.max(first, math.min(length, range.last + padding) + 1)
  end
  table.insert(gaps, { first = first, last = length })
  return gaps
end

function M.comments(files, items, resolve, read, expansions, previous, filtered)
  local changed, unchanged = {}, {}
  for _, file in ipairs(files) do
    changed[file.file] = true
    if file.old_file then changed[file.old_file] = true end
  end
  local function include(first, file, lines, target)
    if not first or target.line_ref ~= "new" then return end
    local last = first + (target.end_line or target.line) - target.line
    local context = expansions[file]
    if context then
      M.reveal(context, first, lines)
      if last ~= first then M.reveal(context, last, lines) end
      return
    end
    if changed[file] or (filtered and filtered[file]) then return end
    lines = lines or read(file, "new")
    if not lines or not lines[first] then return end
    unchanged[file] = unchanged[file] or { lines = lines, ranges = {} }
    table.insert(unchanged[file].ranges, { first = first, last = last })
  end
  for _, item in ipairs(items) do
    if item.status == "open" then include(resolve(item)) end
  end
  for path, context in pairs(unchanged) do
    context.gaps = comment_gaps(context, previous[path])
  end
  return unchanged
end

function M.expand(context, index, direction, count)
  local gaps = context.gaps
  local i = direction < 0 and index - 1 or index
  while gaps[i] do
    local gap = gaps[i]
    if gap.first <= gap.last then
      if direction < 0 then
        gap.last = math.max(gap.first - 1, gap.last - count)
      else
        gap.first = math.min(gap.last + 1, gap.first + count)
      end
      return true
    end
    i = i + direction
  end
  return false
end

-- Reveal the nearest hunk edge through a saved comment, including the
-- one-line gap Git leaves between otherwise adjacent changes.
function M.reveal(context, line, lines)
  if not lines or not lines[line] then return end
  local last = #context.gaps
  for index = 0, last do
    local gap = context.gaps[index]
    local finish = gap.last or #lines
    if gap.first <= line and line <= finish then
      context.lines = lines
      context.gaps[last].last = #lines
      if index == 0 or (index < last and finish - line < line - gap.first) then
        gap.last = line - 1
      else
        gap.first = line + 1
      end
      return
    end
  end
end

local function append(lines, source, first, last, offset)
  for n = first, last do
    table.insert(lines, { type = "context", text = " " .. source[n], new_line = n, old_line = n + offset })
  end
end

function M.visible(context, hunk, index)
  if not context then return { lines = hunk.lines } end
  local above, below = context.gaps[index - 1], context.gaps[index]
  local visible = {
    lines = hunk.lines,
    above = above.last - above.first + 1,
    below = below.last and below.last - below.first + 1,
  }
  if not context.lines then return visible end
  local lines = {}
  local offset = hunk.old_start - hunk.new_start
  append(lines, context.lines, above.last + 1, hunk.new_start - 1, offset)
  vim.list_extend(lines, hunk.lines)
  append(
    lines,
    context.lines,
    hunk.new_start + hunk.new_count,
    below.first - 1,
    offset + hunk.old_count - hunk.new_count
  )
  visible.lines = lines
  return visible
end

return M
