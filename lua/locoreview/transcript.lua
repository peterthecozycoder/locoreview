-- Decode the JSON Lines protocols at the event boundary. Ordinary stdout and
-- stderr share the same log and pass through as text.
local M = {}
local function object(v) return type(v) == "table" and v or {} end
local function text(v) return type(v) == "string" and v or nil end

local function append(lines, value)
  if type(value) == "string" and value ~= "" then table.insert(lines, (value:gsub("\n$", ""))) end
end

local function message(value) return text(value) or text(object(value).message) end

local function changes(lines, result, args)
  local patch = text(result.diffString) or text(result.diff) or text(result.patch) or text(args.patch)
  if patch and patch ~= "" then return append(lines, patch) end
  local hunks = object(result.structuredPatch)
  if #hunks > 0 then
    for _, h in ipairs(hunks) do
      if type(h) == "table" and type(h.lines) == "table" then
        table.insert(lines, ("@@ -%d,%d +%d,%d @@"):format(h.oldStart, h.oldLines, h.newStart, h.newLines))
        for _, row in ipairs(h.lines) do
          append(lines, row)
        end
      end
    end
    return
  end
  local before = text(result.beforeFullFileContent) or text(result.originalFile)
  local after = text(result.afterFullFileContent) or text(result.content)
  if result.type == "create" then before = "" end
  local excerpt = before == nil or after == nil
  if excerpt then
    before = text(args.old_string) or text(args.oldString) or text(args.oldText) or text(result.oldString)
    after = text(args.new_string) or text(args.newString) or text(args.newText) or text(result.newString)
  end
  if before and after and before ~= after then
    local diff = vim.text and vim.text.diff or vim.diff
    local unified = diff(before, after, { result_type = "unified", ctxlen = 3 })
    if excerpt then append(lines, "Replacement excerpt") end
    append(lines, unified)
  end
end

local function tool_label(name, args)
  if type(args.command) == "string" then return "$ " .. args.command end
  local target = text(args.file_path) or text(args.path) or text(args.pattern) or text(args.query)
  return target and (name .. "  " .. target) or name
end

local function tool_result(lines, call, result, fallback, failed)
  if failed then
    append(
      lines,
      "Error · " .. (message(result.error) or text(result.stderr) or message(result) or fallback or call.name)
    )
    return
  end
  local name = call.name:lower()
  if name == "bash" or name == "shell" then
    append(lines, text(result.stdout) or text(result.output) or fallback)
    append(lines, result.stderr)
    if type(result.exitCode) == "number" then append(lines, "Exit " .. result.exitCode) end
  elseif
    result.structuredPatch
    or result.diffString
    or result.diff
    or result.patch
    or result.beforeFullFileContent
    or name:find("edit")
    or name:find("write")
    or name:find("replace")
    or name:find("patch")
  then
    changes(lines, result, call.args)
  elseif not name:find("read") then
    append(lines, message(result) or fallback)
  end
end

local change_labels = { add = "Added", update = "Updated", delete = "Deleted" }

local function codex(lines, state, item, phase)
  local kind = item.type
  if kind == "command_execution" then
    local id = text(item.id) or text(item.command)
    if phase == "item.started" or (phase == "item.completed" and not state.tools[id]) then
      append(lines, "$ " .. (text(item.command) or "command"))
    end
    if id then state.tools[id] = phase ~= "item.completed" or nil end
    if phase == "item.completed" then
      append(lines, item.aggregated_output)
      append(lines, "Exit " .. tostring(item.exit_code ~= vim.NIL and item.exit_code or item.status))
    end
  elseif kind == "file_change" and phase == "item.completed" then
    for _, file in ipairs(object(item.changes)) do
      local complete = item.status == "completed"
      local label = complete and change_labels[file.kind]
        or (item.status or "File change") .. " · " .. (file.kind or "edit")
      append(lines, label .. "  " .. (file.path or ""))
      if complete then changes(lines, file, {}) end
    end
  elseif kind == "mcp_tool_call" then
    if phase == "item.started" then
      append(lines, ("%s · %s"):format(item.server, item.tool))
    elseif phase == "item.completed" then
      append(lines, message(item.error))
      for _, block in ipairs(object(object(item.result).content)) do
        append(lines, object(block).text)
      end
    end
  elseif phase == "item.completed" then
    if kind == "agent_message" then
      state.last_message = text(item.text)
      append(lines, item.text)
    elseif kind == "error" then
      append(lines, "Error · " .. (message(item) or "tool failed"))
    elseif kind == "web_search" then
      append(lines, "Search  " .. (text(item.query) or ""))
    elseif kind == "todo_list" then
      for _, task in ipairs(object(item.items)) do
        append(lines, (task.completed and "[x] " or "[ ] ") .. task.text)
      end
    elseif kind ~= "reasoning" then
      append(lines, kind)
    end
  end
