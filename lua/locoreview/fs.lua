local M = {}

local config = require("locoreview.config")

local function has_vim()
  return type(vim) == "table"
end

local function current_cwd()
  if has_vim() and vim.fn and vim.fn.getcwd then
    return vim.fn.getcwd()
  end
  local p = io.popen("pwd")
  if not p then
    return nil
  end
  local cwd = p:read("*l")
  p:close()
  return cwd
end

local function absolute_path(path)
  if not path or path == "" then
    return false
  end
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
  if not dir or dir == "" then
    return true
  end

  if has_vim() and vim.uv then
    return M.mkdir(dir, 493)
  end

  local ok = os.execute("mkdir -p '" .. dir:gsub("'", "'\"'\"'") .. "'")
  return ok == true or ok == 0
end

function M.repo_root()
  if has_vim() and vim.fn and vim.fn.systemlist then
    local out = vim.fn.systemlist({ "git", "rev-parse", "--show-toplevel" })
    if vim.v and vim.v.shell_error == 0 and out[1] and out[1] ~= "" then
      return out[1]
    end
    return nil
  end

  local p = io.popen("git rev-parse --show-toplevel 2>/dev/null")
  if not p then
    return nil
  end
  local root = p:read("*l")
  p:close()
  if not root or root == "" then
    return nil
  end
  return root
end

function M.review_file_path(root)
  root = root or M.repo_root() or current_cwd()
  if not root then
    return nil
  end

  local cfg = config.get()
  local review_file = (cfg and cfg.review_file) or "review.md"
  if absolute_path(review_file) then
    return review_file
  end
  return root .. "/" .. review_file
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
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()
  return content
end

function M.write(path, content)
  if not path or path == "" then
    return false
  end
  if not ensure_parent_dir(path) then
    return false
  end

  local suffix = has_vim() and vim.fn and vim.fn.tempname and vim.fn.tempname():match("[^/]+$")
    or tostring(os.time())
  local tmp = path .. ".tmp." .. suffix
  local file = io.open(tmp, "w")
  if not file then return false end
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
  if not fd then return nil, "unable to lock review file: " .. tostring(err) end
  local ok, result, detail = pcall(callback)
  vim.uv.fs_close(fd)
  vim.uv.fs_unlink(lock)
  if not ok then return nil, result end
  return result, detail
end

function M.ensure_file(path, initial_content)
  if M.exists(path) then
    return true
  end
  return M.with_lock(path, function()
    return M.exists(path) or M.write(path, initial_content or "# Review Comments\n\n")
  end)
end

return M
