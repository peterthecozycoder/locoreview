describe("comment persistence", function()
  local store = require("locoreview.store")
  local fs = require("locoreview.fs")
  local path, buf
  local function item(issue)
    return store.insert(
      {},
      { file = "a.lua", line = 1, severity = "medium", status = "open", issue = issue or "Comment" }
    )
  end
  before_each(function() path = vim.fn.tempname() end)
  after_each(function()
    if buf and vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
    buf = nil
    vim.fn.delete(path .. ".lock")
    vim.fn.delete(path)
  end)
  it("protects a live writer and reports how to recover an abandoned lock", function()
    local lock = path .. ".lock"
    local function blocked()
      local owner = fs.read(lock)
      local ok, err = fs.with_lock(path, function() error("entered locked section") end, 1)
      assert.is_nil(ok)
      assert.matches(lock, err, 1, true)
      assert.matches("no writer", err, 1, true)
      assert.are.equal(owner, fs.read(lock))
    end
    assert(fs.with_lock(path, function()
      assert.are.equal(vim.fn.getpid(), tonumber(fs.read(lock)))
      blocked()
      return true
    end))
    local result = vim
      .system({
        vim.v.progpath,
        "--headless",
        "-u",
        "NONE",
        "-i",
        "NONE",
        "-c",
        "lua vim.opt.rtp:append(vim.fn.getcwd()); require('locoreview.fs').with_lock("
          .. string.format("%q", path)
          .. ", function() os.exit(0) end)",
        "-c",
        "cq",
      })
      :wait()
    assert.are.equal(0, result.code, result.stderr)
    assert.is_true(fs.exists(lock))
    blocked()
    assert(os.remove(lock))
    assert(fs.with_lock(path, function() return true end))
    assert.is_false(fs.exists(lock))
  end)

  it("round-trips Markdown separators, headers and backslashes", function()
    local items =
      item("Before\n---\n## RV-10000\n### RV-10001\nagent_reply: literal\nrequested_change:\n\\literal\nAfter")
    items[1].requested_change = items[1].issue
    items[1].id = "RV-10000"
    assert.is_true(store.save(path, items))
    assert.are.same(items, store.load(path))
  end)
  it("rejects paths that cannot round-trip through a Markdown field", function()
    for _, file in ipairs({ "a\nb", "a\rb", " a", "b " }) do
      local saved, err = store.add(path, { file = file, line = 1, severity = "low", status = "open", issue = "Check" })
      assert.is_nil(saved)
      assert.matches("Review paths", err)
      assert.is_false(fs.exists(path))
    end
  end)

  it("upgrades a legacy comment on edit and keeps its thread across changes", function()
    local original =
      "# Review Comments\n## RV-0001\nfile: a.lua\nline: 1\nseverity: low\nstatus: open\nissue:\nOriginal"
    assert(fs.write(path, original))
    local legacy = assert(store.load(path))[1]
    assert.is_nil(legacy.thread)
    assert.are.equal(original, fs.read(path))
    assert(store.mutate(path, legacy, store.update, { issue = "Revised" }))
    local edited = assert(store.load(path))[1]
    assert.is_string(edited.thread)
    local saved, err = store.mutate(path, legacy, store.delete)
    assert.is_nil(saved)
    assert.matches("RV-0001 changed or was deleted", err, 1, true)
    assert(store.mutate(path, edited, store.transition, "fixed"))
    assert.are.equal(edited.thread, store.load(path)[1].thread)
  end)
  it("leaves malformed review files byte-for-byte intact on add", function()
    local items = item()
    for _, heading in ipairs({ "### RV-0001", "## Commit abc123\n## RV-0001" }) do
      local original = require("locoreview.formatter").format(items):gsub("## RV%-0001", heading)
      assert(fs.write(path, original))
      local saved, err = store.add(path, items[1])
      assert.is_nil(saved)
      assert.matches("line %d+", err)
      assert.are.equal(original, fs.read(path))
    end
  end)
  it("reuses an earlier commit section and preserves legacy and edited comments", function()
    local first, second = string.rep("a", 40), string.rep("b", 40)
    local items = item("Legacy comment")
    for _, revision in ipairs({ first, second, first }) do
      items = assert(store.insert(items, {
        commit = revision,
        file = "a.lua",
        line = 1,
        severity = "medium",
        status = "open",
        issue = "Heading in comment:\n### RV-9999",
      }))
    end
    assert(store.save(path, items))
    assert(store.mutate(path, "RV-0002", store.transition, "fixed"))
    local saved = assert(store.load(path))
    assert.are.equal(4, #saved)
    assert.is_nil(saved[1].commit)
    assert.are.equal(first, saved[2].commit)
    assert.are.equal("fixed", saved[2].status)
    assert.are.equal(second, saved[3].commit)
    assert.are.equal(items[4].issue, saved[4].issue)
    assert.are.equal(first, saved[4].commit)
    local _, sections = fs.read(path):gsub("## Commit ", "")
    assert.are.equal(2, sections)
  end)
  it("round-trips exact source context including Markdown syntax and whitespace", function()
    local items = item()
    items[1].anchor = { selected = { "  requested_change:  " }, before = { "---", "" }, after = { "## RV-1234", "λ" } }
    assert.is_true(store.save(path, items))
    assert.are.same(items, store.load(path))
  end)
  it("does not overwrite unsaved review-buffer edits", function()
    assert.is_true(store.save(path, item()))
    buf = vim.fn.bufadd(path)
    vim.fn.bufload(buf)
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "Unsaved" })
    local before = fs.read(path)
    local ok, err = store.save(path, item("Replacement"))
    assert.is_nil(ok)
    assert.matches("save or discard", err)
    assert.are.equal(before, fs.read(path))
  end)
  it("updates an unmodified open review buffer after saving", function()
    assert.is_true(store.save(path, item()))
    buf = vim.fn.bufadd(path)
    vim.fn.bufload(buf)
    assert.is_true(store.save(path, item("Updated")))
    assert.is_false(vim.bo[buf].modified)
    assert.matches("Updated", table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
  end)
  it("leaves the original intact if atomic replacement fails", function()
    assert.is_true(fs.write(path, "original"))
    local rename = os.rename
    os.rename = function() return nil, "failure" end
    local ok = fs.write(path, "replacement")
    os.rename = rename
    assert.is_false(ok)
    assert.are.equal("original", fs.read(path))
  end)
  it("serializes overlapping saves from two Neovim processes", function()
    local worker = [[
      vim.opt.rtp:append(vim.env.REVIEW_ROOT)
      local store = require("locoreview.store")
      local path, name = vim.env.REVIEW_PATH, vim.env.REVIEW_WORKER
      vim.fn.writefile({}, path .. name)
      assert(vim.wait(5000, function()
        return vim.fn.filereadable(path .. "A") == 1 and vim.fn.filereadable(path .. "B") == 1
      end, 5))
      local save = store.save
      store.save = function(...)
        vim.uv.sleep(50)
        return save(...)
      end
      assert(store.add(path, { file = "a", line = 1, severity = "low", status = "open", issue = name }))
    ]]
    local processes = {}
    for _, name in ipairs({ "A", "B" }) do
      local command = "local ok,err=pcall(function() "
        .. worker
        .. " end); if not ok then print(err); vim.cmd('cquit 1') end"
      table.insert(
        processes,
        vim.system({
          vim.v.progpath,
          "--headless",
          "-u",
          "NONE",
          "-i",
          "NONE",
          "-c",
          "lua " .. command,
          "-c",
          "qa!",
        }, {
          env = { REVIEW_ROOT = vim.fn.getcwd(), REVIEW_PATH = path, REVIEW_WORKER = name },
        })
      )
    end
    for _, process in ipairs(processes) do
      local result = process:wait(10000)
      assert.are.equal(0, result.code, result.stderr)
    end
    local items = assert(store.load(path))
    assert.are.equal(2, #items)
    assert.are.equal("RV-0001", items[1].id)
    assert.are.equal("RV-0002", items[2].id)
    assert.are_not.equal(items[1].issue, items[2].issue)
    vim.fn.delete(path .. "A")
    vim.fn.delete(path .. "B")
  end)

  it("rejects invalid line ranges", function()
    for _, fields in ipairs({ { line = 0 }, { line = 1.5 }, { end_line = 0 }, { end_line = "bad" } }) do
      local items = store.update(item(), "RV-0001", fields)
      assert.is_nil(items)
    end
  end)
end)
