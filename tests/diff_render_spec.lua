local render = require("locoreview.diff_render")

local function resolve(item) return item.line, item.file end

describe("diff layout", function()
  it("indexes both sides of a rename and groups open comments by their last visible row", function()
    local files = {
      {
        file = "new",
        old_file = "old",
        stats = { added = 1, removed = 1 },
        hunks = {
          {
            header = "@@ -9,2 +9,2 @@",
            lines = {
              { type = "context", text = " same", old_line = 9, new_line = 9 },
              { type = "remove", text = "-before", old_line = 10 },
              { type = "add", text = "+after", new_line = 10 },
            },
          },
        },
      },
    }
    local old = { id = "RV-0001", file = "old", line_ref = "old", line = 9, end_line = 10, status = "open" }
    local new = { id = "RV-0002", file = "new", line_ref = "new", line = 10, status = "fixed" }
    local other = { id = "RV-0003", file = "old", line_ref = "old", line = 10, status = "open" }
    local result = render.build(files, { old, new, other }, nil, resolve, error)
    local layout = result.layout
    assert.are.same({
      "old → new  +1 -1  · 2 open",
      "  Change 1 of 1    Before 9–10 → After 9–10",
      " same",
      "-before",
      "+after",
      "",
    }, result.lines)
    assert.are.same({ 1 }, layout.files)
    assert.are.same({ 2 }, layout.hunks)
    assert.are.equal(1, layout.file_rows.old)
    assert.are.equal(1, layout.file_rows.new)
    assert.are.same({ 10, "" }, result.numbers[4])
    assert.are.same({ "", 10 }, result.numbers[5])
    assert.are.same({ old }, layout.rows[3].comments)
    assert.are.same({ old, other }, layout.cards[4])
    assert.are.same({ new }, layout.cards[5])
    assert.are.equal("before", layout.rows[4].content[10])
    assert.are.equal("after", layout.rows[5].content[10])
    assert.are.equal(2, layout.open_count)
    assert.are.same({ 4 }, layout.open_rows)
  end)

  it("names the section, shows actual ranges and handles zero and single line sides", function()
    local files = require("locoreview.git_diff").parse_lines({
      "diff --git a/one b/one",
      "@@ -20,2 +20,3 @@ function search()",
      " a",
      "-old",
      "+b",
      "+c",
      "diff --git a/two b/two",
      "new file mode 100644",
      "@@ -0,0 +1 @@",
      "+added",
      "diff --git a/three b/three",
      "deleted file mode 100644",
      "@@ -1 +0,0 @@",
      "-removed",
    })
    local result = render.build(files, {})
    local rows = result.layout.hunks
    assert.matches("Before 20–21 → After 20–22.*function search%(%)", result.lines[rows[1]])
    assert.matches("Before — → After 1", result.lines[rows[2]])
    assert.matches("Before 1 → After —", result.lines[rows[3]])
    assert.matches("New", result.lines[result.layout.files[2]])
    assert.matches("Deleted", result.lines[result.layout.files[3]])
  end)

  it("counts reviewed files without changing file positions or hunk rows", function()
    local files = {}
    for _, name in ipairs({ "a", "b", "c" }) do
      table.insert(files, { file = name, stats = { added = 0, removed = 0 }, status = "binary", hunks = {} })
    end
    local result = render.build(files, {}, nil, resolve, error, { a = "changed", b = "reviewed", c = "unreviewed" })
    assert.are.equal(1, result.layout.reviewed)
    assert.are.same({ 1, 4, 7 }, result.layout.files)
    assert.matches("↻ Changed", result.lines[1])
    assert.matches("✓ Reviewed", result.lines[4])
    assert.are.equal("unreviewed", result.layout.contexts[8].status)
  end)

  it("distinguishes comments outside an empty diff from missing source lines", function()
    local saved = { id = "RV-0001", file = "a", line_ref = "new", line = 1, status = "open" }
    local lost = { id = "RV-0002", file = "a", line_ref = "new", line = 2, status = "open", issue = "Check this" }
    local result = render.build({}, { saved, lost }, "main", resolve, function() return { "present" } end)
    assert.are.equal("  no changes against main", result.lines[1])
    assert.are.equal("Outside this diff", result.layout.positions[saved.id].placement)
    assert.are.equal("Needs reattachment", result.layout.positions[lost.id].placement)
    assert.is_true(result.layout.rows[3].unplaced)
    assert.are.same({ 2, 3 }, result.layout.open_rows)
  end)
end)
