local press = require("tests.helpers").press
describe("comment editor", function()
  local buf, win, submitted
  before_each(function() submitted = nil end)
  after_each(function()
    vim.cmd("stopinsert")
    if win and vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end)
  local function open(item, save)
    buf, win = require("locoreview.composer").open(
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
  local function keys(sequence)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(sequence, true, false, true), "mx", false)
  end
  local function title() return vim.api.nvim_win_get_config(win).title[1][1] end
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
    assert.matches("High priority · Open", title(), 1, true)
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
    local cfg = vim.api.nvim_win_get_config(win)
    vim.o.columns = columns
    assert.is_true(cfg.width <= 58)
    assert.is_true(vim.fn.strdisplaywidth(cfg.title[1][1]) <= cfg.width)
    assert.matches("5–9", cfg.title[1][1], 1, true)
    assert.matches("Medium priority · Resolved", cfg.title[1][1], 1, true)
    local footer = cfg.footer[1][1]
    assert.is_true(vim.fn.strdisplaywidth(footer) <= cfg.width)
    for _, key in ipairs({ "Ctrl-S", "Ctrl-C", "? Help" }) do
      assert.matches(key, footer, 1, true)
    end
    assert.matches("Ctrl-T", help_text(), 1, true)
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
    assert.matches("High priority · Resolved", title(), 1, true)
    press("<C-s>")
    assert.are.same({ issue = "Keep me", requested_change = "Retry", severity = "high", status = "fixed" }, submitted)
  end)
end)
