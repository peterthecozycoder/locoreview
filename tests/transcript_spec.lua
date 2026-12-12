local transcript = require("locoreview.transcript")

local function format(events)
  local encoded = {}
  for _, event in ipairs(events) do
    table.insert(encoded, vim.json.encode(event))
  end
  -- Exercise split JSON, UTF-8 codepoints, and a final record without a newline.
  local input = table.concat(encoded, "\n")
  local state, chunks = transcript.new(), {}
  for i = 1, #input, 11 do
    table.insert(chunks, transcript.feed(state, input:sub(i, i + 10), false))
  end
  table.insert(chunks, transcript.feed(state, "", true))
  return table.concat(chunks)
end

describe("agent transcripts", function()
  it("shows Codex commands, output, path-only changes, messages and failures", function()
    local output = format({
      { type = "thread.started", thread_id = "uuid" },
      { type = "item.started", item = { type = "command_execution", command = "git diff" } },
      {
        type = "item.completed",
        item = {
          type = "command_execution",
          command = "git diff",
          aggregated_output = "@@ -1 +1 @@\n-one\n+two\n",
          exit_code = 0,
        },
      },
      {
        type = "item.completed",
        item = {
          type = "file_change",
          status = "completed",
          changes = { { kind = "update", path = "file.lua" } },
        },
      },
      { type = "item.completed", item = { type = "agent_message", text = "Updated café." } },
      { type = "turn.completed", usage = { input_tokens = 350 } },
      { type = "turn.failed", error = { message = "Request failed" } },
    })
    assert.are.equal(
      "Session started\n$ git diff\n@@ -1 +1 @@\n-one\n+two\nExit 0\n"
        .. "Updated  file.lua\nUpdated café.\nError · Request failed\n",
      output
    )
  end)

  it("joins Cursor text deltas without replaying its final answer", function()
    local function assistant(value, timestamp)
      return {
        type = "assistant",
        timestamp_ms = timestamp,
        message = { content = { { type = "text", text = value } } },
      }
    end
    assert.are.equal(
      "Looking\nnow.\n",
      format({
        assistant("Looking\n", 1),
        assistant("now.", 2),
        assistant("Looking\nnow."),
        { type = "result", result = "Looking\nnow." },
      })
    )
  end)

  it("keeps the final streamed message when there is no closing provider event", function()
    local state = transcript.new()
    for i, text in ipairs({ "First ", "second" }) do
      local event = { type = "assistant", timestamp_ms = i, message = { content = text } }
      transcript.feed(state, vim.json.encode(event) .. "\n", false)
    end
    assert.are.equal("", transcript.feed(state, "", true))
    assert.are.equal("First second", state.last_message)
  end)

  it("formats Cursor reads, edit diffs and shell results, and skips duplicate final text", function()
    local function tool(stage, name, payload)
      return { type = "tool_call", subtype = stage, call_id = name, tool_call = { [name] = payload } }
    end
    local output = format({
      tool("started", "readToolCall", { args = { path = "file.lua" } }),
      tool("completed", "readToolCall", { result = { success = { content = "whole file" } } }),
      tool("started", "editToolCall", { args = { path = "file.lua" } }),
      tool(
        "completed",
        "editToolCall",
        { result = { success = { beforeFullFileContent = "one\n", afterFullFileContent = "two\n" } } }
      ),
      tool("started", "shellToolCall", { args = { command = "make test" } }),
      tool("completed", "shellToolCall", { result = { success = { stdout = "tests passed", exitCode = 0 } } }),
      { type = "assistant", message = { content = { { type = "text", text = "Done" } } } },
      { type = "result", result = "Done" },
    })
    assert.are.equal(
      "Read  file.lua\nEdit  file.lua\n@@ -1 +1 @@\n-one\n+two\n$ make test\ntests passed\nExit 0\nDone\n",
      output
    )
  end)

  it("uses Claude's actual hunk coordinates and reports rejected edits without a patch", function()
    local function call(id)
      return {
        type = "assistant",
        message = {
          content = {
            {
              type = "tool_use",
              id = id,
              name = "Edit",
              input = { file_path = "src/x", old_string = "a", new_string = "b" },
            },
          },
        },
      }
    end
    local function result(id, content, tool, failed)
      return {
        type = "user",
        tool_use_result = tool,
        message = { content = { { type = "tool_result", tool_use_id = id, content = content, is_error = failed } } },
      }
    end
    local output = format({
      call("a"),
      result("a", "success", {
        structuredPatch = {
          { oldStart = 91, oldLines = 1, newStart = 91, newLines = 2, lines = { "-a", "+b", "+c" } },
        },
      }),
      call("b"),
      result("b", "User declined", nil, true),
    })
    assert.are.equal("Edit  src/x\n@@ -91,1 +91,2 @@\n-a\n+b\n+c\nEdit  src/x\nError · User declined\n", output)
  end)

  it("passes partial plain output, unknown JSON and malformed records through", function()
    local stream = transcript.new()
    assert.are.equal("waiting", transcript.feed(stream, "waiting", false))
    assert.are.equal("...\n", transcript.feed(stream, "...\n{", false))
    assert.are.equal("{broken\n", transcript.feed(stream, "broken\n", false))
    local line = '{"custom":"☀"}'
    assert.are.equal(line, transcript.feed(stream, line, true))
  end)
end)
