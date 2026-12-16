-- The review view: the diff drawn over any buffer of a changed file, the file
-- keys, and next / previous / viewed in review order. Two layouts: inline
-- (added lines tinted, removed lines as virtual lines) and side by side (the
-- base version in a window on the left, both in diff mode). The pure part is
-- in overlay/marks.lua, side by side in overlay/split.lua, ]] / [[ and viewed
-- in overlay/nav.lua, the file keys in overlay/keys.lua; this module holds
-- the state, draws the boxes and re-exports the others' functions.
local git = require("purr.git")
local model = require("purr.model")
local pure = require("purr.overlay.marks")
local split = require("purr.overlay.split")
local nav = require("purr.overlay.nav")
local keys = require("purr.overlay.keys")

local M = {}

M.ns = vim.api.nvim_create_namespace("purr.overlay")
M.pad_ns = vim.api.nvim_create_namespace("purr.overlay.pad")
M.section_ns = nav.section_ns

M.layouts = { "inline", "side_by_side" }

--- { session, on, layout, current = file index, code_win, split = { head, base, whl } }
--- while a session is active; `split` while the side-by-side windows are open.
M.state = nil

for _, k in ipairs({ "marks", "changes", "change_lines", "change_marks", "map_line", "base_to_head", "hunk_line" }) do
  M[k] = pure[k]
end
M.sync_split, M.pad = split.sync_split, split.pad
for _, k in ipairs({ "open_section", "open_step", "current_step", "current", "step_hunk", "viewed" }) do
  M[k] = nav[k]
end
for _, k in ipairs({ "key_actions", "key_desc", "help_lines", "help", "map_keys" }) do
  M[k] = keys[k]
end

local function purr() return require("purr") end
local function cm() return require("purr.comments") end
local function notify(msg, level) purr().notify(msg, level) end

--- `purr 3/9 · path · M +42 −7 · ✓` (`s.files` is in review order: init.prepare sorts it by guide.order).
function M.echo_line(s, i)
  local f, pos = s.files[i], i
  local e = s.model and s.model.files[i]
  local mark = e and (e.viewed == "viewed" and " · ✓" or e.viewed == "changed" and " · changed since viewed") or ""
  return ("purr %d/%d · %s · %s +%d −%d%s"):format(pos, #s.files, f.path, model.letter(f), f.added, f.removed, mark)
end

--- Echo file `i`'s line (kept in M.last_echo for tests; silent without a UI).
function M.echo(i)
  M.last_echo = M.echo_line(M.state.session, i)
  if #vim.api.nvim_list_uis() > 0 then vim.api.nvim_echo({ { M.last_echo } }, false, {}) end
  require("purr.panel").follow()
end

-- Buffers ------------------------------------------------------------------------------

--- The changed file shown in `buf`: file index, side ("head"|"base"), or nil.
function M.file_of(buf)
  local st = M.state
  if not (st and vim.api.nvim_buf_is_valid(buf)) then return nil end
  local s = st.session
  local path, side = vim.b[buf].purr_file, vim.b[buf].purr_side
  if not path then
    if vim.bo[buf].buftype ~= "" or not s.from_disk then return nil end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then return nil end
    local p = vim.fn.resolve(vim.fs.normalize(name))
    if p:sub(1, #s.top + 1) ~= s.top .. "/" then return nil end
    path, side = p:sub(#s.top + 2), "head"
  end
  for i, f in ipairs(s.files) do
    if side == "head" and f.status ~= "deleted" and f.path == path then return i, side end
    if side == "base" and f.status ~= "added" and (f.old_path == path or f.path == path) then return i, side end
  end
end

--- How each kind of box is told to comments.is_collapsed (a comment: nil).
local collapse_kind = { finding = true, github = "g" }

--- Extend each of the virtual lines `virt` to the full screen width with
--- its last chunk's highlight, so a box's background runs to the window's
--- edge like the line tints around it (the text stays wrapped narrower).
function M.full(virt)
  local width = math.max(vim.o.columns, 80)
  for _, line in ipairs(virt) do
    local w = 0
    for _, ch in ipairs(line) do w = w + vim.fn.strdisplaywidth(ch[1]) end
    local last = line[#line]
    if last and w < width then table.insert(line, { (" "):rep(width - w), last[2] }) end
  end
  return virt
end

--- The box of `x`, one of place_comments' { kind, item }.
local function box(x, width)
  local s, c = M.state.session, x.item
  if x.kind == "github" then return M.full(cm().github_box(c, width, cm().is_collapsed(s, c, "g"))) end
  if x.kind == "finding" then
    return M.full(cm().finding_box(c, width, cm().finding_state(s.review, c), cm().is_collapsed(s, c, true)))
  end
  return M.full(cm().box(c, width, cm().is_collapsed(s, c)))
end

--- What the overlay draws on a buffer of file `f`'s `side`: M.marks inline;
--- side by side only the boxes (diff mode draws the changes).
local function file_marks(f, side, line_count)
  if split.split_file(f) then return { tint = {}, blocks = {} } end
  return M.marks(f, side, line_count)
end

--- Comments, findings and GitHub threads of file `f` (head path) on `side`
--- of a buffer, each as { kind = "comment"|"finding"|"github", item }:
--- { [row] = { below = {x…}, above = {x…} } } plus, inline, the base ones
--- placed in the removed blocks (`block.comments`). Side by side each side
--- shows its own, file comments on the head side.
local function place_comments(st, f, side, marks, line_count)
  local two = split.split_file(f)
  local rows, last = {}, math.max(line_count - 1, 0)
  local function at(row, where, c)
    row = math.max(0, math.min(row, last))
    rows[row] = rows[row] or { below = {}, above = {} }
    table.insert(rows[row][where], c)
  end
  local items = {}
  for _, x in ipairs(st.session.review.comments) do table.insert(items, { kind = "comment", item = x }) end
  for _, x in ipairs(st.session.guide and st.session.guide.findings or {}) do
    table.insert(items, { kind = "finding", item = x })
  end
  -- GitHub threads on lines of this head; an outdated one is only listed (panel, overview)
  for _, x in ipairs(st.session.github and st.session.github.threads or {}) do
    if not x.outdated then
      table.insert(items, { kind = "github", item = x })
    end
  end
  for _, x in ipairs(items) do
    local c = x.item
    if c.file == f.path or (x.kind ~= "comment" and c.file == f.old_path and side == "base") then
      local n = c.endLine or c.line
      if c.fileLevel then
        if not (two and side == "base") then at(0, "above", x) end
      elseif (c.side or "head") == side then
        at(n - 1, "below", x)
      elseif c.side == "base" and side == "head" and not two then
        local placed = false
        for _, b in ipairs(marks.blocks) do
          if n >= b.first and n <= b.last then
            b.comments = b.comments or {}
            table.insert(b.comments, x)
            placed = true
          end
        end
        if not placed then at(M.base_to_head(f, n) - 1, "below", x) end
      end
    end
  end
  return rows
end

--- The width of the boxes in `buf`'s window (overlay/nav draws the section box with it).
function M.box_width(buf)
  local w = vim.fn.bufwinid(buf)
  local cols = w > 0 and vim.api.nvim_win_get_width(w) or 80
  return math.max(24, math.min(76, cols - 8))
end

--- Draw (or clear, when the overlay is off) buffer `buf`'s overlay, and set
--- its file keys. No-op for buffers of unchanged files.
function M.mark(buf)
  local i, side = M.file_of(buf)
  if not i then return end
  local st = M.state
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  M.map_keys(buf)
  vim.b[buf].purr_rows = nil
  local f = st.session.files[i]
  local n = vim.api.nvim_buf_line_count(buf)
  local function set(row, opts) pcall(vim.api.nvim_buf_set_extmark, buf, M.ns, row, 0, opts) end
  if not st.on then
    -- the diff hidden: only where lines changed
    local ch = M.change_marks(f, side, n)
    for row, group in pairs(ch.tint) do
      if row <= n - 1 then set(row, { line_hl_group = group, number_hl_group = group .. "Nr", priority = 10 }) end
    end
    for row in pairs(ch.deleted) do set(row, { sign_text = "▁", sign_hl_group = "PurrDeletedSign", priority = 10 }) end
    return M.pad()
  end
  local marks = file_marks(f, side, n)
  local rows = place_comments(st, f, side, marks, n)
  for row, group in pairs(marks.tint) do
    if row <= n - 1 then set(row, { line_hl_group = group, number_hl_group = group .. "Nr", priority = 10 }) end
  end
  local width, ts = math.max(vim.o.columns, 80), vim.bo[buf].tabstop
  local bw = M.box_width(buf)
  -- the guide's summary of the file above its first line
  local entry = st.session.guide and require("purr.guide").entry(st.session.guide, f)
  if entry and (entry.summary or entry.check) and side == (f.status == "deleted" and "base" or "head") then
    set(0, { virt_lines = cm().summary_lines(entry, bw), virt_lines_above = true })
  end
  local boxed = {}
  for _, b in ipairs(marks.blocks) do
    local virt = {}
    for k, text in ipairs(b.lines) do
      text = text:gsub("\t", (" "):rep(ts))
      table.insert(virt, { { text .. (" "):rep(math.max(0, width - vim.fn.strdisplaywidth(text))), "PurrRemoved" } })
      for _, x in ipairs(b.comments or {}) do
        if (x.item.endLine or x.item.line) == b.first + k - 1 then vim.list_extend(virt, box(x, bw)) end
      end
    end
    if b.comments then boxed[b.row] = true end
    set(b.row, { virt_lines = virt, virt_lines_above = b.above })
  end
  for row, r in pairs(rows) do
    for _, where in ipairs({ "above", "below" }) do
      if #r[where] > 0 then
        local virt = {}
        for _, x in ipairs(r[where]) do vim.list_extend(virt, box(x, bw)) end
        set(row, { virt_lines = virt, virt_lines_above = where == "above" })
        boxed[row] = true
      end
    end
  end
  local list = vim.tbl_keys(boxed)
  table.sort(list)
  vim.b[buf].purr_rows = list
  pcall(function() require("purr.ask").mark(buf, f.path, side) end) -- chat sign
  M.pad()
end

--- The boxes ({ kind, item }) that sit at buffer line `l` (1-based)
--- of `buf`: { above = {…}, below = {…} }, each in drawing order (a removed
--- block's boxes go with the block).
local function boxes_at(buf, l)
  local out = { above = {}, below = {} }
  local i, side = M.file_of(buf)
  if not (i and M.state.on) then return out end
  local st = M.state
  local f = st.session.files[i]
  local n = vim.api.nvim_buf_line_count(buf)
  local marks = file_marks(f, side, n)
  local rows = place_comments(st, f, side, marks, n)
  for _, b in ipairs(marks.blocks) do
    if b.row == l - 1 then vim.list_extend(out[b.above and "above" or "below"], b.comments or {}) end
  end
  local r = rows[l - 1]
  if r then vim.list_extend(out.above, r.above); vim.list_extend(out.below, r.below) end
  return out
end

--- The comments whose box sits at buffer line `l` (1-based) of `buf`.
function M.comments_at(buf, l)
  local b = boxes_at(buf, l)
  return vim.tbl_map(function(x) return x.item end, vim.list_extend(b.above, b.below))
end

--- Re-mark every loaded buffer of a changed file (and the section box).
function M.refresh()
  if not M.state then return end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then M.mark(b) end
  end
  local h = M.state.header
  if h and vim.api.nvim_buf_is_valid(h.buf) then nav.section_header(M.state.session, h.p, h.buf) end
end

--- :Purr overlay: the overlay on / off for all buffers (the file keys stay);
--- off also closes the side-by-side base window.
function M.toggle()
  local st = M.state
  if not st then return end
  st.on = not st.on
  M.refresh()
  M.sync_split(M.code_win())
  notify("overlay " .. (st.on and "on" or "off"))
end

--- :Purr layout: inline <-> side by side (or `layout`, one of M.layouts).
function M.set_layout(layout)
  local st = M.state
  if not st then return end
  if layout and not vim.tbl_contains(M.layouts, layout) then
    return notify("layouts: " .. table.concat(M.layouts, ", "), vim.log.levels.WARN)
  end
  st.layout = layout or (st.layout == "inline" and "side_by_side" or "inline")
  local w = M.code_win()
  M.refresh()
  M.sync_split(w)
  notify("layout " .. st.layout:gsub("_", " "))
end

-- Windows ------------------------------------------------------------------------------

local function eligible(w)
  if not (w and vim.api.nvim_win_is_valid(w)) then return false end
  if vim.api.nvim_win_get_config(w).relative ~= "" then return false end
  if require("purr.panel").is_panel(w) or vim.w[w].purr_base then return false end
  local b = vim.api.nvim_win_get_buf(w)
  return vim.bo[b].buftype == "" or vim.b[b].purr_file ~= nil
end

--- A window showing a start screen (LazyVim's snacks dashboard, alpha,
--- mini.starter, dashboard-nvim): the code can replace it.
local function start_screen(w)
  if vim.api.nvim_win_get_config(w).relative ~= "" or require("purr.panel").is_panel(w) then return false end
  if vim.wo[w].winfixbuf then return false end
  local ft = vim.bo[vim.api.nvim_win_get_buf(w)].filetype
  return ft == "alpha" or ft:match("dashboard") ~= nil or ft:match("starter") ~= nil
end

--- The code window: the current one if it shows code, else the last one that
--- did, else the widest other window, else a start screen (never the panel or
--- an explorer); a new split only when there is none.
function M.code_win()
  local st = M.state
  require("purr.overview").leave() -- the code is in the review's tab
  local cur = vim.api.nvim_get_current_win()
  if eligible(cur) then st.code_win = cur; return cur end
  if st.code_win and eligible(st.code_win) and vim.api.nvim_win_get_tabpage(st.code_win) == vim.api.nvim_get_current_tabpage() then
    return st.code_win
  end
  local best, bw
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if eligible(w) and (not bw or vim.api.nvim_win_get_width(w) > bw) then best, bw = w, vim.api.nvim_win_get_width(w) end
  end
  if not best then
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if not best and start_screen(w) then best = w end
    end
  end
  if not best then
    local panel = require("purr.panel").win()
    best = vim.api.nvim_open_win(0, false, panel and { split = "left", win = panel } or { split = "left", win = cur })
  end
  st.code_win = best
  return best
end

--- A read-only scratch buffer with `path` at `rev` (`git show`) for session
--- `s`; `side` ("head"|"base") tells the overlay which side of the diff it shows.
function M.show_buf(s, rev, path, side)
  local name = ("purr://%s/%s"):format(rev:sub(1, 12), path)
  local b = vim.fn.bufnr("^" .. vim.fn.escape(name, "^$.*~[]\\/") .. "$")
  if b > 0 and vim.api.nvim_buf_is_loaded(b) then return b end
  local lines = git.show(s.top, rev, path) or {}
  b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(b, name)
  vim.b[b].purr_file, vim.b[b].purr_side = path, side
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable, vim.bo[b].readonly, vim.bo[b].bufhidden = false, true, "hide"
  local ft = vim.filetype.match({ filename = path, contents = lines })
  if ft then vim.bo[b].filetype = ft end
  return b
end

--- A read-only `git show` buffer for file `f` on `side`.
function M.file_buf(s, f, side)
  local rev = side == "base" and s.target.base or (s.target.headOid or s.target.head)
  local path = side == "base" and f.old_path or f.path
  return M.show_buf(s, rev, path, side)
end

-- Side by side ---------------------------------------------------------------------------
--- Open file `i` (index into session.files) in the code window, cursor on
--- its first hunk; `line` overrides. Echoes the position unless `quiet`.
function M.open_file(i, line, quiet)
  local st = M.state
  local s = st.session
  local f = s.files[i]
  if not f then return end
  local w = M.code_win()
  vim.api.nvim_set_current_win(w)
  vim.cmd("normal! m'")
  if f.status == "deleted" then
    vim.api.nvim_win_set_buf(w, M.file_buf(s, f, "base"))
  elseif s.from_disk then
    vim.cmd("hide edit " .. vim.fn.fnameescape(s.top .. "/" .. f.path))
  else
    vim.api.nvim_win_set_buf(w, M.file_buf(s, f, "head"))
  end
  M.mark(vim.api.nvim_get_current_buf())
  local l = line or M.hunk_line(f, 1)
  pcall(vim.api.nvim_win_set_cursor, w, { math.max(1, math.min(l, vim.api.nvim_buf_line_count(0))), 0 })
  st.current = i
  require("purr.panel").follow()
  if not quiet then M.echo(i) end
end

-- Comments -----------------------------------------------------------------------------

local function ost() return { session = M.state.session, review = M.state.session.review } end

--- :[range]Purr comment[!] in a real buffer (head side; base side on a removed
--- file, or chosen when a removed block sits at the line).
function M.comment(l1, l2, file_level)
  local buf = vim.api.nvim_get_current_buf()
  local i, side = M.file_of(buf)
  if not i then return notify("not a file of this review", vim.log.levels.WARN) end
  local f = M.state.session.files[i]
  if file_level then return cm().write(ost(), { anchor = { file = f.path, fileLevel = true } }) end
  l1 = l1 or vim.api.nvim_win_get_cursor(0)[1]
  l2 = l2 or l1
  if l2 < l1 then l1, l2 = l2, l1 end
  vim.api.nvim_win_set_cursor(0, { l2, 0 })
  local head = { file = f.path, line = l1, endLine = l2 ~= l1 and l2 or nil, side = side }
  if side == "base" then return cm().write(ost(), { anchor = head }) end
  local block
  for _, b in ipairs(file_marks(f, "head", vim.api.nvim_buf_line_count(buf)).blocks) do
    if (b.above and b.row >= l1 - 1 and b.row <= l2 - 1) or (not b.above and b.row == l2 - 1) then block = b end
  end
  if not block then return cm().write(ost(), { anchor = head }) end
  local base = { file = f.path, line = block.first, endLine = block.last ~= block.first and block.last or nil, side = "base" }
  local choices = {
    ("line %s (head)"):format(head.endLine and (l1 .. "-" .. l2) or l1),
    ("removed %s (base)"):format(base.endLine and (base.line .. "-" .. base.endLine) or base.line),
  }
  vim.ui.select(choices, { prompt = "Comment on" }, function(_, k)
    if k then cm().write(ost(), { anchor = k == 1 and head or base }) end
  end)
end

--- <CR> in a real buffer: the float for the boxes at the line, else <CR>.
function M.enter()
  local b = boxes_at(vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1])
  local list = vim.list_extend(b.above, b.below)
  if #list == 0 then return false end
  local by = { comment = {}, finding = {}, github = {} }
  for _, x in ipairs(list) do table.insert(by[x.kind], x.item) end
  cm().float(ost(), by.comment, by.finding, by.github)
  return true
end

--- The box nearest line `l` of `buf`: the first one under the line, else
--- the one right above it (the section box, a file comment, a removed
--- block's), else the last one under the line before. { item, kind } or nil;
--- `kind` as comments.is_collapsed takes it.
function M.box_near(buf, l)
  local function pick(x) return x and { item = x.item, kind = collapse_kind[x.kind] } end
  local here = boxes_at(buf, l)
  if here.below[1] then return pick(here.below[1]) end
  local sec = nav.section_at(buf, l)
  if sec then return { item = sec, kind = "s" } end
  if #here.above > 0 then return pick(here.above[#here.above]) end
  if l > 1 then
    local before = boxes_at(buf, l - 1).below
    return pick(before[#before])
  end
end

--- Collapse key: collapse or expand the box nearest the cursor (M.box_near);
--- `all`: every box.
function M.collapse(all)
  local s = M.state.session
  if all then return cm().collapse(s, {}, {}, true) end
  local x = M.box_near(vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1])
  if not x then return notify("no comment, finding or section box here") end
  cm().collapse(s, x.kind == nil and { x.item } or {}, x.kind == true and { x.item } or {}, false,
    x.kind == "s" and { x.item } or {}, x.kind == "g" and { x.item } or {})
end

--- ]n / [n in a real buffer.
function M.step_comment(dir)
  local rows = vim.b.purr_rows or {}
  local list = vim.tbl_map(function(r) return r + 1 end, rows)
  local l = model.step(list, vim.api.nvim_win_get_cursor(0)[1], dir)
  if l then vim.api.nvim_win_set_cursor(0, { l, 0 }) end
end

-- Session --------------------------------------------------------------------------------

--- Start the overlay for session `s`: autocmds on every buffer, mark the loaded ones.
function M.start(s)
  require("purr.hl").setup()
  local layout = purr().config.layout
  if not vim.tbl_contains(M.layouts, layout) then
    notify(("layout %q: use %s"):format(tostring(layout), table.concat(M.layouts, " or ")), vim.log.levels.WARN)
    layout = "inline"
  end
  M.state = { session = s, on = true, layout = layout }
  local group = vim.api.nvim_create_augroup("purr.overlay", {})
  vim.api.nvim_create_autocmd({ "BufWinEnter", "BufReadPost" }, { group = group, callback = function(ev)
    if not M.state then return end
    M.mark(ev.buf)
    local w = vim.api.nvim_get_current_win()
    if ev.event == "BufWinEnter" and vim.api.nvim_win_get_buf(w) == ev.buf and eligible(w) then M.sync_split(w) end
  end })
  -- a filetype plugin maps its own ]] / [[ over the file keys: put them back,
  -- scheduled so that it runs after every FileType handler (lazy-loaded ones too)
  vim.api.nvim_create_autocmd("FileType", { group = group, callback = function(ev)
    vim.schedule(function()
      if M.state and vim.api.nvim_buf_is_valid(ev.buf) and vim.b[ev.buf].purr_keys and M.file_of(ev.buf) then
        M.map_keys(ev.buf)
      end
    end)
  end })
  -- a side's window closed by hand: back to one window
  vim.api.nvim_create_autocmd("WinClosed", { group = group, callback = function(ev)
    local sp = M.state and M.state.split
    local w = tonumber(ev.match)
    if sp and (w == sp.base or w == sp.head) then vim.schedule(split.unsplit) end
  end })
  vim.api.nvim_create_autocmd("BufEnter", { group = group, callback = function(ev)
    if not M.state then return end
    local i = M.file_of(ev.buf)
    if i then
      M.state.current = i
      if eligible(vim.api.nvim_get_current_win()) then M.state.code_win = vim.api.nvim_get_current_win() end
      require("purr.panel").follow()
    end
  end })
  M.refresh()
end

--- End the overlay: extmarks and file keys gone from every buffer.
function M.stop()
  if not M.state then return end
  pcall(vim.api.nvim_del_augroup_by_name, "purr.overlay")
  split.unsplit()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then
      vim.api.nvim_buf_clear_namespace(b, M.ns, 0, -1)
      vim.api.nvim_buf_clear_namespace(b, M.section_ns, 0, -1)
      keys.unmap_keys(b)
    end
  end
  M.state = nil
end

return M
