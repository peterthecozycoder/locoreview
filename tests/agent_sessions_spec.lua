local config = require("locoreview.config")
local runs = require("locoreview.runs")
local pr = require("locoreview.pr_view")
local fs = require("locoreview.fs")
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
    press("n")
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
    assert.matches("Please review RV-0002 in", resumed, 1, true)
    assert.matches("Continue from run #1", resumed, 1, true)
    assert.matches("Do not restore your earlier implementation", resumed, 1, true)
    assert.is_nil(fs.read(ctx.review_file):find("work-one", 1, true))
    install(codex, { type = "thread.started", thread_id = "work-two" })
    local store = require("locoreview.store")
    assert(store.mutate(ctx.review_file, ids[1], store.reply, "Test the edge case"))
    pr.refresh()
    press("H")
    press("n")
    press("<C-r>")
    assert.is_nil(finished(3).resumed_from)
    assert.is_nil(fs.read(bin .. "/codex.prompt"):find("Continue from run", 1, true))
    assert.is_false(vim.tbl_contains(args(codex), "resume"))
    assert.are.equal("work-two", runs.session(ctx, codex).session_id)
  end)

  it("shows detected defaults in the chooser without overriding the CLI", function()
    vim.fn.writefile(
      { 'model = "user-model"', "model_reasoning_effort = 'high'", "[other]", 'model = "ignored"' },
      bin .. "/config.toml"
    )
    vim.fn.writefile({ '{"model":{"modelId":"cursor-default"}}' }, bin .. "/cli-config.json")
    install(codex, { type = "thread.started", thread_id = "codex-thread" })
    vim.ui.select = function(choices, opts, choose)
      assert.matches("Codex · user-model · high · Workspace writes", opts.format_item(choices[1]), 1, true)
      assert.matches("Cursor · cursor-default", opts.format_item(choices[2]), 1, true)
      assert.matches("Claude · CLI default", opts.format_item(choices[3]), 1, true)
      choose(choices[1])
    end
    pr.open()
    press("H")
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
  end)

  it("keeps a pending agent choice from undoing a change to the session toggle", function()
    install(codex, { type = "thread.started", thread_id = "first" })
    assert(runs.launch(ctx, codex, { ids[1] }))
    finished(1)
    local submit
    vim.ui.select = function(choices, opts, choose)
      assert.matches("Codex ↩ #1", opts.format_item(choices[1]), 1, true)
      submit = function() choose(choices[1]) end
    end
    pr.open()
    press("H")
    press("<C-r>")
    press("n")
    submit()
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
    local fresh = assert(runs.launch(ctx, codex, { ids[2] }, nil, { new_session = true }))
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
end)
