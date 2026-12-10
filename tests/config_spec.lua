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
end)
