local M = {}
local api = vim.api

function M.open(lines, title, explanation)
  local origin = api.nvim_get_current_win()
  vim.cmd("tabnew")
  local win = api.nvim_get_current_win()
  vim.bo.buftype, vim.bo.bufhidden, vim.bo.swapfile = "nofile", "wipe", false
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.modifiable, vim.bo.readonly = false, true
  vim.wo.winbar = " " .. title:gsub("%%", "%%%%") .. " · Read only %= ? Help · q Back "
  local function back()
    api.nvim_win_close(win, true)
    if api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
  end
  table.insert(explanation, { "q / Esc", "Return to previous view" })
  require("locoreview.help").attach(win, "Read-only preview", explanation)
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, back, { buffer = true, silent = true, desc = "Return to previous view" })
  end
end

return M
