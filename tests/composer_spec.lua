local press = require("tests.helpers").press
local keys = require("tests.helpers").keys
describe("comment editor", function()
  local buf, win, frame, submitted, select
  before_each(function()
    submitted, select = nil, vim.ui.select
  end)
  after_each(function()
    vim.cmd("stopinsert")
    vim.ui.select = select
    if win and vim.api.nvim_win_is_valid(win) then press("<C-c>", buf) end
  end)
  local function open(item, save)
    buf, win, frame = require("locoreview.composer").open(
      vim.tbl_extend("force", {
        file = "example.lua",
        line = 4,
        severity = "medium",
      }, item or {}),
      save or function(fields)
        submitted = fields
        return true
      end
    )
  end
  local function metadata() return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(frame), 0, 1, false)[1] end
  local function help_text()
    press("?")
    local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    assert.is_nil(vim.api.nvim_win_get_config(0).footer[1][1]:find("Tab"))
    press("<Esc>")
    return text
  end
  it("keeps q and ? literal in Insert mode and returns from help to the same draft", function()
    open()
    keys("iquery? <C-g>q<Esc>")
    assert.are.equal("query? q", vim.api.nvim_get_current_line())
    assert.matches("HIGH", metadata())
    assert.is_nil(metadata():find("Open"))
    local cursor = vim.api.nvim_win_get_cursor(win)
    local text = help_text()
    assert.matches("Ctrl-S", text, 1, true)
    assert.matches("Ctrl-G", text, 1, true)
    assert.is_nil(text:find("Ctrl-T", 1, true))
    assert.are.equal(win, vim.api.nvim_get_current_win())
    assert.are.same(cursor, vim.api.nvim_win_get_cursor(win))
    assert.are.equal("query? q", vim.api.nvim_get_current_line())
    press("q")
    assert.is_nil(submitted)
    assert.is_false(vim.api.nvim_win_is_valid(win))
  end)
  it("keeps draft fields and the essential keys visible on narrow screens", function()
    open({
      file = string.rep("長", 70) .. ".lua",
      line = 5,
      end_line = 9,
      id = "RV-0001",
      issue = "Problem",
      status = "open",
    })
    local columns = vim.o.columns
    vim.o.columns = 60
    vim.api.nvim_exec_autocmds("VimResized", {})
    press("<C-t>")
    local cfg = vim.api.nvim_win_get_config(frame)
    local footer = require("tests.helpers").footer(frame)
    vim.o.columns = columns
    assert.is_true(cfg.width <= 58)
    local title = cfg.title[1][1] .. cfg.title[2][1]
    assert.is_true(vim.fn.strdisplaywidth(title) <= cfg.width)
    assert.matches("5–9", title, 1, true)
    assert.matches("Resolved.*MEDIUM", metadata())
    assert.is_true(vim.fn.strdisplaywidth(footer) <= cfg.width)
    for _, key in ipairs({ "Ctrl-S", "Ctrl-C", "? Help" }) do
      assert.matches(key, footer, 1, true)
    end
    assert.matches("Ctrl-T", help_text(), 1, true)
  end)
  it("opts only the two draft fields out of blink.cmp completion", function()
    local original = vim.b.completion
    open()
    assert.is_false(vim.b.completion)
    press("<Tab>")
    assert.is_false(vim.b.completion)
    press("<C-c>")
    assert.are.equal(original, vim.b.completion)
  end)
  it("switches fields while typing and keeps Markdown headings literal", function()
    open({ anchor = { selected = { "return x" } } })
    local display = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(frame), 0, -1, false)
    assert.matches("return x", table.concat(display, "\n"))
    assert.matches("/ Type", metadata(), 1, true)
    assert.matches("\n  Comment\n", table.concat(display, "\n"), 1, true)
    assert.matches("Suggested change  ·  optional", table.concat(display, "\n"), 1, true)
    keys("iProblem<CR>## Requested change (optional)<Tab>Fix<S-Tab><Esc>")
    assert.are.equal(win, vim.api.nvim_get_current_win())
    press("<C-s>")
    assert.are.equal("Problem\n## Requested change (optional)", submitted.issue)
    assert.are.equal("Fix", submitted.requested_change)
    assert.is_false(vim.api.nvim_win_is_valid(frame))
  end)
  it("appends a template without losing text, intent, or priority", function()
    open({ issue = "My note", requested_change = "My fix", severity = "low" })
    keys("i/qu<CR><Esc>")
    local selected
    vim.ui.select = function(list, _, choose)
      selected = list[1]
      choose(selected)
    end
    press("<C-p>")
    press("<Tab>")
    press("<C-s>")
    assert.are.equal("question", submitted.intent)
    assert.are.equal("low", submitted.severity)
    assert.are.equal("My note\n\n" .. selected.issue, submitted.issue)
    assert.are.equal("My fix\n\n" .. selected.requested_change, submitted.requested_change)
  end)
  it("ignores a delayed template selection after discard", function()
    open()
    local choose
    vim.ui.select = function(_, _, callback) choose = callback end
    press("<C-p>")
    press("<C-c>")
    choose({ issue = "Too late" })
    assert.is_nil(submitted)
  end)
  it("offers built-in and custom templates in the same draft", function()
    local config = require("locoreview.config")
    local original = config.get()
    config.setup({ comment_templates = { { name = "Edge case", issue = "What if the input is empty?" } } })
    open()
    config.setup(original)
    keys("i@miss<CR><Esc>")
    vim.ui.select = function(list, _, choose) choose(list[#list]) end
    press("<C-p>")
    press("<C-s>")
    assert.are.equal("What test would catch a regression here?\n\nWhat if the input is empty?", submitted.issue)
  end)
  it("filters @ by name, navigates matches and replaces only the typed token", function()
    local config = require("locoreview.config")
    local original = config.get()
    config.setup({
      builtin_comment_templates = false,
      comment_templates = {
        { name = "Unrelated", issue = "Other" },
        { name = "First test", issue = "First" },
        { name = "Second test", issue = "Second\nline", requested_change = "Try this", intent = "question" },
      },
    })
    open({ issue = "Suffix", requested_change = "Existing fix", severity = "low" })
    config.setup(original)
    keys("iBefore @TeSt<Down><CR> <Esc>")
    press("<C-s>")
    assert.are.equal("Before Second\nline Suffix", submitted.issue)
    assert.are.equal("Existing fix\n\nTry this", submitted.requested_change)
    assert.are.equal("question", submitted.intent)
    assert.are.equal("low", submitted.severity)
  end)
  it("dismisses the menu on a field switch and restores the full picker", function()
    open()
    local count = #vim.api.nvim_list_wins()
    local picked = false
    vim.ui.select = function() picked = true end
    keys("i@<Cmd>doautocmd TextChangedI<CR><Tab><Tab><C-p><Esc>")
    assert.is_true(picked)
    assert.are.equal(count, #vim.api.nvim_list_wins())
    assert.are.equal("@", vim.api.nvim_get_current_line())
  end)
  it("accepts the current query in the change field even during fast typing", function()
    open({ issue = "My note", intent = "bug" })
    keys("i<Tab>@<Cmd>doautocmd TextChangedI<CR>miss<CR> Thanks<Esc>")
    press("<C-s>")
    assert.are.equal("My note\n\nWhat test would catch a regression here?", submitted.issue)
    assert.are.equal("Add a focused test for the observable behavior. Thanks", submitted.requested_change)
    assert.are.equal("bug", submitted.intent)
  end)
  it("leaves emails, unmatched names and dismissed queries alone", function()
    open()
    keys("ipeter@test<CR>@nobody<CR>@test<Cmd>doautocmd TextChangedI<CR><Esc> literal<CR>ok<Esc>")
    press("<C-s>")
    assert.are.equal("peter@test\n@nobody\n@test literal\nok", submitted.issue)
    assert.are.equal("", submitted.requested_change)
    assert.is_nil(submitted.intent)
  end)
  it("selects an intent in either field without inserting text or requiring templates", function()
    local config = require("locoreview.config")
    local original = config.get()
    config.setup({ builtin_comment_templates = false })
    open({ issue = "Suffix", severity = "high" })
    config.setup(original)
    assert.are.equal("", vim.fn.maparg("<C-p>", "n"))
    assert.are.equal("", vim.fn.maparg("<C-l>", "i"))
    keys("i/bu<CR>Before <Tab>/ni<CR>Fix<Esc>")
    assert.matches("Nit", metadata())
    press("<C-s>")
    assert.are.same({ issue = "Before Suffix", requested_change = "Fix", intent = "nit", severity = "high" }, submitted)
  end)
  it("keeps paths and cancelled queries literal and shares navigation with templates", function()
    open()
    keys("i/a/b<CR>https://example.com/q<CR>/bu<Esc> literal<CR>/<Down><CR>@miss<CR><Esc>")
    press("<C-s>")
    assert.are.equal("question", submitted.intent)
    assert.are.equal(
      "/a/b\nhttps://example.com/q\n/bu literal\nWhat test would catch a regression here?",
      submitted.issue
    )
  end)
  it("saves a multiline comment with no required suggestion", function()
    open()
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "First paragraph", "", "Second paragraph" })
    press("<C-s>", buf)
    assert.are.same(
      { issue = "First paragraph\n\nSecond paragraph", requested_change = "", severity = "medium" },
      submitted
    )
    assert.is_false(vim.api.nvim_win_is_valid(win))
  end)
  it("preserves existing suggestions and lets severity change in place", function()
    open({ issue = "Problem", requested_change = "Suggested change\nMore context", severity = "high" })
    press("<C-g>", buf)
    press("<C-s>", buf)
    assert.are.equal("Suggested change\nMore context", submitted.requested_change)
    assert.are.equal("low", submitted.severity)
  end)
  it("edits status in the same editor and persists it only on save", function()
    open({ id = "RV-0001", issue = "Problem", status = "open" })
    press("<C-t>", buf)
    press("<C-t>", buf)
    assert.is_nil(submitted)
    press("<C-s>", buf)
    assert.are.equal("blocked", submitted.status)
  end)
  it("cancels without calling save", function()
    open({ issue = "Discard me" })
    press("<C-c>", buf)
    assert.is_nil(submitted)
    assert.is_false(vim.api.nvim_win_is_valid(win))
  end)
  it("keeps an empty draft open", function()
    open()
    press("<C-s>", buf)
    assert.is_nil(submitted)
    assert.is_true(vim.api.nvim_win_is_valid(win))
  end)
  it("retains the draft when persistence fails", function()
    local attempts = 0
    open({ id = "RV-0001", status = "open", issue = "Keep me", requested_change = "Retry" }, function(fields)
      attempts = attempts + 1
      if attempts == 1 then return false end
      submitted = fields
      return true
    end)
    press("<C-g>")
    press("<C-t>")
    vim.api.nvim_win_set_cursor(win, { 1, 4 })
    press("<C-s>", buf)
    assert.is_true(vim.api.nvim_win_is_valid(win))
    assert.are.same({ 1, 4 }, vim.api.nvim_win_get_cursor(win))
    assert.matches("Resolved.*HIGH", metadata())
    press("<C-s>")
    assert.are.same({ issue = "Keep me", requested_change = "Retry", severity = "high", status = "fixed" }, submitted)
  end)
end)
