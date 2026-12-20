local uv = vim.uv
local fs = require("locoreview.fs")
local sha = require("locoreview.checkpoint_store").digest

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

return { absent = absent, working = working }
