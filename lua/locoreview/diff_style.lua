local M = {}

local function colors(name) return vim.api.nvim_get_hl(0, { name = name, link = false }) end

local function blend(bg, fg, amount)
  local rgb = 0
  for _, shift in ipairs({ 65536, 256, 1 }) do
    local a, b = math.floor(bg / shift) % 256, math.floor(fg / shift) % 256
    rgb = rgb + math.floor(a + (b - a) * amount + 0.5) * shift
  end
  return rgb
end

function M.setup()
  local normal = colors("Normal")
  local dark = vim.o.background == "dark"
  local bg = normal.bg or (dark and 0x101014 or 0xffffff)
  local fg = normal.fg or (dark and 0xeeeeee or 0x202020)
  local function define(name, attrs)
    attrs.default = true
    vim.api.nvim_set_hl(0, "LocoReview" .. name, attrs)
  end
  local panel = blend(bg, fg, 0.055)
  for kind, diagnostic in pairs({ Add = "DiagnosticOk", Delete = "DiagnosticError" }) do
    local accent = colors(kind == "Add" and "Added" or "Removed").fg or colors(diagnostic).fg or fg
    local diff = colors("Diff" .. kind)
    define(kind, { bg = blend(bg, accent, 0.14), ctermbg = diff.ctermbg })
    define(kind .. "Text", { bg = blend(bg, accent, 0.34), ctermbg = diff.ctermbg, bold = true })
    define("Bar" .. kind, { fg = accent, bg = panel, bold = true, ctermfg = colors(diagnostic).ctermfg })
    define(kind .. "Count", { fg = accent, bold = true, ctermfg = colors(diagnostic).ctermfg })
    define(kind .. "Gutter", { fg = accent, bg = blend(bg, accent, 0.22), bold = true, ctermbg = diff.ctermbg })
  end

  local info = colors("DiagnosticInfo")
  define("BarFile", { bg = panel, fg = fg, bold = true })
  define(
    "BarMode",
    { bg = blend(panel, info.fg or fg, 0.10), fg = blend(fg, info.fg or fg, 0.42), ctermfg = info.ctermfg }
  )
  define("FileBar", { bg = blend(bg, fg, 0.10), fg = fg })
  define("File", { bg = blend(bg, fg, 0.10), fg = fg, bold = true })
  define("Hunk", { bg = blend(bg, info.fg or fg, 0.08), fg = blend(fg, info.fg or fg, 0.65), ctermfg = info.ctermfg })
  define("Action", { fg = info.fg, ctermfg = info.ctermfg, bold = true })
  define("Strong", { bold = true })
  define("Subtle", { fg = blend(bg, fg, 0.68), ctermfg = colors("Comment").ctermfg })
  define("Frame", { fg = blend(bg, fg, 0.35), ctermfg = colors("FloatBorder").ctermfg })
  define("Focus", { fg = blend(bg, info.fg or fg, 0.68), ctermfg = info.ctermfg })
  define("Selected", { bg = blend(bg, info.fg or fg, 0.13), ctermbg = colors("CursorLine").ctermbg })
  define("Card", { bg = panel, fg = fg })
  define("Border", { bg = panel, fg = blend(bg, fg, 0.28) })
  define("Muted", { bg = panel, fg = blend(bg, fg, 0.72) })
  define("Label", { bg = panel, fg = colors("DiagnosticInfo").fg, bold = true })
  for level, diagnostic in pairs({ High = "DiagnosticError", Medium = "DiagnosticWarn", Low = "DiagnosticInfo" }) do
    local color = colors(diagnostic)
    define(level, { fg = color.fg, bg = blend(panel, color.fg or fg, 0.16), bold = true, ctermfg = color.ctermfg })
  end
end

