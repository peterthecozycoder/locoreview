describe("plugin entrypoint", function()
  local original_module, original_loaded

  before_each(function()
    original_module = package.loaded["locoreview"]
    original_loaded = vim.g.loaded_locoreview_nvim
    vim.g.loaded_locoreview_nvim = nil
  end)

  after_each(function()
    package.loaded["locoreview"] = original_module
    vim.g.loaded_locoreview_nvim = original_loaded
  end)

  it("does not call setup automatically", function()
    local setup_calls = 0
    package.loaded["locoreview"] = {
      setup = function() setup_calls = setup_calls + 1 end,
    }

    dofile("plugin/locoreview.lua")

    assert.are.equal(1, vim.g.loaded_locoreview_nvim)
    assert.are.equal(0, setup_calls)
  end)
end)
