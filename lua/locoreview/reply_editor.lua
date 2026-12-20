local api = vim.api
local panel = require("locoreview.panel")
local ui = require("locoreview.ui")
local M = {}

-- Keep the diff immutable. Anchor a writable buffer to the selected thread.
function M.open(item, save, row, reserve)
  if item.status ~= "open" then return ui.notify("Reopen the thread with f before replying") end
  local owner = api.nvim_get_current_win()
  local info = vim.fn.getwininfo(owner)[1]
  local height = math.max(1, math.min(4, info.height - 3))
  local width = math.max(1, math.min(78, info.width - info.textoff - 4))
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local offset = reserve and reserve(height + 2) or 0
  if reserve and vim.fn.winline() + offset + height + 2 > info.height then vim.cmd("normal! zt") end
  local win = api.nvim_open_win(buf, true, {
    relative = "win",
    win = owner,
    bufpos = { row - 1, 0 },
    row = 1 + offset,
    col = 2,
    width = width,
    height = height,
    border = "rounded",
    zindex = 80,
    title = " Reply · " .. item.id .. " ",
    footer = panel.footer({ "Ctrl-S Save", "Ctrl-C Cancel" }),
  })
  panel.focus(win, true)
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  local function close()
    if not api.nvim_win_is_valid(win) then return end
    vim.cmd("stopinsert")
    api.nvim_win_close(win, true)
  end
  local function submit()
    local text = vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    if text == "" then return ui.notify("Write a reply before saving") end
    if save(text) then close() end
  end
  vim.keymap.set({ "n", "i" }, "<C-s>", submit, { buffer = buf })
  vim.keymap.set({ "n", "i" }, "<C-c>", close, { buffer = buf })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf })
  local autocmd = api.nvim_create_autocmd(
    "WinClosed",
    { pattern = tostring(owner), once = true, callback = function() vim.schedule(close) end }
  )
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      pcall(api.nvim_del_autocmd, autocmd)
      if reserve then reserve(nil) end
    end,
  })
  vim.cmd("startinsert")
end

return M
