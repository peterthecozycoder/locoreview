local M = {}
local util = require("locoreview.util")
local types = require("locoreview.types")

M.defaults = {
  review_file = "review.md",
  agents = {
    {
      name = "Codex",
      command = { "codex", "-a", "never", "exec", "--trust", "--sandbox", "workspace-write", "--json", "-" },
    },
    { name = "Cursor", command = { "cursor-agent", "-p", "--force", "--trust", "--output-format", "stream-json" } },
    {
      name = "Claude",
      command = { "claude", "-p", "--permission-mode", "acceptEdits", "--verbose", "--output-format", "stream-json" },
    },
  },
  base_branch = nil,
  keymaps = true,
  default_severity = "medium",
  default_author = nil,
  signs = {
    enabled = true,
    priority = 20,
  },
  picker = {
    enabled = true,
    backend = "auto",
  },
  diff_only = false,
  ignore_whitespace = false,
  collapse_reviewed = true,
}

local function deep_merge(base, override)
  local out = util.deepcopy(base or {})
  for key, value in pairs(override or {}) do
    if type(value) == "table" and type(out[key]) == "table" and not vim.islist(out[key]) then
      out[key] = deep_merge(out[key], value)
    else
      out[key] = util.deepcopy(value)
    end
  end
  return out
end

local function notify_error(msg)
  if type(vim) == "table" and vim.notify then
    vim.notify("[review] " .. msg, vim.log.levels.ERROR)
    return
  end
  io.stderr:write("[review] " .. msg .. "\n")
end

local state = util.deepcopy(M.defaults)

local VALID_PICKER_BACKEND = {
  auto = true,
  telescope = true,
  fzf_lua = true,
  snacks = true,
  none = true,
}

function M.normalize(opts)
  local normalized = deep_merge(M.defaults, opts or {})

  if type(normalized.ignore_whitespace) ~= "boolean" then
    return nil, string.format("ignore_whitespace must be a boolean, got: %s", type(normalized.ignore_whitespace))
  end

  if type(normalized.collapse_reviewed) ~= "boolean" then
    return nil, string.format("collapse_reviewed must be a boolean, got: %s", type(normalized.collapse_reviewed))
  end

  if not types.SEVERITY[normalized.default_severity] then
    return nil, string.format("invalid default_severity: %s", tostring(normalized.default_severity))
  end

  if type(normalized.picker) ~= "table" then
    return nil, string.format("picker must be a table, got: %s", type(normalized.picker))
  end

  if type(normalized.picker.backend) ~= "string" then
    return nil, string.format("picker.backend must be a string, got: %s", type(normalized.picker.backend))
  end

  if not VALID_PICKER_BACKEND[normalized.picker.backend] then
    return nil, string.format("invalid picker.backend: %s", tostring(normalized.picker.backend))
  end

  if type(normalized.agents) ~= "table" or not vim.islist(normalized.agents) then
    return nil, "agents must be a list"
  end
  local names = {}
  for _, agent in ipairs(normalized.agents) do
    if
      type(agent) ~= "table"
      or type(agent.name) ~= "string"
      or util.trim(agent.name) == ""
      or agent.name:find("%c")
      or names[util.trim(agent.name)]
    then
      return nil, "each agent needs a unique, single-line name"
    end
    agent.name = util.trim(agent.name)
    names[agent.name] = true
    if type(agent.command) ~= "table" or not vim.islist(agent.command) or #agent.command == 0 then
      return nil, "agent command must be a list of executable and arguments"
    end
    for _, argument in ipairs(agent.command) do
      if type(argument) ~= "string" or argument:find("%z") then return nil, "invalid agent command argument" end
    end
    if agent.command[1] == "" then return nil, "missing agent executable" end
  end

  return normalized
end

function M.setup(opts)
  local normalized, err = M.normalize(opts)
  if not normalized then
    notify_error(err)
    return nil, err
  end

  state = normalized
  return state
end

function M.get() return state end

return M
