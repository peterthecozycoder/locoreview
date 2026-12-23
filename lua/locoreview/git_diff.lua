---@class Locoreview.DiffLine
---@field type "add"|"remove"|"context"|"marker"
---@field text string Includes the diff prefix.
---@field old_line? integer
---@field new_line? integer
---@field crlf? boolean

---@class Locoreview.Hunk
---@field header string
---@field old_start integer
---@field old_count integer
---@field new_start integer
---@field new_count integer
---@field lines Locoreview.DiffLine[]

---@class Locoreview.FileDiff
---@field file string Repository-relative path.
---@field old_file string Original path before a rename.
---@field status "modified"|"added"|"deleted"|"renamed"|"binary"
---@field deleted? boolean
---@field metadata? string
---@field stats { added: integer, removed: integer }
---@field diff_hash string
---@field target? table Working tree metadata for an untracked file.
---@field hunks Locoreview.Hunk[]

local M = { context_size = 3 }

local git = require("locoreview.git")

-- Even with core.quotePath=false, Git C-quotes control characters, quotes
-- and backslashes. Decode the quoted path once.
local escapes = { a = "\a", b = "\b", t = "\t", n = "\n", v = "\v", f = "\f", r = "\r", ['"'] = '"', ["\\"] = "\\" }
local function path_text(path)
  if path:sub(1, 1) ~= '"' then return path end
  return (
    path:sub(2, -2):gsub("\\([0-7]?[0-7]?.)", function(code) return escapes[code] or string.char(tonumber(code, 8)) end)
  )
end

-- Non-renames have identical paths. Matching both copies handles spaces
-- (including " b/") and binary changes without --- / +++ headers.
local function same_path(header)
  local plain = header:match("^diff %-%-git a/(.*) b/%1$")
  if plain then return plain end
  local quoted = header:match('^diff %-%-git "a/(.*)" "b/%1"$')
  if quoted then return path_text('"' .. quoted .. '"') end
end

-- Parse "@@ -old_start[,old_count] +new_start[,new_count] @@ ..."
-- Returns nil if the line does not match the hunk header pattern.
local function parse_hunk_header(line)
  local os, oc, ns, nc = line:match("^@@ %-(%d+),(%d+) %+(%d+),(%d+) @@")
  if os then
    return { old_start = tonumber(os), old_count = tonumber(oc), new_start = tonumber(ns), new_count = tonumber(nc) }
  end
  local os2, oc2, ns2 = line:match("^@@ %-(%d+),(%d+) %+(%d+) @@")
  if os2 then
    return { old_start = tonumber(os2), old_count = tonumber(oc2), new_start = tonumber(ns2), new_count = 1 }
  end
  local os3, ns3, nc3 = line:match("^@@ %-(%d+) %+(%d+),(%d+) @@")
  if os3 then
    return { old_start = tonumber(os3), old_count = 1, new_start = tonumber(ns3), new_count = tonumber(nc3) }
  end
  local os4, ns4 = line:match("^@@ %-(%d+) %+(%d+) @@")
  if os4 then return { old_start = tonumber(os4), old_count = 1, new_start = tonumber(ns4), new_count = 1 } end
  return nil
end

-- Flush the current in-progress file into `files`.
local function flush(files, current, current_hunk, raw_for_hash)
  if not current then return end
  if current_hunk then
    current_hunk._old = nil
    current_hunk._new = nil
    table.insert(current.hunks, current_hunk)
  end
  current.diff_hash = vim.fn.sha256(table.concat(raw_for_hash, "\n"))
  table.insert(files, current)
end

local function command(whitespace)
  local cmd = {
    "git",
    "-c",
    "core.quotePath=false",
    "-c",
    "diff.suppressBlankEmpty=false",
    "diff",
    "--no-relative",
    "--no-ext-diff",
    "--no-textconv",
    "--find-renames",
    "--unified=" .. M.context_size,
    "--no-color",
    "--src-prefix=a/",
    "--dst-prefix=b/",
  }
  if whitespace then table.insert(cmd, whitespace == "trailing" and "--ignore-space-at-eol" or "-w") end
  return cmd
end

