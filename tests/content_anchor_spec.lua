local press = require("tests.helpers").press
-- Exercise capture and relocation through the public commands, without depending
-- on how anchors are encoded in review.md.
describe("content-aware review comments", function()
  local api = vim.api
  local pr = require("locoreview.pr_view")
  local root, cwd, source
  local issue = "Check the cache lookup"
  local block = { "begin", "prepare", "lookup", "return cached", "finish", "cleanup", "end" }

  local git = require("tests.helpers").git

  local function save_comment()
    api.nvim_buf_set_lines(0, 0, 1, false, { issue })
    press("<C-s>")
  end

  local function goto_text(text, occurrence)
    local remaining = occurrence or 1
    for row, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line == text then
        remaining = remaining - 1
        if remaining == 0 then
          api.nvim_win_set_cursor(0, { row, 0 })
          return
        end
      end
    end
    error("missing diff line " .. text)
  end

  local function add_on_diff()
    vim.fn.writefile(block, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+return cached")
    press("c")
    save_comment()
    pr.close()
  end

  local function assert_managed_here()
    local diff = api.nvim_get_current_win()
    press("K")
    assert.are_not.equal(diff, api.nvim_get_current_win(), "K should open the relocated comment")
    assert.matches(issue, table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"), 1, true)
    press("q")
  end

  local function visible_text()
    local lines = api.nvim_buf_get_lines(0, 0, -1, false)
    for _, mark in ipairs(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local decorations = vim.list_extend({}, mark[4].virt_lines or {})
      table.insert(decorations, mark[4].virt_text or {})
      for _, line in ipairs(decorations) do
        table.insert(lines, table.concat(vim.tbl_map(function(chunk) return chunk[1] end, line)))
      end
    end
    return table.concat(lines, "\n"):lower()
  end

  before_each(function()
    cwd, root = vim.fn.getcwd(), vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    vim.api.nvim_set_current_dir(root)
    git("init", "-q")
    vim.fn.writefile({ "old content" }, "example.txt")
    git("add", "example.txt")
    git("commit", "-qm", "base")
    assert(require("locoreview").setup({ keymaps = false }))
    vim.cmd("edit example.txt")
    source = api.nvim_get_current_buf()
  end)
  after_each(function()
    vim.cmd("stopinsert")
    for _, win in ipairs(api.nvim_list_wins()) do
      if api.nvim_win_get_config(win).relative ~= "" then api.nvim_win_close(win, true) end
    end
    pr.close()
    api.nvim_buf_delete(source, { force = true })
    api.nvim_set_current_dir(cwd)
    vim.fn.delete(root, "rf")
  end)

  it("does not open source or start a comment in another checkout", function()
    vim.fn.writefile(block, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+return cached")
    local review = api.nvim_get_current_win()
    vim.fn.mkdir("other")
    vim.cmd("cd other")
    git("init", "-q")
    vim.fn.writefile(block, "example.txt")
    press("go")
    assert.are.equal(review, api.nvim_get_current_win())
    press("c")
    assert.are.equal(review, api.nvim_get_current_win())
  end)

  it("keeps CRLF comments attached and opens their source", function()
    git("config", "core.autocrlf", "false")
    vim.fn.writefile({ "begin\r", "lookup\r" }, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+lookup")
    press("c")
    save_comment()
    goto_text("+lookup")
    assert_managed_here()
    press("go")
    assert.are.equal(source, api.nvim_get_current_buf())
    assert.are.equal(2, vim.fn.line("."))
    vim.cmd("tabclose")
  end)

  it("counts blank context when Git suppresses blank prefixes", function()
    git("config", "diff.suppressBlankEmpty", "true")
    vim.fn.writefile({ "begin", "", "old" }, "example.txt")
    git("commit", "-qam", "blank context")
    vim.fn.writefile({ "begin", "", "lookup" }, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+lookup")
    press("c")
    save_comment()
    assert.are.equal(3, require("locoreview.store").load("review.md")[1].line)
  end)

  it("keeps file marks usable with a damaged run registry", function()
    local runs = require("locoreview.runs")
    local repo = require("locoreview.git").repo_root()
    local ctx = runs.context(repo, repo .. "/review.md")
    vim.fn.mkdir(ctx.dir, "p")
    vim.fn.writefile({ "invalid" }, ctx.registry)
    vim.fn.writefile(block, "example.txt")
    local notify = vim.notify
    local messages = {}
    vim.notify = function(msg) table.insert(messages, msg) end
    local ok, err = pcall(pr.open)
    vim.notify = notify
    vim.fn.delete(ctx.registry)
    assert(ok, err)
    assert.matches("Invalid JSON", table.concat(messages))
    press("m")
    assert.matches("Reviewed", vim.fn.getline(1))
  end)

  it("recovers an unsaved source range after saving, shifting and reopening", function()
    api.nvim_buf_set_lines(0, 0, -1, false, block)
    vim.cmd("3,4ReviewAdd")
    save_comment()
    local saved = vim.fn.readfile("review.md")
    api.nvim_buf_set_lines(0, 0, 0, false, { "inserted", "above" })
    vim.cmd("write")
    vim.cmd("ReviewPR")
    goto_text("+return cached")
    assert_managed_here()
    assert.are.same(saved, vim.fn.readfile("review.md"), "viewing a move must preserve its original anchor")
  end)

  it("uses context when the original line number now belongs to a duplicate", function()
    add_on_diff()
    local current = { "other", "unrelated", "lookup", "return cached", "different" }
    vim.fn.writefile(vim.list_extend(current, block), "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+return cached", 1)
    local diff = api.nvim_get_current_win()
    press("K")
    assert.are.equal(diff, api.nvim_get_current_win(), "the stale coordinate must not claim the comment")
    goto_text("+return cached", 2)
    assert_managed_here()
  end)

  for _, case in ipairs({ "ambiguous", "deleted" }) do
    it("requests reattachment when the anchor is " .. case, function()
      add_on_diff()
      local current = { "shift", "unrelated", "replacement", "still unrelated" }
      if case == "ambiguous" then
        vim.list_extend(current, block)
        vim.list_extend(current, block)
      end
      vim.fn.writefile(current, "example.txt")
      vim.cmd("ReviewPR")
      assert.matches("needs reattachment", visible_text(), 1, true)
      if case == "ambiguous" then
        for copy = 1, 2 do
          goto_text("+return cached", copy)
          local diff = api.nvim_get_current_win()
          press("K")
          assert.are.equal(diff, api.nvim_get_current_win())
        end
      end
      assert.are.equal(issue, require("locoreview.store").load("review.md")[1].issue)
    end)
  end

  it("keeps a follow-up on its original removed line after commit", function()
    vim.fn.writefile(block, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("-old content")
    press("c")
    save_comment()
    git("add", "example.txt")
    git("commit", "-qm", "replace old content")
    pr.refresh()
    local orphan = vim.fn.search("^Needs reattachment", "w")
    assert.is_true(orphan > 0)
    press("c")
    save_comment()
    local items = assert(require("locoreview.store").load("review.md"))
    assert.are.equal(2, #items)
    assert.are.equal("old", items[2].line_ref)
    assert.are.same(items[1].anchor, items[2].anchor)
    assert.are_not.equal(items[1].commit, items[2].commit)
  end)

  it("reattaches a rewritten line by ID and persists the new target", function()
    add_on_diff()
    vim.fn.writefile({ "rewritten lookup" }, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+rewritten lookup")
    press("r")
    local items = require("locoreview.store").load("review.md")
    assert.are.equal(1, #items)
    assert.are.equal("RV-0001", items[1].id)
    assert.are.equal(issue, items[1].issue)
    pr.close()
    vim.fn.writefile({ "shift", "rewritten lookup" }, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+rewritten lookup")
    assert_managed_here()
    assert.is_nil(visible_text():find("needs reattachment", 1, true))
  end)

  it("uses the same shifted source range for signs, ReviewShow and quickfix", function()
    api.nvim_buf_set_lines(0, 0, -1, false, block)
    vim.cmd("3,4ReviewAdd")
    save_comment()
    api.nvim_buf_set_lines(0, 0, 0, false, { "inserted" })
    local items = require("locoreview.store").load("review.md")
    require("locoreview.commands").refresh(items)
    local signs = vim.fn.sign_getplaced(source, { group = "locoreview.nvim" })[1].signs
    local placed = {}
    for _, sign in ipairs(signs) do
      placed[sign.lnum] = true
    end
    assert.are.same({ [4] = true, [5] = true }, placed)
    api.nvim_win_set_cursor(0, { 5, 0 })
    vim.cmd("ReviewShow")
    assert.matches(issue, table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"), 1, true)
    press("q")
    local entries = require("locoreview.qf").populate(items)
    assert.are.equal(4, entries[1].lnum)
    assert.are.equal(5, entries[1].end_lnum)
  end)

  local function outside_row()
    for row, text in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if text:match("^Outside this diff") then
        api.nvim_win_set_cursor(0, { row, 0 })
        return
      end
    end
    error("missing outside-diff comment")
  end

  it("continues a committed review from the same file and diff view", function()
    add_on_diff()
    local first = vim.fn.systemlist({ "git", "rev-parse", "HEAD" })[1]
    git("add", "example.txt", "review.md")
    git("commit", "-qm", "reviewed lookup")
    local second = vim.fn.systemlist({ "git", "rev-parse", "HEAD" })[1]
    vim.cmd("ReviewPR")
    outside_row()
    press("c")
    assert.is_truthy(vim.fn.maparg("<C-s>", "n", false, true).callback, "expected comment editor after commit")
    save_comment()
    pr.close()
    vim.cmd("ReviewAdd")
    save_comment()
    local items = require("locoreview.store").load("review.md")
    assert.are.equal(3, #items)
    assert.are.equal(first, items[1].commit)
    assert.are.equal(second, items[2].commit)
    assert.are.equal(second, items[3].commit)
    local headings = vim.tbl_filter(function(line) return line:match("^## Commit ") end, vim.fn.readfile("review.md"))
    assert.are.same({ "## Commit " .. first, "## Commit " .. second }, headings)
  end)

  it("continues a legacy review with no remaining diff hunks", function()
    local store = require("locoreview.store")
    local items = assert(
      store.insert({}, { file = "example.txt", line = 1, severity = "low", status = "open", issue = "Old comment" })
    )
    assert(store.save("review.md", items))
    git("add", "review.md")
    git("commit", "-qm", "save original review")
    vim.cmd("ReviewPR")
    outside_row()
    press("c")
    save_comment()
    items = assert(store.load("review.md"))
    assert.are.equal("Old comment", items[1].issue)
    assert.is_nil(items[1].commit)
    assert.are.equal(issue, items[2].issue)
    assert.are.equal(vim.fn.systemlist({ "git", "rev-parse", "HEAD" })[1], items[2].commit)
  end)

  it("persists the exact Git path when commenting on a filename containing spaces", function()
    git("mv", "example.txt", "example with spaces.txt")
    vim.fn.writefile(block, "example with spaces.txt")
    vim.cmd("ReviewPR")
    goto_text("+return cached")
    press("c")
    save_comment()
    assert.are.equal("example with spaces.txt", require("locoreview.store").load("review.md")[1].file)
    assert_managed_here()
    assert.is_nil(visible_text():find("needs reattachment", 1, true))
  end)

  it("follows a Git-detected rename before and after commit from a subdirectory", function()
    vim.fn.writefile(block, "example.txt")
    git("add", "example.txt")
    git("commit", "-qm", "add lookup")
    local current = vim.deepcopy(block)
    current[4] = "return fresh"
    vim.fn.writefile(current, "example.txt")
    vim.cmd("ReviewPR")
    goto_text("+return fresh")
    press("c")
    save_comment()
    pr.close()
    git("mv", "example.txt", "renamed.txt")
    table.insert(current, 1, "shift")
    vim.fn.writefile(current, "renamed.txt")
    git("config", "diff.relative", "true")
    vim.fn.mkdir("nested")
    vim.cmd("cd nested")
    vim.cmd("ReviewPR")
    goto_text("+return fresh")
    assert_managed_here()
    pr.close()
    git("commit", "-qam", "move reviewed lookup")
    vim.cmd("ReviewPR")
    outside_row()
    assert_managed_here()
    press("go")
    assert.matches("renamed.txt$", api.nvim_buf_get_name(0))
    assert.are.equal(5, api.nvim_win_get_cursor(0)[1])
    vim.cmd("cd ..")
    vim.cmd("ReviewShow")
    assert.matches(issue, table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"), 1, true)
    press("q")
    local items = require("locoreview.store").load("review.md")
    local entry = require("locoreview.qf").populate(items)[1]
    assert.matches("renamed.txt$", entry.filename)
    assert.are.equal(5, entry.lnum)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local original_select = vim.ui.select
    vim.ui.select = function(entries, opts, choose)
      assert.matches("renamed.txt:5", opts.format_item(entries[1]), 1, true)
      choose(entries[1])
    end
    require("locoreview.config").setup({ picker = { backend = "none" } })
    local ok, err = pcall(require("locoreview.picker").open, items)
    vim.ui.select = original_select
    assert(ok, err)
    assert.are.equal(5, api.nvim_win_get_cursor(0)[1])
    vim.cmd("tabclose")
  end)

  it("anchors a branch review to committed text despite different working-tree text", function()
    git("tag", "review-base")
    vim.fn.writefile(block, "example.txt")
    git("add", "example.txt")
    git("commit", "-qm", "add lookup")
    vim.fn.writefile({ "uncommitted replacement" }, "example.txt")
    vim.cmd("ReviewPR review-base")
    goto_text("+return cached")
    press("c")
    save_comment()
    pr.close()
    local current = vim.deepcopy(block)
    table.insert(current, 1, "shift in next commit")
    vim.fn.writefile(current, "example.txt")
    git("add", "example.txt")
    git("commit", "-qm", "shift lookup")
    vim.cmd("ReviewPR review-base")
    goto_text("+return cached")
    assert_managed_here()
  end)

  for _, case in ipairs({
    { name = "both copies lose their context", other = "three" },
    { name = "only the other copy retains its context", other = "one" },
  }) do
    it("opens the selected occurrence after an external edit when " .. case.name, function()
      vim.fn.writefile({ "one", "target", "one", "one", "one", "target", "one" }, "example.txt")
      vim.cmd("edit!")
      vim.cmd("ReviewPR")
      goto_text("+target")
      vim.fn.writefile({ "changed", "target", "two", case.other, case.other, "target", case.other }, "example.txt")
      vim.cmd("checktime")
      press("go")
      assert.are.equal(source, api.nvim_get_current_buf())
      assert.are.equal(2, api.nvim_win_get_cursor(0)[1])
      vim.cmd("tabclose")
    end)
  end

  it("follows a shifted block when an unsaved duplicate occupies its old line", function()
    vim.fn.writefile(block, "example.txt")
    vim.cmd("edit!")
    vim.cmd("ReviewPR")
    goto_text("+return cached")
    api.nvim_buf_set_lines(source, 0, 0, false, { "other", "unrelated", "lookup", "return cached" })
    press("go")
    assert.are.equal(source, api.nvim_get_current_buf())
    assert.are.equal(8, api.nvim_win_get_cursor(0)[1])
    assert.is_true(vim.bo[source].modified)
    vim.cmd("tabclose")
  end)

  it("reloads a clean source buffer after an external edit before locating the line", function()
    vim.fn.writefile(block, "example.txt")
    vim.cmd("edit!")
    vim.cmd("ReviewPR")
    goto_text("+return cached")
    local current = vim.deepcopy(block)
    table.insert(current, 1, "external insertion")
    vim.fn.writefile(current, "example.txt")
    press("go")
    assert.are.equal(source, api.nvim_get_current_buf())
    assert.are.equal("return cached", api.nvim_get_current_line())
    assert.are.equal(5, api.nvim_win_get_cursor(0)[1])
    vim.cmd("tabclose")
  end)

  it("opens branch-review code at its shifted working-buffer line", function()
    git("tag", "review-base")
    api.nvim_buf_set_lines(0, 0, -1, false, block)
    vim.cmd("write")
    git("add", "example.txt")
    git("commit", "-qm", "add lookup")
    api.nvim_buf_set_lines(0, 0, 0, false, { "unsaved insertion" })
    vim.cmd("ReviewPR review-base")
    goto_text("+return cached")
    local mappings = api.nvim_buf_get_keymap(source, "n")
    press("go")
    assert.are.equal(source, api.nvim_get_current_buf())
    assert.are.same(mappings, api.nvim_buf_get_keymap(source, "n"))
    assert.are.equal(5, api.nvim_win_get_cursor(0)[1])
    vim.cmd("tabclose")
  end)

  it("distinguishes an intact anchor outside the visible hunks", function()
    add_on_diff()
    git("add", "example.txt")
    git("commit", "-qm", "include reviewed code")
    vim.fn.writefile({ "distant change" }, "example.txt", "a")
    vim.cmd("ReviewPR")
    assert.matches("outside this diff", visible_text(), 1, true)
    assert.is_nil(visible_text():find("needs reattachment", 1, true))
  end)
end)
