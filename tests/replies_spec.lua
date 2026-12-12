local replies = require("locoreview.replies")

describe("agent replies", function()
  local function parse(results)
    local comments = {}
    for i = 1, 8 do
      table.insert(comments, { id = "RV-" .. i })
    end
    return replies.parse("Done\n```json\n" .. vim.json.encode({ results = results }) .. "\n```", comments)
  end

  it("keeps only valid assigned outcomes and flags duplicates", function()
    local results = {}
    for i, outcome in ipairs({
      "addressed",
      "already_fixed",
      "needs_clarification",
      "unable_to_address",
      "unknown",
      "addressed",
      "addressed",
      "addressed",
      "addressed",
    }) do
      results[i] = { id = "RV-" .. i, outcome = outcome, summary = "Summary", files = {}, checks = {} }
    end
    results[6].summary = "  "
    results[7].files = vim.empty_dict()
    results[8].checks = { 3 }
    local parsed = parse(results)
    assert.are.equal(4, vim.tbl_count(parsed))
    for i = 1, 4 do
      assert.are.equal(results[i].outcome, parsed[results[i].id].outcome)
    end
    table.insert(results, { id = "RV-2" })
    assert.are.same({ ambiguous = true }, parse(results)["RV-2"])
  end)

  it("rejects malformed saved attempts before the UI uses their fields", function()
    local attempt =
      { run = 1, agent = "Demo", uid = "abc", date = "today", started = 0, elapsed = 2, status = "finished" }
    assert.are.same(attempt, replies.decode(vim.json.encode(attempt)))
    for _, fields in ipairs({ { run = -1 }, { elapsed = 1.5 }, { files = 3 }, { summary = {} } }) do
      local invalid = vim.tbl_extend("force", attempt, fields)
      assert.is_nil(replies.decode(vim.json.encode(invalid)))
    end
  end)

  it("never salvages earlier examples from malformed or plain output", function()
    local comments = { { id = "RV-1" } }
    local example =
      '```json\n{"results":[{"id":"RV-1","outcome":"addressed","summary":"ok","files":[],"checks":[]}]}\n```'
    for _, text in ipairs({ "Done", example .. "\nDone", example .. "\n```json\n{\n```", replies.prompt }) do
      assert.are.same({}, replies.parse(text, comments))
    end
  end)
end)
