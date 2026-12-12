describe("review keymaps", function()
  after_each(function() require("locoreview.keymaps").setup({ keymaps = false }) end)
  it("replaces old mappings and keeps commands and user overrides when disabled", function()
    local review = require("locoreview")
    review.setup({ keymaps = true })
    review.setup({ keymaps = { add = "gA", add_range = "gA" } })
    for _, mode in ipairs({ "n", "x" }) do
      assert.are.equal("", vim.fn.maparg("<leader>ra", mode))
      assert.matches("ReviewAdd", vim.fn.maparg("gA", mode))
    end
    vim.keymap.set("n", "gA", "<Nop>")
    review.setup({ keymaps = false })
    assert.are.equal("<Nop>", vim.fn.maparg("gA", "n"))
    vim.keymap.del("n", "gA")
    assert.are.equal("", vim.fn.maparg("gA", "x"))
    assert.are.equal("", vim.fn.maparg("<leader>rl", "n"))
    assert.are.equal(2, vim.fn.exists(":ReviewAdd"))
  end)
  it("installs four normal mappings and reuses add in visual mode", function()
    require("locoreview.keymaps").setup({ keymaps = true })
    local installed = {}
    for _, map in ipairs(vim.api.nvim_get_keymap("n")) do
      if map.rhs and map.rhs:match("Review") then table.insert(installed, map.rhs:match("Review%w+")) end
    end
    table.sort(installed)
    assert.are.same({ "ReviewAdd", "ReviewList", "ReviewPR", "ReviewShow" }, installed)
    assert.are.equal(":ReviewAdd<CR>", vim.fn.maparg("<leader>ra", "x"))
  end)
end)
