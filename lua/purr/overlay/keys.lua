-- The file keys: what each does, the `g?` help, and mapping them on a
-- buffer of a changed file (and back off, restoring what they covered).
local M = {}

local function ov() return require("purr.overlay") end
local function purr() return require("purr") end

M.key_actions = {
  viewed = function() ov().viewed() end,
  overlay = function() ov().toggle() end,
  comment = function() ov().comment() end,
  comment_file = function() ov().comment(nil, nil, true) end,
  ask = function() purr().command({ "ask" }) end,
  ask_strong = function() purr().command({ "ask" }, { bang = true }) end,
  overview = function() require("purr.overview").toggle() end,
  layout = function() ov().set_layout() end,
  panel = function() require("purr.panel").toggle() end,
  collapse = function() ov().collapse(false) end,
  collapse_all = function() ov().collapse(true) end,
  next_hunk = function() ov().step_hunk(1) end,
  prev_hunk = function() ov().step_hunk(-1) end,
  next_comment = function() ov().step_comment(1) end,
  prev_comment = function() ov().step_comment(-1) end,
  help = function() ov().help() end,
}

--- Every file key in the order the help shows it, with what it does.
M.key_desc = {
  { "next_hunk", "next change, on into the next file or section" },
  { "prev_hunk", "previous change" },
  { "next_comment", "next comment or finding" },
  { "prev_comment", "previous comment or finding" },
  { "viewed", "mark viewed, open the next unviewed" },
  { "overlay", "the diff on / off" },
  { "layout", "inline / side by side" },
  { "comment", "comment on the line or selection" },
  { "comment_file", "comment on the file" },
  { "collapse", "collapse / expand the nearest box" },
  { "collapse_all", "collapse / expand every box" },
  { "ask", "ask Claude about the line or selection" },
  { "ask_strong", "ask the stronger model" },
  { "overview", "the overview (a float), or close it" },
  { "panel", "show / hide the panel" },
  { "help", "this list" },
}

