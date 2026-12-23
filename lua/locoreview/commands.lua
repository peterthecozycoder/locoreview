local M = {}

local config = require("locoreview.config")
local fs = require("locoreview.fs")
local git = require("locoreview.git")
local store = require("locoreview.store")
local ui = require("locoreview.ui")

local function review_path()
  local path = fs.review_file_path()
  if not path then ui.notify("unable to resolve review file path", vim.log.levels.ERROR) end
  return path
end

local function buffer_path()
  local abs = vim.api.nvim_buf_get_name(0)
  if abs == "" or vim.bo.buftype ~= "" then
    ui.notify("place the cursor in a source file", vim.log.levels.WARN)
    return
  end
  local root = git.repo_root(vim.fn.getcwd())
  if root and vim.startswith(abs, root .. "/") then return abs:sub(#root + 2) end
  return vim.fn.fnamemodify(abs, ":.")
end

function M.refresh(items, source_path)
  local current_path = fs.review_file_path()
  if source_path and source_path ~= current_path then return end
  require("locoreview.signs").refresh(items)
  require("locoreview.qf").refresh(items, current_path)
  require("locoreview.pr_view").refresh(items)
end

local function diagnostics(buf, line, end_line)
  if not buf then return {} end
  if not end_line or end_line == line then return vim.diagnostic.get(buf, { lnum = line - 1 }) end
  return vim.tbl_filter(
    function(d) return d.lnum < end_line and (d.end_lnum or d.lnum) >= line - 1 end,
    vim.diagnostic.get(buf)
  )
end

function M.add_at(file, line, end_line, line_ref, anchor, source_buf)
  local path = review_path()
  if not path then return end
  local cfg = config.get()
  return ui.edit_comment({
    severity = cfg.default_severity,
    file = file,
    line = line,
    end_line = end_line,
    anchor = anchor,
    line_ref = line_ref,
    diagnostics = diagnostics(source_buf, line, end_line),
  }, function(fields)
    fields.commit = git.head()
    fields.anchor = anchor
    fields.file, fields.line, fields.end_line = file, line, end_line
    fields.line_ref, fields.status, fields.author = line_ref, "open", cfg.default_author
    local next_items, inserted = store.add(path, fields)
    if not next_items then
      ui.notify(inserted, vim.log.levels.ERROR)
      return false
    end
    M.refresh(next_items, path)
    require("locoreview.pr_view").saved(inserted)
    ui.notify("added " .. inserted.id)
    return true
  end)
end

local function add(opts)
  local file = buffer_path()
  if not file then return end
  local line = opts.range > 0 and opts.line1 or vim.api.nvim_win_get_cursor(0)[1]
  local end_line = opts.range > 0 and opts.line2 or nil
  local cfg = config.get()
  if cfg.diff_only then
    local ranges, err = git.changed_lines(file, git.base_branch(cfg))
    if err then
      ui.notify("git diff failed: " .. err, vim.log.levels.ERROR)
      return
    end
    for lnum = line, end_line or line do
      local changed = false
      for _, range in ipairs(ranges) do
        if lnum >= range.start and lnum <= range["end"] then
          changed = true
          break
        end
      end
      if not changed then
        ui.notify("selection contains unchanged lines from base diff", vim.log.levels.WARN)
        return
      end
    end
  end
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  M.add_at(file, line, end_line, nil, require("locoreview.anchor").capture(lines, line, end_line), 0)
end

local function context()
  local path = review_path()
  if path then return require("locoreview.runs").context(git.repo_root(), path) end
end

function M.register()
  vim.api.nvim_create_user_command("ReviewAdd", add, { range = true, desc = "Add a comment on this line or range" })
  vim.api.nvim_create_user_command("ReviewShow", function()
    local file = buffer_path()
    local ctx = file and context()
    if ctx then require("locoreview.comment_view").show_at(ctx, file, vim.api.nvim_win_get_cursor(0)[1]) end
  end, { desc = "Jump to a comment on this line in the review" })
  vim.api.nvim_create_user_command("ReviewList", function()
    local ctx = context()
    if ctx then require("locoreview.comment_view").open(ctx) end
  end, { desc = "Browse review comments" })
  vim.api.nvim_create_user_command("ReviewQuickfix", function()
    local path = review_path()
    if not path then return end
    local items, err = store.load(path)
    if not items then return ui.notify(err, vim.log.levels.ERROR) end
    if require("locoreview.qf").populate(items, nil, path) then vim.cmd("copen") end
  end, { desc = "Send open comments to quickfix" })
  vim.api.nvim_create_user_command(
    "ReviewSinceLast",
    function(opts) require("locoreview.pr_view").open(opts.args ~= "" and opts.args or nil, true) end,
    { nargs = "?", desc = "Review changes since each file was marked" }
  )
  vim.api.nvim_create_user_command("ReviewToggleSigns", function()
    local enabled = require("locoreview.signs").toggle()
    ui.notify("Source signs " .. (enabled and "enabled" or "disabled"))
  end, { desc = "Toggle source comment signs" })
  vim.api.nvim_create_user_command("ReviewAgents", function()
    local root = git.repo_root()
    if not root then return ui.notify("Open ReviewAgents in a Git checkout", vim.log.levels.WARN) end
    local ctx = require("locoreview.runs").context(root, fs.review_file_path(root))
    require("locoreview.pr_view").open_agents(ctx)
  end, { desc = "Browse agent runs in this checkout" })
  vim.api.nvim_create_user_command(
    "ReviewPR",
    function(opts) require("locoreview.pr_view").open(opts.args ~= "" and opts.args or nil) end,
    { nargs = "?", desc = "Review a diff" }
  )
end

return M
