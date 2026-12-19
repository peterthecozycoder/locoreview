local git = require("tests.helpers").git
local diff = require("locoreview.git_diff")

describe("Git patch parsing", function()
  local cwd, root
  before_each(function()
    cwd, root = vim.fn.getcwd(), vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    vim.fn.chdir(root)
  end)
  after_each(function()
    vim.fn.chdir(cwd)
    vim.fn.delete(root, "rf")
  end)
  local function commit()
    if vim.fn.isdirectory(".git") == 0 then git("init", "-q") end
    git("add", "-A")
    git("commit", "-qm", "fixture")
  end

  it("reports filenames that would split a display row", function()
    vim.fn.writefile({ "one" }, "two\nlines")
    commit()
    vim.fn.writefile({ "updated" }, "two\nlines")
    local files, err = diff.parse()
    assert.is_nil(files)
    assert.matches("line breaks", err)
  end)

  it("uses the caller's fallback only outside a repository", function()
    local repo_root = require("locoreview.git").repo_root
    assert.is_nil(repo_root())
    assert.are.equal("fallback", repo_root("fallback"))
    git("init", "-q")
    vim.fn.mkdir("nested")
    vim.fn.chdir("nested")
    assert.are.equal(vim.uv.fs_realpath(root), repo_root("fallback"))
  end)

  it("keeps repository paths and siblings when Git defaults to relative diffs", function()
    vim.fn.mkdir("src")
    vim.fn.writefile({ "one" }, "src/a")
    vim.fn.writefile({ "two" }, "b")
    commit()
    git("config", "diff.relative", "true")
    vim.fn.writefile({ "updated" }, "src/a")
    vim.fn.writefile({ "updated" }, "b")
    vim.fn.chdir("src")
    local files = assert(diff.parse())
    assert.are.same({ "b", "src/a" }, vim.tbl_map(function(file) return file.file end, files))
  end)

  it("retains both names of a rename and the old line numbers of a deletion", function()
    vim.fn.writefile({ "keep" }, "old name")
    vim.fn.writefile({ "first", "second" }, "gone")
    commit()
    git("mv", "old name", 'new "name"')
    vim.fn.delete("gone")
    local files = assert(diff.parse())
    local by_status = {}
    for _, file in ipairs(files) do
      by_status[file.status] = file
    end
    assert.are.equal("old name", by_status.renamed.old_file)
    assert.are.equal('new "name"', by_status.renamed.file)
    local deleted = by_status.deleted
    assert.are.equal("gone", deleted.file)
    assert.are.equal(2, deleted.stats.removed)
    assert.are.same({ type = "remove", text = "-second", old_line = 2 }, deleted.hunks[1].lines[2])
  end)

  it("keeps a binary patch with a quoted path and no text hunks", function()
    local path = 'icon "dark".bin'
    vim.fn.writefile({ "a\nb" }, path, "b")
    commit()
    vim.fn.writefile({ "c\nd" }, path, "b")
    local file = assert(diff.parse())[1]
    assert.are.equal(path, file.file)
    assert.are.equal("binary", file.status)
    assert.are.same({}, file.hunks)
  end)

  it("decodes quoted paths and tracks both sides in a branch comparison", function()
    local path = 'tab\tand "quote".txt'
    vim.fn.writefile({ "one", "two" }, path)
    commit()
    vim.fn.writefile({ "one", "updated" }, path)
    commit()
    local file = assert(diff.parse("HEAD~1"))[1]
    assert.are.equal(path, file.file)
    assert.are.equal(path, file.old_file)
    assert.are.equal("modified", file.status)
    local lines = file.hunks[1].lines
    assert.are.same({ type = "context", text = " one", old_line = 1, new_line = 1 }, lines[1])
    assert.are.same({ type = "remove", text = "-two", old_line = 2 }, lines[2])
    assert.are.same({ type = "add", text = "+updated", new_line = 2 }, lines[3])
  end)

  describe("whitespace changes", function()
    local config = require("locoreview.config")

    before_each(function()
      vim.fn.writefile({ "one", "two", "three" }, "a.txt")
      commit()
      vim.fn.writefile({ "  one", "two", "THREE" }, "a.txt")
    end)

    after_each(function() config.setup({}) end)

    local function changed_lines(base_ref)
      local files = assert(diff.parse(base_ref))
      local out = {}
      for _, hunk in ipairs(files[1].hunks) do
        for _, line in ipairs(hunk.lines) do
          if line.type ~= "context" then table.insert(out, line.text) end
        end
      end
      return out, files[1]
    end

    it("keeps indentation and spaces inside strings visible by default", function()
      config.setup({})
      local changed = changed_lines()
      assert.are.same({ "-one", "+  one", "-three", "+THREE" }, changed)
    end)

    it("hides trailing whitespace only and supports the exact view", function()
      vim.fn.writefile({ "one   ", "two\t", "three" }, "a.txt")
      assert.are.same({}, assert(diff.parse()))
      assert.are.equal(2, assert(diff.parse(nil, nil, false))[1].stats.added)
      vim.fn.writefile({ "one", "t wo", "three" }, "a.txt")
      assert.are.same({ "-two", "+t wo" }, changed_lines())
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
      commit()
      local changed = changed_lines("HEAD~1")
      assert.are.same({ "-three", "+THREE" }, changed)
    end)
  end)
end)
