-- Review totals and the file list share the rendered diff's navigation index.
local M = {}
local api = vim.api
local panel = require("locoreview.panel")
local render_diff = require("locoreview.diff_render")
local labels, colors = render_diff.labels, render_diff.colors
local filters = { "All", "Needs review", "Open comments" }

function M.tab(owner, get_layout, incremental, jump, mark)
  local function content(width, part)
    local layout = get_layout()
    local added, removed, remaining, outside = 0, 0, 0, layout.open_count
    local label_width = 15
    for _, header in ipairs(layout.files) do
      local file = layout.contexts[header]
      if file.status == "changed" then label_width = vim.fn.strdisplaywidth(labels.changed) + 2 end
      outside = outside - file.open
      if not file.unchanged and file.status ~= "reviewed" then remaining = remaining + 1 end
      added, removed = added + file.added, removed + file.removed
    end
    local title = incremental and " Since last review · " or " "
    title = title .. #layout.files .. (#layout.files == 1 and " file" or " files")
    local left = ""
    if layout.files[1] and layout.contexts[layout.files[1]].status then left = " · " .. remaining .. " left" end
    local totals = { { title } }
    if added > 0 then table.insert(totals, { "  +" .. added, "LocoReviewAddCount" }) end
    if removed > 0 then table.insert(totals, { "  -" .. removed, "LocoReviewDeleteCount" }) end
    table.insert(totals, { left .. " · " .. layout.open_count .. " open " })
    local note = outside > 0 and (outside .. " open outside file list") or nil
    return totals,
      nil,
      note,
      function(filter, query, row)
        for _, header in ipairs(layout.files) do
          local ctx = layout.contexts[header]
          local count = ctx.open
          local match = filter == 1
            or filter == 2 and not ctx.unchanged and ctx.status ~= "reviewed"
            or filter == 3 and count > 0
          if match and ctx.file:lower():find(query:lower(), 1, true) then
            local status = ctx.unchanged and "Unchanged" or labels[ctx.status] or ""
            local compact = width - label_width < 54
            local status_width = compact and 3 or label_width
            if compact then status = ctx.unchanged and "=" or vim.fn.strcharpart(status, 0, 1) end
            local plus, minus = ("  +%d"):format(ctx.added), (" -%d"):format(ctx.removed)
            local open = count > 0 and count .. " open" or ""
            local stats = width >= 43
            local cells =
              math.max(1, width - status_width - 2 - (stats and (math.max(#plus, 7) + math.max(#minus, 7) + 10) or 0))
            row(ctx.file, ctx.file, vim.fn.strdisplaywidth(ctx.file) > cells and ctx.file or nil)
            part("  ")
            part(panel.pad(status, status_width), ctx.unchanged and "LocoReviewSubtle" or colors[ctx.status])
            panel.path_parts(part, ctx.file, cells)
            if stats then
              part(("%7s"):format(ctx.added == 0 and "" or plus), "LocoReviewAddCount")
              part(("%7s"):format(ctx.removed == 0 and "" or minus), "LocoReviewDeleteCount")
              part(("%9s"):format(open), count > 0 and "LocoReviewAction" or "LocoReviewSubtle")
            end
          end
        end
      end
  end
  return {
    name = "files",
    filters = filters,
    content = content,
    mark = mark,
    key = get_layout().contexts[api.nvim_win_get_cursor(owner)[1]].file,
    jump = function(file, close)
      close()
      jump(file)
    end,
  }
end

return M
