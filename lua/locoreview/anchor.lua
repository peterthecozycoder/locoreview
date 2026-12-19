local M = {}
local git = require("locoreview.git")

---@class Locoreview.Anchor
---@field before string[]
---@field selected string[]
---@field after string[]

---@return Locoreview.Anchor?
function M.capture(lines, first, last)
  last = last or first
  if not lines or not lines[first] or not lines[last] then return end
  local before, selected, after = {}, {}, {}
  for i = first - 1, first - 3, -1 do
    if not lines[i] then break end
    table.insert(before, 1, lines[i])
  end
  for i = first, last do
    table.insert(selected, lines[i])
  end
  for i = last + 1, last + 3 do
    if not lines[i] then break end
    table.insert(after, lines[i])
  end
  return { before = before, selected = selected, after = after }
end

function M.valid(anchor)
  if type(anchor) ~= "table" then return false end
  for _, key in ipairs({ "before", "selected", "after" }) do
    if type(anchor[key]) ~= "table" or not vim.islist(anchor[key]) then return false end
    for _, text in ipairs(anchor[key]) do
      if type(text) ~= "string" then return false end
    end
  end
  return #anchor.selected > 0
end

local function context_score(lines, first, anchor)
  local count = 0
  for i = 1, #anchor.before do
    if lines[first - i] ~= anchor.before[#anchor.before - i + 1] then break end
    count = count + 1
  end
  for i, text in ipairs(anchor.after) do
    if lines[first + #anchor.selected + i - 1] ~= text then break end
    count = count + 1
  end
  return count
end

local function score(lines, first, anchor)
  for i, text in ipairs(anchor.selected) do
    if lines[first + i - 1] ~= text then return -1 end
  end
  return context_score(lines, first, anchor)
end

function M.resolve(item, lines)
  local anchor = item.anchor
  if not anchor then return item.line end
  if not lines then return end
  -- A verified original position also keeps an explicit reattachment stable.
  if score(lines, item.line, anchor) == #anchor.before + #anchor.after then return item.line end
  local best, winner = -1, nil
  for first, text in ipairs(lines) do
    if text == anchor.selected[1] then
      local points = score(lines, first, anchor)
      if points > best then
        best, winner = points, first
      elseif points == best then
        winner = nil
      end
    end
  end
  if best >= 0 or item.line_ref == "old" or #anchor.before == 0 or #anchor.after == 0 then return winner end
  -- A same-size rewrite between two intact, unique blocks of context.
  for first = #anchor.before + 1, #lines - #anchor.after - #anchor.selected + 1 do
    if lines[first - 1] == anchor.before[#anchor.before] and lines[first + #anchor.selected] == anchor.after[1] then
      if context_score(lines, first, anchor) == #anchor.before + #anchor.after then
        if winner then return end
        winner = first
      end
    end
  end
  return winner
end

-- Cache each side's file contents for one render. Only source navigation
-- consults loaded buffers; a Git diff describes disk or committed text.
function M.reader(base, use_buffers)
  local root
  local cache, old_rev = {}, nil
  return function(file, side)
    local key = side .. ":" .. file
    if cache[key] ~= nil then return cache[key] or nil end
    local lines
    if side == "old" or base then
      if side == "old" and base and not old_rev then
        local result = git.run({ "git", "merge-base", base, "HEAD" })
        if not result then return end
        old_rev = result[1]
      end
      local rev = side == "old" and old_rev or "HEAD"
      lines = git.run({ "git", "show", rev .. ":" .. file })
    else
      root = root or git.repo_root(vim.fn.getcwd())
      local path = root .. "/" .. file
      local buf = use_buffers and vim.fn.bufnr(path) or -1
      if buf >= 0 and vim.api.nvim_buf_is_loaded(buf) then
        lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      elseif vim.fn.filereadable(path) == 1 then
        lines = vim.fn.readfile(path)
      end
    end
    -- systemlist and readfile represent embedded NUL bytes as newlines.
    for i, line in ipairs(lines or {}) do
      lines[i] = line:gsub("\r$", "")
      if line:find("\n", 1, true) then
        lines = nil
        break
      end
    end
    cache[key] = lines or false
    return lines
  end
end

-- Git emits NUL-delimited status, old path, new path triples for renames.
local function rename_pairs(command)
  local result = vim.system(command):wait()
  if result.code ~= 0 then return {} end
  local fields = vim.split(result.stdout, "\0", { plain = true })
  local pairs = {}
  for i = 1, #fields - 2, 3 do
    table.insert(pairs, { fields[i + 1], fields[i + 2] })
  end
  return pairs
end

-- Read history lazily, only for missing paths. Walk renames in commit order
-- so a file added after the review began can also be followed.
function M.resolver(base, use_buffers)
  local read, root, working
  local history = {}
  return function(item)
    local side, file = item.line_ref or "new", item.file
    if use_buffers and side == "old" then return nil, file end
    if not item.anchor then return item.line, file end
    read = read or M.reader(base, use_buffers)
    local contents = read(file, side)
    root = root or git.repo_root(vim.fn.getcwd())
    if side == "new" and (not contents or (not base and vim.fn.filereadable(root .. "/" .. file) == 0)) then
      local range = item.commit and (item.commit .. "..HEAD") or "HEAD"
      history[range] = history[range]
        or rename_pairs({
          "git",
          "log",
          "--no-relative",
          "--first-parent",
          "--reverse",
          "--format=",
          "--name-status",
          "-z",
          "-M",
          "--diff-filter=R",
          range,
          "--",
        })
      for _, rename in ipairs(history[range]) do
        if rename[1] == file then file = rename[2] end
      end
      if not base then
        working = working
          or rename_pairs({
            "git",
            "diff",
            "--no-relative",
            "--name-status",
            "-z",
            "--diff-filter=R",
            "-M",
            "HEAD",
            "--",
          })
        for _, rename in ipairs(working) do
          if rename[1] == file then
            file = rename[2]
            break
          end
        end
      end
      contents = read(file, side)
    end
    return M.resolve(item, contents), file, contents
  end
end

-- Keep the stored thread intact. The fourth result describes the displayed range.
function M.review_resolver(base, use_buffers)
  local resolve = M.resolver(base, use_buffers)
  local fixes = require("locoreview.fixes")
  return function(item)
    local locations = fixes.latest(item)
    if locations and locations[1] and locations[1].role == "primary" then
      local target = fixes.target(locations[1])
      local first, file, lines = resolve(target)
      if first then return first, file, lines, target end
    end
    local first, file, lines = resolve(item)
    return first, file, lines, item
  end
end

function M.source_resolver() return M.review_resolver(nil, true) end

return M