-- Diff characters as lines, then translate back to extmark byte columns.
-- The first byte of each row is the patch prefix.
local function characters(lines, row)
  if #lines[row] > 1024 then return end
  local chars = vim.fn.split(lines[row]:sub(2), "\\zs")
  if #chars == 0 then return end
  local cols = { 1 }
  for i, ch in ipairs(chars) do
    cols[i + 1] = cols[i] + #ch
  end
  return { row = row, text = table.concat(chars, "\n") .. "\n", cols = cols, size = #chars }
end

local function compare(a, b)
  if not a or not b then return 0 end
  local diff = vim.text and vim.text.diff or vim.diff
  -- Group nearby edits so shared letters inside a replacement (query → term)
  -- don't fragment the highlight. Distinct edits farther apart stay separate.
  local edits = diff(a.text, b.text, { result_type = "indices", interhunkctxlen = 2 })
  local changed = 0
  for _, edit in ipairs(edits) do
    changed = changed + edit[2] + edit[4]
  end
  return 1 - changed / (a.size + b.size), edits
end

local function replacements(buf, ns, lines, removed, added, offset)
  if #removed == 0 or #added == 0 then return end
  local function span(line, start, count, group)
    if count > 0 then
      vim.api.nvim_buf_set_extmark(buf, ns, offset + line.row - 1, line.cols[start], {
        end_col = line.cols[start + count],
        hl_group = group,
        priority = 75,
      })
    end
  end
  -- Align the shorter side in order, allowing inserted or deleted rows
  -- between matches. Bound the search for large rewrites.
  local short, long = removed, added
  if #removed > #added then
    short, long = added, removed
  end
  local extra = #long - #short
  if extra > 0 and #short * (extra + 1) > 256 then return end
  local candidates, first = {}, 1
  for i, row in ipairs(short) do
    local line = characters(lines, row)
    local best, match, edits, old, new = 0
    for j = first, i + extra do
      local a, b = line, candidates[j] or characters(lines, long[j])
      if extra > 0 then candidates[j] = b end
      if short == added then
        a, b = b, a
      end
      local score, changes = compare(a, b)
      if score > best then
        best, match, edits, old, new = score, j, changes, a, b
      end
    end
    if match and (extra == 0 or best >= 0.4) then
      for _, edit in ipairs(edits) do
        local x, n, y, m = unpack(edit)
        span(old, x, n, "LocoReviewDeleteText")
        span(new, y, m, "LocoReviewAddText")
      end
      first = match + 1
    else
      first = first + 1
    end
  end
end

function M.replacements(buf, ns, rendered, first_row)
  local removed, added = {}, {}
  local function flush()
    replacements(buf, ns, rendered.lines, removed, added, first_row or 0)
    removed, added = {}, {}
  end
  for row, text in ipairs(rendered.lines) do
    local pair = rendered.numbers[row]
    if pair and pair[2] == "" then
      if #added > 0 then flush() end
      table.insert(removed, row)
    elseif pair and pair[1] == "" then
      table.insert(added, row)
    elseif text:sub(1, 1) ~= "\\" and (#removed > 0 or #added > 0) then
      flush()
    end
  end
  flush()
end

-- Parse only the visible source. Keep a row map because the opposite side
-- can interrupt a multiline capture, and the diff prefix is not source code.
local function highlight_side(buf, ns, path, lines, rows)
  if #lines == 0 then return end
  local ft = vim.filetype.match({ filename = path })
  local lang = ft and (vim.treesitter.language.get_lang(ft) or ft)
  if not lang then return end
  local source = table.concat(lines, "\n") .. "\n"
  local parser = vim.treesitter.get_string_parser(source, lang)
  if not parser then return end
  local query = vim.treesitter.query.get(lang, "highlights")
  if not query then return end
  local tree = parser:parse()[1]
  for id, node, metadata in query:iter_captures(tree:root(), source) do
    local name = query.captures[id]
    if name:sub(1, 1) ~= "_" then
      local first, start_col, last, end_col = node:range()
      for i = first, math.min(last, #lines - 1) do
        local row = rows[i + 1]
        local left = i == first and start_col or 0
        local right = i == last and end_col or #lines[i + 1]
        if row and right > left then
          vim.api.nvim_buf_set_extmark(buf, ns, row - 1, left + 1, {
            end_col = right + 1,
            hl_group = "@" .. name .. "." .. lang,
            priority = tonumber(metadata.priority) or 100,
          })
        end
      end
    end
  end
end

-- The editor keeps one metadata row above the indented excerpt.
function M.excerpt(buf, ns, path, lines)
  if #lines > 0 then pcall(highlight_side, buf, ns, path, lines, vim.fn.range(2, #lines + 1)) end
end

-- Include nearby source for multiline captures, but only mark this page.
local function syntax(buf, ns, rendered, first, last)
  local row = first
  while row > first - 32 and rendered.numbers[row - 1] and not rendered.layout.hints[row] do
    row = row - 1
  end
  while row <= last do
    if not rendered.numbers[row] then
      row = row + 1
    else
      local old, new, old_rows, new_rows = {}, {}, {}, {}
      local old_path, new_path
      local start = row
      while row <= last + 32 and rendered.numbers[row] and (row == start or not rendered.layout.hints[row]) do
        local pair = rendered.numbers[row]
        local path = rendered.layout.rows[row].file
        local text = rendered.lines[row]:sub(2)
        local visible = row >= first and row <= last
        if pair[1] ~= "" then
          table.insert(old, text)
          if visible and pair[2] == "" then
            old_rows[#old], old_path = row, path
          end
        end
        if pair[2] ~= "" then
          table.insert(new, text)
          if visible then
            new_rows[#new], new_path = row, path
          end
        end
        row = row + 1
      end
      -- Missing parsers and incompatible user queries must not block review.
      if old_path then pcall(highlight_side, buf, ns, old_path, old, old_rows) end
      if new_path then pcall(highlight_side, buf, ns, new_path, new, new_rows) end
    end
  end
end

local function background(buf, ns, row, group)
  vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
    end_row = row + 1,
    end_col = 0,
    end_right_gravity = false,
    hl_eol = true,
    hl_group = group,
    priority = 50,
  })
end

function M.header(buf, ns, row, ctx)
  background(buf, ns, row, "LocoReviewFileBar")
  local start = 0
  for _, part in ipairs(require("locoreview.diff_render").header(ctx)) do
    local stop = start + #part[1]
    vim.api.nvim_buf_set_extmark(buf, ns, row, start, { end_col = stop, hl_group = part[2], priority = 110 })
    start = stop
  end
end

local function paint_page(buf, ns, rendered, columns, first, last)
  for i = first, last do
    local pair = rendered.numbers[i]
    if pair then
      local kind = pair[1] == "" and "LocoReviewAdd" or pair[2] == "" and "LocoReviewDelete"
      if kind then background(buf, ns, i - 1, kind) end
      local text = columns:format(rendered.layout.contexts[i].unchanged and "" or pair[1], pair[2])
      vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
        virt_text = { { text, kind and kind .. "Gutter" or "LineNr" } },
        virt_text_pos = "inline",
      })
    end
  end
  syntax(buf, ns, rendered, first, last)
end

function M.paint(buf, ns, rendered)
  local digits = rendered.digits
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for row, hint in pairs(rendered.layout.hints) do
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
      virt_lines = { { { hint, "Comment" } } },
      virt_lines_above = true,
    })
  end
  for _, entry in ipairs(rendered.highlights) do
    local row, group = entry[1], entry[2]
    if group == "LocoReviewFile" then
      M.header(buf, ns, row, rendered.layout.contexts[row + 1])
    elseif group == "LocoReviewHunk" then
      background(buf, ns, row, group)
      local title = rendered.lines[row + 1]
      for _, label in ipairs({ "Before", "After" }) do
        local first, last = title:find(label, 1, true)
        vim.api.nvim_buf_set_extmark(
          buf,
          ns,
          row,
          first - 1,
          { end_col = last, hl_group = "LocoReviewSubtle", priority = 100 }
        )
      end
    else
      vim.api.nvim_buf_set_extmark(buf, ns, row, 0, { line_hl_group = group })
    end
  end
  M.replacements(buf, ns, rendered)
  -- A new file can be a single enormous hunk. Bound work by buffer rows
  -- and share painted pages between splits until the layout is replaced.
  local columns = "%" .. digits .. "s %" .. digits .. "s │ "
  local painted, size = {}, 128
  return function()
    local row = math.max(1, vim.fn.line("w0") - 16)
    local bottom = math.min(#rendered.lines, vim.fn.line("w$") + 16)
    while row <= bottom do
      local folded = vim.fn.foldclosedend(row)
      if folded >= row then
        row = folded + 1
      else
        local first = row - (row - 1) % size
        local last = math.min(first + size - 1, #rendered.lines)
        if not painted[first] then
          painted[first] = true
          paint_page(buf, ns, rendered, columns, first, last)
        end
        row = last + 1
      end
    end
  end
end

return M
