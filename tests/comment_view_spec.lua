local fixture = require("tests.run_fixture")
local helpers = require("tests.helpers")
local press = helpers.press
local pr = require("locoreview.pr_view")
local store = require("locoreview.store")
local api = vim.api

describe("review lists", function()
  local ctx
  before_each(function()
    ctx = fixture.start()
    require("locoreview.commands").register()
  end)
  after_each(fixture.stop)

  it("uses the space after short paths for the comment when the editor grows", function()
    local issue = string.rep("long comment ", 9) .. "end"
    assert(store.mutate(ctx.review_file, fixture.ids[1], store.update, { issue = issue }))
    vim.cmd("ReviewList")
    local columns = vim.o.columns
    vim.o.columns = 190
    api.nvim_exec_autocmds("VimResized", {})
    local row = api.nvim_get_current_line()
    vim.o.columns = columns
    press("q")
    assert.matches(issue, row, 1, true)
  end)

  it("switches tabs in one window and keeps searches and selections separate", function()
    pr.open()
    local owner = api.nvim_get_current_win()
    assert.equals("", vim.fn.maparg("L", "n"))
    press("F")
    local list = api.nvim_get_current_win()
    assert.matches("Files.*Comments.*0 high", fixture.lines())
    assert.matches("m Reviewed", helpers.footer())
    vim.ui.input = function(_, cb) cb("work") end
    press("/")
    press("<Tab>")
    assert.equals(list, api.nvim_get_current_win())
    assert.is_nil(helpers.footer():find("m Reviewed"))
    assert.equals("", vim.fn.maparg("m", "n"))
    assert.is_nil(fixture.lines():find("/work"))
    api.nvim_win_set_cursor(0, { 4, 0 })
    press("<Tab>")
    assert.equals(list, api.nvim_get_current_win())
    assert.matches("/work", fixture.lines())
    press("m")
    assert.matches("Reviewed", api.nvim_get_current_line())
    press("<Tab>")
    assert.matches("second", api.nvim_get_current_line())
    press("q")
    assert.equals(owner, api.nvim_get_current_win())
  end)

  it("keeps comments accessible with no files left to review", function()
    pr.open(nil, true)
    press("m")
    press("F")
    assert.matches("No matching files", api.nvim_get_current_line())
    press("<Tab>")
    assert.matches("work.txt:1", api.nvim_get_current_line())
    press("q")
    vim.cmd("ReviewList")
    assert.matches("work.txt:1", api.nvim_get_current_line())
    press("<Tab>")
    assert.matches("No matching files", api.nvim_get_current_line())
    press("q")
  end)

  it("can find a resolved thread from an earlier commit in the Comments tab", function()
    assert(store.add(ctx.review_file, {
      file = "work.txt",
      line = 1,
      issue = "Earlier feedback",
      severity = "low",
      status = "fixed",
      commit = require("locoreview.git").head(),
    }))
    helpers.git("commit", "-qam", "include reviewed work")
    pr.open()
    press("F")
    press("<Tab>")
    assert.is_nil(fixture.lines():find("Earlier feedback"))
    press("f")
    assert.matches("Earlier feedback", fixture.lines())
    press("q")
  end)

  it("shows one row per thread, filters, and focuses the selected stacked card in the same comparison", function()
    assert(
      store.mutate(
        ctx.review_file,
        fixture.ids[2],
        store.update,
        { issue = "Second line\nmore detail", severity = "high" }
      )
    )
    pr.open(nil, true)
    local owner = api.nvim_get_current_win()
    for _, key in ipairs({ "K", "M", "P", "T", "D", "gA", "gl", "R" }) do
      assert.equals("", vim.fn.maparg(key, "n"))
    end
    press("F")
    press("<Tab>")
    assert.equals(4, api.nvim_buf_line_count(0))
    assert.is_false(vim.wo.wrap)
    assert.matches("Enter Go.*Tab Select.*/ Search.*q Close", helpers.footer())
    for _, key in ipairs({ "a", "r", "e", "d", "m", "?", "Q", "p", "O", "R", "S", "A", "P", "T", "D" }) do
      assert.equals("", vim.fn.maparg(key, "n"))
    end
    vim.ui.input = function(_, cb) cb("more detail") end
    press("/")
    assert.equals(3, api.nvim_buf_line_count(0))
    assert.matches("HIGH.*work.txt:1.*Second line", api.nvim_get_current_line())
    press("<CR>")
    assert.equals(owner, api.nvim_get_current_win())
    assert.matches("Since last review", vim.wo.winbar)
    assert.equals("+two", api.nvim_get_current_line())
    assert.equals("RV-0002", helpers.cards():match("RV%-%d+"))
  end)

  it("remembers All and jumps to a resolved comment from source", function()
    assert(store.mutate(ctx.review_file, fixture.ids[2], store.transition, "fixed"))
    vim.cmd("edit work.txt")
    vim.cmd("ReviewList")
    assert.equals(3, api.nvim_buf_line_count(0))
    press("<Tab>")
    assert.equals(4, api.nvim_buf_line_count(0))
    press("q")
    vim.cmd("ReviewList")
    assert.equals(4, api.nvim_buf_line_count(0))
    api.nvim_win_set_cursor(0, { 4, 0 })
    press("<CR>")
    assert.is_true(pr.is_open())
    assert.matches("second", helpers.cards())
    assert.equals("RV-0002", helpers.cards():match("RV%-%d+"))
  end)

  it("refreshes external edits in the list and rejects a reused ID", function()
    pr.open()
    press("F")
    press("<Tab>")
    local list = api.nvim_get_current_win()
    assert(store.mutate(ctx.review_file, fixture.ids[2], store.update, { issue = "New description" }))
    fixture.wait_until(function() return fixture.lines():find("New description") end)
    api.nvim_win_set_cursor(0, { 4, 0 })
    assert(store.mutate(ctx.review_file, fixture.ids[2], store.delete))
    assert(
      store.add(
        ctx.review_file,
        { file = "work.txt", line = 1, issue = "New thread", severity = "low", status = "open" }
      )
    )
    press("<CR>")
    assert.equals(list, api.nvim_get_current_win())
  end)

  it("toggles marks without leaving Files and updates the filtered rows", function()
    pr.open()
    press("F")
    local files = api.nvim_get_current_win()
    press("m")
    assert.equals(files, api.nvim_get_current_win())
    assert.matches("Reviewed.*work.txt", api.nvim_get_current_line())
    press("m")
    assert.matches("Unreviewed", api.nvim_get_current_line())
    press("f")
    press("m")
    assert.matches("No matching files", api.nvim_get_current_line())
    press("q")
    assert.matches("1/1 reviewed", vim.wo.winbar)
    press("m")
    press("S")
    press("F")
    press("m")
    assert.matches("No matching files", api.nvim_get_current_line())
    press("q")
    assert.matches("All files reviewed", fixture.lines())
  end)

  it("refreshes stale file marks without marking unseen content", function()
    pr.open()
    press("F")
    vim.fn.writefile({ "changed", "again" }, "work.txt")
    press("m")
    assert.matches("Unreviewed", api.nvim_get_current_line())
    press("q")
    assert.matches("+changed", fixture.lines(), 1, true)
    assert.matches("0/1 reviewed", vim.wo.winbar)
  end)

  it("reloads edits after focus returns and when the review file changes", function()
    pr.open()
    vim.fn.writefile({ "changed" }, "work.txt")
    api.nvim_exec_autocmds("FocusGained", {})
    fixture.wait_until(function() return fixture.lines():find("+changed", 1, true) end)
    assert(store.mutate(ctx.review_file, fixture.ids[1], store.update, { issue = "External update" }))
    fixture.wait_until(function() return helpers.cards():find("External update") end)
  end)
end)
