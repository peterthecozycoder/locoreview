local config = require("locoreview.config")
local runs = require("locoreview.runs")
local pr = require("locoreview.pr_view")
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local fixture = require("tests.run_fixture")
local helpers = require("tests.helpers")
local ids, lines, press = fixture.ids, fixture.lines, helpers.press
local presets = config.defaults.agents
local codex, cursor, claude = unpack(presets)

describe("handoff conversations", function()
  local ctx, bin, env
  before_each(function()
    ctx = fixture.start()
    bin = fixture.tmp .. "/bin"
    vim.fn.mkdir(bin, "p")
    env = vim.fn.environ()
    vim.env.PATH = bin .. ":" .. fixture.previous_path
    vim.env.CODEX_HOME, vim.env.CLAUDE_CONFIG_DIR, vim.env.CURSOR_CONFIG_DIR = bin, bin, bin
    vim.env.ANTHROPIC_MODEL = nil
    config.setup({})
  end)
  after_each(function()
    for _, key in ipairs({ "CODEX_HOME", "CLAUDE_CONFIG_DIR", "CURSOR_CONFIG_DIR", "ANTHROPIC_MODEL" }) do
      vim.env[key] = env[key]
    end
    fixture.stop()
  end)

  -- Run the real detached worker against deterministic streaming CLIs.
  local function install(agent, event, code)
    local path = bin .. "/" .. agent.command[1]
    vim.fn.writefile({
      "#!/bin/sh",
      [[printf '%s\n' "$@" > "$0.args"]],
      [[cat > "$0.prompt"]],
      [[printf '%s\n' ']] .. vim.json.encode(event) .. "'",
      [[if [ -e "$0.hold" ]; then touch "$0.waiting"; while [ ! -f release ]; do sleep 0.05; done; fi]],
      "exit " .. (code or 0),
    }, path)
    assert(vim.uv.fs_chmod(path, 493))
  end
  local function args(agent) return vim.fn.readfile(bin .. "/" .. agent.command[1] .. ".args") end
  local function finished(id)
    fixture.wait_until(function() return #runs.registry(ctx).runs == 0 end)
    return assert(runs.record(runs.directory(ctx, id)))
  end

  it("resumes the precise Codex conversation across reviews and starts fresh on n", function()
    config.setup({ agents = { codex }, agent_models = { codex = "review-model" } })
    install(codex, { type = "thread.started", thread_id = "work-one" })
    pr.open()
    press("H")
    assert.matches("Codex · review-model · Workspace writes", lines(), 1, true)
    assert.is_nil(helpers.footer():find("New session"))
    press("j")
    press("<Space>")
    press("<C-r>")
    press("<C-r>")
    local first = finished(1)
    assert.are.equal("work-one", first.session_id)
    local initial = fs.read(bin .. "/codex.prompt")
    assert.matches("Address only the IDs in this handoff", initial, 1, true)
    assert.matches("manual edits and intentional reversions", initial, 1, true)
    assert.is_nil(initial:find("Continue from run", 1, true))
    assert.are.same(
      { "-a", "never", "exec", "--trust", "--sandbox", "workspace-write", "--json", "--model", "review-model", "-" },
      args(codex)
    )
    pr.close()
    pr.open()
    press("H")
    assert.matches("Codex ↩ #1", lines(), 1, true)
    assert.matches("n New session", helpers.footer(), 1, true)
    press("n")
    assert.is_nil(lines():find("↩"))
    press("<Tab>")
    assert.is_nil(lines():find("Continue from run", 1, true))
    press("n")
    local preview = lines()
    assert.matches("Continue from run #1", preview, 1, true)
    press("<C-r>")
    press("<C-r>")
    local second = finished(2)
    assert.are.equal(first.id, second.resumed_from)
    assert.are.equal(ids[2], second.comments[1].id)
    assert.are.same({
      "-a",
      "never",
      "exec",
      "--trust",
      "--sandbox",
      "workspace-write",
      "resume",
      "--json",
      "--model",
      "review-model",
      "work-one",
      "-",
    }, args(codex))
    local resumed = fs.read(bin .. "/codex.prompt")
    assert.equals("You are Codex, run #2.\n\n" .. preview, resumed)
    assert.matches("Please review RV-0002 in", resumed, 1, true)
    assert.matches("Continue from run #1", resumed, 1, true)
    assert.matches("Do not restore your earlier implementation", resumed, 1, true)
    assert.is_nil(fs.read(ctx.review_file):find("work-one", 1, true))
    install(codex, { type = "thread.started", thread_id = "work-two" })
    assert(store.mutate(ctx.review_file, ids[1], store.reply, "Test the edge case"))
    pr.refresh()
    press("H")
    press("n")
    press("<C-r>")
    press("<C-r>")
    assert.is_nil(finished(3).resumed_from)
    assert.is_nil(fs.read(bin .. "/codex.prompt"):find("Continue from run", 1, true))
    assert.is_false(vim.tbl_contains(args(codex), "resume"))
    assert.are.equal("work-two", runs.session(ctx, codex).session_id)
  end)

  it("keeps Enter for selection and shows access on narrow picker tabs", function()
    config.setup({ agents = { codex }, agent_models = { codex = string.rep("long", 12) } })
    pr.open()
    press("H")
    press("<Tab>")
    local preview = vim.api.nvim_get_current_win()
    press("<C-r>")
    local columns = vim.o.columns
    vim.o.columns = 60
    vim.api.nvim_exec_autocmds("VimResized", {})
    local label = vim.api.nvim_get_current_line()
    local width = vim.api.nvim_win_get_width(0)
    local warning = helpers.footer(preview)
    press("<CR>")
    local models = lines()
    local model_warning = helpers.footer(preview)
    vim.o.columns = columns
    assert.matches("Writes · No approvals", label, 1, true)
    assert.is_true(vim.fn.strdisplaywidth(label) <= width)
    assert.matches("No approvals.*2 selected", warning)
    assert.equals(warning, model_warning)
    assert.matches("Enter model name", models)
    press("<CR>")
    assert.matches("Codex", lines())
    assert.equals(0, #runs.history(ctx))
    press("q")
    press("q")
  end)

  it("shows detected defaults in the chooser without overriding the CLI", function()
    vim.fn.writefile(
      { 'model = "user-model"', "model_reasoning_effort = 'high'", "[other]", 'model = "ignored"' },
      bin .. "/config.toml"
    )
    vim.fn.writefile({ '{"model":{"modelId":"cursor-default"}}' }, bin .. "/cli-config.json")
    install(codex, { type = "thread.started", thread_id = "codex-thread" })
    pr.open()
    press("H")
    press("<C-r>")
    assert.matches("Codex · user-model · high · Workspace writes", lines(), 1, true)
    assert.matches("Cursor · cursor-default", lines(), 1, true)
    assert.matches("Claude · CLI default", lines(), 1, true)
    press("<C-r>")
    assert.are.equal("user-model", finished(1).configured_model)
    assert.are.same(vim.list_slice(codex.command, 2), args(codex))
  end)

  it("starts an independent conversation in another editor using the same checkout and history", function()
    install(codex, { type = "thread.started", thread_id = "first-editor" })
    assert(runs.launch(ctx, codex, { ids[1] }))
    finished(1)
    install(codex, { type = "thread.started", thread_id = "second-editor" })
    local script = bin .. "/editor.lua"
    vim.fn.writefile({
      "vim.opt.runtimepath:prepend(arg[1])",
      'local runs = require("locoreview.runs")',
      "local ctx = runs.context(arg[2], arg[3])",
      "assert(#runs.history(ctx) == 1)",
      'local run = assert(runs.launch(ctx, require("locoreview.config").get().agents[1], { "RV-0002" }))',
      "assert(run.id == 2 and not run.resumed_from)",
    }, script)
    local child = vim
      .system({
        vim.v.progpath,
        "-u",
        "NONE",
        "-i",
        "NONE",
        "-l",
        script,
        fixture.previous_cwd,
        ctx.root,
        ctx.review_file,
      })
      :wait(8000)
    assert.are.equal(0, child.code, child.stderr)
    assert.are.equal("second-editor", finished(2).session_id)
    assert.are.equal("first-editor", runs.session(ctx, codex).session_id)
    assert(store.mutate(ctx.review_file, ids[1], store.reply, "Check again"))
    pr.open()
    press("H")
    press("s")
    assert.is_true(vim.fn.search("↩ #2", "w") > 0)
    press("<CR>")
    press("<C-r>")
    assert.equals(2, finished(3).resumed_from)
    assert.is_true(vim.tbl_contains(args(codex), "second-editor"))
  end)

  it("keeps a pending agent choice from undoing a change to the session toggle", function()
    install(codex, { type = "thread.started", thread_id = "first" })
    assert(runs.launch(ctx, codex, { ids[1] }))
    finished(1)
    pr.open()
    press("H")
    local checklist = vim.api.nvim_get_current_buf()
    press("<C-r>")
    assert.matches("Codex ↩ #1", lines(), 1, true)
    press("n", checklist)
    press("<C-r>")
    assert.are.equal(1, #runs.history(ctx))
    assert.matches("New session", vim.api.nvim_win_get_config(0).title[1][1], 1, true)
  end)

  it("keeps Claude and Cursor sessions independent and reports the model returned by the agent", function()
    config.setup({ agent_models = { cursor = "cursor-choice", claude = "sonnet" } })
    for _, agent in ipairs({ cursor, claude }) do
      install(
        agent,
        { type = "system", subtype = "init", session_id = agent.name .. "-id", model = agent.name .. "-actual" }
      )
      local first = assert(runs.launch(ctx, agent, { ids[1] }))
      assert.are.equal(agent.name .. "-actual", finished(first.id).model)
      assert.is_false(vim.tbl_contains(args(agent), "--resume"))
    end
    for _, agent in ipairs({ cursor, claude }) do
      local next_run = assert(runs.launch(ctx, agent, { ids[2] }))
      local run = finished(next_run.id)
      local expected = vim.list_slice(agent.command, 2)
      vim.list_extend(
        expected,
        { "--model", agent == cursor and "cursor-choice" or "sonnet", "--resume", agent.name .. "-id" }
      )
      assert.are.same(expected, args(agent))
      assert.matches(
        "Model  " .. agent.name .. "-actual · Continued from #",
        table.concat(require("locoreview.run_render").report_header(run), "\n"),
        1,
        true
      )
    end
    assert.is_nil(runs.session(ctx, codex))
    assert.is_nil(runs.session(runs.context(fixture.tmp, ctx.review_file), claude))
  end)

  it("updates a busy picker when the run finishes and resumes without reopening", function()
    install(codex, { type = "thread.started", thread_id = "slow" })
    vim.fn.writefile({}, bin .. "/codex.hold")
    assert(runs.launch(ctx, codex, { ids[1] }))
    pr.open()
    press("H")
    press("<C-r>")
    assert.matches("Codex #1 busy", lines(), 1, true)
    press("<Tab>")
    assert.is_true(vim.fn.search("Enter model name", "w") > 0)
    vim.ui.input = function(_, done) done("selected-model") end
    press("<CR>")
    vim.fn.writefile({}, "release")
    fixture.wait_until(function() return lines():find("Codex ↩ #1 · selected-model", 1, true) ~= nil end)
    press("<C-r>")
    assert.equals(1, finished(2).resumed_from)
    assert.is_true(vim.tbl_contains(args(codex), "selected-model"))
  end)

  it("reuses the checklist window and restores its selection and cursor on cancel", function()
    pr.open()
    press("H")
    press("j")
    press("<Space>")
    local win = vim.api.nvim_get_current_win()
    local position = vim.api.nvim_win_get_cursor(win)
    local checklist = lines()
    press("<C-r>")
    assert.equals(win, vim.api.nvim_get_current_win())
    press("<Tab>")
    press("<Tab>")
    press("q")
    assert.same(position, vim.api.nvim_win_get_cursor(win))
    assert.equals(checklist, lines())
    press("<Space>")
    assert.matches("[x] RV-0002", lines(), 1, true)
  end)

  it("prevents simultaneous use and ignores a late completion after starting fresh", function()
    install(codex, { type = "thread.started", thread_id = "slow" })
    vim.fn.writefile({}, bin .. "/codex.hold")
    assert(runs.launch(ctx, codex, { ids[1] }))
    fixture.wait_until(function() return fs.exists(bin .. "/codex.waiting") end)
    local run, err = runs.launch(ctx, codex, { ids[2] })
    assert.is_nil(run)
    assert.matches("still running", err)
    vim.fn.delete(bin .. "/codex.hold")
    install(codex, { type = "thread.started", thread_id = "fast" })
    local fresh = assert(runs.launch(ctx, codex, { ids[2] }, nil, { session = false }))
    fixture.wait_until(function() return #runs.registry(ctx).runs == 1 end)
    vim.fn.writefile({}, "release")
    finished(fresh.id)
    assert.are.equal("fast", runs.session(ctx, codex).session_id)
  end)

  it("never resumes a failed or unidentified run or changes a custom command", function()
    config.setup({ agent_models = { codex = "test" } })
    install(codex, { type = "thread.started", thread_id = "failed" }, 1)
    assert(runs.launch(ctx, codex, { ids[1] }))
    assert.are.equal("failed", finished(1).status)
    assert.is_nil(runs.session(ctx, codex))
    install(codex, { type = "thread.started", thread_id = "--last" })
    assert(runs.launch(ctx, codex, { ids[1] }))
    assert.is_nil(finished(2).session_id)
    assert.is_false(vim.tbl_contains(args(codex), "resume"))
    install(codex, { type = "thread.started", thread_id = "custom" })
    assert(runs.launch(ctx, { name = "Codex", command = { "codex", "custom" } }, { ids[2] }))
    assert.is_nil(finished(3).session_id)
    assert.are.same({ "custom" }, args(codex))
  end)

  it("cycles through agent, model and session, then resumes an older conversation with a one-run model", function()
    config.setup({ agent_models = { codex = "configured" } })
    vim.fn.writefile(
      { [[{"models":[{"slug":"alternate","visibility":"list"},{"slug":"hidden","visibility":"hide"}]}]] },
      bin .. "/models_cache.json"
    )
    install(codex, { type = "thread.started", thread_id = "older" })
    assert(runs.launch(ctx, codex, { ids[1] }))
    local first = finished(1)
    install(codex, { type = "thread.started", thread_id = "current" })
    assert(runs.launch(ctx, codex, { ids[1] }, nil, { session = false }))
    finished(2)
    helpers.git("switch", "-q", "-c", "other-topic")
    install(codex, { type = "thread.started", thread_id = "older" })
    pr.open()
    press("H")
    press("<C-r>")
    assert.matches("Codex ↩ #2", lines(), 1, true)
    press("<Tab>")
    assert.is_nil(lines():find("hidden", 1, true))
    assert.is_true(vim.fn.search("alternate", "w") > 0)
    press("<Tab>")
    assert.matches("New conversation", lines(), 1, true)
    assert.is_true(vim.fn.search("↩ #1", "w") > 0)
    press("<Tab>")
    assert.matches("Codex ↩ #1 · alternate", lines(), 1, true)
    assert.matches(first.branch .. " → other-topic", vim.inspect(vim.api.nvim_win_get_config(0).title), 1, true)
    press("<C-r>")
    local run = finished(3)
    assert.equals(1, run.resumed_from)
    assert.equals("other-topic", run.branch)
    assert.is_true(vim.tbl_contains(args(codex), "older"))
    assert.is_true(vim.tbl_contains(args(codex), "alternate"))
    assert.equals("configured", config.get().agent_models.codex)
    assert.matches("Continue from run #1", fs.read(bin .. "/codex.prompt"), 1, true)
    assert(store.mutate(ctx.review_file, ids[1], store.reply, "Check"))
    pr.refresh()
    press("H")
    press("<Tab>")
    local preview_win = vim.api.nvim_get_current_win()
    press("<Tab>")
    press("s")
    assert.matches("Workspace writes", helpers.footer(preview_win))
    assert.matches("2 runs from #1", lines(), 1, true)
    assert.is_nil(lines():find("↩ #1", 1, true))
    press("q")
    assert.matches("Agent handoff", vim.api.nvim_win_get_config(0).title[1][1])
    assert.matches("Tab Full prompt", helpers.footer(preview_win))
    assert.equals(3, #runs.history(ctx))
  end)

  it("blocks a simultaneous explicit resume and a stale selection after it completes", function()
    install(codex, { type = "thread.started", thread_id = "same" })
    assert(runs.launch(ctx, codex, { ids[1] }))
    local first = finished(1)
    local wrong = { id = first.id, uid = "replaced" }
    local denied, reason = runs.launch(ctx, codex, { ids[2] }, nil, { session = wrong })
    assert.is_nil(denied)
    assert.matches("unavailable", reason)
    local opts = { session = first }
    vim.fn.writefile({}, bin .. "/codex.hold")
    assert(runs.launch(ctx, codex, { ids[1] }, nil, opts))
    local _, err = runs.launch(ctx, codex, { ids[2] }, nil, opts)
    assert.matches("busy", err)
    vim.fn.writefile({}, "release")
    finished(2)
    local _, stale = runs.launch(ctx, codex, { ids[2] }, nil, opts)
    assert.matches("changed", stale)
    assert.equals(2, #runs.history(ctx))
  end)

  it("accepts a typed model, then lets CLI default bypass the configured override", function()
    config.setup({ agents = { claude }, agent_models = { claude = "sonnet" } })
    install(claude, { type = "system", subtype = "init", session_id = "qa" })
    vim.ui.input = function(_, done) done("custom-model") end
    pr.open()
    press("H")
    press("<Space>")
    press("<C-r>")
    press("<Tab>")
    assert.is_true(vim.fn.search("Enter model name", "w") > 0)
    press("<CR>")
    assert.matches("Claude · custom-model", lines(), 1, true)
    press("<C-r>")
    finished(1)
    assert.is_true(vim.tbl_contains(args(claude), "custom-model"))
    pr.refresh()
    press("H")
    press("<C-r>")
    press("<Tab>")
    assert.is_true(vim.fn.search("CLI default", "w") > 0)
    press("<C-r>")
    assert.equals(1, finished(2).resumed_from)
    assert.is_false(vim.tbl_contains(args(claude), "--model"))
  end)
end)