--- The lines of the `g?` float (pure): `keys` are the resolved file keys (init.resolve_keys), `chat` the
--- chat keys (config.keys). A key that is off is left out.
function M.help_lines(keys, chat)
  local rows = {}
  local function add(title, list)
    local kept = vim.tbl_filter(function(r) return r[1] and r[1] ~= "" end, list)
    if #kept == 0 then return end
    table.insert(rows, { title })
    for _, r in ipairs(kept) do table.insert(rows, r) end
    table.insert(rows, {})
  end
  local file = {}
  for _, d in ipairs(M.key_desc) do table.insert(file, { keys[d[1]], d[2] }) end
  add("On changed files", file)
  add("In the panel", { { "<Tab>", "next view" }, { "<CR>", "open" }, { "q", "hide" }, { "R", "refresh" },
    { keys.help, "this list" } })
  add("In the chat", { { chat and chat.cancel, "stop the answer (either window)" },
    { chat and chat.history, "every chat so far" }, { "<CR>", "send, in the input (<CR> in insert is a newline)" },
    { "<C-s>", "send, from insert or normal mode" }, { "<CR>", "open the file:line, in the transcript" } })
  local width = 0
  for _, r in ipairs(rows) do if r[2] then width = math.max(width, #r[1]) end end
  local lines = {}
  for _, r in ipairs(rows) do
    table.insert(lines, r[2] and ("  %-" .. width .. "s  %s"):format(r[1], r[2]) or (r[1] or ""))
  end
  if lines[#lines] == "" then table.remove(lines) end
  return lines
end

--- `g?`: a float with every purr key, closed with q or <Esc>. Returns its window.
function M.help()
  local lines = M.help_lines(purr().resolve_keys(purr().config), purr().config.keys)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, "wipe"
  local width = 20
  for _, l in ipairs(lines) do width = math.max(width, vim.fn.strdisplaywidth(l) + 2) end
  width = math.min(width, vim.o.columns - 4)
  local height = math.min(#lines, math.max(vim.o.lines - 6, 3))
  local win = vim.api.nvim_open_win(buf, true, { relative = "editor", style = "minimal", border = "rounded",
    title = " purr keys ", width = width, height = height, row = math.max((vim.o.lines - height) / 2 - 1, 0),
    col = math.max((vim.o.columns - width) / 2, 0) })
  for _, k in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", k, function() pcall(vim.api.nvim_win_close, win, true) end, { buffer = buf, nowait = true })
  end
  return win
end

--- Buffer-local mappings the file keys replaced, by buffer: restored when
--- the keys go (a filetype's own `]]`, say).
local shadowed = {}
--- The { mode, lhs } mapped on each buffer, so they go even when the config changed since.
local mapped = {}

--- Group "purr" for the prefix on `buf` in which-key, when it is installed.
local function which_key(buf, prefix)
  if prefix == "" then return end
  local ok, wk = pcall(require, "which-key")
  if ok and type(wk) == "table" and wk.add then pcall(wk.add, { { prefix, group = "purr", buffer = buf } }) end
end

--- Set the file keys on `buf`. Called again on every `BufWinEnter` and
--- `FileType`: a filetype plugin that runs later (`:e`, `:set ft`) maps its
--- own `]]` over ours, so the keys are put back, and the mapping they cover
--- now is the one restored on close.
function M.map_keys(buf)
  local first = not vim.b[buf].purr_keys
  vim.b[buf].purr_keys = true
  if first then shadowed[buf], mapped[buf] = {}, {} end
  local fk = purr().resolve_keys(purr().config)
  local function map(mode, lhs, fn, desc)
    if not lhs or lhs == "" then return end
    local old = vim.api.nvim_buf_call(buf, function() return vim.fn.maparg(lhs, mode, false, true) end)
    if old.buffer == 1 and not (old.desc or ""):match("^purr: ") then
      for i = #shadowed[buf], 1, -1 do
        local s = shadowed[buf][i]
        if s.mode == mode and s.map.lhs == old.lhs then table.remove(shadowed[buf], i) end
      end
      table.insert(shadowed[buf], { mode = mode, map = old })
    end
    vim.keymap.set(mode, lhs, fn, { buffer = buf, desc = "purr: " .. desc })
    if first then table.insert(mapped[buf], { mode, lhs }) end
  end
  if first then which_key(buf, purr().config.prefix or "") end
  for _, d in ipairs(M.key_desc) do map("n", fk[d[1]], M.key_actions[d[1]], (d[1]:gsub("_", " "))) end
  map("x", fk.comment, function()
    local a, b = vim.fn.line("v"), vim.fn.line(".")
    vim.cmd("normal! \27")
    ov().comment(a, b)
  end, "comment on the selection")
  for _, x in ipairs({ { fk.ask, false }, { fk.ask_strong, true } }) do
    map("x", x[1], function()
      local a, b = vim.fn.line("v"), vim.fn.line(".")
      vim.cmd("normal! \27")
      require("purr.ask").ask({ range = 2, line1 = a, line2 = b, bang = x[2] })
    end, "ask Claude about the selection")
  end
  -- not an expr mapping: those may not open windows (textlock)
  map("n", "<CR>", function()
    if ov().state and ov().enter() then return end
    vim.cmd(("normal! %d\r"):format(vim.v.count1))
  end, "comments on this line")
end

function M.unmap_keys(buf)
  if not vim.b[buf].purr_keys then return end
  for _, m in ipairs(mapped[buf] or {}) do pcall(vim.keymap.del, m[1], m[2], { buffer = buf }) end
  mapped[buf] = nil
  for _, x in ipairs(shadowed[buf] or {}) do
    vim.api.nvim_buf_call(buf, function() pcall(vim.fn.mapset, x.mode, false, x.map) end)
  end
  shadowed[buf] = nil
  vim.b[buf].purr_keys = nil
  vim.b[buf].purr_rows = nil
end

return M
