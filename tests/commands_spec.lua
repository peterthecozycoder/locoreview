local press = require("tests.helpers").press

describe("review commands", function()
  local path, source
  local ns = vim.api.nvim_create_namespace("test.review.diagnostics")
  before_each(function()
    path = vim.fn.tempname()
    require("locoreview").setup({ review_file = path, keymaps = false })
    vim.cmd("edit README.md")
    source = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_cursor(0, { 5, 0 })
  end)
  after_each(function()
    vim.cmd("stopinsert")
    vim.diagnostic.reset(ns)
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then vim.api.nvim_win_close(win, true) end
    end
    vim.fn.delete(path)
  end)
  it("registers the global review commands", function()
    local names = {}
    for name in pairs(vim.api.nvim_get_commands({})) do
      if name:match("^Review") then table.insert(names, name) end
    end
    table.sort(names)
    assert.are.same({
      "ReviewAdd",
      "ReviewAgents",
      "ReviewList",
      "ReviewPR",
      "ReviewQuickfix",
      "ReviewShow",
      "ReviewSinceLast",
      "ReviewToggleSigns",
    }, names)
  end)
  for _, command in ipairs({ "ReviewAgents", "ReviewList" }) do
    it("closes " .. command .. " and its poller with the owner without creating review data", function()
      vim.cmd("split")
      local owner = vim.api.nvim_get_current_win()
      local timers = {}
      for _, timer in ipairs(vim.fn.timer_info()) do
        timers[timer.id] = true
      end
      vim.cmd(command)
      local popup = vim.api.nvim_get_current_win()
      assert.is_false(require("locoreview.pr_view").is_open())
      assert.are.equal(0, vim.fn.filereadable(path))
      local poll
      for _, timer in ipairs(vim.fn.timer_info()) do
        if not timers[timer.id] and timer.time == 750 then poll = timer.id end
      end
      assert.is_number(poll)
      vim.api.nvim_win_close(owner, true)
      assert.is_false(vim.api.nvim_win_is_valid(popup))
      assert.are.same({}, vim.fn.timer_info(poll))
    end)
  end
  it("adds a comment on the current line", function()
    vim.cmd("ReviewAdd")
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "A comment" })
    press("<C-s>")
    local item = require("locoreview.store").load(path)[1]
    assert.are.equal("README.md", item.file)
    assert.are.equal(5, item.line)
    assert.is_nil(item.end_line)
    assert.are.equal(source, vim.api.nvim_get_current_win())
  end)
  it("accepts a range on the same command", function()
    vim.cmd("2,4ReviewAdd")
    local location
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local title = vim.api.nvim_win_get_config(win).title
      if title then location = title[2][1] end
    end
    assert.matches("README.md:2–4", location, 1, true)
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "A range comment" })
    press("<C-s>")
    local item = require("locoreview.store").load(path)[1]
    assert.are.equal(2, item.line)
    assert.are.equal(4, item.end_line)
  end)
  it("inserts the line diagnostic and optional fix without saving or editing the source", function()
    require("locoreview.config").setup({
      review_file = path,
      builtin_comment_templates = false,
      diagnostic_fixes = { ["Ruff:ANN001"] = "Add a type annotation." },
    })
    local buf = vim.api.nvim_get_current_buf()
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    vim.diagnostic.set(ns, buf, {
      { lnum = 3, col = 0, message = "Unrelated" },
      { lnum = 4, col = 0, source = "Ruff", code = "ANN001", message = "Missing type for `request`" },
    })
    vim.cmd("ReviewAdd")
    require("tests.helpers").keys("iPlease check /dia<CR> Thanks<Esc>")
    assert.are.equal(0, vim.fn.filereadable(path))
    press("<C-s>")
    local item = require("locoreview.store").load(path)[1]
    assert.are.equal(
      "Please check Ruff [ANN001] Missing type for `request`\n\nAdd a type annotation. Thanks",
      item.issue
    )
    assert.are.equal(5, item.line)
    assert.are.equal(tick, vim.api.nvim_buf_get_changedtick(buf))
  end)
  it("offers each overlapping diagnostic once for a range", function()
    vim.diagnostic.set(ns, 0, {
      { lnum = 0, end_lnum = 2, col = 0, message = "Overlapping" },
      { lnum = 3, col = 0, source = "ts", code = 123, message = "First line\nSecond line" },
      { lnum = 4, col = 0, message = "Outside" },
    })
    vim.cmd("2,4ReviewAdd")
    require("tests.helpers").keys("i/diagnostic<CR><Down><CR><CR>/<CR><Down><Down><CR><Esc>")
    press("<C-s>")
    local item = require("locoreview.store").load(path)[1]
    assert.are.equal("ts [123] First line\nSecond line\nOverlapping", item.issue)
    assert.are.equal(2, item.line)
    assert.are.equal(4, item.end_line)
  end)
  it("does not create a file when cancelled", function()
    vim.cmd("ReviewAdd")
    press("<C-c>")
    assert.is_false(require("locoreview.fs").exists(path))
  end)
  it("opens an empty list without creating a review file", function()
    vim.cmd("ReviewList")
    assert.matches("No matching comments", vim.api.nvim_get_current_line())
    assert.is_false(require("locoreview.fs").exists(path))
  end)
  it("leaves unrelated quickfix entries alone when saving", function()
    vim.fn.setqflist(
      {},
      " ",
      { title = "Build errors", items = { { filename = "README.md", lnum = 1, text = "Build error" } } }
    )
    vim.cmd("ReviewAdd")
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "A comment" })
    press("<C-s>")
    assert.are.equal("Build errors", vim.fn.getqflist({ title = 1 }).title)
  end)
