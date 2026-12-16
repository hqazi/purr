-- The Purr panel: one vertical split right of the real-file layout showing one view at a time — `files` (the review list,
-- tree.lua), `comments` (the current file's comments and findings) or `chat` (ask.lua). <Tab> cycles, q hides.
-- It also owns the overview's buffer, which overview.lua shows in a float.
local M = {}

M.views = { "files", "comments", "chat" }

--- { win, view, pst } — pst is what tree.lua and overview.lua render:
--- { session, model, review, tree = { buf, … }, comments = { buf, … }, overview = { buf }, chat = { buf } }.
M.state = nil

local ns = vim.api.nvim_create_namespace("purr.panel")
local util = require("purr.util")

local function purr() return require("purr") end
local function ov() return require("purr.overlay") end

function M.win()
  local p = M.state
  if p and p.win and vim.api.nvim_win_is_valid(p.win) then return p.win end
end

--- The chat's input window under the panel, when it is open.
function M.input()
  local p = M.state
  if p and p.input and vim.api.nvim_win_is_valid(p.input) then return p.input end
end

--- Whether `w` is the panel or its input window (never a code window).
function M.is_panel(w)
  return M.state ~= nil and w ~= nil and (w == M.win() or w == M.input())
end

M.INPUT_MIN, M.INPUT_MAX = 3, 10

--- Fit the input window's height to its text: INPUT_MIN to INPUT_MAX rows.
function M.fit_input()
  local w = M.input()
  if not w then return end
  local ok, h = pcall(vim.api.nvim_win_text_height, w, {})
  local rows = ok and h.all or vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(w))
  vim.api.nvim_win_set_height(w, math.max(M.INPUT_MIN, math.min(M.INPUT_MAX, rows)))
end

local input_opts = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", list = false, spell = false,
  cursorline = false, winfixwidth = true, winfixheight = true, statuscolumn = " ", fillchars = "eob: ",
  wrap = true, linebreak = true, breakindent = true, conceallevel = 0, statusline = " ",
}

--- Open (`show`) or close the chat's input window: a split under the panel
--- window with ask.lua's input buffer. Closing it while it has the focus
--- moves the focus to the panel.
function M.input_win(show)
  local p = M.state
  local w = M.input()
  if not show then
    if not w then return end
    if vim.api.nvim_get_current_win() == w and M.win() then vim.api.nvim_set_current_win(M.win()) end
    if #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(w)) > 1 then pcall(vim.api.nvim_win_close, w, true) end
    p.input = nil
    return
  end
  local pw = M.win()
  if not pw then return end
  local ask = require("purr.ask")
  if not w then
    w = vim.api.nvim_open_win(ask.input_buf(), false, { split = "below", win = pw, height = M.INPUT_MIN })
    p.input = w
    vim.w[w].purr_input = true
    for k, v in pairs(input_opts) do vim.api.nvim_set_option_value(k, v, { scope = "local", win = w }) end
  end
  ask.update_input()
  M.fit_input()
  return w
end

--- `s` cut to `room` display cells, ending in "…" when cut ("" when there is no room).
local function cut(s, room)
  if vim.fn.strdisplaywidth(s) <= room then return s end
  if room < 2 then return "" end
  local n = vim.fn.strchars(s)
  repeat
    n = n - 1
    s = vim.fn.strcharpart(s, 0, n) .. "…"
  until vim.fn.strdisplaywidth(s) <= room
  return s
end

--- The winbar: the three views, the shown one highlighted; in the chat
--- view the thread's title follows after " · ", cut to the window's width.
--- `win` defaults to the window being drawn (or the panel).
function M.winbar(win)
  local p = M.state
  local out, width = {}, 0
  for _, v in ipairs(M.views) do
    table.insert(out, ("%%#%s# %s %%*"):format(p and p.view == v and "PurrPanelTabActive" or "PurrPanelTab", v))
    width = width + #v + 2
  end
  local bar = table.concat(out, " ")
  width = width + #M.views - 1
  local t = p and p.view == "chat" and require("purr.ask").title()
  if t then
    win = win or (vim.g.statusline_winid ~= 0 and vim.g.statusline_winid) or M.win()
    t = cut(t, (win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_width(win) or 0) - width - 3)
    if t ~= "" then bar = bar .. "%#PurrPanelDim# · %#PurrChatTitle#" .. t:gsub("%%", "%%%%") .. "%*" end
  end
  return bar
end

--- The statusline: the progress of a guide being written (:Purr guide), or blank.
function M.statusline()
  local guide = require("purr.guidegen").status()
  if not guide then return "" end
  return ("%%#PurrPanelDim# %s%%*"):format((guide:gsub("%%", "%%%%")))
end

--- Redraw the panel's winbar and statusline (not headless: Neovim 0.12
--- aborts redrawing past column 80 without a UI).
function M.redraw_bars()
  if #vim.api.nvim_list_uis() > 0 and M.win() then vim.cmd("redrawstatus!") end
