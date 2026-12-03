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

  it("defaults ignore_whitespace to false and rejects non-booleans", function()
    assert.is_false(config.normalize({}).ignore_whitespace)
    assert.is_true(config.normalize({ ignore_whitespace = true }).ignore_whitespace)

    local normalized, err = config.normalize({ ignore_whitespace = "yes" })
    assert.is_nil(normalized)
    assert.is_truthy(err:match("ignore_whitespace must be a boolean"))
  end)
end)
