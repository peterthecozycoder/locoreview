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

-- Strip shared characters on both ends, keeping byte offsets for extmarks.
local function replacement(buf, ns, lines, removed, added, offset)
  local a, b = lines[removed], lines[added]
  if #a > 1024 or #b > 1024 then return end
  local left, right = vim.fn.split(a:sub(2), "\\zs"), vim.fn.split(b:sub(2), "\\zs")
  local first, start, tail = 1, 1, 0
  while left[first] and left[first] == right[first] do
    start = start + #left[first]
    first = first + 1
  end
  local i, j = #left, #right
  while i >= first and j >= first and left[i] == right[j] do
    tail = tail + #left[i]
    i, j = i - 1, j - 1
  end
  if start == 1 and tail == 0 then return end
  local function span(row, kind)
    local stop = #lines[row] - tail
    if stop > start then
      vim.api.nvim_buf_set_extmark(buf, ns, offset + row - 1, start, {
        end_col = stop,
        hl_group = "LocoReview" .. kind .. "Text",
        priority = 75,
      })
    end
  end
  span(removed, "Delete")
  span(added, "Add")
end

-- Only pair equal-sized replacement blocks. Insertions can shift alignment.
function M.replacements(buf, ns, rendered, first_row)
  local numbers, row = rendered.numbers, 1
  while row <= #rendered.lines do
    if numbers[row] and numbers[row][2] == "" then
      local removed = row
      while numbers[row] and numbers[row][2] == "" do
        row = row + 1
      end
      local added = row
      while numbers[row] and numbers[row][1] == "" do
        row = row + 1
      end
      if added - removed == row - added then
        for offset = 0, row - added - 1 do
          replacement(buf, ns, rendered.lines, removed + offset, added + offset, first_row or 0)
        end
      end
    else
      row = row + 1
    end
  end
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

function M.syntax(buf, ns, rendered)
  local row = 1
  while row <= #rendered.lines do
    if not rendered.numbers[row] then
      row = row + 1
    else
      local old, new, old_rows, new_rows = {}, {}, {}, {}
      local old_path, new_path
      while rendered.numbers[row] do
        local pair = rendered.numbers[row]
        local path = rendered.layout.rows[row].file
        local text = rendered.lines[row]:sub(2)
        if pair[1] ~= "" then
          table.insert(old, text)
          if pair[2] == "" then
            old_rows[#old], old_path = row, path
          end
        end
        if pair[2] ~= "" then
          table.insert(new, text)
          new_rows[#new], new_path = row, path
        end
        row = row + 1
      end
      -- Missing parsers and incompatible user queries must not block review.
      if old_path then pcall(highlight_side, buf, ns, old_path, old, old_rows) end
      if new_path then pcall(highlight_side, buf, ns, new_path, new, new_rows) end
    end
  end
end

return M
