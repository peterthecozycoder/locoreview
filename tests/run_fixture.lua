local runs = require("locoreview.runs")
local store = require("locoreview.store")
local config = require("locoreview.config")
local pr = require("locoreview.pr_view")
local api = vim.api

local M = {}
local tmp, root, ctx, previous_state, previous_cwd, previous_select, previous_input
local previous_path
M.agent = {
  name = "Scout",
  command = {
    "sh",
    "-c",
    'cat >/dev/null; echo "working in $PWD"; while [ ! -e release ]; do sleep 0.05; done; echo "checked" >&2',
  },
}
M.ids = { "RV-0001", "RV-0002" }
function M.lines() return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n") end
function M.wait_until(predicate) assert(vim.wait(8000, predicate, 20), "timed out waiting for agent") end
function M.start()
  previous_cwd, previous_state = vim.fn.getcwd(), vim.env.XDG_STATE_HOME
  previous_select = vim.ui.select
  previous_path = vim.env.PATH
  previous_input = vim.ui.input
  tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp .. "/checkout", "p")
  root = vim.uv.fs_realpath(tmp .. "/checkout")
  vim.env.XDG_STATE_HOME = tmp .. "/state"
  vim.fn.chdir(root)
  local git = require("tests.helpers").git
  git("init", "-q")
  vim.fn.writefile({ "one" }, "work.txt")
  git("add", "work.txt")
  git("commit", "-qm", "base")
  vim.fn.writefile({ "two" }, "work.txt")
  config.setup({ agents = { M.agent } })
  ctx = runs.context(root, root .. "/review.md")
  for _, issue in ipairs({ "first", "second" }) do
    assert(
      store.add(ctx.review_file, { file = "work.txt", line = 1, status = "open", severity = "low", issue = issue })
    )
  end
  M.tmp, M.previous_cwd, M.previous_path = tmp, previous_cwd, previous_path
  return ctx
end
function M.stop()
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
end

function M.report(id, summary)
  return "```json\n"
    .. vim.json.encode({
      results = {
        { id = id, outcome = "addressed", summary = summary, files = { "work.txt" }, checks = { "2 tests passed" } },
      },
    })
    .. "\n```"
end

function M.emit(output, code, script)
  return {
    name = "Demo",
    command = {
      "sh",
      "-c",
      "cat >/dev/null; " .. (script or ":") .. [[; printf '%s' "$1"; exit "$2"]],
      "demo",
      output,
      tostring(code or 0),
    },
  }
end

return M
