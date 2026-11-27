-- The diff buffer: one read-only buffer with every file, line numbers in the statuscolumn, tints, folds per file, navigation,
-- viewed marks and jumps to the real code.
local git = require("purr.git")
local model = require("purr.model")
local store = require("purr.store")

local M = {}

local ns = vim.api.nvim_create_namespace("purr.diff")
local pad_ns = vim.api.nvim_create_namespace("purr.diff.pad")

--- The open review: { buf, win, tab, session, model, review, generated,
--- from_disk, tree, overview, split, active }. `win` is the centre window (diff
--- or overview). Side by side, `split` = { base = view, head = view } (view =
--- { buf, win, model }; head's buf is the unified one) and `buf`, `win`,
--- `model` are those of the `active` side (the focused window).
M.state = nil

local function notify(msg, level) require("purr").notify(msg, level) end
local function config() return require("purr").config end

-- Highlights ---------------------------------------------------------------------

--- Mix RGB colour `a` into `b`: `alpha` of `a`, the rest `b`.
function M.blend(a, b, alpha)
  local out = 0
  for _, shift in ipairs({ 65536, 256, 1 }) do
    local ca, cb = math.floor(a / shift) % 256, math.floor(b / shift) % 256
    out = out + math.floor(ca * alpha + cb * (1 - alpha) + 0.5) * shift
  end
  return out
end

local function hl(name) return vim.api.nvim_get_hl(0, { name = name, link = false }) end

--- A background of `group`'s colour mixed into Normal's,
--- or nil without 'termguicolors' or colours to mix.
local function tint(group, alpha, use_fg)
  local d = hl(group)
  local c = use_fg and d.fg or (d.bg or d.fg)
  local normal = hl("Normal").bg
  if not (vim.o.termguicolors and c) then return nil end
  -- a foreground colour is bright: use less of it
  if not d.bg or use_fg then alpha = alpha / 2.5 end
  return normal and M.blend(c, normal, alpha) or c
end

function M.set_highlights()
  local nr = hl("LineNr").fg
  local add, del = tint("DiffAdd", 0.3), tint("DiffDelete", 0.3)
  local head = tint("Normal", 0.25, true)
  local hunk = tint("DiffChange", 0.25)
  local function set(name, spec, link)
    spec = (next(spec) or not link) and spec or { link = link }
    spec.default = true
    vim.api.nvim_set_hl(0, name, spec)
  end
  set("PurrAdded", { bg = add }, "DiffAdd")
  set("PurrRemoved", { bg = del }, "DiffDelete")
  set("PurrAddedNr", add and { fg = hl("Added").fg or nr, bg = add } or {}, "DiffAdd")
  set("PurrRemovedNr", del and { fg = hl("Removed").fg or nr, bg = del } or {}, "DiffDelete")
  set("PurrLineNr", {}, "LineNr")
  set("PurrFileHeader", head and { bg = head, bold = true } or {}, "Folded")
  set("PurrHunkHeader", hunk and { fg = hl("Comment").fg, bg = hunk } or {}, "DiffText")
  set("PurrHeaderAdded", { fg = hl("Added").fg, bg = head, bold = true }, "Added")
  set("PurrHeaderRemoved", { fg = hl("Removed").fg, bg = head, bold = true }, "Removed")
  set("PurrHeaderTag", { fg = hl("Comment").fg, bg = head }, "Comment")
  set("PurrHeaderViewed", { fg = hl("DiagnosticOk").fg, bg = head }, "DiagnosticOk")
  set("PurrHeaderChanged", { fg = hl("DiagnosticWarn").fg, bg = head }, "DiagnosticWarn")
  local sec = tint("Title", 0.18, true)
  local fill = tint("Normal", 0.1, true)
  set("PurrFiller", fill and { fg = hl("NonText").fg, bg = fill } or {}, "NonText")
  set("PurrSectionHeader", sec and { fg = hl("Title").fg, bg = sec, bold = true } or {}, "Title")
  set("PurrSectionTag", { fg = hl("Comment").fg, bg = sec }, "Comment")
  set("PurrSectionViewed", { fg = hl("DiagnosticOk").fg, bg = sec }, "DiagnosticOk")
  set("PurrSectionChanged", { fg = hl("DiagnosticWarn").fg, bg = sec }, "DiagnosticWarn")
  vim.api.nvim_set_hl(0, "PurrSectionWhy", { link = "Normal", default = true })
  vim.api.nvim_set_hl(0, "PurrSectionCheck", { link = "DiagnosticInfo", default = true })
  require("purr.syntax").set_highlights()
end

local part_hl = { added = "PurrHeaderAdded", removed = "PurrHeaderRemoved", tag = "PurrHeaderTag",
  viewed = "PurrHeaderViewed", changed = "PurrHeaderChanged" }
local section_hl = { tag = "PurrSectionTag", viewed = "PurrSectionViewed", changed = "PurrSectionChanged" }

-- Window decorations ---------------------------------------------------------------

--- 'statuscolumn': old and new line numbers.
function M.statuscolumn()
  local st = M.state
  local m = st and M.model_of(st, vim.api.nvim_win_get_buf(vim.g.statusline_winid))
  if not m then return "" end
  local w = m.width
  local r = vim.v.virtnum == 0 and m.rows[vim.v.lnum]
  if not r then return (" "):rep(m.layout and w + 2 or 2 * w + 3) end
  local function n(x) return x and ("%" .. w .. "d"):format(x) or (" "):rep(w) end
  local group = ({ add = "PurrAddedNr", del = "PurrRemovedNr", file = "PurrFileHeader", hunk = "PurrHunkHeader",
    section = "PurrSectionHeader", fill = "PurrFiller" })[r.kind]
    or "PurrLineNr"
  -- side by side: one number, the side's
  if m.layout then return ("%%#%s# %s %%*"):format(group, n(m.layout == "base" and r.old or r.new)) end
  return ("%%#%s# %s %s %%*"):format(group, n(r.old), n(r.new))
end

--- 'foldtext': the file (or section) header with a closed marker.
function M.foldtext()
  local st = M.state
  local r = st and st.model.rows[vim.v.foldstart]
  local p = st and st.model.parts[vim.v.foldstart]
  if not (r and p) then return vim.fn.foldtext() end
  local sec = r.kind == "section"
  local base = sec and "PurrSectionHeader" or "PurrFileHeader"
  local out = { { "▸ ", base } }
  for _, x in ipairs(p[2]) do
    table.insert(out, { x[1], (sec and section_hl or part_hl)[x[2]] or base })
  end
  return out
end

local win_opts = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", wrap = false,
  list = false, spell = false, cursorline = true, foldenable = true, foldmethod = "manual",
  foldlevel = 0, fillchars = "fold: ", winhighlight = "Folded:PurrFileHeader",
  statuscolumn = "%!v:lua.require'purr.diffview'.statuscolumn()",
  foldtext = "v:lua.require'purr.diffview'.foldtext()",
}

