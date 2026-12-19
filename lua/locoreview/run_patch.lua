-- Capture worktree content, including new non-ignored files. Neither the
-- temporary index nor its loose objects should end up in the user's .git.
local M = {}
local fs = require("locoreview.fs")
local diff = require("locoreview.git_diff")

local function tree(run, git)
  local cmd = { "git", "add", "-A", "--", "." }
  local prefix = run.root .. "/"
  if vim.startswith(run.review_file, prefix) then
    local path = run.review_file:sub(#prefix + 1)
    for _, suffix in ipairs({ "", ".lock" }) do
      table.insert(cmd, ":(exclude,top,literal)" .. path .. suffix)
    end
  end
  -- Refresh stat information in the private copy even for tracked files
  -- flagged assume-unchanged. The checkout's index keeps its original flags.
  git({ "git", "update-index", "-q", "--really-refresh" })
  git(cmd)
  return vim.trim(git({ "git", "write-tree" }))
end

-- tempname lives under this worker's private Neovim temp directory.
function M.begin(run)
  -- Leave time for Git cleanup and agent exec within start_worker's 3s
  -- acknowledgement window. A slow snapshot must not cancel the assignment.
  local deadline = vim.uv.hrtime() + 1.25e9
  local env
  local function git(cmd)
    local timeout = math.floor((deadline - vim.uv.hrtime()) / 1e6)
    if timeout <= 0 then error("Checkout snapshot timed out", 0) end
    local args =
      { "git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.splitIndex=false" }
    vim.list_extend(args, cmd, 2)
    local result = vim.system(args, { env = env }):wait(timeout)
    if not result or result.code == 124 then error("Checkout snapshot timed out", 0) end
    if result.code ~= 0 then error(vim.trim(result.stderr), 0) end
    return result.stdout
  end
  local paths = git({ "git", "rev-parse", "--path-format=absolute", "--git-path", "objects", "--git-path", "index" })
  local objects, index = paths:match("^([^\n]+)\n([^\n]+)\n")
  local tmp = vim.fn.tempname()
  assert(vim.uv.fs_mkdir(tmp, 448))
  env = {
    GIT_INDEX_FILE = tmp .. "/index",
    GIT_OBJECT_DIRECTORY = tmp .. "/objects",
    GIT_ALTERNATE_OBJECT_DIRECTORIES = objects,
  }
  assert(vim.uv.fs_mkdir(env.GIT_OBJECT_DIRECTORY, 448))
  -- Reuse the stat cache for unchanged files in large checkouts.
  if vim.uv.fs_stat(index) then assert(vim.uv.fs_copyfile(index, env.GIT_INDEX_FILE)) end
  local before = tree(run, git)
  return function(dir)
    deadline = vim.uv.hrtime() + 30e9
    local after = tree(run, git)
    local cmd = diff.command(false)
    vim.list_extend(cmd, { before, after, "--" })
    local patch = git(cmd)
    local files = assert(diff.parse_lines(vim.split(patch, "\n", { plain = true })))
    local stats = { count = #files, added = 0, removed = 0, digest = vim.fn.sha256(patch) }
    for _, file in ipairs(files) do
      stats.added = stats.added + file.stats.added
      stats.removed = stats.removed + file.stats.removed
    end
    assert(fs.write(dir .. "/changes.patch", patch, 384), "Could not save run changes")
    return stats
  end
end

function M.read(dir, run)
  if not run.patch then return nil, run.patch_error or "No saved changes for this run" end
  local raw = fs.read(dir .. "/changes.patch")
  if not raw or vim.fn.sha256(raw) ~= run.patch.digest then return nil, "Saved run changes are missing or damaged" end
  return diff.parse_lines(vim.split(raw, "\n", { plain = true }))
end

return M
