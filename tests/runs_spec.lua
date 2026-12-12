local runs = require("locoreview.runs")
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local config = require("locoreview.config")
local pr = require("locoreview.pr_view")
local api = vim.api

describe("background agent handoff", function()
  local tmp, root, ctx, previous_state, previous_cwd, previous_select, previous_input
  local previous_path
  local agent = {
    name = "Scout",
    command = {
      "sh",
      "-c",
      'cat >/dev/null; echo "working in $PWD"; while [ ! -e release ]; do sleep 0.05; done; echo "checked" >&2',
    },
  }
  local ids = { "RV-0001", "RV-0002" }
  local function lines() return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n") end
  local function key(lhs) vim.fn.maparg(lhs, "n", false, true).callback() end
  local function wait_until(predicate) assert.is_true(vim.wait(8000, predicate, 20)) end
  before_each(function()
    previous_cwd, previous_state = vim.fn.getcwd(), vim.env.XDG_STATE_HOME
    previous_select = vim.ui.select
    previous_path = vim.env.PATH
    previous_input = vim.ui.input
    tmp = vim.fn.tempname()
    vim.fn.mkdir(tmp .. "/checkout", "p")
    root = vim.uv.fs_realpath(tmp .. "/checkout")
    vim.env.XDG_STATE_HOME = tmp .. "/state"
    vim.opt.runtimepath:append(previous_cwd)
    vim.fn.chdir(root)
    local function git(args) assert.are.equal(0, vim.system(vim.list_extend({ "git" }, args)):wait().code) end
    git({ "init", "-q" })
    vim.fn.writefile({ "one" }, "work.txt")
    git({ "add", "work.txt" })
    git({ "-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "-qm", "base" })
    vim.fn.writefile({ "two" }, "work.txt")
    config.setup({ agents = { agent } })
    ctx = runs.context(root, root .. "/review.md")
    for _, issue in ipairs({ "first", "second" }) do
      assert(
        store.add(ctx.review_file, { file = "work.txt", line = 1, status = "open", severity = "low", issue = issue })
      )
    end
  end)
  after_each(function()
    vim.ui.select = previous_select
    vim.ui.input = previous_input
    vim.env.PATH = previous_path
    pr.close()
    vim.fn.writefile({}, root .. "/release")
    vim.wait(5000, function() return #assert(runs.registry(ctx)).runs == 0 end, 20)
    vim.fn.chdir(previous_cwd)
    vim.env.XDG_STATE_HOME = previous_state
    config.setup({})
    vim.fn.delete(tmp, "rf")
  end)

  local function report(id, summary)
    return "```json\n"
      .. vim.json.encode({
        results = {
          { id = id, outcome = "addressed", summary = summary, files = { "work.txt" }, checks = { "2 tests passed" } },
        },
      })
      .. "\n```"
  end

  local function emit(output, code)
    return {
      name = "Demo",
      command = {
        "sh",
        "-c",
        [[cat >/dev/null; printf '%s' "$1"; exit "$2"]],
        "demo",
        output,
        tostring(code or 0),
      },
    }
  end

  it("jumps from list and transcript, preserving Markdown and linking the latest reply", function()
    local text = "Please fix this\nagent_reply: literal\n---\n### RV-9999"
    assert(store.mutate(ctx.review_file, ids[1], store.update, { requested_change = text }))
    pr.open()
    local owner = api.nvim_get_current_win()
    local answer = report(ids[1], "Fixed empty input")
    local run = assert(runs.launch(ctx, emit(answer), { ids[1] }))
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    local function cards() return vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) end
    wait_until(function() return cards():find("Fixed empty input", 1, true) end)
    assert.matches("Reported check: 2 tests passed", cards(), 1, true)
    key("A")
    key("c")
    assert.are.equal(owner, api.nvim_get_current_win())
    assert.are.equal("+two", api.nvim_get_current_line())
    key("T")
    assert.matches("needs_clarification", lines())
    assert.matches(answer, lines(), 1, true)
    key("c")
    assert.are.equal(owner, api.nvim_get_current_win())
    local item = store.load(ctx.review_file)[1]
    assert.are.equal(text, item.requested_change)
    assert.are.equal("open", item.status)
    assert.are.equal(run.uid, item.replies[1].uid)
    pr.close()
    pr.open()
    pr.refresh()
    pr.refresh()
    assert.are.equal(1, #store.load(ctx.review_file)[1].replies)
    assert.matches("Fixed empty input", cards(), 1, true)
  end)

  it("shows a live reply outside the diff and remembers pending review without local history", function()
    vim.fn.writefile({ "one" }, "work.txt")
    pr.open()
    assert.matches("Outside this diff", lines())
    assert(runs.launch(ctx, emit(report(ids[1], "Outside fix")), { ids[1] }))
    wait_until(function()
      local marks = api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })
      return vim.inspect(marks):find("Outside fix", 1, true)
    end)
    pr.close()
    vim.fn.delete(ctx.dir, "rf")
    vim.fn.writefile({ "two" }, "work.txt")
    pr.open()
    pr.show_handoff()
    assert.matches("Demo #1 · Awaiting review", lines(), 1, true)
    assert.matches("[ ] RV-0001", lines(), 1, true)
    assert.matches("[x] RV-0002", lines(), 1, true)
  end)

  it("verifies checkout changes and sends one reply back with a saved follow-up", function()
    local run = assert(runs.launch(ctx, emit(report(ids[1], "First pass")), { ids[1] }))
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    pr.open()
    pr.jump_to_run(run, function() end)
    local cards = vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }))
    assert.matches("Ready for review", cards, 1, true)
    key("D")
    assert.matches("work.txt", api.nvim_get_current_line(), 1, true)
    pr.jump_to_run(run, function() end)
    key("H")
    assert.matches("[x] RV-0001", lines(), 1, true)
    assert.matches("[ ] RV-0002", lines(), 1, true)
    local note = "Also test whitespace."
    vim.ui.input = function(_, callback) callback(note) end
    key("i")
    key("<Tab>")
    assert.matches(note, lines(), 1, true)
    assert.matches("First pass", lines(), 1, true)
    key("<C-r>")
    vim.fn.writefile({}, root .. "/release")
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    assert.matches(note, fs.read(runs.directory(ctx, 2) .. "/prompt.md"), 1, true)
    pr.close()
    pr.open()
    pr.refresh()
    pr.refresh()
    local items = store.load(ctx.review_file)
    assert.are.equal(2, #items[1].replies)
    assert.are.equal(note, items[1].replies[2].instructions)
    assert.are.equal("first", items[1].issue)
    assert.are.equal("open", items[1].status)
    assert.is_nil(items[2].replies)
  end)

  it("notifies once without changing focus and retries a failed selection from its transcript", function()
    pr.open()
    local messages = {}
    local notify = vim.notify
    vim.notify = function(text) table.insert(messages, text) end
    local ok, err = pcall(function()
      assert(runs.launch(ctx, emit(report(ids[2], "Partial"), 1), { ids[2] }))
      wait_until(function() return #runs.registry(ctx).runs == 0 end)
      local owner = api.nvim_get_current_win()
      pr.refresh()
      pr.refresh()
      assert.are.equal(owner, api.nvim_get_current_win())
      assert.are.equal(1, #messages)
      assert.matches("Demo #1 failed · 1 reply", messages[1], 1, true)
    end)
    vim.notify = notify
    assert(ok, err)
    key("A")
    local footer = api.nvim_win_get_config(0).footer[1][1]
    assert.matches("R retry", footer, 1, true)
    assert.is_nil(footer:find("s stop", 1, true))
    key("<CR>")
    key("R")
    assert.matches("[ ] RV-0001", lines(), 1, true)
    assert.matches("[x] RV-0002", lines(), 1, true)
    assert.are.equal(1, runs.registry(ctx).last_id)
    assert(runs.launch(ctx, agent, { ids[2] }))
    local asked = false
    vim.ui.select = function(_, opts, callback)
      asked = opts.prompt:find("Already assigned", 1, true) ~= nil
      callback("no")
    end
    key("<C-r>")
    assert.is_true(asked)
    assert.are.equal(2, runs.registry(ctx).last_id)
  end)

  it("filters assigned comments and ignores reports inside provider tool output", function()
    assert(store.add(ctx.review_file, { file = "other", line = 1, status = "open", severity = "low", issue = "other" }))
    assert(store.mutate(ctx.review_file, ids[2], store.update, { file = "missing" }))
    local output = vim.json.encode({
      type = "item.completed",
      item = { type = "command_execution", aggregated_output = report(ids[2], "tool output"), exit_code = 0 },
    }) .. "\n" .. vim.json.encode({
      type = "item.completed",
      item = { type = "agent_message", text = report(ids[1], "Done") },
    })
    assert(runs.launch(ctx, emit(output), ids))
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    pr.open()
    key("A")
    key("<CR>")
    assert.matches("RV-0001 · Addressed", lines(), 1, true)
    assert.matches("RV-0002 · No structured reply", lines(), 1, true)
    assert.matches("Reported check: 2 tests passed", lines(), 1, true)
    assert.is_nil(lines():find("tool output", 1, true))
    key("t")
    assert.matches("Handoff", lines())
    key("t")
    assert.matches("Agent report", lines())
    vim.ui.select = function(items, opts, callback)
      assert.are.equal(2, #items)
      assert.matches("second", opts.format_item(items[2]))
      callback(items[2])
    end
    key("c")
    assert.matches("Needs reattachment · RV-0002", api.nvim_get_current_line(), 1, true)
    local items = store.load(ctx.review_file)
    assert.are.equal("Done", items[1].replies[1].summary)
    assert.is_nil(items[2].replies[1].summary)
    assert.is_nil(items[3].replies)
    assert.matches("No structured reply", vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })))
  end)

  it("brings the chosen card to the front when comments share a line", function()
    assert(runs.launch(ctx, emit("Done"), ids))
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    pr.open()
    key("A")
    key("<CR>")
    assert.matches("Done", lines())
    local row = vim.fn.search(ids[2], "W")
    assert.is_true(row > 0)
    vim.ui.select = function() error("report row already identifies the comment") end
    key("c")
    local cards = vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }))
    assert.is_true(cards:find(ids[2], 1, true) < cards:find(ids[1], 1, true))
  end)

  it("keeps late replies in launch order without restoring a deleted comment", function()
    local first = assert(runs.launch(ctx, agent, ids))
    assert(store.mutate(ctx.review_file, ids[2], store.delete))
    assert(
      store.add(ctx.review_file, { file = "work.txt", line = 1, status = "open", severity = "low", issue = "new" })
    )
    assert(runs.launch(ctx, emit(report(ids[1], "Partial fix"), 1), { ids[1] }, { [first.id] = true }))
    wait_until(function() return #runs.registry(ctx).runs == 1 end)
    assert(store.mutate(ctx.review_file, ids[1], store.update, { issue = "Reviewer edit" }))
    vim.fn.writefile({}, root .. "/release")
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    local items = store.load(ctx.review_file)
    assert.is_nil(items[2].replies)
    assert.are.equal("Reviewer edit", items[1].issue)
    local history = items[1].replies
    assert.are.equal(2, #history)
    assert.are.equal("Scout", history[1].agent)
    assert.are.equal("failed", history[2].status)
    pr.open()
    key("A")
    key("c")
    key("K")
    assert.matches("Partial fix", lines())
    assert.matches("Scout #1", lines(), 1, true)
  end)

  it("launches the checked selection from the diff and opens live output and history", function()
    pr.open()
    local owner = api.nvim_get_current_win()
    local cursor = api.nvim_win_get_cursor(owner)
    key("H")
    assert.matches("Ctrl-R Run Scout", api.nvim_win_get_config(0).footer[1][1], 1, true)
    assert.matches("Checkout  " .. root, lines(), 1, true)
    assert.matches("Scout · Access unknown · sh -c", lines(), 1, true)
    key("j")
    key("<Space>")
    key("<C-r>")
    assert.are.equal(owner, api.nvim_get_current_win())
    assert.are.same(cursor, api.nvim_win_get_cursor(owner))
    assert.matches("1 active", vim.wo[owner].winbar)
    local cards = vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }))
    assert.matches("#1 running", cards, 1, true)
    local tick = api.nvim_buf_get_changedtick(0)
    vim.cmd("redraw")
    wait_until(function() return vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) ~= cards end)
    assert.are.equal(tick, api.nvim_buf_get_changedtick(0))
    local items = assert(store.load(ctx.review_file))
    assert.are.equal("Scout", items[1].assigned_to)
    assert.is_nil(items[2].assigned_to)
    assert.are.equal("open", items[1].status)
    key("H")
    assert.matches("Scout #1 running", lines(), 1, true)
    key("q")
    key("A")
    assert.matches("Scout", lines())
    key("<CR>")
    wait_until(function() return lines():find("working in " .. root, 1, true) ~= nil end)
    assert.matches(ctx.registry, lines(), 1, true)
    vim.fn.writefile({}, root .. "/release")
    wait_until(function() return lines():match("checked") and #assert(runs.registry(ctx)).runs == 0 end)
    key("q")
    assert.matches("finished", lines())
    key("q")
    assert.are.equal(owner, api.nvim_get_current_win())
    wait_until(function() return not vim.wo[owner].winbar:match("active") end)
    assert.are.equal("open", store.load(ctx.review_file)[1].status)
    assert.are.equal(0, vim.fn.isdirectory(root .. "/.locoreview"))
  end)

  it("reconciles a run left active after its processes have disappeared", function()
    local run = {
      id = 1,
      agent = "Scout",
      review_file = ctx.review_file,
      root = root,
      status = "running",
      started = os.time(),
      comments = { { id = ids[1], file = "work.txt" } },
      worker_pid = 2147483646,
      agent_pid = 2147483645,
    }
    local dir = runs.directory(ctx, run.id)
    assert(fs.write(dir .. "/run.json", vim.json.encode(run)))
    assert(fs.write(ctx.registry, vim.json.encode({ last_id = 1, runs = { run } })))
    pr.open()
    assert.are.equal(0, #runs.registry(ctx).runs)
    key("A")
    assert.matches("interrupted", lines())
  end)

  it("makes a recovered retry supersede the previous successful attempt", function()
    local run = assert(runs.launch(ctx, emit(report(ids[1], "First pass")), { ids[1] }))
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    run.id, run.uid = 2, "interrupted-retry"
    run.worker_pid, run.agent_pid = 2147483646, 2147483645
    assert(fs.write(runs.directory(ctx, 2) .. "/run.json", vim.json.encode(run)))
    assert(fs.write(ctx.registry, vim.json.encode({ last_id = 2, runs = { run } })))
    pr.open()
    local history = store.load(ctx.review_file)[1].replies
    assert.are.equal("finished", history[1].status)
    assert.are.equal("interrupted", history[2].status)
    pr.show_handoff()
    assert.matches("[x] RV-0001", lines(), 1, true)
  end)

  it("stops the selected run and its shell tool, keeping the other run and the transcript", function()
    local stubborn = {
      name = "Writer",
      command = {
        "sh",
        "-c",
        [[
      cat >/dev/null
      echo edited >work.txt
      echo "edit saved"
      sh -c 'trap "" TERM; echo $$ >tool.pid; while [ ! -e release ]; do sleep 0.05; done' &
      wait
    ]],
      },
    }
    local writer = assert(runs.launch(ctx, stubborn, { ids[1] }))
    local other = assert(runs.launch(ctx, agent, { ids[2] }))
    local dir = runs.directory(ctx, writer.id)
    wait_until(
      function() return fs.read(root .. "/tool.pid") and fs.read(dir .. "/transcript.log") == "edit saved\n" end
    )
    local tool_pid = tonumber(fs.read(root .. "/tool.pid"))
    pr.open()
    key("A")
    assert.matches("s stop", api.nvim_win_get_config(0).footer[1][1], 1, true)
    local preview = vim.fn.search("edit saved", "c")
    assert.is_true(preview > 1)
    local answer = "no"
    vim.ui.select = function(_, opts, choose)
      assert.are.equal("Stop Writer #" .. writer.id .. "?", opts.prompt)
      choose(answer)
    end
    key("s") -- The preview row belongs to Writer, even though Scout is listed first.
    assert.are.equal("running", runs.record(dir).status)
    answer = "yes"
    key("s")
    assert.matches("stopping", lines())
    assert(runs.stop(ctx, writer.id)) -- A second editor can request the same stop.
    wait_until(function() return runs.record(dir).status == "stopped" and #runs.registry(ctx).runs == 1 end)
    assert.are.equal(other.id, runs.registry(ctx).runs[1].id)
    wait_until(function() return vim.uv.kill(tool_pid, 0) == nil end)
    assert.are.equal("edited\n", fs.read(root .. "/work.txt"))
    assert.are.equal("edit saved\n", fs.read(dir .. "/transcript.log"))
    assert.are.equal("open", store.load(ctx.review_file)[1].status)
    assert.are.equal("Writer", store.load(ctx.review_file)[1].assigned_to)
    assert.is_nil(runs.stop(ctx, writer.id))
    key("q")
    key("H")
    assert.matches("[x] RV-0001", lines(), 1, true)
    assert.matches("[ ] RV-0002", lines(), 1, true)
    key("q")
    assert(runs.launch(ctx, agent, { ids[1] })) -- No active assignment conflict.
  end)

  it("stops from the transcript and keeps a run's natural result if it finishes during confirmation", function()
    local run = assert(runs.launch(ctx, agent, { ids[1] }))
    local dir = runs.directory(ctx, run.id)
    pr.open()
    key("A")
    key("<CR>")
    local confirm
    vim.ui.select = function(_, _, choose) confirm = choose end
    key("s")
    vim.fn.writefile({}, root .. "/release")
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    confirm("yes")
    assert.are.equal("finished", runs.record(dir).status)

    vim.fn.delete(root .. "/release")
    local next_run = assert(runs.launch(ctx, agent, { ids[1] }))
    key("q")
    api.nvim_win_set_cursor(0, { 1, 0 })
    key("<CR>")
    wait_until(function() return lines():find("working in", 1, true) ~= nil end)
    assert.matches("s stop", api.nvim_win_get_config(0).footer[1][1], 1, true)
    key("s")
    confirm("yes")
    wait_until(function() return api.nvim_win_get_config(0).title[1][1]:find("stopped", 1, true) ~= nil end)
    assert.are.equal("stopped", runs.record(runs.directory(ctx, next_run.id)).status)
    assert.is_nil(api.nvim_win_get_config(0).footer[1][1]:find("s stop", 1, true))
  end)

  it("launches a preset and displays its live and saved patches in the runs view", function()
    config.setup({})
    local bin = tmp .. "/bin"
    vim.fn.mkdir(bin, "p")
    vim.fn.writefile({
      "#!/bin/sh",
      "cat >/dev/null",
      [[printf '%s\n' '{"type":"tool_call","subtype":"completed","tool_call":{"editToolCall":{"args":{"path":"work.txt"},"result":{"success":{"diffString":"@@ -1 +1 @@\n-one\n+two"}}}}}']],
      "while [ ! -f release ]; do sleep 0.05; done",
    }, bin .. "/cursor-agent")
    assert(vim.uv.fs_chmod(bin .. "/cursor-agent", 493))
    vim.env.PATH = bin .. ":" .. previous_path
    vim.ui.select = function(choices, opts, choose)
      assert.matches("Codex · Workspace writes · No approval prompts", opts.format_item(choices[1]), 1, true)
      assert.matches("Cursor · Force and trust", opts.format_item(choices[2]), 1, true)
      assert.matches("Claude · Accepts file edits", opts.format_item(choices[3]), 1, true)
      assert.matches("Custom command… · Access unknown", opts.format_item(choices[4]), 1, true)
      choose(choices[2])
    end
    pr.open()
    key("H")
    assert.matches("Ctrl-R Choose agent…", api.nvim_win_get_config(0).footer[1][1], 1, true)
    key("<C-r>")
    local dir = runs.directory(ctx, 1)
    wait_until(function() return (fs.read(dir .. "/transcript.log") or ""):find("+two", 1, true) ~= nil end)
    assert.matches('"tool_call"', fs.read(dir .. "/output.log"), 1, true)
    assert.matches("Edit  work.txt\n@@ -1 +1 @@\n-one\n+two", fs.read(dir .. "/transcript.log"), 1, true)
    key("A")
    assert.matches("+two", lines(), 1, true)
    key("<CR>")
    assert.matches("@@ -1 +1 @@\n-one\n+two", lines(), 1, true)
    local marks = vim.inspect(api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true }))
    assert.matches("DiffAdd", marks)
    assert.matches("DiffDelete", marks)
    key("r")
    assert.matches('"editToolCall"', lines(), 1, true)
    key("r")
    assert.is_nil(lines():find('"editToolCall"', 1, true))
    key("D")
    assert.is_true(pr.is_open())
    assert.matches("+two", lines(), 1, true)
    vim.fn.writefile({}, root .. "/release")
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    vim.fn.delete(dir .. "/transcript.log") -- Earlier runs only have output.log.
    key("A")
    assert.matches("+two", lines(), 1, true)
    key("<CR>")
    assert.matches("Checks unknown", lines())
    key("t")
    assert.matches("@@ -1 +1 @@\n-one\n+two", lines(), 1, true)
  end)

  it("previews and submits the checked comments from either pane without configured agents", function()
    config.setup({ agents = {} })
    pr.open()
    local owner = api.nvim_get_current_win()
    key("H")
    local picker = api.nvim_get_current_win()
    local list = api.nvim_win_get_config(picker)
    assert.matches("Ctrl-R Enter command…", list.footer[1][1], 1, true)
    key("<Tab>")
    local preview = api.nvim_get_current_win()
    local pane = api.nvim_win_get_config(preview)
    assert.matches("Prompt preview", pane.title[1][1], 1, true)
    assert.is_true(pane.row >= list.row + list.height + 2)
    assert.matches("RV-0001, RV-0002", lines(), 1, true)
    key("<Tab>")
    assert.are.equal(picker, api.nvim_get_current_win())
    key("a")
    key("<Tab>")
    assert.matches("Select a comment", lines(), 1, true)
    key("<Tab>")
    key("<Space>")
    local asked = 0
    local command
    vim.ui.input = function(_, done)
      asked = asked + 1
      done(command)
    end
    key("<C-r>") -- Cancelling keeps the checklist and preview.
    assert.are.equal(1, asked)
    assert.are.equal(picker, api.nvim_get_current_win())
    assert.are.equal(0, #runs.history(ctx))
    key("<Tab>")
    local body = lines()
    assert.matches("RV-0001", body, 1, true)
    assert.is_nil(body:find("RV-0002", 1, true))
    assert.matches(ctx.registry, body, 1, true)
    command = [[sh -c 'printf "%s\n" "$1"; cat' agent "argument with spaces"]]
    key("<C-r>")
    assert.are.equal(2, asked)
    assert.are.equal(owner, api.nvim_get_current_win())
    assert.is_false(api.nvim_win_is_valid(preview))
    assert.is_false(api.nvim_win_is_valid(picker))
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    local dir = runs.directory(ctx, 1)
    local saved = fs.read(dir .. "/prompt.md")
    assert.are.equal("You are sh, run #1.\n\n" .. body, saved)
    assert.are.equal("argument with spaces\n" .. saved, fs.read(dir .. "/output.log"))
    assert.are.equal("sh", store.load(ctx.review_file)[1].assigned_to)
  end)

  it("chooses an agent and lets the reviewer decline or accept duplicate assignments", function()
    local other = { name = "Second", command = agent.command }
    config.setup({ agents = { agent, other } })
    local proceed = false
    vim.ui.select = function(options, opts, choose)
      if options[1] == "yes" then
        assert.matches("Scout #1 (RV-0001)", opts.prompt, 1, true)
        choose(proceed and "yes" or "no")
      else
        assert.matches("Second · Access unknown · sh -c", opts.format_item(options[2]), 1, true)
        choose(options[2])
      end
    end
    pr.open()
    key("H")
    local picker = api.nvim_get_current_win()
    key("<Tab>")
    assert(runs.launch(ctx, agent, { ids[1] }))
    wait_until(function() return lines():find("Scout #1 is addressing RV-0001", 1, true) ~= nil end)
    key("<Tab>")
    key("<C-r>")
    assert.are.equal(picker, api.nvim_get_current_win())
    assert.are.equal(1, #runs.registry(ctx).runs)
    proceed = true
    key("<C-r>")
    assert.are_not.equal(picker, api.nvim_get_current_win())
    assert.are.equal(2, #runs.registry(ctx).runs)
    for _, item in ipairs(store.load(ctx.review_file)) do
      assert.are.equal("Second", item.assigned_to)
    end
  end)

  it("excludes finished work until reopened and allows retries after failure", function()
    assert(runs.launch(ctx, { name = "Done", command = { "cat" } }, { ids[1] }))
    assert(runs.launch(ctx, { name = "Failed", command = { "sh", "-c", "cat >/dev/null; exit 1" } }, { ids[2] }))
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    config.setup({ agents = { { name = "Codex", command = { "another", "two words" } } } })
    pr.open()
    key("H")
    assert.matches('Codex · Access unknown · another "two words"', lines(), 1, true)
    assert.matches("[ ] RV-0001", lines(), 1, true)
    assert.matches("Done #1 · Awaiting review", lines(), 1, true)
    assert.matches("[x] RV-0002", lines(), 1, true)
    key("q")
    assert(store.mutate(ctx.review_file, ids[1], store.transition, "fixed"))
    assert(store.mutate(ctx.review_file, ids[1], store.transition, "open"))
    pr.refresh()
    key("H")
    assert.matches("2 of 2 selected", api.nvim_win_get_config(0).title[1][1])
  end)

  it("preserves assignments on failed exec and unsaved Markdown and keeps the picker open", function()
    assert(runs.launch(ctx, agent, { ids[1] }))
    local content = fs.read(ctx.review_file)
    config.setup({ agents = { { name = "Missing", command = { root .. "/missing" } } } })
    pr.open()
    key("H")
    assert.matches("[ ] RV-0001", lines(), 1, true)
    assert.matches("Scout #1 running", lines(), 1, true)
    assert.matches("[x] RV-0002", lines(), 1, true)
    local picker = api.nvim_get_current_win()
    key("<C-r>")
    assert.are.equal(picker, api.nvim_get_current_win())
    assert.matches("1 of 2 selected", api.nvim_win_get_config(picker).title[1][1])
    assert.are.equal(content, fs.read(ctx.review_file))
    local history = runs.history(ctx)
    assert.are.equal("failed", history[2].status)
    assert.matches("missing", history[2].detail)
    key("q")
    local buf = vim.fn.bufadd(ctx.review_file)
    vim.fn.bufload(buf)
    api.nvim_buf_set_lines(buf, 0, 1, false, { "pending edit" })
    local run, err = runs.launch(ctx, agent, { ids[2] })
    assert.is_nil(run)
    assert.matches("review buffer", err)
    assert.are.equal(content, fs.read(ctx.review_file))
    assert.are.equal(2, #runs.history(ctx))
    api.nvim_buf_delete(buf, { force = true })
  end)

  it("survives concurrent launching editors exiting and checks exact overlaps under lock", function()
    local script = tmp .. "/launch.lua"
    vim.fn.writefile({
      "vim.opt.rtp:prepend(arg[1])",
      "local runs = require('locoreview.runs')",
      "local ctx = runs.context(arg[2], arg[2] .. '/review.md', 'topic')",
      "assert(vim.wait(5000, function() return vim.uv.fs_stat(arg[2] .. '/start') end, 5))",
      "assert(runs.launch(ctx, vim.json.decode(arg[3]), { arg[4] }))",
    }, script)
    local children = {}
    for _, id in ipairs(ids) do
      table.insert(
        children,
        vim.system({
          vim.v.progpath,
          "-u",
          "NONE",
          "-i",
          "NONE",
          "-l",
          script,
          previous_cwd,
          root,
          vim.json.encode(agent),
          id,
        })
      )
    end
    vim.fn.writefile({}, root .. "/start")
    for _, child in ipairs(children) do
      local res = child:wait(8000)
      assert.are.equal(0, res.code, res.stderr)
    end
    local active = assert(runs.registry(ctx)).runs
    assert.are.equal(2, #active)
    local dir = runs.directory(ctx, active[2].id)
    local prompt = fs.read(dir .. "/prompt.md")
    assert.matches("topic...HEAD", prompt, 1, true)
    assert.matches("Scout #1 is addressing " .. active[1].comments[1].id .. " (work.txt)", prompt, 1, true)
    assert.matches(ctx.registry, prompt, 1, true)
    local another = { name = "Second", command = { "sh", "-c", "cat >/dev/null; exit 7" } }
    local denied, overlap = runs.launch(ctx, another, ids)
    assert.is_nil(denied)
    assert.are.same({ true, true }, overlap.matches)
    assert(runs.launch(ctx, another, ids, overlap.matches))
    local stopping = active[1].id
    assert(runs.stop(ctx, stopping)) -- The launching editor has already exited.
    wait_until(function() return runs.record(runs.directory(ctx, stopping)).status == "stopped" end)
    vim.fn.writefile({}, root .. "/release")
    wait_until(function() return #assert(runs.registry(ctx)).runs == 0 end)
    local history = runs.history(ctx)
    assert.are.equal(3, #history)
    assert.are.equal(7, history[1].exit_code)
    for _, item in ipairs(store.load(ctx.review_file)) do
      assert.are.equal("Second", item.assigned_to)
      assert.are.equal("open", item.status)
    end
  end)
end)
