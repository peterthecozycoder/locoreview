local M = {}

local function termcodes(key) return vim.api.nvim_replace_termcodes(key, true, false, true) end

function M.keys(sequence) vim.api.nvim_feedkeys(termcodes(sequence), "mx", false) end

function M.press(key, buf)
  local expected = termcodes(key)
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(buf or 0, "n")) do
    if termcodes(mapping.lhs) == expected then return mapping.callback() end
  end
  error("missing normal mode mapping " .. key, 2)
end

function M.footer(win)
  local chunks = vim.api.nvim_win_get_config(win or 0).footer
  return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
end

function M.git(...)
  local result = vim
    .system({
      "git",
      "-c",
      "user.name=Review",
      "-c",
      "user.email=test@example.org",
      "-c",
      "commit.gpgsign=false",
      ...,
    })
    :wait()
  assert(result.code == 0, result.stderr)
  return result.stdout
end

function M.cards()
  local ns = vim.api.nvim_get_namespaces()["locoreview.pr.cards"]
  return vim.inspect(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true }))
end

return M