end

local function cursor_tool(lines, state, event)
  local tools = object(event.tool_call)
  local key, spec = "function", object(tools["function"])
  for name, value in pairs(tools) do
    if type(name) == "string" and name:match("ToolCall$") then
      key, spec = name, object(value)
      break
    end
  end
  local name = text(spec.name) or key:gsub("ToolCall$", "")
  name = name:sub(1, 1):upper() .. name:sub(2)
  local args = spec.args or spec.arguments
  if type(args) == "string" then
    local ok, decoded = pcall(vim.json.decode, args)
    args = ok and decoded or nil
  end
  local call = { name = name, args = object(args) }
  local id = text(event.call_id)
  if event.subtype == "started" then
    if id then state.tools[id] = call end
    append(lines, tool_label(name, call.args))
  else
    local previous = id and state.tools[id]
    if previous and not next(call.args) then call = previous end
    if not previous then append(lines, tool_label(call.name, call.args)) end
    if id then state.tools[id] = nil end
    local outcome = object(spec.result or event.result)
    local failure = outcome.error or outcome.failure or outcome.rejected
    local result = object(failure or outcome.success or outcome)
    tool_result(lines, call, result, message(failure), failure ~= nil or event.success == false)
  end
end

local function blocks_text(blocks)
  if type(blocks) == "string" then return blocks end
  local pieces = {}
  for _, block in ipairs(object(blocks)) do
    if object(block).type == "text" and text(block.text) then table.insert(pieces, block.text) end
  end
  return #pieces > 0 and table.concat(pieces, "\n") or nil
end

local function session_metadata(state, event)
  if event.parent_tool_use_id and event.parent_tool_use_id ~= vim.NIL then return end
  local id = text(event.thread_id) or text(event.session_id)
  if id and id:match("^[%w][%w_.%-]*$") then state.session_id = state.session_id or id end
  local model = text(event.model) or text(object(event.message).model)
  if model and model:find("%S") and not model:find("%c") then state.model = model end
end

