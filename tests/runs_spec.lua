local runs = require("locoreview.runs")
local fs = require("locoreview.fs")
local store = require("locoreview.store")
local pr = require("locoreview.pr_view")
local api = vim.api
local fixture = require("tests.run_fixture")
local press = require("tests.helpers").press
local agent = fixture.agent
local ids = fixture.ids
local lines = fixture.lines
local wait_until = fixture.wait_until
local report = fixture.report
local emit = fixture.emit

describe("agent lifecycle", function()
  local ctx
  before_each(function() ctx = fixture.start() end)
  after_each(fixture.stop)

  it("reconciles a run left active after its processes have disappeared", function()
    local run = {
      id = 1,
      agent = "Scout",
      review_file = ctx.review_file,
      root = ctx.root,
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
    press("A")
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
      function() return fs.read(ctx.root .. "/tool.pid") and fs.read(dir .. "/transcript.log") == "edit saved\n" end
    )
    local tool_pid = tonumber(fs.read(ctx.root .. "/tool.pid"))
    pr.open()
    press("A")
    assert.matches("s Stop", require("tests.helpers").footer(), 1, true)
    local preview = vim.fn.search("edit saved", "c")
    assert.is_true(preview > 1)
    local answer = "no"
    vim.ui.select = function(_, opts, choose)
      assert.are.equal("Stop Writer #" .. writer.id .. "?", opts.prompt)
      choose(answer)
    end
    press("s") -- The preview row belongs to Writer, even though Scout is listed first.
    assert.are.equal("running", runs.record(dir).status)
    answer = "yes"
    press("s")
    assert.matches("stopping", lines())
    assert(runs.stop(ctx, writer.id)) -- A second editor can request the same stop.
    wait_until(function() return runs.record(dir).status == "stopped" and #runs.registry(ctx).runs == 1 end)
    assert.are.equal(other.id, runs.registry(ctx).runs[1].id)
    wait_until(function() return vim.uv.kill(tool_pid, 0) == nil end)
    assert.are.equal("edited\n", fs.read(ctx.root .. "/work.txt"))
    assert.are.equal("edit saved\n", fs.read(dir .. "/transcript.log"))
    assert.are.equal("open", store.load(ctx.review_file)[1].status)
    assert.are.equal("Writer", store.load(ctx.review_file)[1].assigned_to)
    assert.is_nil(runs.stop(ctx, writer.id))
    press("q")
    press("H")
    assert.matches("[x] RV-0001", lines(), 1, true)
    assert.matches("[ ] RV-0002", lines(), 1, true)
    press("q")
    assert(runs.launch(ctx, agent, { ids[1] })) -- No active assignment conflict.
  end)

  it("stops from the transcript and keeps a run's natural result if it finishes during confirmation", function()
    local run = assert(runs.launch(ctx, agent, { ids[1] }))
    local dir = runs.directory(ctx, run.id)
    pr.open()
    press("A")
    press("<CR>")
    local confirm
    vim.ui.select = function(_, _, choose) confirm = choose end
    press("s")
    vim.fn.writefile({}, ctx.root .. "/release")
    wait_until(function() return #runs.registry(ctx).runs == 0 end)
    confirm("yes")
    assert.are.equal("finished", runs.record(dir).status)

    vim.fn.delete(ctx.root .. "/release")
    local next_run = assert(runs.launch(ctx, agent, { ids[1] }))
    press("q")
    assert.is_true(vim.fn.search("#" .. next_run.id .. " ", "w") > 0)
    press("<CR>")
    wait_until(function() return lines():find("working in", 1, true) ~= nil end)
    assert.matches("s Stop", require("tests.helpers").footer(), 1, true)
    press("s")
    confirm("yes")
    wait_until(function() return api.nvim_win_get_config(0).title[1][1]:find("stopped", 1, true) ~= nil end)
    assert.are.equal("stopped", runs.record(runs.directory(ctx, next_run.id)).status)
    assert.is_nil(require("tests.helpers").footer():find("s Stop", 1, true))
  end)

  it("survives concurrent launching editors exiting and checks exact overlaps under lock", function()
    local script = fixture.tmp .. "/launch.lua"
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
          fixture.previous_cwd,
          ctx.root,
          vim.json.encode(agent),
          id,
        })
      )
    end
    vim.fn.writefile({}, ctx.root .. "/start")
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
    vim.fn.writefile({}, ctx.root .. "/release")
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
