local fixture = require("tests.run_fixture")
local press = require("tests.helpers").press
local runs = require("locoreview.runs")
local store = require("locoreview.store")
local pr = require("locoreview.pr_view")
local anchor = require("locoreview.anchor")
local fixes = require("locoreview.fixes")
local api = vim.api

describe("fix locations", function()
  local ctx
  local function saved() return assert(store.load(ctx.review_file))[1] end
  before_each(function()
    ctx = fixture.start()
    local items = store.load(ctx.review_file)
    items[1].anchor = anchor.capture({ "two" }, 1)
    assert(store.save(ctx.review_file, items))
  end)
  after_each(fixture.stop)

  local function agent(script, locations)
    local result = {
      id = "RV-0001",
      outcome = "addressed",
      files = { "work.txt", "moved.txt" },
      checks = {},
      summary = "Reworked",
      locations = locations,
    }
    local cmd = fixture.emit("```json\n" .. vim.json.encode({ results = { result } }) .. "\n```", 0, script)
    assert(runs.launch(ctx, cmd, { "RV-0001" }))
    fixture.wait_until(function() return #runs.registry(ctx).runs == 0 end)
  end

  it("follows a cross-file fix live, navigates related code and preserves the original", function()
    pr.open()
    agent("echo test > work.txt; printf 'start\\nfixed\\n' > moved.txt; git add moved.txt", {
      { file = "work.txt", start_line = 1, end_line = 1, role = "test" },
      { file = "moved.txt", start_line = 2, end_line = 2, role = "primary" },
    })
    local item = saved()
    assert.are.equal("two", item.anchor.selected[1])
    assert.are.equal("work.txt", item.file)
    local locs = item.replies[1].locations
    assert.are.equal("fixed", locs[1].anchor.selected[1])
    assert.are.equal("test", locs[2].role)
    fixture.wait_until(function() return fixture.lines():find("+fixed", 1, true) end)
    press("]r")
    assert.are.equal("+fixed", api.nvim_get_current_line())
    vim.fn.writefile({ "shift", "start", "fixed" }, "moved.txt")
    pr.refresh()
    press("[r")
    assert.are.equal("+fixed", api.nvim_get_current_line())
    local first, file = anchor.source_resolver()(saved())
    assert.are.equal(3, first)
    assert.are.equal("moved.txt", file)
    press("f")
    assert.are.equal("fixed", saved().status)
    assert.are.equal("two", saved().anchor.selected[1])
  end)

  it("keeps the primary fix after a follow-up answer without code changes", function()
    agent("echo test > work.txt; echo fixed > moved.txt", {
      { file = "moved.txt", start_line = 1, end_line = 1, role = "primary" },
    })
    assert(store.mutate(ctx.review_file, "RV-0001", store.reply, "Why was this moved?"))
    assert(runs.launch(ctx, fixture.emit(fixture.report("RV-0001", "Explanation")), { "RV-0001" }))
    fixture.wait_until(function() return #runs.registry(ctx).runs == 0 end)
    local _, file = anchor.source_resolver()(saved())
    assert.equals("moved.txt", file)
    pr.open()
    press("gr")
    assert.equals("+fixed", api.nvim_get_current_line())
  end)

  it("infers an exact replacement hunk for older agents and follows the next fix", function()
    agent("echo fixed > work.txt")
    local first = saved().replies[1].locations[1]
    assert.is_true(first.inferred)
    assert.are.equal("fixed", first.anchor.selected[1])
    agent("echo improved > work.txt")
    pr.open()
    press("gr")
    assert.are.equal("+improved", api.nvim_get_current_line())
  end)

  it("cycles ready comments sharing one row in both directions", function()
    assert(runs.launch(ctx, fixture.emit("Done"), fixture.ids))
    fixture.wait_until(function() return #runs.registry(ctx).runs == 0 end)
    pr.open()
    local function front(key, expected)
      press(key)
      local cards = vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }))
      assert.are.equal(expected, cards:match("RV%-%d+"))
    end
    front("]r", "RV-0001")
    front("]r", "RV-0002")
    pr.refresh()
    assert.are.equal("RV-0002", require("tests.helpers").cards():match("RV%-%d+"))
    front("[r", "RV-0001")
    front("[r", "RV-0002")
  end)

  it("shows a deleted anchor at the actual removed line", function()
    local items = store.load(ctx.review_file)
    items[1].anchor = anchor.capture({ "one" }, 1)
    assert(store.save(ctx.review_file, items))
    vim.fn.delete("work.txt")
    pr.open()
    press("]o")
    assert.are.equal("-one", api.nvim_get_current_line())
    press("f")
    assert.are.equal("fixed", saved().status)
    assert.are.equal("new", saved().line_ref)
  end)

  it("does not infer a concurrent or partial replacement or attach an unchanged range", function()
    local result = { outcome = "addressed", files = { "work.txt" } }
    local before = { file = "work.txt", lines = { "one", "keep" }, first = 1, count = 1, concurrent = true }
    vim.fn.writefile({ "two", "keep" }, "work.txt")
    assert.is_nil(fixes.capture(fixes.checkout(ctx.root), result, before))
    local unchanged = { file = "work.txt", start_line = 2, end_line = 2, role = "primary" }
    assert.is_nil(fixes.capture(fixes.checkout(ctx.root), result, before, { unchanged }))
    before.concurrent = false
    vim.fn.writefile({ "two", "also changed" }, "work.txt")
    assert.is_nil(fixes.capture(fixes.checkout(ctx.root), result, before))
  end)

  it("ignores stale, malformed, ignored and escaping paths", function()
    vim.fn.writefile({ "ignored" }, ".gitignore")
    vim.fn.writefile({ "sensitive" }, "ignored")
    vim.uv.fs_symlink(ctx.root .. "/work.txt", ctx.root .. "/link")
    local locations = {}
    for _, file in ipairs({ "../work.txt", "/work.txt", ".git/config", "link", "ignored", "missing.txt" }) do
      table.insert(locations, { file = file, start_line = 1, end_line = 1, role = "primary" })
    end
    table.insert(locations, { file = "work.txt", start_line = 2, end_line = 2, role = "primary" })
    table.insert(locations, { file = "work.txt", start_line = 1, end_line = 1, role = "unknown" })
    assert.is_nil(fixes.capture(fixes.checkout(ctx.root), { outcome = "already_fixed" }, nil, locations))
  end)

  it("recovers only a unique rewrite with intact context", function()
    local item = { line = 2, anchor = anchor.capture({ "a", "b", "c" }, 2) }
    assert.are.equal(3, anchor.resolve(item, { "shift", "a", "d", "c" }))
    assert.is_nil(anchor.resolve(item, { "a", "d", "c", "a", "e", "c" }))
    assert.is_nil(anchor.resolve(item, { "a", "d", "x" }))
  end)
end)
