local winbar = require("locoreview.winbar")
require("locoreview.diff_style").setup()

describe("review winbar", function()
  local state
  before_each(
    function()
      state = {
        layout = {
          contexts = { { file = "lua/search/query.lua", added = 4, removed = 2, index = 2 } },
          files = { 1, 2, 3 },
          reviewed = 1,
          priorities = { high = 1 },
          open_count = 2,
        },
        review = { full = { 1, 2, 3 } },
        pending = 0,
      }
    end
  )

  local function render(columns)
    local format = winbar.render(state, 1, columns)
    return vim.api.nvim_eval_statusline(format, { use_winbar = true, maxwidth = columns, highlights = true })
  end

  it("separates file stats, review counts, actions and progress", function()
    local bar = render(140)
    assert.matches(
      "Working tree.*query.lua.*%+4 %-2.*2 open.*1 high priority.*H Handoff.*A Runs.*1/3 reviewed.*%? Help",
      bar.str
    )
    local highlights = {}
    for _, span in ipairs(bar.highlights) do
      highlights[span.group] = true
    end
    for _, name in ipairs({ "BarFile", "BarAdd", "BarDelete", "High", "Label" }) do
      assert.is_true(highlights["LocoReview" .. name])
    end
  end)

  it("indicates the active whitespace mode and links its switch", function()
    for mode, label in pairs({ trailing = "Trailing hidden", [true] = "Whitespace hidden", [false] = "Show all spaces" }) do
      state.filter = mode
      assert.matches("W " .. label, render(160).str, 1, true)
      assert.matches("show_whitespace", winbar.render(state, 1, 160))
    end
  end)
  it("keeps filenames and progress intact when a split shrinks", function()
    state.layout.contexts[1].file = "lua/検索/long/path/to/100%f.lua"
    state.base = "release/100%f"
    for columns = 38, 140 do
      local bar = render(columns)
      assert.matches("100%f.lua", bar.str, 1, true)
      assert.matches("F .*1/3", bar.str)
      assert.is_nil(bar.str:find("<", 1, true))
    end
    assert.matches("release/100%f...HEAD", render(140).str, 1, true)
  end)
end)
