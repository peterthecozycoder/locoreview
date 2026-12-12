-- Private, content-addressed snapshots. Publish the manifest last, under
-- the comparison lock, so readers never see a partially written record.
local M = {}
local fs = require("locoreview.fs")
local uv = vim.uv
-- Neovim 0.10 rejects blobs in sha256(). Use one encoding for all keys and
-- snapshot bytes on those builds, preserving existing hashes elsewhere.
local hashes_blobs = pcall(vim.fn.sha256, "\0")
function M.digest(bytes) return vim.fn.sha256(hashes_blobs and bytes or vim.base64.encode(bytes)) end

local kinds = { ["100644"] = "file", ["100755"] = "file", ["120000"] = "link", ["000000"] = "deleted" }

local function valid_record(path, record)
  if
    type(path) ~= "string"
    or path == ""
    or path:find("[\r\n%z]")
    or path:sub(1, 1) == "/"
    or ("/" .. path .. "/"):find("/../", 1, true)
  then
    return false
  end
  if
    type(record) ~= "table"
    or record.path ~= path
    or type(record.head) ~= "string"
    or not record.head:match("^%x+$")
    or not kinds[record.mode]
    or record.kind ~= kinds[record.mode]
  then
    return false
  end
  if record.kind == "deleted" then return record.present == false and record.snapshot == nil end
  return record.present == true
    and type(record.digest) == "string"
    and #record.digest == 64
    and record.digest:match("^%x+$")
    and record.snapshot == record.digest .. ".snap"
end

function M.load(view)
  local _, err, code = uv.fs_lstat(view.path)
  if code == "ENOENT" then return {} end
  if err then return nil, err end
  local ok, data = pcall(vim.json.decode, fs.read(view.path) or "")
  if not ok or type(data) ~= "table" or data.version ~= 1 or type(data.files) ~= "table" then
    return nil, "Cannot read review checkpoints: " .. view.path
  end
  for path, record in pairs(data.files) do
    if not valid_record(path, record) then return nil, "Invalid review checkpoint in " .. view.path end
  end
  return data.files
end

function M.snapshot(view, record)
  local bytes = fs.read(view.dir .. "/" .. record.snapshot)
  if bytes and M.digest(bytes) == record.digest then return bytes end
  return nil, "Missing or damaged review snapshot for " .. record.path
end

local function cleanup(view, records)
  local keep = {}
  for _, record in pairs(records) do
    if record.snapshot then keep[record.snapshot] = true end
  end
  for name in vim.fs.dir(view.dir) do
    if name:match("^%x+%.snap$") and not keep[name] then uv.fs_unlink(view.dir .. "/" .. name) end
  end
end

function M.write_snapshot(view, record, bytes)
  record.digest = M.digest(bytes)
  record.snapshot = record.digest .. ".snap"
  if not fs.write(view.dir .. "/" .. record.snapshot, bytes, 384) then return nil, "Cannot save review snapshot" end
  return true
end

function M.update(view, mutate)
  if not fs.mkdir(view.dir, 448) then return nil, "Cannot create review checkpoint directory" end
  return fs.with_lock(view.path, function()
    local original, err = M.load(view)
    if not original then return nil, err end
    local records
    records, err = mutate(vim.tbl_extend("force", {}, original))
    if not records then return nil, err end
    if not fs.write(view.path, vim.json.encode({ version = 1, files = records }), 384) then
      cleanup(view, original)
      return nil, "Cannot save review checkpoints"
    end
    cleanup(view, records)
    return records
  end)
end

return M
