local press = require("tests.helpers").press
describe("PR review", function()
  local pr, path, files, added
  local original_parse, clipboard_file
  before_each(function()
    path = vim.fn.tempname()
    require("locoreview.config").setup({ review_file = path })
    original_parse = require("locoreview.git_diff").parse
    files = {
      {
        file = "new.lua",
        old_file = "old.lua",
        status = "renamed",
        stats = { added = 1, removed = 1 },
        hunks = {
          {
            header = "@@ -2 +2 @@",
            lines = {
              { type = "remove", text = "-old", old_line = 2 },
              { type = "add", text = "+new", new_line = 2 },
            },
          },
        },
      },
    }
    require("locoreview.git_diff").parse = function() return files end
    pr = require("locoreview.pr_view")
    pr.open(false)
    added = nil
  end)
  after_each(function()
    pr.close()
    require("locoreview.git_diff").parse = original_parse
    vim.fn.delete(path)
    if clipboard_file then
      vim.fn.delete(clipboard_file)
      clipboard_file = nil
      vim.cmd("unlet! g:clipboard g:loaded_clipboard_provider")
      vim.cmd("runtime autoload/provider/clipboard.vim")
    end
  end)
  it("advertises commands and opens a bottom panel without moving the diff cursor", function()
    local owner = vim.api.nvim_get_current_win()
    local hint = vim.api.nvim_eval_statusline(vim.wo[owner].winbar, { winid = owner, use_winbar = true })
    assert.matches("?", hint.str, 1, true)
    assert.matches("H Handoff", hint.str, 1, true)
    vim.api.nvim_win_set_cursor(owner, { 4, 0 })
    press("?")
    local panel = vim.api.nvim_get_current_win()
    local cfg = vim.api.nvim_win_get_config(panel)
    assert.are.equal(owner, cfg.win)
    assert.are.equal("SW", cfg.anchor)
    assert.are.equal(vim.api.nvim_win_get_height(owner) - vim.fn.getwininfo(owner)[1].winbar, cfg.row)
    assert.is_table(cfg.border)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local text = table.concat(lines, "\n")
    for _, action in ipairs({
      "Add comment",
      "Expand or collapse discussion",
      "Open agent handoff",
      "Open source at cursor",
      "[c / ]c",
      "Previous / next hunk",
      "Show changes since last review",
      "Mark / unmark reviewed",
      "Close review",
    }) do
      assert.matches(action, text, 1, true)
    end
    assert.is_nil(text:find(":ReviewReset"))
    press("<Tab>")
    local all = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    assert.matches(":ReviewReset", all, 1, true)
    assert.matches("Reply inline", all, 1, true)
    press("<Tab>")
    assert.are.same(lines, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    press("?")
    assert.is_false(vim.api.nvim_win_is_valid(panel))
    assert.are.equal(owner, vim.api.nvim_get_current_win())
    assert.are.same({ 4, 0 }, vim.api.nvim_win_get_cursor(owner))
  end)
  it("clears stale diff lines when there are no changes", function()
    files = {}
    pr.refresh()
    assert.are.same(
      { "  No visible changes · W Cycle whitespace filter" },
      vim.api.nvim_buf_get_lines(0, 0, -1, false)
    )
  end)
  it("anchors removed lines to the old path and revision", function()
    local commands = require("locoreview.commands")
    local original_add = commands.add_at
    commands.add_at = function(file, line, _, side) added = { file, line, side } end
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    press("c")
    commands.add_at = original_add
    assert.are.same({ "old.lua", 2, "old" }, added)
  end)
  it("offers diagnostics only for matching current lines in a loaded source buffer", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, vim.fn.getcwd() .. "/new.lua")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", "new" })
    local ns = vim.api.nvim_create_namespace("test.diff.diagnostics")
    vim.diagnostic.set(ns, buf, { { lnum = 1, col = 0, message = "Check new" } })
    local function draft(row)
      vim.api.nvim_win_set_cursor(0, { row, 0 })
      press("c")
      require("tests.helpers").keys("i/dia<CR><Esc>")
      local first = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
      press("<C-c>")
      return first
    end
    assert.are.equal("Check new", draft(4))
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "changed" })
    assert.are.equal("/dia", draft(4))
    vim.api.nvim_buf_set_name(buf, vim.fn.getcwd() .. "/old.lua")
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "old" })
    assert.are.equal("/dia", draft(3))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
  -- Use legacy comments here so card rendering also exercises existing review files.
  local function save_comments(fields)
    local store = require("locoreview.store")
    local items = {}
    for _, overrides in ipairs(fields) do
      items = assert(store.insert(
        items,
        vim.tbl_extend("force", {
          file = "new.lua",
          line = 2,
          severity = "medium",
          status = "open",
        }, overrides)
      ))
    end
    assert.is_true(store.save(path, items))
    pr.refresh()
  end
  it("restores source positions across reopen and keeps comparisons separate", function()
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    pr.close()
    pr.open("HEAD")
    assert.are.equal(1, vim.fn.line("."))
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    pr.open(false)
    assert.are.equal(3, vim.fn.line("."))
    table.insert(files, 1, { file = "first", status = "binary", stats = { added = 0, removed = 0 }, hunks = {} })
    pr.refresh()
    assert.are.equal("-old", vim.api.nvim_get_current_line())
    pr.open("HEAD")
    assert.are.equal("+new", vim.api.nvim_get_current_line())
  end)
  it("falls back to the next open comment when the saved line changes", function()
    save_comments({ { issue = "Review this" } })
    local original = vim.fn.readfile(path)
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    pr.close()
    files[1].hunks[1].lines[1].text = "-changed"
    pr.open(false)
    assert.are.equal(4, vim.fn.line("."))
    assert.are.same(original, vim.fn.readfile(path))
  end)
  it("wraps by open thread, including displaced comments, and preserves hunk keys", function()
    save_comments({
      { issue = "First" },
      { issue = "Same line" },
      { file = "old.lua", line_ref = "old", issue = "Closed", status = "fixed" },
      { file = "absent.lua", issue = "Displaced" },
    })
    press("]c")
    assert.are.equal(2, vim.fn.line("."))
    press("]o")
    assert.are.equal(4, vim.fn.line("."))
    press("]o")
    assert.are.equal(4, vim.fn.line("."))
    assert.equals("RV-0002", require("tests.helpers").cards():match("RV%-%d+"))
    press("]o")
    assert.matches("Outdated", vim.api.nvim_get_current_line())
    press("]o")
    assert.are.equal(4, vim.fn.line("."))
    press("[o")
    assert.matches("Outdated", vim.api.nvim_get_current_line())
  end)
  it("shows the comparison and escaped current path with virtual source numbers", function()
    files[1].file = "100%ok.lua"
    pr.open("HEAD")
    local bar = vim.api.nvim_eval_statusline(vim.wo.winbar, { use_winbar = true }).str
    assert.matches("100%ok.lua", bar, 1, true)
    assert.matches("HEAD...HEAD", bar, 1, true)
    local marks =
      vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace("locoreview.pr"), 0, -1, { details = true })
    local numbers = {}
    for _, mark in ipairs(marks) do
      if mark[4].virt_text then numbers[mark[2] + 1] = mark[4].virt_text[1][1] end
    end
    assert.are.equal("2   │ ", numbers[3])
    assert.are.equal("  2 │ ", numbers[4])
  end)
  it("copies only selected open IDs in diff order", function()
    clipboard_file = vim.fn.tempname()
    local copy, paste = { "tee", clipboard_file }, { "cat", clipboard_file }
    vim.g.clipboard = {
      name = "test clipboard",
      cache_enabled = 0,
      copy = { ["+"] = copy, ["*"] = copy },
      paste = { ["+"] = paste, ["*"] = paste },
    }
    vim.cmd("unlet! g:loaded_clipboard_provider")
    vim.cmd("runtime autoload/provider/clipboard.vim")
    local function keys(sequence)
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(sequence, true, false, true), "mx", false)
    end
    save_comments({
      { file = "absent.lua", issue = "Outdated" },
      { issue = "Range\nMore details", end_line = 3 },
      { file = "old.lua", line_ref = "old", issue = "Check removal", status = "fixed" },
      { file = "README.md", line = 1, issue = "Unchanged file" },
    })
    local saved = vim.fn.readfile(path)
    local owner = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_cursor(owner, { 4, 2 })
    keys("H")
    local panel = vim.api.nvim_get_current_win()
    assert.are.equal(owner, vim.api.nvim_win_get_config(panel).win)
    assert.matches("3 of 3 selected", vim.api.nvim_win_get_config(panel).title[1][1])
    assert.is_nil(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("RV-0003"))
    keys("j<Space>j<Space><Tab>")
    local initial = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    assert.matches("Please review RV-0002 in", initial, 1, true)
    keys("y")
    assert.are.equal(initial, vim.fn.getreg("+"))
    assert.are.equal(owner, vim.api.nvim_get_current_win())
    assert.are.same({ 4, 2 }, vim.api.nvim_win_get_cursor(owner))

    keys("Hay")
    assert.are_not.equal(owner, vim.api.nvim_get_current_win())
    assert.are.equal(initial, vim.fn.getreg("+"))
    keys("a<Tab>")
    local preview = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    keys("<Tab>y")
    local partial = vim.fn.getreg("+")
    assert.are.equal(preview, partial)
    assert.matches("RV-0002, RV-0004, RV-0001", partial, 1, true)
    assert.matches(path, partial, 1, true)
    assert.is_nil(partial:find("RV-0003", 1, true))
    for _, cancel in ipairs({ "<C-c>", "q", "<Esc>" }) do
      keys("H")
      assert.matches("3 of 3 selected", vim.api.nvim_win_get_config(0).title[1][1])
      keys("a" .. cancel)
      assert.are.equal(owner, vim.api.nvim_get_current_win())
      assert.are.same({ 4, 2 }, vim.api.nvim_win_get_cursor(owner))
      assert.are.equal(partial, vim.fn.getreg("+"))
    end
    assert.are.same(saved, vim.fn.readfile(path))
  end)
  it("includes outstanding comments outside the diff", function()
    save_comments({
      { file = "absent.lua", issue = "missing" },
      { file = "README.md", line = 1, issue = "existing" },
    })
    press("H")
    assert.matches("2 of 2 selected", vim.api.nvim_win_get_config(0).title[1][1])
    local rows = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    assert.matches("missing +Outdated", rows)
    assert.matches("L1 +existing", rows)
    assert.is_nil(rows:find("Outside this diff"))
  end)
  it("keeps an empty review in the diff without creating a file", function()
    local owner = vim.api.nvim_get_current_win()
    press("H")
    assert.are.equal(owner, vim.api.nvim_get_current_win())
    assert.are.equal(0, vim.fn.filereadable(path))
  end)
  local function cards_at(row)
    local lines = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
      for _, line in ipairs(mark[4].virt_lines or {}) do
        assert.is_falsy(mark[4].virt_lines_above)
        table.insert(lines, table.concat(vim.tbl_map(function(chunk) return chunk[1] end, line)))
      end
    end
    return table.concat(lines, "\n")
  end
  it("keeps syntax off diff prefixes and extends both backgrounds past the code", function()
    local lines = files[1].hunks[1].lines
    lines[1].text, lines[2].text = "-local x = 1", "+local x = 2"
    pr.refresh()
    local available, query = pcall(vim.treesitter.query.get, "lua", "highlights")
    for row, kind in ipairs({ "Delete", "Add" }) do
      local start = row + 1
      local marks = vim.api.nvim_buf_get_extmarks(0, -1, { start, 0 }, { start, -1 }, { details = true })
      local highlights = {}
      for _, mark in ipairs(marks) do
        local group = mark[4].hl_group
        if group then highlights[group] = mark end
      end
      local background = highlights["LocoReview" .. kind][4]
      assert.is_true(background.hl_eol)
      assert.are.equal(start + 1, background.end_row)
      if available and query then
        assert.are.equal(1, highlights["@keyword.lua"][3])
        assert.are.equal(6, highlights["@keyword.lua"][4].end_col)
      end
    end
  end)
  it("paints distant source rows on scroll and avoids duplicate marks on return", function()
    local lines = files[1].hunks[1].lines
    for i = 3, 2000 do
      lines[i] = { type = "add", text = "+local x = " .. i, new_line = i }
    end
    pr.refresh()
    local ns = vim.api.nvim_create_namespace("locoreview.pr")
    local function marks(row)
      local groups = {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
        table.insert(groups, mark[4].hl_group or "gutter")
      end
      return groups
    end
    local function jump(row)
      vim.api.nvim_win_set_cursor(0, { row, 0 })
      vim.cmd("normal! zz")
      vim.cmd("redraw")
      assert(vim.wait(500, function() return #marks(row) > 0 end))
    end
    local first = marks(6)
    assert.is_true(vim.tbl_contains(first, "LocoReviewAdd"))
    assert.are.same({}, marks(1500))
    jump(1500)
    assert.are.same(first, marks(1500))
    assert.are.same({}, marks(750))
    jump(6)
    assert.are.same(first, marks(6))
    -- Closing a fold can expose new lines without moving the cursor or scrolling.
    vim.cmd("1,1900fold")
    vim.cmd("redraw")
    assert(vim.wait(500, function() return #marks(1902) > 0 end))
    assert.are.same({}, marks(750))
  end)
  it("highlights only the changed characters in a replacement with multibyte text", function()
    local lines = files[1].hunks[1].lines
    lines[1].text, lines[2].text = "-print('界é!')", "+print('界è!')"
    pr.refresh()
    local spans = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local group = mark[4].hl_group
      if group == "LocoReviewDeleteText" or group == "LocoReviewAddText" then
        spans[group] = vim.api.nvim_buf_get_text(0, mark[2], mark[3], mark[2], mark[4].end_col, {})[1]
      end
    end
    assert.are.same({ LocoReviewDeleteText = "é", LocoReviewAddText = "è" }, spans)
  end)
  it("highlights individual edits across unequal blocks and missing final newlines", function()
    local patch = require("locoreview.git_diff").parse_lines({
      "diff --git a/work.lua b/work.lua",
      "@@ -1,3 +1,4 @@",
      "-call(x, middle, y)",
      "-return find(query)",
      "-local value = 10",
      "\\ No newline at end of file",
      "+local unrelated = false",
      "+call(z, middle, q)",
      "+return find(term, limit)",
      "+local value = 15",
      "\\ No newline at end of file",
    })
    files = patch
    pr.refresh()
    local spans = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local group = m[4].hl_group
      if group == "LocoReviewDeleteText" or group == "LocoReviewAddText" then
        table.insert(spans, vim.api.nvim_buf_get_text(0, m[2], m[3], m[2], m[4].end_col, {})[1])
      end
    end
    assert.are.same({ "x", "y", "query", "0", "z", "q", "term, limit", "5" }, spans)
  end)
  it("shows the newly saved intent on the card and the open priority in the overview", function()
    save_comments({ { issue = "Does this work?" } })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    press("e")
    press("<Tab>")
    press("<Tab>")
    press("p")
    press("<C-s>")
    assert.matches("Question · ✓ Saved", cards_at(4), 1, true)
    assert.matches("1 high", vim.wo.winbar, 1, true)
    press("F")
    local title = vim.api.nvim_win_get_config(0).title
    assert.matches("1 file", title[1][1])
    assert.matches("1 open", title[#title][1])
    press("<Tab>")
    assert.matches("1 high", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
    press("q")
    press("f")
    assert.is_nil(vim.wo.winbar:find("1 high"))
  end)
  it("aligns severity badges and separates requested changes from the issue", function()
    save_comments({ { severity = "high", issue = "Check 界", requested_change = "Return early" } })
    press("]o")
    local text = cards_at(4)
    assert.matches("HIGH +│", text)
    assert.matches("Suggested change[^\n]*\n[^\n]*Return early", text)
    local lines = vim.split(text, "\n")
    for _, line in ipairs(lines) do
      assert.are.equal(vim.fn.strdisplaywidth(lines[1]), vim.fn.strdisplaywidth(line))
    end
  end)
  it("wraps comments between words and splits oversized identifiers without losing characters", function()
    local word = "configuration"
    local identifier = string.rep("界", 60)
    save_comments({ { issue = string.rep(word .. " ", 8) .. "end\n" .. identifier } })
    press("]o")
    local text = cards_at(4)
    local _, words = text:gsub(word, "")
    local _, chars = text:gsub("界", "")
    assert.equals(8, words)
    assert.equals(60, chars)
    local lines = vim.split(text, "\n")
    for _, line in ipairs(lines) do
      assert.equals(vim.fn.strdisplaywidth(lines[1]), vim.fn.strdisplaywidth(line))
    end
  end)
  it("expands compact cards on the cursor row and counts both sides of renames", function()
    save_comments({ { issue = "Added" }, { file = "old.lua", line_ref = "old", issue = "Removed" } })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    assert.equals("", vim.fn.maparg("C", "n"))
    assert.matches("▸ RV-0001", cards_at(4), 1, true)
    assert.is_nil(cards_at(4):find("\n"))
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    assert.matches("▸", cards_at(4))
    assert(vim.wait(1000, function() return cards_at(4):find("╭") end))
    assert.matches("▸", cards_at(3))
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    assert(vim.wait(1000, function() return not cards_at(4):find("╭") end))
    press("F")
    assert.matches("Unreviewed.*new.lua.*%+1.*%-1.*2 open", vim.api.nvim_get_current_line())
    press("<CR>")
    assert.are.equal(1, vim.fn.line("."))
  end)
  it("shows the removed-line comment below the old side only", function()
    local before = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    save_comments({ { file = "old.lua", line_ref = "old", issue = "Check removal" } })
    assert.matches("Check removal", cards_at(3), 1, true)
    assert.are.equal("", cards_at(4))
    before[1] = before[1] .. "  · 1 open"
    assert.are.same(before, vim.api.nvim_buf_get_lines(0, 0, -1, false))
  end)
  it("stacks comments once at the last visible line of a range", function()
    table.insert(files[1].hunks[1].lines, { type = "add", text = "+next", new_line = 3 })
    save_comments({ { issue = "Range issue", end_line = 5 }, { issue = "Second issue", line = 3 } })
    assert.are.equal("", cards_at(4))
    for _, issue in ipairs({ "Range issue", "Second issue" }) do
      local _, count = cards_at(5):gsub(issue, "")
      assert.are.equal(1, count, issue)
    end
  end)
  it("expands only the focused thread and identifies it before deleting a stacked comment", function()
    save_comments({ { issue = "First" }, { issue = "Second" } })
    press("]o")
    press("]o")
    assert.matches("▸ RV-0001", cards_at(4), 1, true)
    assert.is_nil(cards_at(4):find("▸ RV-0002", 1, true))
    local original = vim.ui.select
    local label
    vim.ui.select = function(items, opts, callback)
      if opts.prompt == "Choose comment" then
        label = opts.format_item(items[2])
        callback(items[2])
      else
        callback("yes")
      end
    end
    press("d")
    vim.ui.select = original
    assert.matches("› RV-0002 · Second", label, 1, true)
    local items = require("locoreview.store").load(path)
    assert.are.equal(1, #items)
    assert.are.equal("First", items[1].issue)
  end)
  it("deletes a diff comment only after confirmation", function()
    save_comments({ { issue = "Review this" } })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    local original = vim.ui.select
    local function respond(choice)
      vim.ui.select = function(options, opts, callback)
        assert.are.equal("no", options[1])
        assert.matches("RV-0001", opts.prompt, 1, true)
        assert.matches("new.lua:2", opts.prompt, 1, true)
        callback(choice)
      end
      press("d")
      vim.ui.select = original
    end
    respond(nil)
    assert.are.equal(1, #require("locoreview.store").load(path))
    respond("yes")
    assert.are.equal(0, #require("locoreview.store").load(path))
    assert.are.equal("", cards_at(4))
  end)
  it("resolves from inside a range and collapses its body", function()
    table.insert(files[1].hunks[1].lines, { type = "add", text = "+next", new_line = 3 })
    save_comments({ { issue = "Range issue", end_line = 3 } })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    press("f")
    assert.are.equal("fixed", require("locoreview.store").load(path)[1].status)
    assert.matches("Range issue", cards_at(5))
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    assert(vim.wait(1000, function() return cards_at(5) == "" end))
    vim.api.nvim_win_set_cursor(0, { 5, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    assert(vim.wait(1000, function() return cards_at(5):find("Range issue") ~= nil end))
  end)
  it("hides resolved cards behind a single marker while keeping open and blocked cards", function()
    save_comments({
      { issue = "Closed one", status = "fixed" },
      { issue = "Closed two", status = "fixed" },
      { issue = "Blocker", status = "blocked" },
      { issue = "Important", severity = "high" },
    })
    local function move(row)
      vim.api.nvim_win_set_cursor(0, { row, 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    end
    local function marker()
      local ns = vim.api.nvim_get_namespaces()["locoreview.pr.cards"]
      local marks = vim.api.nvim_buf_get_extmarks(0, ns, { 3, 0 }, { 3, -1 }, { details = true })
      return marks[1][4].virt_text
    end
    move(1)
    assert.matches("1 open.*1 high", vim.fn.getline(1))
    assert.matches("✓ 2", marker()[1][1])
    assert.is_nil(cards_at(4):find("Closed"))
    assert.matches("Blocker", cards_at(4))
    assert.matches("Important", cards_at(4))
    move(4)
    assert.is_truthy(marker())
    move(1)
    move(4)
    assert(vim.wait(1000, function() return not marker() end))
    assert.is_nil(marker())
    assert.matches("Closed one", cards_at(4))
    assert.matches("Closed two", cards_at(4))
    press("<CR>")
    assert.matches("╭", cards_at(4))
    press("<CR>")
    move(1)
    assert(vim.wait(1000, function() return marker() ~= nil end))
    assert.matches("✓ 2", marker()[1][1])
    assert.is_nil(cards_at(4):find("Closed"))
  end)
  it("lets the reviewer choose which stacked comment to resolve", function()
    save_comments({ { issue = "First issue" }, { issue = "Second issue" } })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    local original = vim.ui.select
    vim.ui.select = function(items, options, callback)
      local label = options.format_item(items[2])
      assert.matches("RV-0002", label, 1, true)
      assert.matches("Second issue", label, 1, true)
      callback(items[2])
    end
    local ok, err = pcall(press, "f")
    vim.ui.select = original
    assert(ok, err)
    local items = require("locoreview.store").load(path)
    assert.are.equal("open", items[1].status)
    assert.are.equal("fixed", items[2].status)
  end)
  it("edits a single comment directly from its diff line", function()
    save_comments({ { issue = "Original" } })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    press("e")
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "Revised" })
    vim.fn.maparg("<C-s>", "n", false, true).callback()
    assert.are.equal("Revised", require("locoreview.store").load(path)[1].issue)
  end)
  it("preserves a newer edit while a diff draft is open", function()
    local store = require("locoreview.store")
    save_comments({ { issue = "Original" } })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    press("e")
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "My draft" })
    assert(store.mutate(path, "RV-0001", store.update, { issue = "Newer edit" }))
    vim.fn.maparg("<C-s>", "n", false, true).callback()
    local draft = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
    if vim.bo.filetype == "markdown" then vim.fn.maparg("<C-c>", "n", false, true).callback() end
    assert.are.equal("Newer edit", store.load(path)[1].issue)
    assert.are.equal("My draft", draft)
  end)
  it("manages removed-line comments directly from the diff", function()
    local store = require("locoreview.store")
    local items = store.insert({}, {
      file = "old.lua",
      line = 2,
      line_ref = "old",
      severity = "medium",
      status = "open",
      issue = "Check removal",
    })
    assert.is_true(store.save(path, items))
    pr.refresh()
    local diff_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    press("f")
    assert.are.equal("fixed", store.load(path)[1].status)
    assert.are.equal(diff_win, vim.api.nvim_get_current_win())
    assert.is_true(pr.is_open())
  end)
  it("opens source from comments without replacing the diff buffer", function()
    local store = require("locoreview.store")
    local items = store.insert({}, {
      file = "README.md",
      line = 2,
      severity = "medium",
      status = "open",
      issue = "Check source",
    })
    assert.is_true(store.save(path, items))
    local diff_win = vim.api.nvim_get_current_win()
    local diff_buf = vim.api.nvim_get_current_buf()
    press("F")
    press("<Tab>")
    press("<CR>")
    assert.are.equal(diff_win, vim.api.nvim_get_current_win())
    press("go")
    local source_tab = vim.api.nvim_get_current_tabpage()
    assert.are.equal(diff_buf, vim.api.nvim_win_get_buf(diff_win))
    assert.matches("README.md$", vim.api.nvim_buf_get_name(0))
    assert.is_true(pr.is_open())
    vim.cmd("tabclose")
    assert.is_false(vim.api.nvim_tabpage_is_valid(source_tab))
  end)
  it("keeps the current view when git fails", function()
    local before = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    require("locoreview.git_diff").parse = function() return nil, "bad ref" end
    pr.refresh()
    assert.are.same(before, vim.api.nvim_buf_get_lines(0, 0, -1, false))
  end)
end)

describe("file review controls", function()
  local fixture = require("tests.run_fixture")
  local pr = require("locoreview.pr_view")
  local fs = require("locoreview.fs")
  local git = require("tests.helpers").git
  local ctx
  before_each(function()
    ctx = fixture.start()
    fs.write("image", "a\0b")
    fs.write("last", "new")
    git("add", "image", "last")
    pr.open()
  end)
  after_each(fixture.stop)

  it("marks and folds the file under the active split's cursor", function()
    local original = vim.api.nvim_get_current_win()
    vim.cmd("vsplit")
    local header = vim.fn.search("work.txt", "W")
    assert.is_true(header > 1)
    vim.cmd("normal! 3j")
    press("m")
    assert.are.equal(header, vim.fn.foldclosed(header))
    assert.matches("Reviewed.*work.txt", vim.fn.foldtextresult(header))
    assert.matches("Unreviewed.*image", vim.fn.getline(1))
    vim.cmd("close")
    assert.are.equal(original, vim.api.nvim_get_current_win())
    assert.are.equal(header, vim.fn.foldclosed(header))
    press("m")
    press("]u")
    assert.matches("last", vim.api.nvim_get_current_line())
  end)

  it("uses the active review tab for branch checkpoints and source jumps", function()
    pr.close()
    git("commit", "-qm", "add two files")
    git("commit", "--allow-empty", "-qm", "intermediate")
    vim.fn.writefile({ "two", "three", "four" }, "work.txt")
    git("add", "work.txt")
    git("commit", "-qm", "change work")
    pr.open("HEAD~3")
    local original = vim.api.nvim_get_current_win()
    vim.cmd("tab split")
    local header = vim.fn.search("work.txt", "W")
    assert.is_true(vim.fn.search("^+four", "W") > header)
    press("m")
    assert.are.equal(header, vim.fn.foldclosed("."))
    assert.matches("Reviewed.*work.txt", vim.fn.foldtextresult(header))
    press("m")
    assert.is_true(vim.fn.search("^+four", "W") > header)
    press("go")
    assert.are.equal("work.txt", vim.fn.expand("%:t"))
    assert.are.equal(3, vim.fn.line("."))
    vim.cmd("tabclose")
    vim.cmd("tabclose")
    assert.are.equal(original, vim.api.nvim_get_current_win())
    press("m")
    press("]u")
    assert.matches("last", vim.api.nvim_get_current_line())
  end)

  it("opens the first changed source line of the selected hunk", function()
    local lines = {}
    for n = 1, 50 do
      lines[n] = "line " .. n
    end
    vim.fn.writefile(lines, "work.txt")
    git("add", "work.txt")
    git("commit", "-qm", "two distant edits")
    lines[5], lines[40] = "first change", "second change"
    vim.fn.writefile(lines, "work.txt")
    require("locoreview.pr_view").refresh()
    press("]c")
    press("]c")
    assert.matches("Change 2 of 2", vim.api.nvim_get_current_line())
    press("go")
    assert.are.equal("second change", vim.api.nvim_get_current_line())
    assert.are.equal(40, vim.fn.line("."))
    vim.cmd("tabclose")
  end)

  it("folds reviewed patches to their headers until unmarked or changed", function()
    press("m")
    press("]u")
    assert.are.equal(1, vim.fn.foldclosed(1))
    assert.matches("last", vim.api.nvim_get_current_line())
    local header = vim.fn.line(".")
    vim.api.nvim_win_set_cursor(0, { header + 2, 0 })
    press("m")
    assert.are.equal(header, vim.fn.line("."))
    assert.matches("Reviewed.*last", vim.fn.foldtextresult(header))
    require("locoreview.pr_view").refresh()
    assert.are.equal(header, vim.fn.foldclosed(header + 2))
    press("m")
    assert.are.equal(-1, vim.fn.foldclosed(header + 2))
    assert.are.equal(1, vim.fn.foldclosed(1))
    fs.write("image", "updated\0data")
    require("locoreview.pr_view").refresh()
    assert.are.equal(-1, vim.fn.foldclosed(1))
  end)

  it("filters paths and jumps from the overview without changing review marks", function()
    local owner = vim.api.nvim_get_current_win()
    press("F")
    local title = vim.api.nvim_win_get_config(0).title
    assert.matches("3 files", title[1][1])
    assert.matches("2 open", title[#title][1])
    vim.ui.input = function(_, cb) cb("WORK") end
    press("/")
    assert.matches("work.txt", vim.api.nvim_get_current_line())
    press("<CR>")
    assert.are.equal(owner, vim.api.nvim_get_current_win())
    assert.matches("Unreviewed.*work.txt", vim.api.nvim_get_current_line())
  end)
  it("wraps file headers and opens reviewed folds for hunk and thread jumps", function()
    press("[f")
    local last = vim.fn.line(".")
    assert.matches("work.txt", vim.api.nvim_get_current_line())
    press("]f")
    assert.are.equal(1, vim.fn.line("."))
    press("[f")
    press("m")
    assert.are.equal(last, vim.fn.foldclosed(last))
    press("]c")
    assert.matches("Change 1 of", vim.api.nvim_get_current_line())
    assert.are.equal(-1, vim.fn.foldclosed("."))
    require("locoreview.pr_view").refresh()
    press("]o")
    assert.are.equal("+two", vim.api.nvim_get_current_line())
    assert.are.equal(-1, vim.fn.foldclosed("."))
    assert.matches("1/3 reviewed", vim.wo.winbar)
  end)

  it("tracks metadata sections, wraps outstanding navigation and leaves open comments untouched", function()
    local original = fs.read(ctx.review_file)
    assert.matches("Unreviewed.*image", vim.api.nvim_get_current_line())
    press("m")
    press("]u")
    assert.matches("last", vim.api.nvim_get_current_line())
    assert.matches("1/3 reviewed", vim.wo.winbar)
    press("[u")
    assert.matches("work.txt", vim.api.nvim_get_current_line())
    press("]u")
    assert.matches("last", vim.api.nvim_get_current_line())
    press("]f")
    press("m")
    assert.matches("✓ Reviewed", vim.api.nvim_get_current_line())
    press("F")
    press("f")
    assert.matches("last", vim.api.nvim_get_current_line())
    press("f")
    assert.matches("✓ Reviewed.*work.txt.*2 open", vim.api.nvim_get_current_line())
    press("q")
    assert.are.equal(original, fs.read(ctx.review_file))
    pr.close()
    pr.open()
    assert.matches("2/3 reviewed", vim.wo.winbar)
    press("m")
    assert.matches("Unreviewed", vim.api.nvim_get_current_line())
    assert.matches("1/3 reviewed", vim.wo.winbar)
    fs.write("image", "updated\0data")
    require("locoreview.pr_view").refresh()
    assert.matches("↻ Changed.-image", fixture.lines())
    assert.matches("0/3 reviewed", vim.wo.winbar)
  end)

  it("requires confirmation before clearing marks and skips unchanged files in review progress", function()
    press("m")
    vim.ui.select = function(_, _, cb) cb("no") end
    vim.cmd("ReviewReset")
    assert.matches("1/3 reviewed", vim.wo.winbar)
    vim.ui.select = function(_, _, cb) cb("yes") end
    vim.cmd("ReviewReset")
    assert.matches("0/3 reviewed", vim.wo.winbar)
    fs.write("work.txt", "one\n")
    require("locoreview.pr_view").refresh()
    press("]o")
    assert.equals(" one", vim.api.nvim_get_current_line())
    press("m")
    assert.matches("0/2 reviewed", vim.wo.winbar)
    press("]u")
    assert.matches("Unreviewed.*image", vim.api.nvim_get_current_line())
    press("m")
    press("[u")
    assert.matches("Unreviewed.*last", vim.api.nvim_get_current_line())
    press("F")
    assert.matches("Unchanged.*work.txt.*2 open", fixture.lines())
    press("f")
    assert.is_nil(fixture.lines():find("work.txt"))
    press("f")
    assert.matches("work.txt", vim.api.nvim_get_current_line())
    press("m")
    press("<CR>")
    assert.matches("work.txt  Unchanged", vim.api.nvim_get_current_line())
    assert.matches("1/2 reviewed", vim.wo.winbar)
  end)
end)