end

M.WINBAR = "%!v:lua.require'purr.panel'.winbar()"

local win_opts = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", list = false, spell = false,
  cursorline = false, winfixwidth = true, statuscolumn = " ", fillchars = "eob: ,fold: ", foldenable = false,
  -- long lines wrap (the panel is narrow), continuation lines indented under their text
  wrap = true, linebreak = true, breakindent = true, breakindentopt = "shift:2", conceallevel = 0,
  statusline = "%!v:lua.require'purr.panel'.statusline()",
  -- a sidebar next to the code
  winhighlight = "Normal:PurrPanelNormal",
  winbar = M.WINBAR, -- the views; in the chat, the thread's title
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
  if r.kind == "overview" then return require("purr.overview").open() end
  if r.kind == "dir" then
    pst.tree.collapsed[r.dir] = not pst.tree.collapsed[r.dir] or nil
    M.render()
    return pcall(vim.api.nvim_win_set_cursor, 0, { l, 0 })
  end
  if r.section then return ov().open_section(r.section, r.kind == "file" and r.file or nil) end
  if r.kind == "file" then ov().open_file(r.file) end
end

--- <CR> in the comments view: the comment's or finding's line in the code window.
local function comment_enter()
  local cv = M.state.pst.comments
  local r = cv.content and cv.content.rows[vim.api.nvim_win_get_cursor(0)[1]]
  local s = M.state.pst.session
  local f = cv.file and s.files[cv.file]
  if not (r and f) then return end
  local line = r.line
  if line and r.side == "base" and f.status ~= "deleted" then line = ov().map_line(f, "base", line) end
  ov().open_file(cv.file, line, true)
end

--- `g?` (file_keys.help) on a panel buffer: the list of purr's keys.
function M.map_help(buf)
  local lhs = purr().resolve_keys(purr().config).help
  if lhs ~= "" then
    vim.keymap.set("n", lhs, function() ov().help() end, { buffer = buf, nowait = true, desc = "purr: the keys" })
  end
end

local function new_buf(view)
  local s = M.state.pst.session
  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, buf, ("purr: %s %s"):format(s.target.key, view))
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable, vim.bo[buf].filetype = "hide", false, "purr-" .. view
  local function map(lhs, fn, desc) vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "purr: " .. desc }) end
  map("R", function() purr().command({ "refresh" }) end, "refresh")
  if view == "overview" then require("purr.overview").map_keys(buf); return buf end
  map("<Tab>", M.cycle, "next panel view")
  M.map_help(buf)
  map("q", M.hide, "hide the panel")
  if view == "files" then map("<CR>", select, "open the file") end
  if view == "comments" then map("<CR>", comment_enter, "go to the comment") end
  if view == "chat" then map(purr().config.keys.history, function() require("purr.ask").history() end, "the chat history") end
  return buf
end

