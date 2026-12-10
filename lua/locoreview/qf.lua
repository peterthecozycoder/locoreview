local M = {}

local fs = require("locoreview.fs")
local git = require("locoreview.git")
local store = require("locoreview.store")
local ui = require("locoreview.ui")
local util = require("locoreview.util")

local last_filter = nil
local SEVERITY_ORDER = { high = 1, medium = 2, low = 3 }

local function default_filter(item)
  return item.status == "open"
end

local function review_rows(path)
  local rows = {}
  local content = fs.read(path) or ""
  local row = 0
  for line in (content .. "\n"):gmatch("([^\n]*)\n") do
    row = row + 1
    local id = line:match("^###?%s+(RV%-%d+)%s*$")
    if id then rows[id] = row end
  end
  return rows
end

function M.populate(items, filter, review_path)
  local root = git.repo_root()
  if not root or root == "" then
    local err = "could not determine repository root"
    ui.notify(err, vim.log.levels.ERROR)
    return nil, err
  end
  local matcher = filter or default_filter
  local matched = {}

  for _, item in ipairs(items or {}) do
    if matcher(item) then
      table.insert(matched, item)
    end
  end

  table.sort(matched, function(a, b)
    local sa = SEVERITY_ORDER[a.severity] or 99
    local sb = SEVERITY_ORDER[b.severity] or 99
    if sa ~= sb then
      return sa < sb
    end
    if a.file ~= b.file then
      return a.file < b.file
    end
    return a.line < b.line
  end)

  local entries = {}
  local review_lines
  review_path = review_path or fs.review_file_path()
  local resolve = require("locoreview.anchor").source_resolver()
  for _, item in ipairs(matched) do
    local line, filename = resolve(item)
    if filename:sub(1, 1) ~= "/" then
      filename = root .. "/" .. filename
    end
    local use_review = item.line_ref == "old" or not line
    if use_review and review_path then
      review_lines = review_lines or review_rows(review_path)
    end
    table.insert(entries, {
      filename = use_review and review_path or filename,
      lnum = use_review and (review_lines and review_lines[item.id] or 1) or line,
      end_lnum = not use_review and item.end_line and line + item.end_line - item.line or nil,
      text = string.format("[%s][%s][%s] %s", item.id, item.severity, item.status, util.truncate(item.issue, 80)),
    })
  end

  vim.fn.setqflist({}, " ", {
    title = "locoreview.nvim",
    items = entries,
  })
  last_filter = matcher
  return entries
end

function M.refresh(items, path)
  if not last_filter or vim.fn.getqflist({ title = 1 }).title ~= "locoreview.nvim" then return end
  local current_win = vim.api.nvim_get_current_win()
  path = path or fs.review_file_path()
  if not path then
    ui.notify("unable to resolve review file path", vim.log.levels.ERROR)
    return nil, "unable to resolve review file path"
  end

  if not items then
    local err
    items, err = store.load(path)
    if not items then
      ui.notify(err, vim.log.levels.ERROR)
      return nil, err
    end
  end

  local entries, populate_err = M.populate(items, last_filter, path)
  if not entries then
    return nil, populate_err
  end
  if vim.api.nvim_win_is_valid(current_win) then
    vim.api.nvim_set_current_win(current_win)
  end
  return entries
end

return M
