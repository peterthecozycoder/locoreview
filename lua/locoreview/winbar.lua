local M = {}
local panel = require("locoreview.panel")
local width = vim.fn.strdisplaywidth
local whitespace = {
  trailing = { "Trim", "Trailing hidden" },
  [false] = { "Exact", "Show all spaces" },
  [true] = { "Ignore", "Whitespace hidden" },
}

local function paint(group, text) return "%#LocoReview" .. group .. "#" .. text:gsub("%%", "%%%%") end

local function link(action, text) return "%@v:lua.require'locoreview.pr_view'.show_" .. action .. "@" .. text .. "%T" end

local function shortcut(action, key, label) return link(action, paint("Label", key) .. paint("Muted", label)) end

local gap = paint("Card", "  ")

-- Reserve space in priority order, then render in a fixed reading order.
-- Measure only the visible text. Highlight and click codes occupy no cells.
function M.render(state, row, columns)
  local layout, review = state.layout, state.review
  local ctx = layout.contexts[row] or {}
  local path = ctx.file or "Diff review"
  local reserved = math.min(width(path), 22, math.floor(columns / 3))
  local free = columns - reserved - 4
  local function reserve(text, spacing)
    local cells = width(text) + (spacing or 0)
    if cells > free then return false end
    free = free - cells
    return true
  end

  local help = ""
  if reserve("?", 2) then help = gap .. shortcut("help", "?", "") end
  local progress = ""
  local total = review and #review.full or 0
  local fraction = total > 0 and ("%d/%d"):format(layout.reviewed, total) or "Files"
  if reserve(fraction, 2) then
    progress = " " .. fraction
    if total > 0 and columns >= 50 and reserve(" reviewed") then progress = progress .. " reviewed" end
  end

  local comparison = state.base and state.base .. "...HEAD" or "Working tree"
  local mode = ""
  if state.incremental then
    if reserve("S Since last review", 3) then
      mode = link("mode", paint("Low", " S Since last review ")) .. paint("Card", " ")
    elseif reserve("Since", 3) then
      mode = link("mode", paint("Low", " Since ")) .. paint("Card", " ")
    end
  elseif columns >= 96 and reserve("S Full diff", 3) then
    mode = shortcut("mode", "S", " Full diff") .. gap
  elseif reserve("S Full", 2) then
    mode = shortcut("mode", "S", " Full") .. gap
  end
  local notice = ""
  local function alert(text, group)
    if reserve(text, 3) then notice = notice .. paint(group, " " .. text .. " ") .. paint("Card", " ") end
  end
  if review and (review.extra or 0) > 0 then alert(review.extra .. " outside full diff", "Muted") end
  if ctx.placement then alert(ctx.placement, ctx.placement == "Outdated" and "Medium" or "Muted") end
  if ctx.unchanged then alert("Unchanged", "Muted") end

  local active = state.registry and #state.registry.runs or 0
  local runs = ""
  if active > 0 then
    local status = active .. " active"
    if reserve("A Runs (" .. status .. ")", 2) then
      runs = shortcut("runs", "A", " Runs (" .. status .. ")") .. gap
    elseif reserve("A " .. status, 2) then
      runs = shortcut("runs", "A", " " .. status) .. gap
    end
  end
  local base = ""
  if columns >= 60 and reserve(comparison, 3) then
    base = paint("BarMode", " " .. comparison .. " ") .. paint("Card", " ")
  else
    local short = state.base and "Branch" or "Local"
    if reserve(short, 3) then base = paint("BarMode", " " .. short .. " ") .. paint("Card", " ") end
  end

  local function badge(n, label)
    local text = (" %d %s "):format(n, label)
    if n > 0 and reserve(text, 1) then return text end
    return ""
  end
  local ready = badge(state.pending, "ready")
  local open = badge(layout.open_count, "open")
  local high = badge(layout.priorities.high, "high")
  local function count(text, group, action)
    return text ~= "" and (link(action, paint(group, text)) .. paint("Card", " ")) or ""
  end

  local filter, short, long = ""
  if state.filter ~= nil then
    short, long = unpack(whitespace[state.filter])
    if reserve("W " .. short, 2) then filter = shortcut("whitespace", "W", " " .. short) .. gap end
  end

  local handoff = ""
  if reserve("H Handoff", 2) then handoff = shortcut("handoff", "H", " Handoff") .. gap end
  local detail = ""
  if ctx.placement then
    local hint = "go Open source"
    if layout.rows[row].unplaced then hint = "r Reply" end
    if reserve(hint, 2) then detail = gap .. paint("Muted", hint) end
  elseif ctx.index then
    local plus, minus = "+" .. ctx.added, "-" .. ctx.removed
    if reserve(plus .. " " .. minus, 2) then
      detail = gap .. paint("BarAdd", plus) .. paint("BarDelete", " " .. minus)
    end
  end

  if help ~= "" and reserve(" Help") then help = gap .. shortcut("help", "?", " Help") end
  if active == 0 and reserve("A Runs", 2) then runs = shortcut("runs", "A", " Runs") .. gap end
  if high ~= "" and reserve(" priority") then high = high .. "priority " end
  if filter ~= "" and reserve(long, -#short) then filter = shortcut("whitespace", "W", " " .. long) .. gap end
  if progress ~= "" then
    local meter = ""
    if total > 0 and reserve(" ━━━━━━") then
      local done = math.floor(6 * layout.reviewed / total)
      meter = paint("BarAdd", " " .. string.rep("━", done)) .. paint("Border", string.rep("━", 6 - done))
    end
    progress = link("files", paint("Label", "F") .. meter .. paint("BarFile", progress))
    if (handoff ~= "" or runs ~= "") and reserve("│ ") then progress = paint("Border", "│ ") .. progress end
  end

  local count_files = review and review.files and #review.files or #layout.files
  if ctx.index and count_files > 1 then
    local position = ("%d/%d"):format(ctx.index, count_files)
    if reserve(position, 2) then detail = detail .. gap .. paint("Muted", position) end
  end
  path = panel.tail(path, math.max(1, reserved + free))
  local dir, name = path:match("^(.*/)(.*)$")
  if not dir then
    dir, name = "", path
  end
  local file = paint("Muted", dir) .. paint("BarFile", name)
  return paint("Card", " ")
    .. base
    .. mode
    .. file
    .. detail
    .. paint("Card", " ")
    .. "%="
    .. notice
    .. count(ready, "Low", "ready")
    .. count(open, "BarMode", "comments")
    .. count(high, "High", "comments")
    .. filter
    .. handoff
    .. runs
    .. progress
    .. help
    .. paint("Card", " ")
end

return M