local function render(state, event)
  local lines, kind = {}, event.type
  if type(kind) ~= "string" then return nil end
  -- Cursor's optional partial-output mode sends text deltas, then repeats
  -- their assembled text before a tool call or the final result.
  local content = object(event.message).content
  if kind == "assistant" and event.timestamp_ms and not event.model_call_id and not event.tool_call then
    local piece = blocks_text(content)
    if piece then
      state.deltas = state.deltas or {}
      table.insert(state.deltas, piece)
      return piece
    end
  end
  local prefix = ""
  if state.deltas then
    state.last_message = table.concat(state.deltas)
    state.deltas = nil
    if state.last_message:sub(-1) ~= "\n" then prefix = "\n" end
    if kind == "assistant" and blocks_text(content) == state.last_message then return prefix end
  end
  if kind:match("^item%.") then
    codex(lines, state, object(event.item), kind)
  elseif kind == "error" or kind == "turn.failed" then
    append(lines, "Error · " .. (message(event.error) or message(event) or kind))
  elseif kind == "thread.started" or (kind == "system" and event.subtype == "init") then
    session_metadata(state, event)
    append(lines, "Session started")
  elseif kind == "tool_call" or type(event.tool_call) == "table" then
    cursor_tool(lines, state, event)
  elseif kind == "assistant" or kind == "user" then
    if kind == "assistant" then session_metadata(state, event) end
    local blocks = object(event.message).content
    for _, block in ipairs(object(blocks)) do
      if block.type == "text" and kind == "assistant" then
        append(lines, block.text)
      elseif block.type == "tool_use" then
        local call = { name = text(block.name) or "Tool", args = object(block.input) }
        if block.id then state.tools[block.id] = call end
        append(lines, tool_label(call.name, call.args))
      elseif block.type == "tool_result" then
        local call = state.tools[block.tool_use_id] or { name = "Tool", args = {} }
        if block.tool_use_id then state.tools[block.tool_use_id] = nil end
        tool_result(lines, call, object(event.tool_use_result), blocks_text(block.content), block.is_error == true)
      end
    end
    if kind == "assistant" then
      state.last_message = blocks_text(blocks)
      if type(blocks) == "string" then append(lines, blocks) end
      if event.error then append(lines, message(event.error)) end
    end
  elseif kind == "result" then
    session_metadata(state, event)
    if event.result ~= state.last_message then append(lines, event.result) end
    state.last_message = text(event.result) or state.last_message
    for _, err in ipairs(object(event.errors)) do
      append(lines, message(err))
    end
    if event.is_error and #lines == 0 then append(lines, event.subtype or "Agent failed") end
  elseif kind == "system" then
    append(lines, text(event.message) or text(event.subtype))
  elseif
    kind == "turn.started"
    or kind == "turn.completed"
    or kind == "stream_event"
    or kind == "thinking"
    or kind == "rate_limit_event"
  then
    -- The complete assistant/tool messages carry the user-facing content.
    return prefix
  else
    return nil
  end
  return prefix .. (#lines > 0 and table.concat(lines, "\n") .. "\n" or "")
end

local function format_line(state, line, ending)
  if line:match("^%s*{") then
    local ok, event = pcall(vim.json.decode, line)
    if ok and type(event) == "table" then
      local rendered, result = pcall(render, state, event)
      if rendered and result then
        state.protocol = true
        return result
      end
    end
  end
  return line .. ending
end

function M.new() return { pending = "", tools = {} } end

-- A read can end inside a JSON string or even a UTF-8 character. Only decode
-- complete records. Plain text may stream partial lines without a newline.
function M.feed(state, data, eof)
  if data == "" and not eof then return "" end
  data = state.pending .. data
  state.pending = ""
  local out, start = {}, 1
  while true do
    local stop = data:find("\n", start, true)
    if not stop then break end
    local line = data:sub(start, stop - 1)
    table.insert(out, state.plain and (line .. "\n") or format_line(state, line, "\n"))
    state.plain, start = false, stop + 1
  end
  local rest = data:sub(start)
  if rest ~= "" then
    if state.plain or not (rest:match("^%s*{") or rest:match("^%s*$")) then
      table.insert(out, rest)
      state.plain = true
    elseif eof then
      table.insert(out, format_line(state, rest, ""))
    else
      state.pending = rest
    end
  end
  -- A stream can end before the provider sends its assembled message.
  if eof and state.deltas then
    state.last_message = table.concat(state.deltas)
    state.deltas = nil
  end
  return table.concat(out)
end

-- Read a bounded block, or the tail when offset is nil.
function M.read(path, offset, limit)
  local fd = vim.uv.fs_open(path, "r", 0)
  if not fd then return "", true, 0 end
  local stat = vim.uv.fs_fstat(fd)
  local size = stat and stat.size or 0
  offset = offset or math.max(0, size - limit)
  local data = vim.uv.fs_read(fd, math.min(limit, math.max(0, size - offset)), offset) or ""
  vim.uv.fs_close(fd)
  return data, #data == 0 or offset + #data >= size, offset
end

return M
