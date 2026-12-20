local M = {}
local config = require("locoreview.config")
local fs = require("locoreview.fs")

-- A custom command named "Codex" may have entirely different flags and access.
function M.preset(agent)
  for _, preset in ipairs(config.defaults.agents) do
    if vim.deep_equal(agent.command, preset.command) then return preset.name:lower() end
  end
end

local function setting(value)
  if type(value) == "string" and value:find("%S") and not value:find("%c") then return value end
end

local function read_config(path)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type == "file" and stat.size <= 1024 * 1024 then return fs.read(path) end
end

local function settings(path)
  local data = read_config(path)
  if data then
    local ok, obj = pcall(vim.json.decode, data)
    if ok and type(obj) == "table" then return obj end
  end
  return {}
end

-- Display hints only. Leave profiles, policy and final model resolution to
-- the CLI. Read simple top-level strings, never similarly named TOML tables.
local function codex_defaults(path)
  local values = {}
  for line in (read_config(path) or ""):gmatch("[^\r\n]+") do
    if line:match("^%s*%[") then break end
    local key, value = line:match([=[^%s*([%w_]+)%s*=%s*["']([^"']+)["']]=])
    if key then values[key] = setting(value) end
  end
  return values
end

function M.defaults(provider, root)
  local home = vim.fn.expand("~")
  if provider == "codex" then
    local user = codex_defaults((vim.env.CODEX_HOME or home .. "/.codex") .. "/config.toml")
    local project = codex_defaults(root .. "/.codex/config.toml")
    if user.profile or project.profile then return end
    return project.model or user.model, project.model_reasoning_effort or user.model_reasoning_effort
  elseif provider == "claude" then
    local dir = vim.env.CLAUDE_CONFIG_DIR or home .. "/.claude"
    return setting(vim.env.ANTHROPIC_MODEL)
      or setting(settings(root .. "/.claude/settings.local.json").model)
      or setting(settings(root .. "/.claude/settings.json").model)
      or setting(settings(dir .. "/settings.json").model)
  elseif provider == "cursor" then
    local model = settings((vim.env.CURSOR_CONFIG_DIR or home .. "/.cursor") .. "/cli-config.json").model
    return setting(model) or type(model) == "table" and setting(model.modelId) or nil
  end
end

-- Offer local choices without starting an agent or requiring a network call.
function M.models(info, history)
  local models, seen = {}, {}
  local function add(name)
    if config.valid_model(name) and not seen[name] then
      table.insert(models, name)
      seen[name] = true
    end
  end
  add(info.override)
  add(info.default)
  for _, run in ipairs(history) do
    if run.provider == info.provider then
      add(run.model)
      add(run.configured_model)
    end
  end
  if info.provider == "codex" then
    local cache = settings((vim.env.CODEX_HOME or vim.fn.expand("~/.codex")) .. "/models_cache.json")
    for _, model in ipairs(type(cache.models) == "table" and cache.models or {}) do
      if type(model) == "table" and model.visibility ~= "hide" then add(model.slug) end
    end
  elseif info.provider == "claude" then
    for _, name in ipairs({ "sonnet", "opus", "haiku" }) do
      add(name)
    end
  end
  return models
end

-- Only a plugin override becomes a flag. Keep the preset intact for later
-- runs, and keep Codex's stdin marker after its optional session argument.
function M.command(agent, provider, session_id, model)
  if not provider then return agent.command end
  local argv = vim.list_slice(agent.command)
  if model == nil then model = config.get().agent_models[provider] end
  if provider == "codex" then
    table.remove(argv) -- stdin
    if session_id then table.insert(argv, #argv, "resume") end -- before --json
  end
  if model then vim.list_extend(argv, { "--model", model }) end
  if session_id then
    if provider ~= "codex" then table.insert(argv, "--resume") end
    table.insert(argv, session_id)
  end
  if provider == "codex" then table.insert(argv, "-") end
  return argv, model
end

return M