---@param base_ref string? Compare the merge base with head, or the working tree against head when nil.
---@param head string? Pinned target commit
---@param whitespace? boolean|"trailing"
---@param root string? Repository root if already known
---@param previous Locoreview.FileDiff[]? Earlier patches with the same whitespace setting
---@return Locoreview.FileDiff[]? files, string? error
function M.parse(base_ref, head, whitespace, root, previous)
  if whitespace == nil then whitespace = require("locoreview.config").get().ignore_whitespace end
  local cmd = command(whitespace)
  head = head or "HEAD"
  table.insert(cmd, base_ref and base_ref .. "..." .. head or head)
  table.insert(cmd, "--")

  local raw, err = git.run(cmd)
  if not raw then return nil, err or "git diff failed" end

  local files, detail = M.parse_lines(raw)
  if base_ref or not files then return files, detail end
  root = root or git.repo_root()
  local result = vim.system({ "git", "ls-files", "--others", "--exclude-standard", "-z" }, { cwd = root }):wait()
  if result.code ~= 0 then return nil, result.stderr end
  local review = require("locoreview.fs").review_file_path(root)
  local checkout = require("locoreview.checkout")
  local seen = {}
  for _, file in ipairs(files) do
    seen[file.file] = true
  end
  for path in result.stdout:gmatch("([^%z]+)%z") do
    local name = root .. "/" .. path
    -- A staged deletion takes precedence over a leftover copy at the same path.
    if not seen[path] and name ~= review and name ~= review .. ".lock" and not path:match("/$") then
      if path:find("[\r\n]") then return nil, "Review paths cannot contain line breaks" end
      local target, why, bytes = checkout.working({ root = root }, path)
      if not target then return nil, why end
      if target.present then
        -- Always read and hash the file. Only reuse the patch after verifying its identity.
        local hash = path .. ":" .. target.mode .. ":" .. target.digest
        local file = previous and previous[#files + 1]
        if not file or file.diff_hash ~= hash then
          file = M.between({ path = path, present = false, mode = "000000" }, "", path, target, bytes, whitespace)
          file.untracked, file.baseline, file.target, file.diff_hash = true, nil, target, hash
        end
        table.insert(files, file)
      end
    end
  end
  return files
end

function M.parse_lines(raw)
  local files = {}
  local current = nil -- FileDiff being built
  local current_hunk = nil -- Hunk being built
  local in_header = false -- true while parsing file header (before first @@)
  local raw_for_hash = {} -- raw diff lines for the current file

  for _, raw_line in ipairs(raw) do
    local line = raw_line:gsub("\r$", "")
    -- ── New file section ────────────────────────────────────────────────────
    if line:match("^diff %-%-git ") then
      flush(files, current, current_hunk, raw_for_hash)
      current_hunk = nil
      raw_for_hash = { line }
      in_header = true

      local path = same_path(line)
      current = {
        file = path or "",
        old_file = path or "",
        status = "modified",
        stats = { added = 0, removed = 0 },
        hunks = {},
        diff_hash = "",
      }
    elseif current then
      table.insert(raw_for_hash, raw_line)

      -- ── Transition from header → hunk mode on @@ ─────────────────────────
      if in_header and line:match("^@@ ") then
        in_header = false
        -- fall through immediately to hunk-header processing below
      end

      -- ── File header parsing ───────────────────────────────────────────────
      if in_header then
        if line:match("^new file mode") then
          current.status = "added"
        elseif line:match("^deleted file mode") then
          current.status = "deleted"
          current.deleted = true
        elseif line:match("^rename from ") then
          current.status = "renamed"
          current.old_file = path_text(line:sub(13))
        elseif line:match("^rename to ") then
          current.file = path_text(line:sub(11))
        elseif line:match("^old mode ") then
          current.old_mode = line:sub(10)
        elseif line:match("^new mode ") then
          current.metadata = current.old_mode .. " → " .. line:sub(10)
        elseif line:match("^Binary files") then
          current.status = "binary"
        end

      -- ── Hunk header ───────────────────────────────────────────────────────
      elseif line:match("^@@ ") then
        if current_hunk then
          current_hunk._old = nil
          current_hunk._new = nil
          table.insert(current.hunks, current_hunk)
        end
        local hh = parse_hunk_header(line)
        if hh then
          current_hunk = {
            header = line,
            old_start = hh.old_start,
            old_count = hh.old_count,
            new_start = hh.new_start,
            new_count = hh.new_count,
            lines = {},
            _old = hh.old_start,
            _new = hh.new_start,
          }
        else
          current_hunk = nil
        end

      -- ── Hunk content ──────────────────────────────────────────────────────
      elseif current_hunk and line:match("^\\") then
        table.insert(current_hunk.lines, { type = "marker", text = line })
      elseif current_hunk then
        local ch = line:sub(1, 1)
        if ch == "+" then
          table.insert(current_hunk.lines, {
            type = "add",
            text = line,
            crlf = line ~= raw_line or nil,
            new_line = current_hunk._new,
          })
          current_hunk._new = current_hunk._new + 1
          current.stats.added = current.stats.added + 1
        elseif ch == "-" then
          table.insert(current_hunk.lines, {
            type = "remove",
            text = line,
            old_line = current_hunk._old,
            crlf = line ~= raw_line or nil,
          })
          current_hunk._old = current_hunk._old + 1
          current.stats.removed = current.stats.removed + 1
        elseif ch == " " then
          table.insert(current_hunk.lines, {
            type = "context",
            text = line,
            old_line = current_hunk._old,
            new_line = current_hunk._new,
          })
          current_hunk._old = current_hunk._old + 1
          current_hunk._new = current_hunk._new + 1
        end
      end
    end
  end

  flush(files, current, current_hunk, raw_for_hash)
  for _, file in ipairs(files) do
    if file.file == "" or file.old_file == "" then return nil, "Could not read a file path from the Git patch" end
    if file.file:find("[\r\n]") or file.old_file:find("[\r\n]") then
      return nil, "Review paths cannot contain line breaks"
    end
  end
  return files
end

-- Use Neovim's xdiff binding so private snapshots never need temporary paths.
function M.between(record, before, path, target, after, whitespace)
  if whitespace == nil then whitespace = require("locoreview.config").get().ignore_whitespace end
  local renamed = record.path ~= path
  local binary = before:find("%z") or after:find("%z")
  local raw = { "diff --git a/file b/file" }
  if not binary then
    local unified = (vim.text and vim.text.diff or vim.diff)(before, after, {
      result_type = "unified",
      ctxlen = M.context_size,
      ignore_whitespace = whitespace == true,
      ignore_whitespace_change_at_eol = whitespace == "trailing",
    })
    vim.list_extend(raw, vim.split(unified, "\n", { plain = true }))
  end
  local file = M.parse_lines(raw)[1]
  file.file, file.old_file = path, record.path
  file.deleted = not target.present
  file.status = binary and "binary"
    or renamed and "renamed"
    or file.deleted and "deleted"
    or not record.present and "added"
    or "modified"
  if record.mode ~= target.mode then file.metadata = record.mode .. " → " .. target.mode end
  if #file.hunks == 0 and not binary and not renamed and not file.metadata then return nil end
  if #file.hunks > 0 then file.baseline = vim.split(before, "\r?\n") end
  return file
end

return M