local function set_win_opts(win)
  for k, v in pairs(win_opts) do vim.api.nvim_set_option_value(k, v, { scope = "local", win = win }) end
end

-- Render -------------------------------------------------------------------------------

--- Highlight the header on buffer line `lnum` (file, short file or section header).
local function decorate(buf, m, lnum)
  local p = m.parts[lnum]
  local sec = m.rows[lnum].kind == "section"
  local l = lnum - 1
  vim.api.nvim_buf_clear_namespace(buf, ns, l, l + 1)
  vim.api.nvim_buf_set_extmark(buf, ns, l, 0, { line_hl_group = sec and "PurrSectionHeader" or "PurrFileHeader" })
  local col = p[1]
  for _, x in ipairs(p[2]) do
    local group = (sec and section_hl or part_hl)[x[2]]
    if group then vim.api.nvim_buf_set_extmark(buf, ns, l, col, { end_col = col + #x[1], hl_group = group }) end
    col = col + #x[1]
  end
end

--- The `why` bullets and `check` of a section as virtual lines.
function M.section_virt(sec, width)
  local out = {}
  local wrap = require("purr.comments").wrap
  for _, w in ipairs(sec.why or {}) do
    for k, line in ipairs(wrap(w, width - 6)) do
      table.insert(out, { { (k == 1 and "    • " or "      ") .. line, "PurrSectionWhy" } })
    end
  end
  if sec.check then
    for k, line in ipairs(wrap(sec.check, width - 6)) do
      table.insert(out, { { (k == 1 and "    ? " or "      ") .. line, "PurrSectionCheck" } })
    end
  end
  return out
end

local function set_lines(buf, s, e, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, s, e, false, lines)
  vim.bo[buf].modifiable = false
end

--- Should file entry `e` start folded? Viewed, generated or guide tier `trust`.
local function starts_folded(st, e)
  return e.viewed == "viewed" or st.generated[e.file.path] == true
    or require("purr.guide").tier(st.session.guide, e.file) == "trust"
end

--- Fold keys: a file in file order, a section in guide order.
local function fold_entries(m)
  if #m.sections > 0 then
    return vim.tbl_map(function(se) return { key = "§" .. se.sec.id, start = se.start, stop = se.stop, viewed = se.viewed,
      trust = se.sec.tier == "trust" } end, m.sections)
  end
  return vim.tbl_map(function(e) return { key = e.file.path, start = e.start, stop = e.stop, viewed = e.viewed, e = e } end, m.files)
end

local function fold_state(m)
  local keep = {}
  for _, f in ipairs(fold_entries(m)) do keep[f.key] = { closed = vim.fn.foldclosed(f.start) ~= -1, viewed = f.viewed } end
  return keep
end

--- Guide order is on (a guide with sections, and `O` not toggled off)?
function M.guide_order(st) return st.session.sections ~= nil and st.order ~= "file" end

--- The model shown in buffer `buf` (either side of side-by-side), or nil.
function M.model_of(st, buf)
  if st.split then
    for _, v in pairs(st.split) do
      if v.buf == buf then return v.model end
    end
  elseif buf == st.buf then
    return st.model
  end
end

--- `st` seen from one side of side-by-side: that side's buf, win and model,
--- and `layout` = the side (comments.lua draws only that side's comments).
function M.view(st, side)
  local v = st.split[side]
  return setmetatable({ buf = v.buf, win = v.win, model = v.model, layout = side }, { __index = st, __newindex = st })
end

--- Side by side: pad each line's virtual lines (comments, summaries) with
--- empty ones up to the other side's count, so the sides stay aligned.
function M.pad(st)
  local bufs, counts = { st.split.base.buf, st.split.head.buf }, {}
  for k, b in ipairs(bufs) do
    vim.api.nvim_buf_clear_namespace(b, pad_ns, 0, -1)
    counts[k] = {}
    for _, x in ipairs(vim.api.nvim_buf_get_extmarks(b, -1, 0, -1, { details = true, type = "virt_lines" })) do
      counts[k][x[2]] = (counts[k][x[2]] or 0) + #(x[4].virt_lines or {})
    end
  end
  for k, b in ipairs(bufs) do
    for row, n in pairs(counts[3 - k]) do
      local virt = {}
      for _ = 1, n - (counts[k][row] or 0) do table.insert(virt, { { "", "Normal" } }) end
      if #virt > 0 then vim.api.nvim_buf_set_extmark(b, pad_ns, row, 0, { virt_lines = virt }) end
    end
  end
end

--- Lines, tints and headers of model `m` in buffer `buf`; section notes
--- wrapped to `width`.
local function paint(buf, m, width)
  set_lines(buf, 0, -1, m.lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local line_hl = { add = "PurrAdded", del = "PurrRemoved", hunk = "PurrHunkHeader" }
  for l, r in ipairs(m.rows) do
    -- a range to the line end, not line_hl_group (which would hide syntax.lua's word diff)
    if line_hl[r.kind] then
      vim.api.nvim_buf_set_extmark(buf, ns, l - 1, 0, { end_row = l, hl_eol = true, hl_group = line_hl[r.kind], priority = 110 })
    elseif r.kind == "fill" then
      vim.api.nvim_buf_set_extmark(buf, ns, l - 1, 0, { virt_text = { { ("╱"):rep(300), "PurrFiller" } },
        virt_text_pos = "overlay" })
    end
  end
  for l in pairs(m.parts) do decorate(buf, m, l) end
  for _, se in ipairs(m.sections) do
    local virt = M.section_virt(se.sec, width)
    if #virt > 0 then vim.api.nvim_buf_set_extmark(buf, ns, se.start - 1, 0, { virt_lines = virt }) end
  end
end

--- Back to one window and buffer (the head side's, the unified buffer).
local function unsplit(st)
  local sp = st.split
  st.split, st.active = nil, nil
  st.buf, st.win = sp.head.buf, sp.head.win
  if not vim.api.nvim_win_is_valid(st.win) then st.win = vim.api.nvim_win_is_valid(sp.base.win) and sp.base.win or nil end
  for _, w in ipairs({ sp.head.win, sp.base.win }) do
    if vim.api.nvim_win_is_valid(w) then
      vim.wo[w].scrollbind, vim.wo[w].cursorbind = false, false
      if w ~= st.win then vim.api.nvim_win_close(w, true) end
    end
  end
  if st.win then vim.api.nvim_win_set_buf(st.win, st.buf) end
  if vim.api.nvim_buf_is_valid(sp.base.buf) then vim.api.nvim_buf_delete(sp.base.buf, { force = true }) end
end

local function render(st, win, keep)
  -- a side's window closed by hand: back to unified
  if st.split and not (vim.api.nvim_win_is_valid(st.split.base.win) and vim.api.nvim_win_is_valid(st.split.head.win)) then
    unsplit(st)
    win = st.win
  end
  local guided = M.guide_order(st)
  local m = model.build(st.session.files, { viewed = st.review.viewed,
    sections = guided and st.session.sections or nil, section_viewed = st.review.sections })
  local views = { st }
  if st.split then
    st.split.base.model, st.split.head.model = model.split(m)
    local a = st.split[st.active]
    st.buf, st.win, st.model = a.buf, a.win, a.model
    views = { M.view(st, "base"), M.view(st, "head") }
  else
    st.model = m
  end
  local width = math.max(40, math.min(96, vim.api.nvim_win_get_width(win) - 2 * m.width - 4))
  for _, v in ipairs(views) do
    paint(v.buf, v.model, width)
    require("purr.syntax").apply(v)
  end
  if st.split then
    local b, h = st.split.base, st.split.head
    require("purr.syntax").split_words(b.buf, b.model, h.buf, h.model)
  end
  require("purr.comments").render(st)
  for _, v in ipairs(views) do
    require("purr.ask").mark_diff(v)
    vim.api.nvim_win_call(st.split and v.win or win, function()
      vim.cmd("normal! zE")
      for _, f in ipairs(fold_entries(v.model)) do
        vim.cmd(("%d,%dfold"):format(f.start, f.stop))
        -- keep the fold as it was, unless the viewed state changed
        local k = keep and keep[f.key]
        local closed = f.e and starts_folded(st, f.e) or (not f.e and (f.viewed == "viewed" or f.trust))
        if k and k.viewed == f.viewed then closed = k.closed end
        if not closed then vim.cmd(f.start .. "foldopen") end
      end
    end)
  end
end

--- Side by side: copy the focused side's folds to the other side.
function M.sync_folds()
  local st = M.state
  if not (st and st.split) then return end
  local src = st.split[st.active].win
  local dst = st.split[st.active == "base" and "head" or "base"].win
  if not (vim.api.nvim_win_is_valid(src) and vim.api.nvim_win_is_valid(dst)) then return end
  for _, f in ipairs(fold_entries(st.model)) do
    local closed = vim.api.nvim_win_call(src, function() return vim.fn.foldclosed(f.start) ~= -1 end)
    vim.api.nvim_win_call(dst, function()
      if (vim.fn.foldclosed(f.start) ~= -1) ~= closed then
        vim.cmd(("silent! %d%s"):format(f.start, closed and "foldclose" or "foldopen"))
      end
    end)
  end
end

-- Real files ---------------------------------------------------------------------------

--- A read-only scratch buffer with `path` at `rev` (`git show`); `side`
--- ("head"|"base") lets the overlay know which side of the diff it shows.
function M.show_buf(st, rev, path, side)
  local name = ("purr://%s/%s"):format(rev:sub(1, 12), path)
  local b = vim.fn.bufnr("^" .. vim.fn.escape(name, "^$.*~[]\\/") .. "$")
  if b > 0 and vim.api.nvim_buf_is_loaded(b) then return b end
  local lines = git.show(st.session.top, rev, path) or {}
  b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(b, name)
  vim.b[b].purr_file, vim.b[b].purr_side = path, side
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable, vim.bo[b].readonly, vim.bo[b].bufhidden = false, true, "hide"
  local ft = vim.filetype.match({ filename = path, contents = lines })
  if ft then vim.bo[b].filetype = ft end
  return b
end

--- Open the real file for the cursor line in this window (`<C-o>` comes back)
--- and replay `key` there. On the base side, or a head that is not checked
--- out, the file is a `git show` buffer and `key` is not replayed.
function M.jump(key)
  local st = M.state
  local lnum, col = unpack(vim.api.nvim_win_get_cursor(0))
  local p = model.position(st.model, lnum)
  if not p then return end
  col = st.model.rows[lnum].side and math.max(col - 1, 0) or 0
  local t = st.session.target
  local real = p.side == "head" and st.from_disk
  vim.cmd("normal! m'")
  if real then
    vim.cmd.edit(vim.fn.fnameescape(st.session.top .. "/" .. p.path))
  else
    local rev = p.side == "base" and t.base or (t.headOid or t.head)
    vim.cmd.buffer(M.show_buf(st, rev, p.path, p.side))
  end
  local n = vim.api.nvim_buf_line_count(0)
  pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, math.min(p.line, n)), col })
  if not key then return end
  if real then
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(key, true, false, true), "m", false)
  else
    notify(("%s: LSP is not available on %s"):format(key, p.side == "base" and "the base side" or "a head not checked out"),
      vim.log.levels.WARN)
  end
end

-- Keys -----------------------------------------------------------------------------------

local function cursor_line() return vim.api.nvim_win_get_cursor(0)[1] end
local function folded(l) return vim.fn.foldclosed(l) ~= -1 end
local function go(l) if l then vim.api.nvim_win_set_cursor(0, { l, 0 }) end end


function M.next_hunk(dir)
  go(model.step(M.state.model.hunks, cursor_line(), dir, folded))
end

function M.next_file(dir)
  local l = cursor_line()
  if dir < 0 and folded(l) then l = vim.fn.foldclosed(l) end
  go(model.step(M.state.model.heads, l, dir, function(x) return folded(x) and vim.fn.foldclosed(x) ~= x end))
end

--- Redraw the diff in its window keeping folds, the cursor on the same diff
--- line (model.position → find), or on `line_for(model)` if given.
local function redraw(st, line_for)
  local w = M.center_win(st)
  local keep = fold_state(st.model)
  local pos = model.position(st.model, vim.api.nvim_win_get_cursor(w)[1])
  render(st, w, keep)
  local l = line_for and line_for(st.model) or (pos and model.find(st.model, pos.path, pos.side, pos.line)) or 1
  pcall(vim.api.nvim_win_set_cursor, w, { l, 0 })
  if not line_for then vim.api.nvim_win_call(w, function() vim.cmd("silent! normal! zv") end) end
  require("purr.tree").render(st)
  require("purr.tree").follow(st)
end

--- `O`: file order <-> guide order (a guide with sections only); the cursor
--- stays on the same diff line.
function M.toggle_order()
  local st = M.state
  if not st.session.sections then return notify("the guide has no sections", vim.log.levels.WARN) end
  st.order = M.guide_order(st) and "file" or "guide"
  redraw(st)
end

--- Toggle section `k` viewed (rolling up to its files) and redraw; marking
--- moves on to the next unviewed section.
function M.toggle_section(k)
  local st = M.state
  local se = st.model.sections[k]
  local review = store.read_review(st.session.top, st.session.target.key) or st.review
  local mark = se.viewed ~= "viewed"
  model.mark_section(review, st.session.sections, st.session.files, k, mark)
  local ok, err = store.write_review(st.session.top, st.session.target.key, review)
  if not ok then notify(err, vim.log.levels.ERROR) end
  require("purr").review_changed(review) -- redraws this view through sync_viewed
  local m = st.model
  local l = m.sections[k].start
  if mark then
    for j = k + 1, #m.sections do
      if m.sections[j].viewed ~= "viewed" then l = m.sections[j].start; break end
    end
  end
  go(l)
  require("purr.tree").follow(st)
end

--- Toggle the cursor's file viewed; marking it folds it and moves on to the
--- next unviewed file.
local function toggle_viewed()
  local st = M.state
  local r = st.model.rows[cursor_line()]
  if not r then return end
  if r.section then return M.toggle_section(r.section) end
  local e = st.model.files[r.file]
  local mark = require("purr").set_viewed(r.file) -- redraws this view through sync_viewed
  go(e.start)
  if not mark then return vim.cmd("silent! " .. e.start .. "foldopen") end
  vim.cmd("silent! " .. e.start .. "foldclose")
  for i = r.file + 1, #st.model.files do
    if st.model.files[i].viewed ~= "viewed" then return go(st.model.files[i].start) end
  end
end

function M.toggle_viewed()
  toggle_viewed()
  M.sync_folds()
end

--- Bring the file headers, folds and tree in line with `st.review.viewed`
--- (after a viewed mark changed in either view).
function M.sync_viewed()
  local st = M.state
  if not st then return end
  -- guide order: section marks and roll-ups can change anywhere, redraw it all
  if #st.model.sections > 0 or st.split then return redraw(st) end
  local w = M.center_win(st)
  local shown = w and vim.api.nvim_win_get_buf(w) == st.buf
  for i, e in ipairs(st.model.files) do
    local v = st.review.viewed[e.file.path]
    local state = v and (v == e.hash and "viewed" or "changed") or nil
    if state ~= e.viewed then
      e.viewed = state
      set_lines(st.buf, e.start - 1, e.start, { "▾ " .. model.header(e.file, e.viewed) })
      st.model.parts[e.start] = { #"▾ ", model.header_parts(e.file, e.viewed) }
      decorate(st.buf, st.model, e.start)
      if shown then
        vim.api.nvim_win_call(w, function()
          vim.cmd(("silent! %d%s"):format(e.start, state == "viewed" and "foldclose" or "foldopen"))
        end)
      end
    end
  end
  require("purr.tree").render(st)
end

--- Show the diff in the centre window and focus it.
function M.show_diff()
  local st = M.state
  local w = M.center_win(st)
  if vim.api.nvim_win_get_buf(w) ~= st.buf then vim.api.nvim_win_set_buf(w, st.buf) end
  vim.api.nvim_set_current_win(w)
  require("purr.tree").follow(st)
end

--- The diff at file `i`'s header (focused).
function M.goto_file(i)
  M.show_diff()
  go(M.state.model.files[i].start)
  require("purr.tree").follow(M.state)
end

--- The diff at buffer line `l` (focused, fold opened).
function M.goto_line(l)
  M.show_diff()
  go(l)
  vim.cmd("silent! normal! zv")
  require("purr.tree").follow(M.state)
end

--- <CR>: the comments on this line in a float; else, on a header, toggle its fold.
function M.enter()
  if require("purr.comments").show() then return end
  local r = M.state.model.rows[cursor_line()]
  if r and (r.kind == "file" or r.kind == "section") then vim.cmd("silent! normal! za") end
  M.sync_folds()
end

M.help_lines = {
  { "j k <C-d> <C-u>", "move" },
  { "next_hunk prev_hunk", "next / previous hunk (across files)" },
  { "next_file prev_file", "next / previous file" },
  { "next_comment prev_comment", "next / previous comment" },
  { "viewed", "toggle file (or section) viewed" },
  { "order", "file order / guide order (guide sections)" },
  { "za", "fold / unfold the file" },
  { "comment", "comment on the line (or the selection)" },
  { "comment_file", "comment on the file" },
  { "toggle", "comments on this line; on a file header: fold / unfold" },
  { "copy", "copy the open comments as markdown" },
  { "collapse collapse_all", "collapse / expand the boxes on the line; all boxes" },
  { "ask ask_strong", "ask Claude about the line (or selection); stronger model" },
  { "chat", "show / hide the chat" },
  { "submit", "submit the review to GitHub (PR only)" },
  { "code_keys", "jump to the real file and run the key there" },
  { "open_file", "open the real file at this line (<C-o> comes back)" },
  { "overview", "overview (and back)" },
  { "layout", "unified / side by side" },
  { "refresh", "refresh (re-diff, reload review)" },
  { "help", "this help" },
  { "close", "close the review tab" },
}

function M.help()
  local keys, lines = config().keys, {}
  for _, h in ipairs(M.help_lines) do
    local lhs = h[1] == "code_keys" and table.concat(config().code_keys, " ")
      or h[1]:gsub("%S+", function(w) return keys[w] or w end)
    table.insert(lines, (" %-20s %s "):format(lhs, h[2]))
  end
  local b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable = false
  local w = 0
  for _, l in ipairs(lines) do w = math.max(w, vim.fn.strdisplaywidth(l)) end
  local win = vim.api.nvim_open_win(b, true, { relative = "editor", style = "minimal", border = "rounded",
    title = " purr keys ", width = w, height = #lines,
    row = math.floor((vim.o.lines - #lines) / 2) - 1, col = math.floor((vim.o.columns - w) / 2) })
  for _, k in ipairs({ "q", "<Esc>", "?" }) do
    vim.keymap.set("n", k, function() vim.api.nvim_win_close(win, true) end, { buffer = b, nowait = true })
  end
  return win
end

--- Close the diff tab (the session stays: back to the real files).
function M.close()
  local st = M.state
  if not st then return end
  M.state = nil
  if vim.api.nvim_tabpage_is_valid(st.tab) and #vim.api.nvim_list_tabpages() > 1 then
    vim.api.nvim_set_current_tabpage(st.tab)
    vim.cmd("tabclose")
  elseif vim.api.nvim_get_current_buf() == st.buf then
    vim.cmd("enew")
  end
  if st.split then st.buf = st.split.head.buf end
  for _, b in ipairs({ st.buf, st.split and st.split.base.buf or -1, st.tree and st.tree.buf or -1,
    st.overview and st.overview.buf or -1 }) do
    if vim.api.nvim_buf_is_valid(b) then vim.api.nvim_buf_delete(b, { force = true }) end
  end
end

local function map_keys(buf)
  local k = config().keys
  local function map(lhs, fn, desc, mode, wait)
    if lhs and lhs ~= "" then
      vim.keymap.set(mode or "n", lhs, fn, { buffer = buf, nowait = not wait, desc = "purr: " .. desc })
    end
  end
  -- `]`/`[` wait so that `]n`/`[n` (and global `]d`, `[q`…) still work
  map(k.next_hunk, function() M.next_hunk(1) end, "next hunk", "n", true)
  map(k.prev_hunk, function() M.next_hunk(-1) end, "previous hunk", "n", true)
  local cm = function() return require("purr.comments") end
  map(k.next_comment, function() cm().step(1) end, "next comment", "n", true)
  map(k.prev_comment, function() cm().step(-1) end, "previous comment", "n", true)
  map(k.comment, function() cm().comment() end, "comment on the line")
  map(k.comment, function()
    local a, b = vim.fn.line("v"), vim.fn.line(".")
    vim.cmd("normal! \27")
    cm().comment(a, b)
  end, "comment on the selection", "x")
  map(k.comment_file, function() cm().comment_file() end, "comment on the file")
  map(k.copy, function() cm().copy() end, "copy the comments")
  map(k.collapse, function() cm().collapse_here(false) end, "collapse / expand the boxes on the line")
  map(k.collapse_all, function() cm().collapse_here(true) end, "collapse / expand all boxes")
  local ask = function() return require("purr.ask") end
  map(k.ask, function() ask().ask() end, "ask Claude about the line")
  map(k.ask_strong, function() ask().ask({ bang = true }) end, "ask Claude (stronger model)")
  for _, x in ipairs({ { k.ask, false }, { k.ask_strong, true } }) do
    map(x[1], function()
      local a, b = vim.fn.line("v"), vim.fn.line(".")
      vim.cmd("normal! \27")
      ask().ask({ range = 2, line1 = a, line2 = b, bang = x[2] })
    end, "ask Claude about the selection", "x")
  end
  map(k.chat, function() ask().toggle() end, "show / hide the chat")
  map(k.submit, function() require("purr.submit").open() end, "submit to GitHub")
  map(k.next_file, function() M.next_file(1) end, "next file")
  map(k.prev_file, function() M.next_file(-1) end, "previous file")
  map(k.viewed, M.toggle_viewed, "toggle viewed")
  map(k.order, M.toggle_order, "file order / guide order")
  map(k.toggle, M.enter, "toggle fold")
  map(k.open_file, function() M.jump() end, "open the real file")
  map(k.overview, function()
    if M.state.split then M.toggle_layout() end
    require("purr.overview").show(M.state)
  end, "overview")
  map(k.layout, function() M.toggle_layout() end, "unified / side by side")
  map("za", function()
    vim.cmd("silent! normal! za")
    M.sync_folds()
  end, "fold / unfold")
  map(k.refresh, function() require("purr").command({ "refresh" }) end, "refresh")
  map(k.help, M.help, "help")
  map(k.close, M.close, "close")
  for _, key in ipairs(config().code_keys) do
    map(key, function() M.jump(key) end, key .. " on the real code")
  end
end

-- Open -------------------------------------------------------------------------------------

--- The centre window of the review tab (diff or overview).
function M.center_win(st)
  if st.win and vim.api.nvim_win_is_valid(st.win) and vim.api.nvim_win_get_tabpage(st.win) == st.tab then
    return st.win
  end
  local tree = st.tree and st.tree.buf
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(st.tab)) do
    if vim.api.nvim_win_get_buf(w) ~= tree and vim.api.nvim_win_get_config(w).relative == "" then
      st.win = w
      return w
    end
  end
end

local function new_buf(key)
  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, buf, "purr: " .. key)
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable = "hide", false
  vim.bo[buf].filetype = "purr-diff"
  map_keys(buf)
  vim.api.nvim_create_autocmd("BufWinEnter", { buffer = buf, callback = function() set_win_opts(0) end })
  vim.api.nvim_create_autocmd("CursorMoved", { buffer = buf, callback = function()
    if M.state then require("purr.tree").follow(M.state) end
  end })
  -- side by side: the focused side is the active one
  vim.api.nvim_create_autocmd("WinEnter", { buffer = buf, callback = function()
    local st = M.state
    for side, v in pairs(st and st.split or {}) do
      if v.buf == buf and v.win == vim.api.nvim_get_current_win() then
        st.active, st.buf, st.win, st.model = side, v.buf, v.win, v.model
      end
    end
  end })
  return buf
end

--- `s`: unified <-> side by side (base left, head right, scroll- and
--- cursor-bound windows); the cursor stays on the same diff line.
function M.toggle_layout()
  local st = M.state
  M.show_diff()
  local w = M.center_win(st)
  local keep = fold_state(st.model)
  local pos = model.position(st.model, vim.api.nvim_win_get_cursor(w)[1])
  if st.split then
    unsplit(st)
  else
    local head = { buf = st.buf, win = w }
    vim.cmd("leftabove vsplit")
    local base = { buf = new_buf(st.session.target.key .. " (base)"), win = vim.api.nvim_get_current_win() }
    vim.api.nvim_win_set_buf(base.win, base.buf)
    st.split = { base = base, head = head }
    st.active = pos and pos.side == "base" and "base" or "head"
    for _, x in ipairs({ base, head }) do set_win_opts(x.win) end
  end
  render(st, st.win, keep)
  local l = pos and model.find(st.model, pos.path, pos.side, pos.line) or 1
  vim.api.nvim_set_current_win(st.win)
  pcall(vim.api.nvim_win_set_cursor, st.win, { l, 0 })
  vim.cmd("silent! normal! zv")
  M.sync_folds()
  if st.split then
    -- same view on both sides before binding them (scrollbind keeps any offset)
    local view = vim.fn.winsaveview()
    for _, v in pairs(st.split) do
      vim.api.nvim_win_call(v.win, function() vim.fn.winrestview(view) end)
      vim.wo[v.win].scrollbind, vim.wo[v.win].cursorbind = true, true
    end
  end
  require("purr.tree").follow(st)
end

--- Show `session` (init.prepare) in the review tab, reusing it if open; `at`
--- = { path, side, line } puts the cursor there (`:Purr diff` from a real file).
--- Returns the state.
function M.open(session, at)
  M.set_highlights()
  local st, keep, pos, overview = M.state, nil, nil, nil
  if st and vim.api.nvim_tabpage_is_valid(st.tab) and vim.api.nvim_buf_is_valid(st.buf)
    and st.session.target.key == session.target.key then
    vim.api.nvim_set_current_tabpage(st.tab)
    overview = require("purr.overview").shown(st)
    M.show_diff()
    local w = M.center_win(st)
    keep = fold_state(st.model)
    pos = model.position(st.model, vim.api.nvim_win_get_cursor(w)[1])
  else
    if st then M.close() end
    vim.cmd("tabnew")
    local empty = vim.api.nvim_get_current_buf()
    st = { tab = vim.api.nvim_get_current_tabpage(), buf = new_buf(session.target.key),
      win = vim.api.nvim_get_current_win() }
    vim.api.nvim_win_set_buf(0, st.buf)
    overview = session.target.kind == "pr"
    if vim.api.nvim_buf_get_name(empty) == "" and not vim.bo[empty].modified then
      pcall(vim.api.nvim_buf_delete, empty, {})
    end
  end
  M.state = st
  local t, top = session.target, session.top
  st.session = session
  st.review = store.read_review(top, t.key) or { viewed = {}, comments = {}, dismissed = {} }
  st.generated = git.generated(top, vim.tbl_map(function(f) return f.path end, session.files))
  st.from_disk = not t.head or git.rev_parse(top, "HEAD") == (t.headOid or git.rev_parse(top, t.head))
  local win = vim.api.nvim_get_current_win()
  set_win_opts(win)
  render(st, win, keep)
  pos = at or pos
  local l = pos and model.find(st.model, pos.path, pos.side, pos.line) or (#st.model.files > 0 and 1)
  if l then pcall(vim.api.nvim_win_set_cursor, win, { l, 0 }) end
  require("purr.tree").open(st, win)
  if overview and not at then require("purr.overview").show(st) end
  return st
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("purr.diff.hl", {}),
  callback = function() M.set_highlights() end,
})

return M
