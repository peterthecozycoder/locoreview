local M = {}
local api = vim.api
local panel = require("locoreview.panel")
local store = require("locoreview.store")
local fs = require("locoreview.fs")
local progress = require("locoreview.progress")
local anchor = require("locoreview.anchor")
local intents = require("locoreview.types").INTENTS
local ui = require("locoreview.ui")

local function load(ctx)
  if not fs.exists(ctx.review_file) then return {} end
  local items, err = store.load(ctx.review_file)
  if not items then ui.notify(err, vim.log.levels.ERROR) end
  return items
end

local function jump(ctx, item, close) require("locoreview.pr_view").jump_to_comment(ctx, item, close) end

function M.show_at(ctx, file, line)
  local items = load(ctx)
  if not items then return end
  local resolve = anchor.source_resolver()
  local matches = {}
  for _, item in ipairs(items) do
    local first, path, _, target = resolve(item)
    if
      first
      and path == file
      and target.line_ref ~= "old"
      and line >= first
      and line <= first + (target.end_line or target.line) - target.line
    then
      table.insert(matches, item)
    end
  end
  if #matches == 0 then return ui.notify("No comments on this line") end
  if #matches == 1 then return jump(ctx, matches[1]) end
  vim.ui.select(matches, {
    prompt = "Choose comment",
    format_item = function(item) return item.id .. " · " .. item.issue:match("[^\n]*") end,
  }, function(item)
    if item then jump(ctx, item) end
  end)
end

function M.tab(ctx, get_items, initial)
  local function content(width, part)
    local items = get_items()
    local priorities = { high = 0, medium = 0, low = 0 }
    local count = 0
    for _, item in ipairs(items) do
      if item.status == "open" then
        count = count + 1
        priorities[item.severity] = priorities[item.severity] + 1
      end
    end
    return (" %d comment%s · %d open "):format(#items, #items == 1 and "" or "s", count),
      priorities,
      nil,
      function(filter, query, row)
        local resolve = anchor.review_resolver(ctx.base, false)
        local matches, cells = {}, 0
        for _, item in ipairs(items) do
          if filter == 2 or item.status == "open" then
            local line, path, _, target = resolve(item)
            local location = path .. ":" .. (line or target.line)
            if target.line_ref == "old" then
              location = location .. " (removed)"
            elseif not line then
              location = location .. " (outdated)"
            end
            local issue = item.issue:gsub("%s+", " ")
            local text =
              table.concat({ item.id, location, issue, item.requested_change, item.severity, item.intent or "" }, " ")
            if text:lower():find(query, 1, true) then
              cells = math.max(cells, vim.fn.strdisplaywidth(location))
              table.insert(matches, { item = item, location = location, issue = issue })
            end
          end
        end
        cells = math.min(cells, math.floor(width * 0.36))
        for _, match in ipairs(matches) do
          local item = match.item
          local label = item.id .. (item.intent and " · " .. intents[item.intent] or "")
          local description = item.issue
          if item.requested_change ~= "" then
            description = description .. "\nSuggested change · " .. item.requested_change
          end
          row(item.thread or item.id, item, label .. "  " .. match.location, description)
          local open = item.status == "open"
          local status = open and item.severity:upper() or ui.statuses[item.status]
          local color = open and "LocoReview" .. item.severity:gsub("^%l", string.upper)
            or item.status == "fixed" and "DiagnosticOk"
            or "LocoReviewSubtle"
          part("  ")
          part(panel.pad(panel.clip(status, 9), 10), color)
          panel.path_parts(part, match.location, cells)
          part("  ")
          part(panel.clip(match.issue, width - cells - 14))
        end
      end
  end
  return {
    name = "comments",
    filters = { "Open", "All" },
    key = initial,
    filter = (progress.read(ctx, "filter") or {}).all and 2 or 1,
    on_filter = function(index) progress.write(ctx, "filter", { all = index == 2 }) end,
    content = content,
    jump = function(item, close) jump(ctx, item, close) end,
  }
end

function M.open(ctx)
  local timer
  local stamp = fs.stamp(ctx.review_file)
  local items = load(ctx)
  if not items then return end
  local tab = M.tab(ctx, function() return items end)
  local win, render = require("locoreview.list").open(
    api.nvim_get_current_win(),
    { tab },
    1,
    function() vim.fn.timer_stop(timer) end
  )
  timer = vim.fn.timer_start(750, function()
    if not api.nvim_win_is_valid(win) then return end
    local current = fs.stamp(ctx.review_file)
    if current == stamp then return end
    stamp = current
    local updated = load(ctx)
    if updated then
      items = updated
      render()
    end
  end, { ["repeat"] = -1 })
  return win
end

return M
