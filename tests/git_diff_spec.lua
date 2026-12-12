describe("git_diff.parse", function()
  local git_diff = require("locoreview.git_diff")
  local config = require("locoreview.config")
  local repo, original_cwd

  local function git(...)
    local out = vim.fn.system({ "git", "-C", repo, ... })
    assert.are.equal(0, vim.v.shell_error, out)
  end

  local function write(lines)
    vim.fn.writefile(lines, repo .. "/a.txt")
  end

  before_each(function()
    original_cwd = vim.fn.getcwd()
    repo = vim.fn.tempname()
    vim.fn.mkdir(repo, "p")
    git("init", "-q")
    git("config", "user.email", "test@example.com")
    git("config", "user.name", "Test")
    write({ "one", "two", "three" })
    git("add", ".")
    git("commit", "-q", "-m", "init")
    -- whitespace-only change on line 1, real change on line 3
    write({ "  one", "two", "THREE" })
    vim.cmd("cd " .. vim.fn.fnameescape(repo))
  end)

  after_each(function()
    vim.cmd("cd " .. vim.fn.fnameescape(original_cwd))
    vim.fn.delete(repo, "rf")
    config.setup({})
  end)

  local function changed_lines()
    local files = assert(git_diff.parse(nil))
    local out = {}
    for _, hunk in ipairs(files[1].hunks) do
      for _, line in ipairs(hunk.lines) do
        if line.type ~= "context" then table.insert(out, line.text) end
      end
    end
    return out, files[1]
  end

  it("shows whitespace-only changes by default", function()
    config.setup({})
    local changed = changed_lines()
    assert.are.same({ "-one", "+  one", "-three", "+THREE" }, changed)
  end)

  it("hides whitespace-only changes when ignore_whitespace is set", function()
    config.setup({ ignore_whitespace = true })
    local changed, file = changed_lines()
    assert.are.same({ "-three", "+THREE" }, changed)
    assert.are.same({ added = 1, removed = 1 }, file.stats)
    assert.are.equal(3, file.hunks[1].lines[#file.hunks[1].lines].new_line)
  end)

  it("ignores whitespace when diffing against a base ref too", function()
    config.setup({ ignore_whitespace = true })
    local base = vim.trim(vim.fn.system({ "git", "-C", repo, "rev-parse", "HEAD" }))
    git("commit", "-q", "-am", "change")
    local files = assert(git_diff.parse(base))
    local count = 0
    for _, hunk in ipairs(files[1].hunks) do
      for _, line in ipairs(hunk.lines) do
        if line.type ~= "context" then count = count + 1 end
      end
    end
    assert.are.equal(2, count)
  end)
end)
