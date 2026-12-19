local M = {}

local config = require("locoreview.config")
local git = require("locoreview.git")
local ui = require("locoreview.ui")
local util = require("locoreview.util")
local AUTO_BACKENDS = { "telescope", "fzf_lua", "snacks" }

local function location_label(item, resolve)
  local line, file = resolve(item)
  return string.format("%s:%d", file, line or item.line)
end

local function to_entries(items)
  local entries = {}
  local resolve = require("locoreview.anchor").source_resolver()
  for _, item in ipairs(items or {}) do
    local age = util.format_age(item.created_at)
    local age_str = age ~= "" and (" " .. age) or ""
    local location = location_label(item, resolve)
    local display = string.format(
      "%s %s [%s][%s]%s %s",
      item.id,
      location,
      item.severity,
      item.status,
      age_str,
      util.truncate(item.issue, 60)
    )
    local ordinal = string.format(
      "%s %s %s %s %s %s",
      item.id,
      location,
      item.severity,
      item.status,
      item.issue,
      item.requested_change or ""
    )
    table.insert(entries, {
      value = item,
      text = display,
      ordinal = ordinal,
    })
  end
  return entries
end

local function make_preview_lines(item)
  local lines = {
    string.format("  %s   %s", item.id, location_label(item, require("locoreview.anchor").source_resolver())),
    string.format("  Status: %-10s  Severity: %s", item.status, item.severity),
    "",
    "  Comment:",
  }
  for _, l in ipairs(vim.split(item.issue or "", "\n", { plain = true })) do
    table.insert(lines, "    " .. l)
  end
  if item.requested_change and item.requested_change ~= "" then
    table.insert(lines, "")
    table.insert(lines, "  Suggested change:")
    for _, l in ipairs(vim.split(item.requested_change, "\n", { plain = true })) do
      table.insert(lines, "    " .. l)
    end
  end
  return lines
end

local function jump_to(item)
  local line, file = require("locoreview.anchor").source_resolver()(item)
  if not line then
    require("locoreview.comment_view").open(require("locoreview.fs").review_file_path(), {
      file = file,
      line = item.line,
      side = item.line_ref,
      ids = { [item.id] = { file = file, line = line } },
    })
    return true
  end
  local root = git.repo_root(vim.fn.getcwd())
  if not root or root == "" then
    ui.notify("could not determine repository root", vim.log.levels.ERROR)
    return false
  end
  if vim.bo.buftype ~= "" then vim.cmd("tabnew") end
  vim.cmd("edit " .. vim.fn.fnameescape(root .. "/" .. file))
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  return true
end

local function open_select(entries, on_select)
  if not vim.ui or not vim.ui.select then
    ui.notify("no picker backend available", vim.log.levels.ERROR)
    return false
  end
  vim.ui.select(entries, {
    prompt = "Review items",
    format_item = function(entry) return entry.text end,
  }, function(choice)
    if choice then on_select(choice.value) end
  end)
  return true
end

local function open_telescope(entries, on_select)
  local ok_pickers, pickers = pcall(require, "telescope.pickers")
  if not ok_pickers then return false end
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local previewers = require("telescope.previewers")

  local previewer = previewers.new_buffer_previewer({
    define_preview = function(self, entry)
      if entry and entry.value then
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, make_preview_lines(entry.value))
      end
    end,
  })

  pickers
    .new({}, {
      prompt_title = "Review items",
      finder = finders.new_table({
        results = entries,
        entry_maker = function(entry)
          return {
            value = entry.value,
            display = entry.text,
            ordinal = entry.ordinal,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      previewer = previewer,
      attach_mappings = function(bufnr, _)
        actions.select_default:replace(function()
          local selected = action_state.get_selected_entry()
          actions.close(bufnr)
          if selected and selected.value then on_select(selected.value) end
        end)
        return true
      end,
    })
    :find()
  return true
end

local function open_fzf_lua(entries, on_select)
  local ok, fzf = pcall(require, "fzf-lua")
  if not ok then return false end
  local lines = {}
  local lookup = {}
  for _, entry in ipairs(entries) do
    table.insert(lines, entry.text)
    lookup[entry.text] = entry.value
  end

  fzf.fzf_exec(lines, {
    prompt = "Review> ",
    preview = function(selected)
      if selected and selected[1] and lookup[selected[1]] then
        return table.concat(make_preview_lines(lookup[selected[1]]), "\n")
      end
      return ""
    end,
    actions = {
      ["default"] = function(selected)
        if selected and selected[1] and lookup[selected[1]] then on_select(lookup[selected[1]]) end
      end,
    },
  })
  return true
end

local function open_snacks(entries, on_select)
  local ok, snacks = pcall(require, "snacks")
  if not ok or not snacks.picker then return false end
  snacks.picker.pick({
    title = "Review items",
    items = entries,
    format = "text",
    main = { current = true },
    confirm = function(picker, entry)
      picker:close()
      if entry and entry.value then on_select(entry.value) end
    end,
  })
  return true
end

-- Keep the caller alive until a backend confirms a selection.
function M.open(items, on_select)
  on_select = on_select or jump_to
  local cfg = config.get()
  if cfg.picker and cfg.picker.enabled == false then
    ui.notify("picker integration is disabled", vim.log.levels.INFO)
    return false
  end

  if #items == 1 then
    on_select(items[1])
    return true
  end
  local entries = to_entries(items)
  if #entries == 0 then
    ui.notify("no review items found", vim.log.levels.INFO)
    return false
  end

  local backend = (cfg.picker and cfg.picker.backend) or "auto"
  if backend == "none" then return open_select(entries, on_select) end

  local backends = {
    telescope = {
      open = open_telescope,
      unavailable = "telescope backend unavailable",
    },
    fzf_lua = {
      open = open_fzf_lua,
      unavailable = "fzf-lua backend unavailable",
    },
    snacks = {
      open = open_snacks,
      unavailable = "snacks backend unavailable",
    },
  }

  if backend == "auto" then
    for _, name in ipairs(AUTO_BACKENDS) do
      if backends[name].open(entries, on_select) then return true end
    end
    return open_select(entries, on_select)
  end

  local selected = backends[backend]
  if selected then
    if selected.open(entries, on_select) then return true end
    ui.notify(selected.unavailable, vim.log.levels.ERROR)
    return false
  end

  ui.notify("unknown picker backend: " .. tostring(backend), vim.log.levels.ERROR)
  return false
end

return M
