-- :checkhealth purr: Neovim version, git, and the optional tools (gh, claude,
-- the purr CLI) with what each one enables.
local M = {}

local function exe(name) return vim.fn.executable(name) == 1 end

local function version_of(cmd)
  local out = vim.fn.system(cmd)
  if vim.v.shell_error ~= 0 then return nil end
  return vim.trim(vim.split(out, "\n")[1] or "")
end

function M.check()
  local h = vim.health
  local config = require("purr").config

  h.start("purr: required")
  if vim.fn.has("nvim-0.10") == 1 then
    h.ok("Neovim " .. tostring(vim.version()))
  else
    h.error("Neovim 0.10 or newer is required", { "Upgrade Neovim" })
  end
  if exe("git") then
    h.ok(version_of({ "git", "--version" }) or "git found")
  else
    h.error("git not found", { "Install git and put it on PATH" })
  end

  h.start("purr: optional")
  if not exe("gh") then
    h.warn("gh not found: PR targets and :Purr submit are unavailable",
      { "Install the GitHub CLI: https://cli.github.com" })
  else
    vim.fn.system({ "gh", "auth", "status" })
    if vim.v.shell_error == 0 then
      h.ok("gh found and logged in (PR targets, :Purr submit)")
    else
      h.warn("gh found but not logged in: PR targets and :Purr submit will fail", { "Run `gh auth login`" })
    end
  end
  if exe(config.claude) then
    h.ok(("%s found (chats: :Purr ask; guides: :Purr guide)"):format(config.claude))
  else
    h.warn(("%s not found: chats (:Purr ask) and guides (:Purr guide) are unavailable"):format(config.claude),
      { "Install Claude Code and log in, or set `claude` in setup() to its path" })
  end
  if exe("purr") then
    h.ok("purr CLI on PATH (for agents and the skills)")
  else
    h.info("purr CLI not on PATH; agents and the skills need it: symlink bin/purr into a PATH directory")
  end
end

return M
