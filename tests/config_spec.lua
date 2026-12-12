package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

describe("review config", function()
  local config = require("locoreview.config")

  it("returns a validation error for non-table picker config", function()
    local normalized, err = config.normalize({
      picker = false,
    })

    assert.is_nil(normalized)
    assert.is_truthy(err)
    assert.is_truthy(err:match("picker must be a table"))
  end)

  it("validates unique agent names and literal command arguments", function()
    assert.is_nil(config.normalize({ agents = "Scout" }))
    assert.is_nil(config.normalize({ agents = { { name = "Scout", command = "review" } } }))
    assert.is_nil(config.normalize({ agents = { { name = "Scout", command = { "review", 1 } } } }))
    local agent = { name = "Scout", command = { "review", "--model", "name with spaces" } }
    assert.is_nil(config.normalize({ agents = { agent, agent } }))
    assert.are.same({ agent }, assert(config.normalize({ agents = { agent } })).agents)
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
