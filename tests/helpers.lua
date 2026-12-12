local M = {}

local function termcodes(key) return vim.api.nvim_replace_termcodes(key, true, false, true) end

function M.press(key, buf)
  local expected = termcodes(key)
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(buf or 0, "n")) do
    if termcodes(mapping.lhs) == expected then return mapping.callback() end
  end
  error("missing normal mode mapping " .. key, 2)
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

return M
