-- :Purr command and completion.
if vim.g.loaded_purr then return end
vim.g.loaded_purr = true

vim.api.nvim_create_user_command("Purr", function(o) require("purr").command(o.fargs, o) end, {
  nargs = "*",
  range = true,
  bang = true,
  bar = true,
  desc = "purr: review uncommitted changes, a branch or a PR",
  complete = function(lead, line) return require("purr").complete(lead, line) end,
})
