local M = {}

local config = require("locoreview.config")
local git = require("locoreview.git")

local function absolute_path(path)
  if not path or path == "" then return false end
  return path:sub(1, 1) == "/"
end

-- mkdir -p can race when two sessions first create the state directory.
function M.mkdir(dir, mode)
  if vim.fn.isdirectory(dir) == 1 then return true end
  local parent = vim.fs.dirname(dir)
  if parent and parent ~= dir and not M.mkdir(parent, mode) then return false end
  local created, _, code = vim.uv.fs_mkdir(dir, mode)
  return created or (code == "EEXIST" and vim.fn.isdirectory(dir) == 1)
end

local function ensure_parent_dir(path)
  local dir = path:match("^(.*)/[^/]+$")
  if not dir or dir == "" then return true end

  return M.mkdir(dir, 493)
end

function M.review_file_path(root)
  root = root or git.repo_root(vim.fn.getcwd())
  if not root then return nil end

  local cfg = config.get()
  local review_file = (cfg and cfg.review_file) or "review.md"
  if absolute_path(review_file) then return review_file end
  return root .. "/" .. review_file
end

function M.stamp(path)
  local stat = vim.uv.fs_stat(path)
  return stat and table.concat({ stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }, "/") or ""
end

function M.exists(path)
  local file = io.open(path or "", "r")
  if file then
    file:close()
    return true
  end
  return false
end

function M.read(path)
  local file = io.open(path or "", "r")
  if not file then return nil end
  local content = file:read("*a")
  file:close()
  return content
end

function M.write(path, content, mode)
  if not path or path == "" then return false end
  if not ensure_parent_dir(path) then return false end

  local suffix = vim.fn.tempname():match("[^/]+$")
  local tmp = path .. ".tmp." .. suffix
  local file = io.open(tmp, "w")
  if not file then return false end
  if mode and not vim.uv.fs_chmod(tmp, mode) then
    file:close()
    os.remove(tmp)
    return false
  end
  local written = file:write(content or "")
  local closed = file:close()
  if written and closed and os.rename(tmp, path) then return true end
  os.remove(tmp)
  return false
end

-- Serialize plugin writers across Neovim processes, including first creation.
function M.with_lock(path, callback, attempts)
  if not ensure_parent_dir(path) then return nil, "unable to create review directory" end
  local lock = path .. ".lock"
  local fd, err, code
  attempts = attempts or 26
  for attempt = 1, attempts do
    fd, err, code = vim.uv.fs_open(lock, "wx", 384)
    if fd or code ~= "EEXIST" then break end
    if attempt < attempts then vim.uv.sleep(10) end
  end
  if not fd and code == "EEXIST" then
    local pid = tonumber(M.read(lock))
    local owner = pid and (" (PID %d)"):format(pid) or ""
    return nil,
      "Review lock " .. lock .. owner .. " exists. Retry or remove it only after confirming no writer is active."
  end
  if not fd then return nil, "unable to lock review file: " .. tostring(err) end
  -- Diagnostic only. A PID can be reused, so never break a lock automatically.
  vim.uv.fs_write(fd, tostring(vim.fn.getpid()), 0)
  local ok, result, detail = pcall(callback)
  vim.uv.fs_close(fd)
  vim.uv.fs_unlink(lock)
  if not ok then return nil, result end
  return result, detail
end

function M.ensure_file(path, initial_content)
  if M.exists(path) then return true end
  return M.with_lock(
    path,
    function() return M.exists(path) or M.write(path, initial_content or "# Review Comments\n\n") end
  )
end

return M
