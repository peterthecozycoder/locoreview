local M = {}
local api = vim.api
local ui = require("locoreview.ui")
local fixes = require("locoreview.fixes")
local anchor = require("locoreview.anchor")

-- Resolve against the current checkout even when reviewing a committed branch.
local function in_hunk(file, first, last)
  local files, err = require("locoreview.git_diff").parse()
  if not files then return nil, err end
  for _, change in ipairs(files) do
    if change.file == file then
      for _, hunk in ipairs(change.hunks) do
        for _, line in ipairs(hunk.lines) do
          if line.new_line and line.new_line >= first and line.new_line <= last then return line.new_line end
        end
      end
    end
  end
end

local function visit(loc, working_tree)
  local target = fixes.target(loc)
  local first, file = anchor.resolver(nil, false)(target)
  if first then
    local match, err = in_hunk(file, first, first + #target.anchor.selected - 1)
    if err then return ui.notify(err, vim.log.levels.ERROR) end
    if match then
      local layout = working_tree()
      if not layout then return end
      local header = layout.file_rows[file]
      if header then
        for row = header + 1, layout.contexts[header].end_row do
          local line = layout.rows[row]
          if line and line.side == "new" and line.line == match then
            api.nvim_win_set_cursor(0, { row, 0 })
            vim.cmd("normal! zvzt")
            return
          end
        end
      end
    end
  end
  first, file = anchor.source_resolver()(target)
  if not first then return ui.notify("Fix location has changed. Use K to inspect the saved attempt.") end
  vim.cmd("tabnew " .. vim.fn.fnameescape(require("locoreview.git").repo_root() .. "/" .. file))
  api.nvim_win_set_cursor(0, { first, 0 })
end

function M.inspect(item, reply, working_tree)
  if reply.locations and reply.locations[1] then return visit(reply.locations[1], working_tree) end
  local function inspect(file)
    if not file then return end
    local layout = working_tree()
    if not layout then return end
    local row = layout.file_rows[file]
    if not row then return ui.notify("No tracked checkout changes for " .. file) end
    api.nvim_win_set_cursor(0, { row, 0 })
    vim.cmd("normal! zt")
  end
  local files = reply.files or {}
  if #files < 2 then return inspect(files[1] or item.file) end
  vim.ui.select(files, { prompt = "Reported files · working tree diff" }, inspect)
end

function M.choose(reply, working_tree)
  local count = #(reply.locations or {})
  if count < 2 then return ui.notify(count == 1 and "One location · use D" or "No saved fix locations") end
  vim.ui.select(reply.locations, {
    prompt = "Fix locations · working tree",
    format_item = function(loc)
      return ("%s · %s:%d-%d"):format(loc.role:gsub("^%l", string.upper), loc.file, loc.start_line, loc.end_line)
    end,
  }, function(loc)
    if loc then visit(loc, working_tree) end
  end)
end

-- Compare immutable excerpts, including when a later attempt moves the fix.
local function versions_for(item)
  local versions = {}
  local function add(label, file, line, captured)
    local last = line + #captured.selected - 1
    local range = last == line and tostring(line) or line .. "-" .. last
    table.insert(versions, {
      title = ("%s · %s:%s"):format(label, file, range),
      text = table.concat(captured.selected, "\n") .. "\n",
    })
  end
  if item.anchor then add("Original", item.file, item.line, item.anchor) end
  for _, reply in ipairs(item.replies) do
    local loc = reply.locations and reply.locations[1]
    if loc and reply.status == "finished" and loc.role == "primary" then
      add(reply.agent .. " #" .. reply.run, loc.file, loc.start_line, loc.anchor)
    end
  end
  return versions
end

function M.can_compare(item) return #versions_for(item) >= 2 end

function M.compare(item)
  local versions = versions_for(item)
  if #versions < 2 then return ui.notify("Need two saved excerpts to compare") end
  local latest = table.remove(versions)
  local function show(previous)
    if not previous then return end
    local diff = vim.text and vim.text.diff or vim.diff
    local patch = diff(previous.text, latest.text, { ctxlen = 3 })
    local lines = { "--- " .. previous.title, "+++ " .. latest.title }
    vim.list_extend(lines, vim.split(patch == "" and "Identical excerpts" or patch, "\n", { trimempty = true }))
    require("locoreview.preview").open(lines, "Saved excerpts", {
      { "---", "Earlier excerpt" },
      { "+++", "Latest saved primary fix" },
    })
    vim.bo.filetype = "diff"
  end
  if #versions == 1 then return show(versions[1]) end
  vim.ui.select(
    versions,
    { prompt = "Compare with " .. latest.title, format_item = function(v) return v.title end },
    show
  )
end

return M
