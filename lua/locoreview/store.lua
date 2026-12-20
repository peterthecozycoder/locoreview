local M = {}

local formatter = require("locoreview.formatter")
local fs = require("locoreview.fs")
local parser = require("locoreview.parser")
local types = require("locoreview.types")
local util = require("locoreview.util")

---@return Locoreview.Comment[]? items, string? error
function M.load(path)
  local target = path or fs.review_file_path()
  if not target then return nil, "unable to resolve review file path" end

  local content = fs.read(target)
  if content == nil then return nil, "unable to read review file" end

  local items, err = parser.parse(content)
  if not items then return nil, err end
  table.sort(items, function(a, b) return tonumber(a.id:sub(4)) < tonumber(b.id:sub(4)) end)
  return items
end

function M.save(path, items)
  local target = path or fs.review_file_path()
  if not target then return nil, "unable to resolve review file path" end

  -- Never overwrite unsaved manual edits to the review file.
  if type(vim) == "table" and vim.fn and vim.fn.bufnr then
    local buf = vim.fn.bufnr(target)
    if buf >= 0 and vim.bo[buf].modified then return nil, "save or discard changes to the review buffer first" end
  end

  local content = formatter.format(items or {})
  local ok = fs.write(target, content)
  if not ok then return nil, "failed to write review file" end
  if type(vim) == "table" and vim.fn and vim.fn.bufnr then
    local buf = vim.fn.bufnr(target)
    if buf >= 0 and vim.api.nvim_buf_is_loaded(buf) then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(content, "\n", { plain = true }))
      vim.bo[buf].modified = false
    end
  end
  return true
end

function M.next_id(items)
  local max_id = 0
  for _, item in ipairs(items or {}) do
    local n = tostring(item.id or ""):match("^RV%-(%d+)$")
    local parsed = tonumber(n)
    if parsed and parsed > max_id then max_id = parsed end
  end
  return string.format("RV-%04d", max_id + 1)
end

-- Display IDs can be reused after deletion. Agent replies and UI actions
-- share a stable thread identity from the moment a comment is created.
local function new_thread()
  return (vim.uv.random(16):gsub(".", function(byte) return string.format("%02x", byte:byte()) end))
end

function M.insert(items, fields)
  local updated_items = util.deepcopy(items or {})
  local ts = util.now_utc()
  local item_data = util.deepcopy(fields or {})
  item_data.id = M.next_id(updated_items)
  item_data.thread = new_thread()
  item_data.created_at = item_data.created_at or ts
  item_data.updated_at = ts
  local new_item, err = types.new_item(item_data)
  if not new_item then return nil, err end
  table.insert(updated_items, new_item)
  return updated_items, new_item
end

-- Shared by assignment invalidation and the final handoff check.
function M.same_request(before, current)
  for _, key in ipairs({
    "file",
    "line",
    "end_line",
    "line_ref",
    "anchor",
    "intent",
    "severity",
    "issue",
    "requested_change",
    "feedback",
  }) do
    if not vim.deep_equal(before[key], current[key]) then return false end
  end
  return true
end

local function unassign(item)
  item.assigned_to, item.assigned_run_uid = nil, nil
end

-- The full editor can correct any status directly. Quick actions use
-- transition() below to restrict changes to closing or reopening a comment.
function M.update(items, id, fields)
  local updated_items = util.deepcopy(items or {})
  for index, item in ipairs(updated_items) do
    if item.id == id then
      local previous = items[index]
      for key, value in pairs(fields or {}) do
        if key ~= "thread" then item[key] = value end
      end
      -- An omitted intent leaves it unchanged. An empty value clears the label.
      if item.intent == "" then item.intent = nil end
      item.updated_at = util.now_utc()
      local validated, err = types.new_item(item)
      if not validated then return nil, err end
      for key, value in pairs(validated) do
        item[key] = value
      end
      if (previous.status ~= "open" and item.status == "open") or not M.same_request(previous, item) then
        unassign(item)
      end
      return updated_items, item
    end
  end
  return nil, string.format("item not found: %s", tostring(id))
end

function M.reply(items, id, text)
  for _, item in ipairs(items) do
    if item.id == id then
      if item.status ~= "open" then return nil, "Reopen the thread before replying" end
      local feedback = vim.deepcopy(item.feedback or {})
      local latest = require("locoreview.replies").latest(item)
      table.insert(feedback, { text = text, date = util.now_utc(), after = latest and latest.uid })
      return M.update(items, id, { feedback = feedback })
    end
  end
  return nil, "Thread no longer exists"
end

function M.delete(items, id)
  local updated_items = util.deepcopy(items or {})
  for i, item in ipairs(updated_items) do
    if item.id == id then
      table.remove(updated_items, i)
      return updated_items
    end
  end
  return nil, string.format("item not found: %s", tostring(id))
end

function M.delete_by_statuses(items, statuses)
  local status_set = {}
  for _, status in ipairs(statuses or {}) do
    if type(status) == "string" and status ~= "" then status_set[status] = true end
  end

  if next(status_set) == nil then return util.deepcopy(items or {}), 0 end

  local next_items = {}
  local removed = 0
  for _, item in ipairs(items or {}) do
    if status_set[item.status] then
      removed = removed + 1
    else
      table.insert(next_items, util.deepcopy(item))
    end
  end
  return next_items, removed
end

function M.transition(items, id, new_status)
  local updated_items = util.deepcopy(items or {})
  for _, item in ipairs(updated_items) do
    if item.id == id then
      if not types.is_valid_transition(item.status, new_status) then
        return nil, string.format("invalid transition: %s -> %s", item.status, tostring(new_status))
      end
      if new_status == "open" then unassign(item) end
      item.status = new_status
      item.updated_at = util.now_utc()
      return updated_items, item
    end
  end
  return nil, string.format("item not found: %s", tostring(id))
end

-- Reload on every action so delayed editors and pickers preserve other edits.
local function transact(path, create, apply)
  return fs.with_lock(path, function()
    local items, err
    local _, _, stat_error = vim.uv.fs_stat(path)
    if create and stat_error == "ENOENT" then
      items = {}
    else
      items, err = M.load(path)
      if not items then return nil, err end
    end
    local updated, detail = apply(items)
    if not updated then return nil, detail end
    local saved, save_err = M.save(path, updated)
    if not saved then return nil, save_err end
    return updated, detail
  end)
end

function M.add(path, fields)
  return transact(path, true, function(items) return M.insert(items, fields) end)
end

-- UI callers pass the displayed snapshot. An ID alone targets the current
-- record and is only appropriate for immediate, unconditional operations.
function M.mutate(path, target, operation, value)
  return transact(path, false, function(items)
    if type(target) == "string" then return operation(items, target, value) end
    for _, item in ipairs(items) do
      if item.id == target.id and vim.deep_equal(item, target) then
        -- Older files have no thread until the first successful mutation.
        if not item.thread then item.thread = new_thread() end
        return operation(items, item.id, value)
      end
    end
    return nil, target.id .. " changed or was deleted. Try again."
  end)
end

function M.find_by_location(items, file, line)
  local lnum = tonumber(line) or 0
  for _, item in ipairs(items or {}) do
    if item.status == "open" and item.file == file then
      if item.end_line and lnum >= item.line and lnum <= item.end_line then return item end
      if item.line == lnum then return item end
    end
  end
  return nil
end

return M
