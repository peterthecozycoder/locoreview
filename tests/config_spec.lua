package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

describe("review config", function()
  local config = require("locoreview.config")

  it("hides trailing whitespace by default and accepts boolean overrides", function()
    assert.are.equal("trailing", config.normalize({}).ignore_whitespace)
    assert.is_false(config.normalize({ ignore_whitespace = false }).ignore_whitespace)
    assert.is_true(config.normalize({ ignore_whitespace = true }).ignore_whitespace)

    local normalized, err = config.normalize({ ignore_whitespace = "yes" })
    assert.is_nil(normalized)
    assert.is_truthy(err:match("ignore_whitespace must be a boolean"))
  end)

  it("collapses reviewed files by default and accepts a boolean override", function()
    assert.is_true(config.normalize({}).collapse_reviewed)
    assert.is_false(config.normalize({ collapse_reviewed = false }).collapse_reviewed)
    assert.is_nil(config.normalize({ collapse_reviewed = "yes" }))
  end)

  it("accepts diagnostic fixes keyed by source and code", function()
    local fixes = { ["Ruff:ANN001"] = "Annotate the argument." }
    assert.are.same({}, config.normalize({}).diagnostic_fixes)
    assert.are.same(fixes, config.normalize({ diagnostic_fixes = fixes }).diagnostic_fixes)
    assert.is_nil(config.normalize({ diagnostic_fixes = false }))
    assert.is_nil(config.normalize({ diagnostic_fixes = { ANN001 = "Missing source" } }))
    assert.is_nil(config.normalize({ diagnostic_fixes = { ["Ruff:ANN001"] = true } }))
  end)

  it("appends custom comment templates after the built-ins by default", function()
    local defaults = config.normalize({})
    assert.is_true(defaults.builtin_comment_templates)
    assert.are.same(defaults.comment_templates, config.normalize({ comment_templates = {} }).comment_templates)
    local custom = { { name = "Small", issue = "Simplify" }, { name = "Large", issue = "Split this up" } }
    local opts = config.normalize({ comment_templates = custom })
    assert.are.same(vim.list_extend(defaults.comment_templates, custom), opts.comment_templates)
    assert.are.same(opts, config.normalize(opts))
  end)

  it("lets a custom template replace a built-in with the same name", function()
    local replacement = { name = "Missing test", issue = "Please cover this case." }
    local opts = config.normalize({ comment_templates = { replacement } })
    local matches = vim.tbl_filter(function(t) return t.name == replacement.name end, opts.comment_templates)
    assert.are.same({ replacement }, matches)
    assert.are.equal(#config.normalize({}).comment_templates, #opts.comment_templates)
  end)

  it("can disable built-in comment templates with or without custom entries", function()
    local custom = { { name = "Small", issue = "Simplify" } }
    local opts = config.normalize({ builtin_comment_templates = false, comment_templates = custom })
    assert.are.same(custom, opts.comment_templates)
    assert.are.same({}, config.normalize({ builtin_comment_templates = false }).comment_templates)
  end)

  it("validates the built-in switch, template names, intent and fields", function()
    local t = { name = "Small", issue = "Simplify", intent = "nit" }
    assert.is_nil(config.normalize({ builtin_comment_templates = "yes" }))
    assert.is_nil(config.normalize({ comment_templates = false }))
    assert.is_nil(config.normalize({ comment_templates = { t, t } }))
    assert.is_nil(config.normalize({ comment_templates = { { name = "Missing issue" } } }))
    t.intent = "invalid"
    assert.is_nil(config.normalize({ comment_templates = { t } }))
  end)

  it("validates unique agent names and literal command arguments", function()
    assert.is_nil(config.normalize({ agents = "Scout" }))
    assert.is_nil(config.normalize({ agents = { { name = "Scout", command = "review" } } }))
    assert.is_nil(config.normalize({ agents = { { name = "Scout", command = { "review", 1 } } } }))
    local agent = { name = "Scout", command = { "review", "--model", "name with spaces" } }
    assert.is_nil(config.normalize({ agents = { agent, agent } }))
    assert.are.same({ agent }, assert(config.normalize({ agents = { agent } })).agents)
  end)

  it("validates optional model overrides without changing the preset list", function()
    local models = { claude = "sonnet", codex = "custom-model" }
    local opts = assert(config.normalize({ agent_models = models }))
    assert.are.same(models, opts.agent_models)
    assert.are.same(config.defaults.agents, opts.agents)
    for _, invalid in ipairs({ false, { unknown = "x" }, { claude = 1 }, { cursor = " " }, { codex = "--last" } }) do
      assert.is_nil(config.normalize({ agent_models = invalid }))
    end
  end)

  it("provides streaming agent presets and replaces the whole list on override", function()
    local defaults = assert(config.normalize({})).agents
    assert.are.same({ "Codex", "Cursor", "Claude" }, vim.tbl_map(function(a) return a.name end, defaults))
    assert.are.same(
      { "codex", "-a", "never", "exec", "--trust", "--sandbox", "workspace-write", "--json", "-" },
      defaults[1].command
    )
    assert.are.same(
      { "cursor-agent", "-p", "--force", "--trust", "--output-format", "stream-json" },
      defaults[2].command
    )
    assert.are.same(
      { "claude", "-p", "--permission-mode", "acceptEdits", "--verbose", "--output-format", "stream-json" },
      defaults[3].command
    )
    assert.are.same({}, assert(config.normalize({ agents = {} })).agents)
  end)
end)