end)

describe("ReviewAdd in diff_only mode", function()
  local ui = require("locoreview.ui")
  local cwd, root, original_notify, notices

  local git = require("tests.helpers").git

  before_each(function()
    original_notify, notices = ui.notify, {}
    cwd, root = vim.fn.getcwd(), vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    vim.api.nvim_set_current_dir(root)
    git("init", "-q")
    vim.fn.writefile({ "one", "two", "three" }, "source.txt")
    git("add", "source.txt")
    git("commit", "-qm", "base")
    vim.fn.writefile({ "one", "updated", "three" }, "source.txt")
    git("commit", "-qam", "change line two")
    vim.cmd("edit source.txt")
    ui.notify = function(message, level) table.insert(notices, { message = message, level = level }) end
  end)

  after_each(function()
    ui.notify = original_notify
    vim.api.nvim_set_current_dir(cwd)
    vim.fn.delete(root, "rf")
  end)

  it("opens the editor for a changed line", function()
    assert(require("locoreview").setup({ keymaps = false, diff_only = true, base_branch = "HEAD~1" }))
    local source = vim.api.nvim_get_current_win()
    vim.cmd("2ReviewAdd")
    assert.are_not.equal(source, vim.api.nvim_get_current_win())
    press("<C-c>")
  end)

  local function rejected_range(base)
    assert(require("locoreview").setup({ keymaps = false, diff_only = true, base_branch = base }))
    local source = vim.api.nvim_get_current_win()
    vim.cmd("2,3ReviewAdd")
    assert.are.equal(source, vim.api.nvim_get_current_win())
    assert.are.equal(0, vim.fn.filereadable("review.md"))
    assert.are.equal(1, #notices)
    return notices[1]
  end

  it("reports the Git error for an invalid base", function()
    local notice = rejected_range("missing-base")
    assert.are.equal(vim.log.levels.ERROR, notice.level)
    assert.matches("missing-base...HEAD", notice.message, 1, true)
  end)

  it("warns when the range includes an unchanged line", function()
    local notice = rejected_range("HEAD~1")
    assert.are.equal(vim.log.levels.WARN, notice.level)
    assert.matches("unchanged lines", notice.message)
  end)
end)