--- The chat view before the first chat: what it is and the keys that start
--- one. Returns lines, { { line, start, end, group } }.
function M.chat_lines()
  local fk = purr().resolve_keys(purr().config)
  local lines = { "Chat with Claude", "",
    "  Ask about a line or a selection. The", "  answer streams here; follow-ups keep", "  the context.", "" }
  local hls = { { 0, 0, #lines[1], "PurrChatTitle" } }
  local keys = { { fk.ask, "ask about the code" }, { fk.ask_strong, "ask the stronger model" },
    { purr().config.keys.history, "every chat so far" } }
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
  local counts, comments, findings = {}, 0, 0
  for _, c in ipairs(s.review.comments) do
    if c.status ~= "resolved" then comments = comments + 1 end
    if c.file and c.status ~= "resolved" then counts[c.file] = (counts[c.file] or 0) + 1 end
  end
  for _, f in ipairs(s.guide and s.guide.findings or {}) do
    if require("purr.guide").open(s.review, f) then
      counts[f.file] = (counts[f.file] or 0) + 1
      findings = findings + 1
    end
  end
  pst.tree.counts, pst.tree.findings, pst.tree.open_comments = counts, findings, comments
  pst.tree.sections = M.sections(s)
  require("purr.tree").render(pst)
  M.render_comments()
  require("purr.overview").render(pst)
  local cb = pst.chat.buf
  if not vim.b[cb].purr_chat then -- ask.lua sets purr_chat and renders here
    local lines, hls = M.chat_lines()
    vim.bo[cb].modifiable = true
    vim.api.nvim_buf_set_lines(cb, 0, -1, false, lines)
    vim.bo[cb].modifiable = false
    util.apply_hls(cb, ns, hls)
  end
  M.follow()
end

--- Draw the comments view for the current file (overlay.state.current).
function M.render_comments()
  local p = M.state
  local cv = p and p.pst.comments
  if not (cv and cv.buf and vim.api.nvim_buf_is_valid(cv.buf)) then return end
  local s = p.pst.session
  local i = ov().state and ov().state.current
  local f = i and s.files[i]
  local w = M.win()
  local width = w and p.view == "comments" and vim.api.nvim_win_get_width(w) - 2 or purr().config.panel_width - 2
  local cm = require("purr.comments")
  local lines, hls
  if f then
    local o = cm.file_list(s.review, s.guide and s.guide.findings, f.path, width, s.github and s.github.threads)
    local head = { f.path, #o.lines == 0 and "No comments on this file yet" or ("%d open"):format(o.open), "" }
    lines, hls = vim.list_extend(head, o.lines), { { 0, 0, #f.path, "PurrPanelTitle" }, { 1, 0, #head[2], "PurrPanelDim" } }
    if #o.lines == 0 then
      local fk = purr().resolve_keys(purr().config)
      vim.list_extend(lines, { ("  %s  comment on the line or selection"):format(fk.comment),
        ("  %s  comment on the file"):format(fk.comment_file) })
      table.insert(hls, { 3, 0, #lines[4], "PurrPanelDim" })
      table.insert(hls, { 4, 0, #lines[5], "PurrPanelDim" })
    end
    for _, h in ipairs(o.hls) do table.insert(hls, { h[1] + 3, h[2], h[3], h[4] }) end
    cv.content = { rows = {} }
    for l, r in pairs(o.rows) do cv.content.rows[l + 3] = r end
  else
    lines, hls, cv.content = { "No file open" }, { { 0, 0, 12, "PurrPanelDim" } }, { rows = {} }
  end
  cv.file = i
  vim.bo[cv.buf].modifiable = true
  vim.api.nvim_buf_set_lines(cv.buf, 0, -1, false, lines)
  vim.bo[cv.buf].modifiable = false
  util.apply_hls(cv.buf, ns, hls)
end

--- The guide's sections for tree.build ({ sec, viewed }), or nil without sections.
function M.sections(s)
  if not s.sections then return nil end
  local seen, model = s.review.sections or {}, require("purr.model")
  return vim.tbl_map(function(sec)
    local v = seen[sec.id]
    return { sec = sec, viewed = v and (v == model.section_hash(sec, s.files) and "viewed" or "changed") or nil }
  end, s.sections)
end

--- Highlight the current file (with sections: the current step's section and
--- its file row) in the files view and put the cursor on it.
function M.follow()
  local p = M.state
  local st = ov().state
  if not (p and st) then return end
  if p.pst.comments.file ~= st.current then M.render_comments() end
  local tr = p.pst.tree
  local step = tr.layout and tr.layout.section_line and ov().current_step()
  -- the ▸ mark moves with the current file (or section)
  local shown = tr.shown or {}
  if tr.layout and (shown[1] ~= st.current or shown[2] ~= (step and step.section)) then
    require("purr.tree").render(p.pst)
  end
  local t = tr.layout
  vim.api.nvim_buf_clear_namespace(p.pst.tree.buf, ns, 0, -1)
  if not t then return end
  local l = st.current and t.file_line[st.current]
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
  -- the input sits under the chat while it shows a thread
  M.input_win(view == "chat" and require("purr.ask").on_show())
  M.redraw_bars()
end

function M.hide()
  local w = M.win()
  if not w then return end
  M.input_win(false)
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
--- without, show / hide the panel. With the overview open, close it and show the panel.
function M.toggle(view)
  local p = M.state
  if not p then return end
  if view and not vim.tbl_contains(M.views, view) then
    return purr().notify("panel views: " .. table.concat(M.views, ", "), vim.log.levels.WARN)
  end
  -- the overview's float hides the panel: close it and show the panel
  local overview = require("purr.overview")
  if overview.is_open() then overview.close()
  elseif M.win() and (not view or view == p.view) then return M.hide() end
  M.show(view)
end

--- Create the panel for session `s` and show `view`.
function M.open(s, view)
  require("purr.hl").ensure()
  M.close()
  M.state = { view = view, pst = { session = s, model = s.model, review = s.review,
    tree = { collapsed = {}, counts = {} }, comments = {}, overview = {}, chat = {} } }
  local pst = M.state.pst
  pst.tree.buf, pst.comments.buf, pst.overview.buf, pst.chat.buf =
    new_buf("files"), new_buf("comments"), new_buf("overview"), new_buf("chat")
  -- the panel closed by hand (:q) takes its input window with it
  vim.api.nvim_create_autocmd("WinClosed", { group = vim.api.nvim_create_augroup("purr.panel", {}), callback = function(ev)
    local p = M.state
    if p and tonumber(ev.match) == p.win then vim.schedule(function() if M.state then M.input_win(false) end end) end
  end })
  M.show(view)
end

function M.close()
  local p = M.state
  if not p then return end
  M.hide()
  pcall(vim.api.nvim_del_augroup_by_name, "purr.panel")
  require("purr.overview").close()
  M.state = nil
  for _, k in ipairs({ "tree", "comments", "overview", "chat" }) do
    local b = p.pst[k].buf
    if b and vim.api.nvim_buf_is_valid(b) then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
  end
end

return M
