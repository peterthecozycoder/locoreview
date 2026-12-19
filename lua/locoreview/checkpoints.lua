-- File checkpoints are local to one checkout, review file and comparison.
local store = require("locoreview.checkpoint_store")
local M = { snapshot = store.snapshot }
local uv = vim.uv
local fs = require("locoreview.fs")
local diff = require("locoreview.git_diff")
local sha = store.digest
local stale = "Review changed. Press R to refresh."

local function git(ctx, ...)
  local result = vim.system({ "git", "-C", ctx.root, ... }):wait()
  if result.code ~= 0 then return nil, result.stderr end
  return result.stdout
end

local function revision(ctx, ref)
  local out, err = git(ctx, "rev-parse", "--verify", "--end-of-options", ref .. "^{commit}")
  if not out then return nil, err end
  return vim.trim(out)
end

local function comparison(ctx)
  local head, err = revision(ctx, "HEAD")
  if not head then return nil, err end
  local ref, detail = git(ctx, "symbolic-ref", "-q", "HEAD")
  if not ref and detail ~= "" then return nil, detail end
  local base
  if ctx.base then
    base, err = revision(ctx, ctx.base)
    if not base then return nil, err end
  end
  return { head = head, branch = ref and vim.trim(ref) or "detached:" .. head, base = base }
end

local function absent() return { present = false, kind = "deleted", mode = "000000" } end

-- Read the link itself. Reject symlinked ancestors, including paths replaced
-- by a link since the diff was displayed.
local function working(ctx, path, cached)
  local name = ctx.root .. "/" .. path
  local parent = vim.fs.dirname(name)
  if parent ~= ctx.root then
    local real, err, code = uv.fs_realpath(parent)
    if code == "ENOENT" then return absent() end
    if real ~= parent then return nil, err or "Unsafe review path: " .. path end
  end
  local stat, err, code = uv.fs_lstat(name)
  if code == "ENOENT" then return absent() end
  if not stat then return nil, err end
  local link = stat.type == "link"
  if not link and stat.type ~= "file" then return nil, "Unsupported review target: " .. path end
  local stamp = { stat.dev, stat.ino, stat.size, stat.mode, stat.mtime, stat.ctime }
  if cached and vim.deep_equal(stamp, cached.stamp) then return cached end
  local bytes
  if link then
    bytes = uv.fs_readlink(name)
  else
    bytes = fs.read(name)
  end
  if not bytes then return nil, "Cannot read " .. path end
  return {
    stamp = stamp,
    present = true,
    kind = stat.type,
    mode = link and "120000" or (bit.band(stat.mode, 64) ~= 0 and "100755" or "100644"),
    digest = sha(bytes),
    line_count = not bytes:find("%z") and vim.fn.count(bytes, "\n") + (bytes:match("[^\n]$") and 1 or 0) or nil,
  },
    nil,
    bytes
end

