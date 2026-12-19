local M = {}
local util = require("locoreview.util")
local types = require("locoreview.types")

M.defaults = {
  review_file = "review.md",
  agent_models = {},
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
  builtin_comment_templates = true,
  comment_templates = {
    {
      name = "Overengineering",
      intent = "suggestion",
      issue = "Can we achieve the same behavior with less code?",
      requested_change = "Simplify the implementation while preserving behavior.",
    },
    {
      name = "Defensive programming",
      intent = "question",
      issue = "Can this state actually occur given the existing guarantees?",
      requested_change = "Remove unnecessary guards, checks and fallbacks.",
    },
    {
      name = "Unnecessary abstraction",
      intent = "question",
      issue = "What complexity does this abstraction remove today?",
      requested_change = "Inline it if the resulting code is easier to follow.",
    },
    {
      name = "Existing solution",
      intent = "question",
      issue = "Does the codebase already solve this problem?",
      requested_change = "Reuse existing helpers or established patterns where applicable.",
    },
    {
      name = "Scope creep",
      intent = "suggestion",
      issue = "Is this change required for the requested behavior?",
      requested_change = "Revert unrelated changes.",
    },
    {
      name = "Assumed requirement",
      intent = "question",
      issue = "What requirement or existing behavior justifies this?",
      requested_change = "Remove speculative behavior unless it's needed.",
    },
    {
      name = "Hidden error",
      intent = "question",
      issue = "How will the caller know that this operation failed?",
      requested_change = "Preserve meaningful failure information.",
    },
    {
      name = "Missing test",
      intent = "suggestion",
      issue = "What test would catch a regression here?",
      requested_change = "Add a focused test for the observable behavior.",
    },
    {
      name = "Brittle test",
      intent = "question",
      issue = "Would this test survive a refactor that preserves behavior?",
      requested_change = "Assert observable outcomes instead of implementation details.",
    },
    {
      name = "Breaking change",
      intent = "question",
      issue = "How does this affect existing callers?",
      requested_change = "Check affected usages and preserve compatibility where required.",
    },
    {
      name = "Readability",
      intent = "suggestion",
      issue = "Can we make this easier to understand at a glance?",
      requested_change = "Improve naming and simplify the control flow.",
    },
  },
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
  ignore_whitespace = "trailing",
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
  opts = opts or {}
  local normalized = deep_merge(M.defaults, opts)

  if normalized.ignore_whitespace ~= "trailing" and type(normalized.ignore_whitespace) ~= "boolean" then
    return nil, 'ignore_whitespace must be a boolean or "trailing"'
  end

  if type(normalized.collapse_reviewed) ~= "boolean" then
    return nil, string.format("collapse_reviewed must be a boolean, got: %s", type(normalized.collapse_reviewed))
  end

  if not types.SEVERITY[normalized.default_severity] then
    return nil, string.format("invalid default_severity: %s", tostring(normalized.default_severity))
  end

  if type(normalized.builtin_comment_templates) ~= "boolean" then
    return nil, "builtin_comment_templates must be a boolean"
  end
  if not normalized.builtin_comment_templates and opts.comment_templates == nil then
    normalized.comment_templates = {}
  end
  if type(normalized.comment_templates) ~= "table" or not vim.islist(normalized.comment_templates) then
    return nil, "comment_templates must be a list"
  end
  local template_names = {}
  for _, template in ipairs(normalized.comment_templates) do
    if
      type(template) ~= "table"
      or type(template.name) ~= "string"
      or template.name:find("%c")
      or util.trim(template.name) == ""
      or template_names[template.name]
    then
      return nil, "each comment template needs a unique, single-line name"
    end
    template_names[template.name] = true
    if type(template.issue) ~= "string" or util.trim(template.issue) == "" then
      return nil, "comment template needs an issue"
    end
    if template.requested_change ~= nil and type(template.requested_change) ~= "string" then
      return nil, "template requested_change must be a string"
    end
    if template.intent ~= nil and not types.INTENTS[template.intent] then return nil, "invalid template intent" end
  end
  if normalized.builtin_comment_templates and opts.comment_templates then
    local templates = {}
    for _, builtin in ipairs(M.defaults.comment_templates) do
      if not template_names[builtin.name] then table.insert(templates, util.deepcopy(builtin)) end
    end
    normalized.comment_templates = vim.list_extend(templates, normalized.comment_templates)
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

  if type(normalized.agent_models) ~= "table" then return nil, "agent_models must be a table" end
  for provider, model in pairs(normalized.agent_models) do
    if provider ~= "codex" and provider ~= "claude" and provider ~= "cursor" then
      return nil, "unknown agent_models key: " .. tostring(provider)
    end
    if type(model) ~= "string" or not model:match("^[^%s%-]") or model:find("%c") or model ~= util.trim(model) then
      return nil, "agent_models." .. provider .. " must be a non-empty, single-line model name"
    end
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
