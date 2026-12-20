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

function M.changes(old, new)
  local diff = vim.text and vim.text.diff or vim.diff
  return diff(table.concat(old, "\n") .. "\n", table.concat(new, "\n") .. "\n", { result_type = "indices" })
end

-- Return the best exact occurrence, retaining ties as ambiguous.
local function occurrence(item, lines, anchor)
  local full = #anchor.before + #anchor.after
  if score(lines, item.line, anchor) == full then return item.line, full end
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
  return winner, best
end

-- Match the two sides independently so an edit may grow, shrink, or
-- disappear entirely. A repeated boundary is insufficient evidence.
local function boundary(lines, block)
  if #block == 0 then return end
  local found
  for i, line in ipairs(lines) do
    if line == block[1] then
      local matches = true
      for j = 2, #block do
        if lines[i + j - 1] ~= block[j] then
          matches = false
          break
        end
      end
      if matches then
        if found then return nil, true end
        found = i
      end
    end
  end
  return found
end

local function surrounded(lines, anchor)
  local before = boundary(lines, anchor.before)
  local after = before and boundary(lines, anchor.after)
  if after then
    local first = before + #anchor.before
    if first <= after then return first, after - first end
  end
end

-- Only use a Git replacement if the saved text and all its context can
-- be verified on the old side and the edit covers exactly that selection.
local function replacement(item, lines, old, winner)
  if not old then return end
  local anchor = item.anchor
  local start, evidence = occurrence(item, old, anchor)
  if not start or evidence ~= #anchor.before + #anchor.after then return end
  local first, count, inserted
  for _, hunk in ipairs(M.changes(old, lines)) do
    if hunk[1] == start and hunk[2] == #anchor.selected then
      first, count = hunk[3], hunk[4]
    elseif hunk[2] == 0 and hunk[3] == winner and hunk[4] == #anchor.selected then
      inserted = winner
    end
  end
  -- A move closes the original gap too. Only follow a unique copy if the
  -- diff shows that exact selection being inserted at its new position.
  if count == 0 and inserted then return inserted, #anchor.selected end
  return first, count
end

local function trimmed(lines) return vim.tbl_map(vim.trim, lines) end

function M.resolve(item, lines, original)
  local anchor = item.anchor
  if not anchor then return item.line end
  if not lines then return end
  local winner, points = occurrence(item, lines, anchor)
  local full = #anchor.before + #anchor.after
  if item.line_ref == "old" or points == full then return winner end
  if points >= 0 and not winner then return end

  -- An unrelated copy can still contain the old text after a rewrite.
  -- Check the original surroundings before following a partial match.
  local first, count = surrounded(lines, anchor)
  if not first then
    -- A whole block can be reindented in the same edit as a rewrite.
    -- Preserve internal whitespace and prefer the exact text on ties.
    local normalized =
      { before = trimmed(anchor.before), selected = trimmed(anchor.selected), after = trimmed(anchor.after) }
    local contents = trimmed(lines)
    local line, matches = occurrence(item, contents, normalized)
    if matches > points and (matches > 0 or full == 0) then
      if not line or matches == full then return line end
      winner = line
    end
    first, count = surrounded(contents, normalized)
  end
  if first and count > 0 then
    if winner and winner >= first and winner + #anchor.selected <= first + count then return winner end
    return first, count
  end

  -- A nearby independent edit may have changed part of the context.
  if count == 0 and not winner then return end
  if original then
    local start, size = replacement(item, lines, original(), winner)
    -- HEAD may already include the edit. The review commit still has
    -- the pre-edit file when the original selection was committed.
    if not start and item.commit then
      start, size = replacement(item, lines, original(item.commit), winner)
    end
    if size == 0 then return end
    if start then return start, size end
  end
  if count ~= 0 then return winner end
end

-- An unset local 'autoread' inherits the global setting.
function M.refresh_buffer(buf)
  if not vim.api.nvim_buf_is_loaded(buf) or vim.bo[buf].modified then return end
  local autoread = vim.bo[buf].autoread
  if autoread == nil then autoread = vim.go.autoread end
  if autoread and vim.fn.filereadable(vim.api.nvim_buf_get_name(buf)) == 1 then vim.cmd("checktime " .. buf) end
end

-- Cache each side's file contents for one render. Only source navigation
-- consults loaded buffers; a Git diff describes disk or committed text.
function M.reader(base, use_buffers)
  local root
  local cache, old_rev = {}, nil
  return function(file, side, revision)
    local key = (revision or side) .. ":" .. file
    if cache[key] ~= nil then return cache[key] or nil end
    local lines
    if side == "old" or base then
      if not revision and side == "old" and base and not old_rev then
        local result = git.run({ "git", "merge-base", base, "HEAD" })
        if not result then return end
        old_rev = result[1]
      end
      local rev = revision or (side == "old" and old_rev) or "HEAD"
      lines = git.run({ "git", "show", rev .. ":" .. file })
    else
      root = root or git.repo_root(vim.fn.getcwd())
      local path = root .. "/" .. file
      local buf = use_buffers and vim.fn.bufnr(path) or -1
      if buf >= 0 and vim.api.nvim_buf_is_loaded(buf) then
        M.refresh_buffer(buf)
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

-- Extracting a function leaves its original file in place. Narrow the
-- candidates to files containing every saved line, then require one intact
-- block, including the context on both sides.
local function extracted(item, base, read)
  local anchor = item.anchor
  if #anchor.before == 0 or #anchor.after == 0 then return end
  local block = {}
  vim.list_extend(block, anchor.before)
  vim.list_extend(block, anchor.selected)
  vim.list_extend(block, anchor.after)
  local patterns = vim.tbl_filter(function(line) return vim.trim(line) ~= "" end, block)
  if #patterns < 3 then return end
  local cmd =
    { "git", "grep", "--full-name", "--all-match", "-IlFz", "-f", "-", base and "HEAD" or "--untracked", "--", ":/" }
  local result = vim.system(cmd, { stdin = table.concat(patterns, "\n") .. "\n" }):wait()
  if result.code ~= 0 then return end
  local first, file, contents
  for path in result.stdout:gmatch("[^%z]+") do
    if base then path = path:gsub("^HEAD:", "") end
    local lines = read(path, "new")
    if lines then
      local start, repeated = boundary(lines, block)
      if repeated or (first and start) then return end
      if start then
        if path == item.file then return end
        first, file, contents = start + #anchor.before, path, lines
      end
    end
  end
  return first, file, contents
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
    local first, count = M.resolve(
      item,
      contents,
      function(revision) return read(revision and item.file or file, "old", revision) end
    )
    if not first and side == "new" and item.id then
      local moved, path, lines = extracted(item, base, read)
      if moved then return moved, path, lines, item end
    end
    if count and count ~= #item.anchor.selected then
      item = vim.tbl_extend("force", item, { end_line = item.line + count - 1 })
    end
    return first, file, contents, item
  end
end

-- Keep the stored thread intact. The fourth result describes the displayed range.
function M.review_resolver(base, use_buffers)
  local resolve = M.resolver(base, use_buffers)
  local fixes = require("locoreview.fixes")
  return function(item)
    local locations = fixes.latest(item)
    if locations then
      local target = fixes.target(locations[1])
      local first, file, lines, adjusted = resolve(target)
      if first then return first, file, lines, adjusted or target end
    end
    local first, file, lines, adjusted = resolve(item)
    return first, file, lines, adjusted or item
  end
end

function M.source_resolver() return M.review_resolver(nil, true) end

return M
