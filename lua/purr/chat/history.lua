-- The chat history: the chats in the panel's chat view, <CR> opens one.
local util = require("purr.util")
local P = require("purr.chat.prompt")

local M = {}

local function purr() return require("purr") end
local function notify(msg, level) purr().notify(msg, level) end
local function ui() return require("purr.chat.ui") end
local function session() return purr().session end
local function hide() require("purr.panel").hide() end

M.hist = nil -- { buf, rows = { line -> thread id } }
local hist_ns = vim.api.nvim_create_namespace("purr.chat.history")

local function hist_buf()
  if M.hist and vim.api.nvim_buf_is_valid(M.hist.buf) then return M.hist.buf end
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, b, ("purr: %s chats"):format(session().target.key))
  vim.bo[b].bufhidden, vim.bo[b].modifiable, vim.bo[b].filetype = "hide", false, "purr-history"
  M.hist = { buf = b, rows = {} }
  local function map(lhs, fn, desc) vim.keymap.set("n", lhs, fn, { buffer = b, nowait = true, desc = "purr: " .. desc }) end
  map("<CR>", function() M.open_row(vim.api.nvim_win_get_cursor(0)[1]) end, "open the chat")
  map(purr().config.keys.history, M.history, "back to the chat")
  map("q", hide, "hide the panel")
  map("<Tab>", function() require("purr.panel").cycle() end, "next panel view")
  return b
end

--- Whether the panel shows the history.
function M.history_shown()
  local w = require("purr.panel").win()
  return w ~= nil and M.hist ~= nil and vim.api.nvim_win_get_buf(w) == M.hist.buf
end

--- Draw the history into its buffer.
function M.render_history()
  local b = hist_buf()
  local lines, rows, hls = P.history_lines(ui().threads(), ui().shown)
  M.hist.rows = rows
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable = false
  util.apply_hls(b, hist_ns, hls)
end

--- H in the chat: the history in the panel, or back to the chat.
function M.history()
  local panel = require("purr.panel")
  if not panel.state then return notify("no review open") end
  if M.history_shown() then return panel.show("chat") end
  if not (panel.win() and panel.state.view == "chat") then panel.show("chat") end
  M.render_history()
  local w = panel.win()
  vim.api.nvim_win_set_buf(w, M.hist.buf)
  -- the panel's winbar: the views, no thread title over the history
  vim.api.nvim_set_option_value("winbar", panel.WINBAR, { scope = "local", win = w })
  panel.input_win(false)
  vim.api.nvim_set_current_win(w)
  local first = 3
  for l, id in pairs(M.hist.rows) do if id == ui().shown then first = l end end
  pcall(vim.api.nvim_win_set_cursor, w, { first, 0 })
end

--- <CR> in the history: the chat's lines in the code window, the chat in the panel.
function M.open_row(l)
  local t = M.hist and M.hist.rows[l] and ui().by_id(M.hist.rows[l])
  if not t then return end
  local s, ov, a = session(), require("purr.overlay"), t.anchor
  for i, f in ipairs(s.files) do
    if f.path == a.file then
      local line = a.startLine
      if a.side == "base" and f.status ~= "deleted" then line = ov.map_line(f, "base", line) end
      ov.open_file(i, line, true)
      break
    end
  end
  ui().show(t, true)
end

return M
