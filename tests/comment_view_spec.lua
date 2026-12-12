local press = require("tests.helpers").press
describe("comment view", function()
  local path, store, view, buf, win, original_confirm
  local function contents() return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") end
  local function add(items, fields)
    return (
      store.insert(
        items,
        vim.tbl_extend("force", {
          file = "README.md",
          line = 5,
          status = "open",
          severity = "medium",
          issue = "First comment",
        }, fields or {})
      )
    )
  end
  before_each(function()
    path = vim.fn.tempname()
    require("locoreview").setup({ review_file = path, keymaps = false })
    store = require("locoreview.store")
    view = require("locoreview.comment_view")
    vim.cmd("edit README.md")
    original_confirm = require("locoreview.ui").prompt_confirm
    assert.is_true(store.save(path, add(add({}, {}), { issue = "Second comment" })))
  end)
  after_each(function()
    vim.cmd("stopinsert")
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(w).relative ~= "" then vim.api.nvim_win_close(w, true) end
    end
    require("locoreview.ui").prompt_confirm = original_confirm
    vim.fn.delete(path)
  end)
  it("shows comment shortcuts above the list and returns to the selected comment", function()
    buf, win = view.open(path)
    press("]c")
    local selected = vim.api.nvim_win_get_cursor(win)
    press("?")
    local cfg = vim.api.nvim_win_get_config(0)
    assert.are.equal(win, cfg.win)
    assert.is_true(cfg.zindex > vim.api.nvim_win_get_config(win).zindex)
    local reference = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    for _, label in ipairs({ "Ctrl-G", "Cycle priority", "Enter", "Search comments", "quickfix" }) do
      assert.matches(label, reference, 1, true)
    end
    press("<Esc>")
    assert.are.equal(win, vim.api.nvim_get_current_win())
    assert.are.same(selected, vim.api.nvim_win_get_cursor(win))
  end)
  it("resolves the selected comment, then reveals and reopens it", function()
    buf, win = view.open(path)
    press("]c")
    press("f")
    local items = store.load(path)
    assert.are.equal("open", items[1].status)
    assert.are.equal("fixed", items[2].status)
    assert.is_nil(contents():find("Second comment", 1, true))
    press("a")
    press("]c")
    press("f")
    assert.are.equal("open", store.load(path)[2].status)
    press("[c")
    press("<C-g>")
    assert.are.equal("high", store.load(path)[1].severity)
    assert.are.equal("medium", store.load(path)[2].severity)
  end)
  it("remembers the repository filter independently of line views", function()
    buf, win = view.open(path)
    press("f")
    press("a")
    press("q")
    buf, win = view.open(path, { file = "README.md", side = "new", line = 5 })
    press("a")
    press("q")
    buf, win = view.open(path)
    assert.matches("First comment", contents())
  end)
  it("keeps priority changes on the selected comment", function()
    buf, win = view.open(path)
    press("]c")
    press("<C-g>")
    assert.are.equal("medium", store.load(path)[1].severity)
    assert.are.equal("high", store.load(path)[2].severity)
    assert.matches(
      "RV%-0002",
      vim.api.nvim_buf_get_lines(
        buf,
        vim.api.nvim_win_get_cursor(win)[1] - 1,
        vim.api.nvim_win_get_cursor(win)[1],
        false
      )[1]
    )
  end)
  it("opens review Markdown directly from the repository list", function()
    view.open(path)
    press("O")
    assert.are.equal(vim.fn.resolve(path), vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
  end)
  it("filters source ranges and removed-line comments independently", function()
    local items =
      add(store.load(path), { file = "old.lua", line = 3, end_line = 7, line_ref = "old", issue = "Removed comment" })
    assert.is_true(store.save(path, items))
    buf, win = view.open(path, { file = "old.lua", line = 5, side = "old" })
    assert.matches("Removed comment", contents())
    assert.is_nil(contents():find("First comment", 1, true))
    press("f")
    assert.are.equal("fixed", store.load(path)[3].status)
    assert.matches("Removed comment", contents())
    press("<CR>")
    assert.is_true(vim.api.nvim_win_is_valid(win))
  end)
  it("cancels deletion and reloads after delayed confirmation", function()
    buf, win = view.open(path)
    local confirm
    require("locoreview.ui").prompt_confirm = function(_, cb) confirm = cb end
    press("d")
    confirm(false)
    assert.are.equal(2, #store.load(path))
    press("d")
    assert.is_true(store.save(path, add(store.load(path), { issue = "Arrived while confirming" })))
    confirm(true)
    local items = store.load(path)
    assert.are.equal(2, #items)
    assert.are.equal("Second comment", items[1].issue)
    assert.are.equal("Arrived while confirming", items[2].issue)
  end)
  it("warns and preserves the draft when another editor updates the same thread", function()
    buf, win = view.open(path)
    press("e")
    local editor = vim.api.nvim_get_current_win()
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "Local draft" })
    local selected = store.load(path)[1]
    assert(store.mutate(path, selected, store.update, { issue = "Other edit" }))
    local ui = require("locoreview.ui")
    local original, notice = ui.notify
    ui.notify = function(message) notice = message end
    local ok, err = pcall(press, "<C-s>")
    ui.notify = original
    assert(ok, err)
    assert.matches("RV-0001 changed", notice, 1, true)
    assert.are.equal("Other edit", store.load(path)[1].issue)
    assert.are.equal(editor, vim.api.nvim_get_current_win())
    assert.are.equal("Local draft", vim.api.nvim_get_current_line())
  end)

  local function replace_selected()
    local original = store.load(path)[2]
    local items = assert(store.mutate(path, original, store.delete))
    local replacement = add(items, { issue = "Second comment" })
    replacement[2].created_at = original.created_at
    replacement[2].updated_at = original.updated_at
    assert.are.equal(original.id, replacement[2].id)
    assert.are_not.equal(original.thread, replacement[2].thread)
    assert(store.save(path, replacement))
    return store.load(path)
  end
  it("keeps a pending draft when an identical replacement reuses the ID", function()
    buf, win = view.open(path)
    press("]c")
    press("e")
    local editor = vim.api.nvim_get_current_win()
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "Unsaved draft" })
    local replacement = replace_selected()
    press("<C-s>")
    assert.are.same(replacement, store.load(path))
    assert.are.equal(editor, vim.api.nvim_get_current_win())
    assert.are.equal("Unsaved draft", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
  end)
  it("rejects a pending delete when the ID has been reused", function()
    buf, win = view.open(path)
    press("]c")
    local confirm
    require("locoreview.ui").prompt_confirm = function(_, cb) confirm = cb end
    press("d")
    local replacement = replace_selected()
    confirm(true)
    assert.are.same(replacement, store.load(path))
  end)
  it("retains a draft and its parent view on failed save", function()
    buf, win = view.open(path)
    press("e")
    local editor = vim.api.nvim_get_current_win()
    local original_save = store.save
    store.save = function() return nil, "disk full" end
    press("<C-s>")
    store.save = original_save
    assert.is_true(vim.api.nvim_win_is_valid(editor))
    assert.is_true(vim.api.nvim_win_is_valid(win))
    press("<C-c>")
    assert.are.equal(win, vim.api.nvim_get_current_win())
  end)
  it("refreshes manual changes while keeping the selected ID", function()
    buf, win = view.open(path)
    press("]c")
    local items = store.update(store.load(path), "RV-0002", { issue = "Updated elsewhere" })
    assert.is_true(store.save(path, items))
    press("R")
    assert.matches("Updated elsewhere", contents())
    press("f")
    assert.are.equal("fixed", store.load(path)[2].status)
  end)
  it("redraws filters locally and shares loaded comments with active views", function()
    local fs = require("locoreview.fs")
    local git_diff = require("locoreview.git_diff")
    local pr = require("locoreview.pr_view")
    local original_read, original_parse = fs.read, git_diff.parse
    local reads, parses = 0, 0
    git_diff.parse = function()
      parses = parses + 1
      return {}
    end
    local ok, err = pcall(function()
      pr.open()
      require("locoreview.qf").populate(store.load(path))
      buf, win = view.open(path)
      local changed = store.update(store.load(path), "RV-0002", { issue = "Updated elsewhere" })
      assert.is_true(store.save(path, changed))
      fs.read = function(target)
        if target == path then reads = reads + 1 end
        return original_read(target)
      end
      parses = 0

      press("a")
      assert.are.same({ 0, 0 }, { reads, parses })
      assert.matches("Second comment", contents())

      press("R")
      assert.are.same({ 1, 1 }, { reads, parses })
      assert.matches("Updated elsewhere", contents())
      assert.matches("Updated elsewhere", vim.fn.getqflist()[2].text)

      press("f")
      assert.are.same({ 2, 2 }, { reads, parses })
      assert.are.equal(1, #vim.fn.getqflist())
    end)
    fs.read, git_diff.parse = original_read, original_parse
    pr.close()
    assert(ok, err)
  end)
end)
