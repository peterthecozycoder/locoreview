-- Agent coordinates are hints. Only persist anchors captured from the checkout.
local M = {}
local anchor = require("locoreview.anchor")
local roles = { primary = 1, related = 2, test = 3 }
local function path_ok(file)
  if type(file) ~= "string" or #file > 2048 or file:find("[%c\\:]") then return false end
  for part in (file .. "/"):gmatch("(.-)/") do
    if part == "" or part == "." or part == ".." or part:lower() == ".git" then return false end
  end
  return true
end

local function valid(loc)
  return type(loc) == "table"
    and roles[loc.role]
    and path_ok(loc.file)
    and type(loc.start_line) == "number"
    and loc.start_line >= 1
    and loc.start_line % 1 == 0
    and type(loc.end_line) == "number"
    and loc.end_line >= loc.start_line
    and loc.end_line % 1 == 0
    and loc.end_line - loc.start_line < 200
end

function M.saved(locations)
  if type(locations) ~= "table" or not vim.islist(locations) or #locations > 12 then return false end
  for _, loc in ipairs(locations) do
    if not valid(loc) or not anchor.valid(loc.anchor) or #loc.anchor.selected ~= loc.end_line - loc.start_line + 1 then
      return false
    end
  end
  return true
end

function M.target(loc)
  return { file = loc.file, line = loc.start_line, end_line = loc.end_line, line_ref = "new", anchor = loc.anchor }
end

function M.latest(item)
  local r = item.replies and item.replies[#item.replies]
  if r and r.status == "finished" and (r.outcome == "addressed" or r.outcome == "already_fixed") then
    return r.locations
  end
end

local function reader(root, snapshot)
  local cache = {}
  return function(file)
    if not path_ok(file) then return end
    if cache[file] ~= nil then return cache[file] or nil end
    cache[file] = false
    local path = vim.fs.normalize(root .. "/" .. file, { expand_env = false })
    local stat = vim.uv.fs_stat(path)
    if
      not stat
      or stat.type ~= "file"
      or stat.size > 4194304
      or vim.fs.normalize(vim.uv.fs_realpath(path) or "", { expand_env = false }) ~= path
    then
      return
    end
    if not snapshot then
      local listing = vim
        .system(
          { "git", "--literal-pathspecs", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", file },
          { cwd = root }
        )
        :wait()
      if listing.code ~= 0 or listing.stdout ~= file .. "\0" then return end
    end
    local ok, lines = pcall(vim.fn.readfile, path)
    if not ok then return end
    for _, line in ipairs(lines) do
      if line:find("\n", 1, true) then return end
    end
    cache[file] = lines
    return lines
  end
end

-- Keep only the files containing assigned lines in worker memory.
function M.before(run)
  local read = reader(vim.uv.fs_realpath(run.root), true)
  local before, selected = {}, {}
  for _, c in ipairs(run.comments) do
    selected[c.id] = c.thread
  end
  for _, item in ipairs(require("locoreview.store").load(run.review_file) or {}) do
    if selected[item.id] and (not item.thread or selected[item.id] == item.thread) then
      local prior = M.latest(item)
      local target = prior and prior[1] and prior[1].role == "primary" and M.target(prior[1]) or item
      if target.line_ref ~= "old" and target.anchor then
        local lines = read(target.file)
        local first = anchor.resolve(target, lines)
        if first then
          before[item.id] = { file = target.file, lines = lines, first = first, count = #target.anchor.selected }
        end
      end
    end
  end
  return before
end

local function changes(old, new)
  local diff = vim.text and vim.text.diff or vim.diff
  return diff(table.concat(old, "\n") .. "\n", table.concat(new, "\n") .. "\n", { result_type = "indices" })
end

function M.checkout(root) return reader(vim.uv.fs_realpath(root)) end

function M.capture(read, result, before, locations)
  local found, seen = {}, {}
  local function add(loc, inferred)
    if not valid(loc) or #found >= 12 then return end
    local key = loc.file .. ":" .. loc.start_line .. ":" .. loc.end_line
    if seen[key] then return end
    local lines = read(loc.file)
    if not lines or not lines[loc.end_line] then return end
    if not inferred and result.outcome == "addressed" then
      if not vim.tbl_contains(result.files, loc.file) then return end
      if before and before.file == loc.file then
        local overlaps = false
        for _, h in ipairs(changes(before.lines, lines)) do
          if h[4] > 0 and h[3] <= loc.end_line and h[3] + h[4] > loc.start_line then overlaps = true end
        end
        if not overlaps then return end
      end
    end
    local captured = anchor.capture(lines, loc.start_line, loc.end_line)
    if #vim.json.encode(captured) > 32768 then return end
    local entry = {
      file = loc.file,
      start_line = loc.start_line,
      end_line = loc.end_line,
      role = loc.role,
      anchor = captured,
      inferred = inferred,
    }
    seen[key] = true
    table.insert(found, entry)
  end
  if type(locations) == "table" and vim.islist(locations) and #locations <= 12 then
    for _, role in ipairs({ "primary", "related", "test" }) do
      for _, loc in ipairs(locations) do
        if type(loc) == "table" and loc.role == role then add(loc) end
      end
    end
  end
  if
    before
    and not before.concurrent
    and result.outcome == "addressed"
    and (not found[1] or found[1].role ~= "primary")
    and vim.tbl_contains(result.files, before.file)
  then
    local lines = read(before.file)
    if lines then
      for _, h in ipairs(changes(before.lines, lines)) do
        -- Only replace the exact reviewed span. A larger rewrite is ambiguous.
        if h[1] == before.first and h[2] == before.count and h[4] > 0 then
          add({ file = before.file, start_line = h[3], end_line = h[3] + h[4] - 1, role = "primary" }, true)
          if found[#found] and found[#found].inferred then table.insert(found, 1, table.remove(found)) end
        end
      end
    end
  end
  if #found > 0 then return found end
end

return M
