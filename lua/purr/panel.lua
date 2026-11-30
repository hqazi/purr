-- The Purr panel: one vertical split right of the real-file layout showing one view at a time — `files` (the review list,
-- tree.lua), `overview` (overview.lua) or `chat` (ask.lua). <Tab> cycles, q hides.
local M = {}

M.views = { "files", "overview", "chat" }

--- { win, view, pst } — pst is shaped like the diff tab's state for tree.lua
--- and overview.lua: { session, model, review, tree = { buf, … }, overview = { buf }, chat = { buf } }.
M.state = nil

local ns = vim.api.nvim_create_namespace("purr.panel")

local function purr() return require("purr") end
local function ov() return require("purr.overlay") end

local function set_hl()
  vim.api.nvim_set_hl(0, "PurrPanelCurrent", { link = "Visual", default = true })
  vim.api.nvim_set_hl(0, "PurrPanelTab", { link = "StatusLineNC", default = true })
  vim.api.nvim_set_hl(0, "PurrPanelTabActive", { link = "TabLineSel", default = true })
end

function M.win()
  local p = M.state
  if p and p.win and vim.api.nvim_win_is_valid(p.win) then return p.win end
end

function M.is_panel(w)
  return M.state ~= nil and w == M.win()
end

--- The statusline: the three views, the shown one highlighted.
function M.statusline()
  local p = M.state
  local out = {}
  for _, v in ipairs(M.views) do
    table.insert(out, ("%%#%s# %s %%*"):format(p and p.view == v and "PurrPanelTabActive" or "PurrPanelTab", v))
  end
  return table.concat(out, " ")
end

local win_opts = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", list = false, spell = false,
  cursorline = false, winfixwidth = true, statuscolumn = " ", fillchars = "eob: ,fold: ", foldenable = false,
  -- long lines wrap (the panel is narrow), continuation lines indented under their text
  wrap = true, linebreak = true, breakindent = true, breakindentopt = "shift:2", conceallevel = 0,
  statusline = "%!v:lua.require'purr.panel'.statusline()",
}

local function set_win_opts(w, view)
  local o = view == "chat" and vim.tbl_extend("force", win_opts, require("purr.ask").win_opts) or win_opts
  for k, v in pairs(o) do vim.api.nvim_set_option_value(k, v, { scope = "local", win = w }) end
end

--- <CR> in the files view: open the file in the code window, the overview,
--- or fold a directory.
local function select()
  local pst = M.state.pst
  local t = pst.tree.layout
  local l = vim.api.nvim_win_get_cursor(0)[1]
  local r = t and t.rows[l]
  if not r then return end
  if r.kind == "overview" then return M.show("overview") end
  if r.kind == "dir" then
    pst.tree.collapsed[r.dir] = not pst.tree.collapsed[r.dir] or nil
    M.render()
    return pcall(vim.api.nvim_win_set_cursor, 0, { l, 0 })
  end
  if r.section then return ov().open_section(r.section, r.kind == "file" and r.file or nil) end
  if r.kind == "file" then ov().open_file(r.file) end
end

--- <CR> in the overview: a comment line opens its file at the line, a
--- section its first hunk, a file or finding/flow line the file.
local function overview_enter()
  local pst = M.state.pst
  local c = pst.overview.content or {}
  local l = vim.api.nvim_win_get_cursor(0)[1]
  local id = (c.comments or {})[l]
  local j = (c.jumps or {})[l]
  if j and j.section then return ov().open_section(j.section) end
  if j and j.index then return ov().open_file(j.index) end
  if j and j.file then
    for i, f in ipairs(pst.session.files) do
      if f.path == j.file or f.old_path == j.file then
        return ov().open_file(i, (j.side ~= "base" and f.status ~= "deleted") and j.line or nil)
      end
    end
  end
  if not id then return end
  for _, c in ipairs(pst.review.comments) do
    if c.id == id then
      for i, f in ipairs(pst.session.files) do
        if f.path == c.file then return ov().open_file(i, (not c.fileLevel) and (c.endLine or c.line) or nil) end
      end
    end
  end
end

local function new_buf(view)
  local s = M.state.pst.session
  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, buf, ("purr: %s %s"):format(s.target.key, view))
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable, vim.bo[buf].filetype = "hide", false, "purr-" .. view
  local function map(lhs, fn, desc) vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "purr: " .. desc }) end
  map("<Tab>", M.cycle, "next panel view")
  map("q", M.hide, "hide the panel")
  map("R", function() purr().command({ "refresh" }) end, "refresh")
  if view == "files" then map("<CR>", select, "open the file") end
  if view == "overview" then map("<CR>", overview_enter, "open the comment") end
  return buf
end