-- Read immutable identities in batches. Read blobs on demand for marking or expanding context.
local function committed(view, files)
  local targets = {}
  for first = 1, #files, 128 do
    local args = { "--literal-pathspecs", "ls-tree", "-z", view.rev.head, "--" }
    for i = first, math.min(first + 127, #files) do
      local path = files[i].file
      targets[path] = absent()
      table.insert(args, path)
    end
    local out, err = git(view.ctx, unpack(args))
    if not out then return nil, err end
    for mode, kind, oid, path in out:gmatch("(%d+) (%w+) (%x+)\t([^%z]+)%z") do
      if kind == "blob" then
        targets[path] = { present = true, kind = mode == "120000" and "link" or "file", mode = mode, oid = oid }
      elseif kind ~= "tree" then
        return nil, "Unsupported review target: " .. path
      end
    end
  end
  return targets
end

-- Only tracked targets count. A staged deletion can leave an untracked
-- copy on disk, even after the deletion is committed.
local function tracked_paths(ctx, paths)
  local tracked = {}
  for first = 1, #paths, 128 do
    local args = { "--literal-pathspecs", "ls-files", "-z", "--" }
    vim.list_extend(args, paths, first, math.min(first + 127, #paths))
    local out, err = git(ctx, unpack(args))
    if not out then return nil, err end
    for path in out:gmatch("([^%z]+)%z") do
      tracked[path] = true
    end
  end
  return tracked
end

local function checkout_target(ctx, file, cached, tracked)
  if not tracked then
    local err
    tracked, err = tracked_paths(ctx, { file.file })
    if not tracked then return nil, err end
  end
  if not tracked[file.file] then return absent() end
  return working(ctx, file.file, cached)
end

local function matches(a, b)
  return a.present == b.present
    and a.kind == b.kind
    and a.mode == b.mode
    and (a.oid and a.oid == b.oid or not a.oid and a.digest == b.digest)
end

local function target_bytes(view, file, tracked)
  local target = view.targets[file.file]
  if view.rev.base then
    if not target.present then return "" end
    return git(view.ctx, "cat-file", "blob", target.oid)
  end
  local current, err, bytes = checkout_target(view.ctx, file, nil, tracked)
  if not current or not matches(current, target) then return nil, err or stale end
  return bytes or ""
end

local function since_mark(view, path, record, before)
  local after, err = target_bytes(view, { file = path }, view.tracked)
  if not after then return nil, err end
  return diff.between(record, before, path, view.targets[path], after, view.whitespace)
end

local function statuses(view, previous)
  local old_status = view.status
  view.status, view.hidden = {}, false
  for path, target in pairs(view.targets) do
    local source = view.sources[path] or path
    local record = view.records[source]
    local cached = previous and old_status[path] ~= "unreviewed" and vim.deep_equal(record, previous[source])
    local bytes
    if not cached then view.patches[path] = nil end
    if record and record.present and not cached then
      local err
      bytes, err = M.snapshot(view, record)
      if not bytes then
        require("locoreview.ui").notify(err, vim.log.levels.WARN)
        record = nil
      end
    end
    view.status[path] = not record and "unreviewed"
      or source == path and matches(target, record) and "reviewed"
      or "changed"
    -- Keep the exact snapshot intact so showing whitespace restores the change.
    if
      view.whitespace
      and view.status[path] == "changed"
      and source == path
      and target.present
      and record.present
      and record.mode == target.mode
    then
      if not cached then
        local patch, err = since_mark(view, path, record, bytes)
        if err then return nil, err end
        view.patches[path] = patch or false
      end
      if view.patches[path] == false then
        view.status[path], view.hidden = "reviewed", true
      end
    end
  end
  return true
end

local function committed_renames(view, missing, present)
  local rev = view.rev
  -- The full patch can be empty after a commit. Ask Git for rename evidence
  -- relative to the recorded HEAD, cached per revision.
  local renames, destinations = {}, {}
  for _, path in ipairs(missing) do
    local record = view.records[path]
    if not present[path] and record.present and record.head and record.head ~= rev.head then
      if not renames[record.head] then
        local out = git(view.ctx, "diff", "--name-status", "-z", "--diff-filter=R", "-M", record.head, rev.head, "--")
        local map = {}
        for from, to in (out or ""):gmatch("R%d+%z([^%z]+)%z([^%z]+)%z") do
          map[from] = to
        end
        renames[record.head] = map
      end
      local dest = renames[record.head][path]
      if dest and not view.records[dest] and not view.sources[dest] then
        if destinations[dest] == nil then
          destinations[dest] = path
        else
          destinations[dest] = false
        end
      end
    end
  end
  return destinations
end

-- Include reviewed files even when the original patch has disappeared.
local function candidates_for(view)
  local ctx, files = view.ctx, view.full
  local err
  local candidates, seen = vim.list_slice(files), {}
  for _, file in ipairs(files) do
    seen[file.file] = true
    local old = file.old_file
    if old ~= file.file and view.records[old] and view.records[old].present and not view.records[file.file] then
      view.sources[file.file] = old
      seen[old] = true
    end
  end
  local missing = {}
  for path in pairs(view.records) do
    if not seen[path] then table.insert(missing, path) end
  end
  local present
  if not view.rev.base then
    present, err = tracked_paths(ctx, vim.list_extend(vim.tbl_keys(seen), missing))
    if not present then return nil, err end
    view.tracked = present
  else
    local extras = {}
    for _, path in ipairs(missing) do
      table.insert(extras, { file = path })
    end
    local blobs
    blobs, err = committed(view, extras)
    if not blobs then return nil, err end
    present = {}
    for path, blob in pairs(blobs) do
      present[path] = blob.present
    end
  end
  local renamed = committed_renames(view, missing, present)
  local destinations = {}
  for dest, source in pairs(renamed) do
    if source then
      if dest:find("[\r\n]") then return nil, "Review paths cannot contain line breaks" end
      if not seen[dest] then table.insert(destinations, dest) end
      view.sources[dest] = source
      seen[source] = true
    end
  end
  if view.tracked and #destinations > 0 then
    local added
    added, err = tracked_paths(ctx, destinations)
    if not added then return nil, err end
    view.tracked = vim.tbl_extend("force", view.tracked, added)
  end
  local paths = vim.list_extend(missing, destinations)
  table.sort(paths)
  for _, path in ipairs(paths) do
    if not seen[path] then
      table.insert(candidates, { file = path, extra = true })
      seen[path] = true
    end
  end
  return candidates
end

-- Pin both revisions. For a mutable checkout, bracket target reads with
-- identical patches so a concurrent edit cannot silently advance the mark.
function M.capture(ctx, previous, whitespace)
  if whitespace == nil then whitespace = require("locoreview.config").get().ignore_whitespace end
  local rev, err = comparison(ctx)
  if not rev then return nil, err end
  local files
  files, err = diff.parse(rev.base, rev.head, whitespace)
  if not files then return nil, err end
  local key = sha(table.concat({ ctx.review_file, rev.branch, ctx.base or "" }, "\0"))
  local dir = ctx.dir .. "/reviews/" .. key
  local view = { ctx = ctx, rev = rev, dir = dir, path = dir .. "/manifest.json", targets = {}, files = files }
  view.whitespace, view.patches = whitespace, {}
  view.records, err = store.load(view)
  if not view.records then return files, err end
  view.full, view.sources = files, {}
  view.candidates, err = candidates_for(view)
  if not view.candidates then return files, err end
  if rev.base then
    view.targets, err = committed(view, view.candidates)
    if not view.targets then return files, err end
  else
    local cache = previous and previous.dir == dir and previous.targets or {}
    for _, file in ipairs(view.candidates) do
      local path = file.file
      view.targets[path], err = checkout_target(ctx, file, cache[path], view.tracked)
      if not view.targets[path] then return files, err end
    end
    if #files > 0 then
      local check = diff.parse(nil, rev.head, whitespace)
      if not check or #check ~= #files then return files, stale end
      for i, file in ipairs(files) do
        if file.diff_hash ~= check[i].diff_hash then return files, stale end
      end
    end
  end
  local ok
  ok, err = statuses(view)
  if not ok then return files, err end
  return files, nil, view
end

function M.context_lines(view, file)
  local bytes, err = target_bytes(view, file, view.tracked)
  if not bytes then return nil, err end
  if bytes:find("%z") then return nil, "Cannot expand binary content" end
  local lines = vim.split(bytes, "\r?\n")
  if lines[#lines] == "" then table.remove(lines) end
  return lines
end

function M.incremental(view)
  local files = {}
  view.extra, view.unavailable = 0, 0
  for _, file in ipairs(view.candidates) do
    local path = file.file
    local status = view.status[path]
    local patch
    if status == "unreviewed" then
      if file.extra then
        view.unavailable = view.unavailable + 1
      else
        patch = file
      end
    elseif status == "changed" then
      local record = view.records[view.sources[path] or path]
      patch = view.patches[path]
      if not patch then
        local before, err = ""
        if record.present then
          before, err = M.snapshot(view, record)
        end
        if not before then return nil, err end
        patch, err = since_mark(view, path, record, before)
        if err then return nil, err end
      end
      if patch and file.extra then
        patch.extra = true
        view.extra = view.extra + 1
      end
    end
    if patch then table.insert(files, patch) end
  end
  return files
end

local function mutate(view, file, undo, records)
  local path = file and file.file
  local source = path and view.sources[path]
  if source and not vim.deep_equal(records[source], view.records[source]) then return nil, stale end
  if
    path and not vim.deep_equal(records[path], view.records[path])
    or not path and not vim.deep_equal(records, view.records)
  then
    return nil, stale
  end
  local ctx = view.ctx
  if not vim.deep_equal(comparison(ctx), view.rev) then return nil, stale end
  if not path then
    records = {}
  elseif undo then
    records[path] = nil
  else
    local target = view.targets[path]
    local bytes, err = target_bytes(view, file)
    if not bytes then return nil, err end
    local record = {
      path = path,
      old_path = file.old_file,
      kind = target.kind,
      mode = target.mode,
      present = target.present,
      oid = target.oid,
      head = view.rev.head,
      timestamp = os.time(),
    }
    if target.present then
      local ok, detail = store.write_snapshot(view, record, bytes)
      if not ok then return nil, detail end
    end
    if source then records[source] = nil end
    records[path] = record
  end
  return records
end

local function update(view, file, undo)
  local records, err = store.update(view, function(current) return mutate(view, file, undo, current) end)
  if not records then return nil, err end
  local previous = view.records
  if file then
    view.sources[file.file] = nil
  else
    view.sources = {}
  end
  view.records = records
  return statuses(view, previous)
end

function M.update(view, file, undo)
  if not file or not view.targets[file.file] then return nil, "No reviewable file" end
  return update(view, file, undo)
end

function M.reset(view) return update(view) end

return M
