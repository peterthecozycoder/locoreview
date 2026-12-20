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
  it("cycles priority in a single draft and keeps punctuation literal", function()
    open()
    keys("iquery? <Tab>q<Esc>")
    assert.are.equal("query? q", vim.api.nvim_get_current_line())
    assert.matches("HIGH", metadata())
    assert.are.equal(win, vim.api.nvim_get_current_win())
    for _, key in ipairs({ "?", "<C-p>", "<C-g>", "<S-Tab>" }) do
      assert.equals("", vim.fn.maparg(key, "n"))
    end
    press("q")
    assert.is_nil(submitted)
    assert.is_false(vim.api.nvim_win_is_valid(win))
  end)
  it("keeps the draft and the essential keys visible on narrow screens", function()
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
    for _, key in ipairs({ "Ctrl-S", "Ctrl-C" }) do
      assert.matches(key, footer, 1, true)
    end
  end)
  it("opts only the draft out of blink.cmp completion", function()
    local original = vim.b.completion
    open()
    assert.is_false(vim.b.completion)
    press("<Tab>")
    assert.is_false(vim.b.completion)
    press("<C-c>")
    assert.are.equal(original, vim.b.completion)
  end)
  it("cycles priority while typing and keeps Markdown headings literal", function()
    open({ anchor = { selected = { "return x" } } })
    local display = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(frame), 0, -1, false)
    assert.matches("return x", table.concat(display, "\n"))
    assert.matches("/ Type", metadata(), 1, true)
    assert.matches("\n  Comment\n", table.concat(display, "\n"), 1, true)
    assert.is_nil(table.concat(display, "\n"):find("Suggested change"))
    keys("iProblem<CR>## Notes<Tab> Fix<Esc>")
    assert.are.equal(win, vim.api.nvim_get_current_win())
    press("<C-s>")
    assert.are.equal("Problem\n## Notes Fix", submitted.issue)
    assert.equals("high", submitted.severity)
    assert.is_false(vim.api.nvim_win_is_valid(frame))
  end)
  it("offers built-in and custom templates in the same draft", function()
    local config = require("locoreview.config")
    local original = config.get()
    config.setup({ comment_templates = { { name = "Edge case", issue = "What if the input is empty?" } } })
    open()
    config.setup(original)
    keys("i@miss<CR><CR>@edge<CR><Esc>")
    press("<C-s>")
    assert.are.equal(
      "What test would catch a regression here? Add a focused test for the observable behavior.\nWhat if the input is empty?",
      submitted.issue
    )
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
    assert.are.equal("Before Second\nline\n\nTry this Suffix\n\nExisting fix", submitted.issue)
    assert.are.equal("", submitted.requested_change)
    assert.are.equal("question", submitted.intent)
    assert.are.equal("low", submitted.severity)
  end)
  it("accepts the current query during fast typing and preserves the intent", function()
    open({ intent = "bug" })
    keys("i@<Cmd>doautocmd TextChangedI<CR>miss<CR> Thanks<Esc>")
    press("<C-s>")
    assert.matches("observable behavior. Thanks", submitted.issue, 1, true)
    assert.are.equal("bug", submitted.intent)
  end)
  it("leaves emails, unmatched names and dismissed queries alone", function()
    open()
    keys("ipeter@test<CR>@nobody<CR>@test<Cmd>doautocmd TextChangedI<CR><Esc> literal<CR>ok<Esc>")
    press("<C-s>")
    assert.are.equal("peter@test\n@nobody\n@test literal\nok", submitted.issue)
    assert.is_nil(submitted.requested_change)
    assert.is_nil(submitted.intent)
  end)
  it("selects an intent without inserting text or requiring templates", function()
    local config = require("locoreview.config")
    local original = config.get()
    config.setup({ builtin_comment_templates = false })
    open({ issue = "Suffix", severity = "high" })
    config.setup(original)
    assert.are.equal("", vim.fn.maparg("<C-p>", "n"))
    assert.are.equal("", vim.fn.maparg("<C-l>", "i"))
    keys("i/bu<CR>Before /ni<CR>Fix<Esc>")
    assert.matches("Nit", metadata())
    press("<C-s>")
    assert.are.same({ issue = "Before FixSuffix", intent = "nit", severity = "high" }, submitted)
  end)
  it("keeps paths and cancelled queries literal and shares navigation with templates", function()
    open()
    keys("i/a/b<CR>https://example.com/q<CR>/bu<Esc> literal<CR>/<Down><CR>@miss<CR><Esc>")
    press("<C-s>")
    assert.are.equal("question", submitted.intent)
    assert.are.equal(
      "/a/b\nhttps://example.com/q\n/bu literal\nWhat test would catch a regression here? Add a focused test for the observable behavior.",
      submitted.issue
    )
  end)
  it("saves a multiline comment with no required suggestion", function()
    open()
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "First paragraph", "", "Second paragraph" })
    press("<C-s>", buf)
    assert.are.same({ issue = "First paragraph\n\nSecond paragraph", severity = "medium" }, submitted)
    assert.is_false(vim.api.nvim_win_is_valid(win))
  end)
  it("preserves existing suggestions and lets severity change in place", function()
    open({ issue = "Problem", requested_change = "Suggested change\nMore context", severity = "high" })
    press("<Tab>", buf)
    press("<C-s>", buf)
    assert.are.equal("Problem", submitted.issue)
    assert.is_nil(submitted.requested_change)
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
    press("<Tab>")
    press("<C-t>")
    vim.api.nvim_win_set_cursor(win, { 1, 4 })
    press("<C-s>", buf)
    assert.is_true(vim.api.nvim_win_is_valid(win))
    assert.are.same({ 1, 4 }, vim.api.nvim_win_get_cursor(win))
    assert.matches("Resolved.*HIGH", metadata())
    press("<C-s>")
    assert.are.same({ issue = "Keep me", severity = "high", status = "fixed" }, submitted)
  end)
end)