--- The chat view before the first chat: what it is and the keys that start
--- one. Returns lines, { { line, start, end, group } }.
function M.chat_lines()
  local fk, k = purr().config.file_keys, purr().config.keys
  local lines = { "Chat with Claude", "",
    "  Ask about a line or a selection. The", "  answer streams here; follow-ups keep", "  the context.", "" }
  local hls = { { 0, 0, #lines[1], "PurrChatTitle" } }
  local keys = { { fk.ask, "ask about the code" }, { fk.ask_strong, "ask the stronger model" },
    { k.ask .. " / " .. k.ask_strong, "the same, in the diff tab" }, { ":Purr threads", "every chat so far" } }
  local width = 0
  for _, r in ipairs(keys) do width = math.max(width, #r[1]) end
  for _, r in ipairs(keys) do
    table.insert(lines, ("  %-" .. width .. "s  %s"):format(r[1], r[2]))
    table.insert(hls, { #lines - 1, 2, 2 + #r[1], "PurrChatKey" })
    table.insert(hls, { #lines - 1, 4 + width, #lines[#lines], "PurrChatDim" })
  end
  return lines, hls
end

--- Redraw the views from the session (counts, viewed, comments) and mark the current file.
function M.render()
  local p = M.state
  if not p then return end
  local pst, s = p.pst, p.pst.session
  pst.model, pst.review = s.model, s.review
  local counts = {}
  for _, c in ipairs(s.review.comments) do
    if c.file and c.status ~= "resolved" then counts[c.file] = (counts[c.file] or 0) + 1 end
  end
  for _, f in ipairs(s.guide and s.guide.findings or {}) do
    if require("purr.guide").open(s.review, f) then counts[f.file] = (counts[f.file] or 0) + 1 end
  end
  pst.tree.counts = counts
  pst.tree.sections = M.sections(s)
  require("purr.tree").render(pst)
  require("purr.overview").render(pst)
  local cb = pst.chat.buf
  if not vim.b[cb].purr_chat then -- ask.lua sets purr_chat and renders here
    local lines, hls = M.chat_lines()
    vim.bo[cb].modifiable = true
    vim.api.nvim_buf_set_lines(cb, 0, -1, false, lines)
    vim.bo[cb].modifiable = false
    require("purr.ask").set_hl()
    vim.api.nvim_buf_clear_namespace(cb, ns, 0, -1)
    for _, h in ipairs(hls) do vim.api.nvim_buf_set_extmark(cb, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] }) end
  end
  M.follow()
end

--- The guide's sections shaped as model.sections entries for tree.build
--- ({ sec, viewed, heads = {} }; no diff lines), or nil without sections.
function M.sections(s)
  if not s.sections then return nil end
  local seen, model = s.review.sections or {}, require("purr.model")
  return vim.tbl_map(function(sec)
    local v = seen[sec.id]
    return { sec = sec, heads = {}, viewed = v and (v == model.section_hash(sec, s.files) and "viewed" or "changed") or nil }
  end, s.sections)
end

--- Highlight the current file (with sections: the current step's section and
--- its file row) in the files view and put the cursor on it.
function M.follow()
  local p = M.state
  local st = ov().state
  if not (p and st) then return end
  local t = p.pst.tree.layout
  vim.api.nvim_buf_clear_namespace(p.pst.tree.buf, ns, 0, -1)
  if not t then return end
  local l = st.current and t.file_line[st.current]
  local step = t.section_line and ov().current_step()
  if step then
    l = t.section_line[step.section]
    local pl = t.part_line[step.section .. ":" .. step.file]
    if pl then vim.api.nvim_buf_set_extmark(p.pst.tree.buf, ns, pl - 1, 0, { line_hl_group = "PurrPanelCurrent", priority = 50 }) end
  end
  if not l then return end
  vim.api.nvim_buf_set_extmark(p.pst.tree.buf, ns, l - 1, 0, { line_hl_group = "PurrPanelCurrent", priority = 50 })
  local w = M.win()
  if w and p.view == "files" and vim.api.nvim_get_current_win() ~= w then pcall(vim.api.nvim_win_set_cursor, w, { l, 0 }) end
end

--- Show view `view` (default the current one) in the panel, opening it if hidden.
function M.show(view)
  local p = M.state
  if not p then return end
  view = view or p.view
  p.view = view
  local buf = p.pst[view == "files" and "tree" or view].buf
  local w = M.win()
  if not w then
    local prev = vim.api.nvim_get_current_win()
    w = vim.api.nvim_open_win(buf, false, { split = "right", win = -1, width = purr().config.panel_width })
    p.win = w
    if vim.api.nvim_win_is_valid(prev) then vim.api.nvim_set_current_win(prev) end
  else
    vim.api.nvim_win_set_buf(w, buf)
  end
  set_win_opts(w, view)
  vim.api.nvim_win_set_width(w, purr().config.panel_width)
  M.render()
  if view == "chat" then require("purr.ask").on_show() end
  if view == "overview" then pcall(vim.api.nvim_win_set_cursor, w, { 1, 0 }) end
  -- not headless: Neovim 0.12 aborts redrawing past column 80 without a UI
  if #vim.api.nvim_list_uis() > 0 then vim.cmd("redrawstatus!") end
end

function M.hide()
  local w = M.win()
  if not w then return end
  if #vim.api.nvim_tabpage_list_wins(0) > 1 then
    vim.api.nvim_win_close(w, true)
  end
  M.state.win = nil
end

--- `<Tab>` in the panel: the next view.
function M.cycle()
  local p = M.state
  local k = 1
  for i, v in ipairs(M.views) do if v == p.view then k = i end end
  M.show(M.views[k % #M.views + 1])
end

--- :Purr panel [view]: with a view, show it (hide if it is already shown);
--- without, show / hide the panel.
function M.toggle(view)
  local p = M.state
  if not p then return end
  if view and not vim.tbl_contains(M.views, view) then
    return purr().notify("panel views: files, overview, chat", vim.log.levels.WARN)
  end
  if M.win() and (not view or view == p.view) then return M.hide() end
  M.show(view)
end

--- Create the panel for session `s` and show `view`.
function M.open(s, view)
  set_hl()
  M.close()
  M.state = { view = view, pst = { session = s, model = s.model, review = s.review,
    tree = { collapsed = {}, counts = {} }, overview = {}, chat = {} } }
  local pst = M.state.pst
  pst.tree.buf, pst.overview.buf, pst.chat.buf = new_buf("files"), new_buf("overview"), new_buf("chat")
  M.show(view)
end

function M.close()
  local p = M.state
  if not p then return end
  M.hide()
  M.state = nil
  for _, k in ipairs({ "tree", "overview", "chat" }) do
    local b = p.pst[k].buf
    if b and vim.api.nvim_buf_is_valid(b) then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
  end
end

return M
