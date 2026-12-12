local M = {}

local defaults = {
  add = "<leader>ra",
  add_range = "<leader>ra",
  show = "<leader>rv",
  list = "<leader>rl",
  pr = "<leader>rP",
}
local commands = {
  add = "ReviewAdd",
  add_range = "ReviewAdd",
  show = "ReviewShow",
  list = "ReviewList",
  pr = "ReviewPR",
}

local installed = {}
local function normalize(key) return vim.api.nvim_replace_termcodes(key, true, false, true) end

-- Only remove global mappings that still match the ones we installed.
local function clear()
  for _, previous in ipairs(installed) do
    for _, map in ipairs(vim.api.nvim_get_keymap(previous.mode)) do
      if
        map.desc == previous.desc
        and map.rhs
        and normalize(map.rhs) == previous.rhs
        and normalize(map.lhs) == previous.lhs
      then
        vim.keymap.del(previous.mode, map.lhs)
        break
      end
    end
  end
  installed = {}
end

function M.setup(cfg)
  clear()
  local keymaps = cfg and cfg.keymaps
  if keymaps == false or (keymaps ~= true and type(keymaps) ~= "table") then return end
  local merged = vim.tbl_extend("force", defaults, type(keymaps) == "table" and keymaps or {})
  for key, command in pairs(commands) do
    local lhs = merged[key]
    if type(lhs) == "string" and lhs ~= "" then
      local visual = key == "add_range"
      local mode = visual and "x" or "n"
      local rhs = (visual and ":" or "<cmd>") .. command .. "<CR>"
      vim.keymap.set(mode, lhs, rhs, {
        silent = true,
        desc = command,
      })
      table.insert(installed, { mode = mode, lhs = normalize(lhs), rhs = normalize(rhs), desc = command })
    end
  end
end

return M
