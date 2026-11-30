-- Real files: the diff drawn over any buffer of a changed file (added lines tinted, removed lines
-- as virtual lines, comment boxes), the file keys, and next / previous /
-- viewed in review order. `marks` and `order` are pure.
local git = require("purr.git")
local model = require("purr.model")

local M = {}

M.ns = vim.api.nvim_create_namespace("purr.overlay")

--- { session, on, current = file index, code_win } while a session is active.
M.state = nil

local function purr() return require("purr") end
local function cm() return require("purr.comments") end
local function notify(msg, level) purr().notify(msg, level) end

-- Pure -------------------------------------------------------------------------------

--- Review order: indices into `s.files`, which init.prepare already sorts
--- by guide.order (file order without a guide). With guide sections,
--- next / prev walk guide.steps(s.sections) instead (M.step).
function M.order(s)
  local out = {}
  for i in ipairs(s.files) do table.insert(out, i) end
  return out
end

--- The overlay of parsed file `f` on a buffer of its `side` ("head" or
--- "base") with `line_count` lines. Returns { tint = { [row] = group },
--- blocks = { { row, above, first, last, lines } } } with 0-based rows;
--- a block is a run of removed lines (base numbers first..last, texts
--- `lines`) shown as virtual lines on the head side: above its replacement,
--- or below the line before a pure deletion (above row 0 at the top).
function M.marks(f, side, line_count)
  local out = { tint = {}, blocks = {} }
  local last = math.max(line_count - 1, 0)
  for _, h in ipairs(f.hunks) do
    -- a hunk with no head lines starts after its head line
    local old, new = h.base.start, h.head.count == 0 and h.head.start + 1 or h.head.start
    local block
    local function flush()
      if not block then return end
      if side == "head" then
        -- `new` is the head line after the block
        local row, above = new - 1, true
        if new - 1 > last then row, above = new - 2, false end
        if row < 0 then row, above = 0, true end
        if row > last then row, above = last, false end
        block.row, block.above = row, above
        table.insert(out.blocks, block)
      end
      block = nil
    end
    for _, line in ipairs(h.lines) do
      local c = line:sub(1, 1)
      if c == "-" then
        if side == "base" then out.tint[old - 1] = "PurrRemoved" end
        block = block or { first = old, lines = {} }
        block.last = old
        table.insert(block.lines, line:sub(2))
        old = old + 1
      elseif c == "+" then
        flush()
        if side == "head" then out.tint[new - 1] = "PurrAdded" end
        new = new + 1
      elseif c ~= "\\" then
        flush()
        old, new = old + 1, new + 1
      end
    end
    flush()
  end
  return out
end

--- Head line for base line `n` of `f` (through the hunks' offsets).
function M.base_to_head(f, n)
  local offset = 0
  for _, h in ipairs(f.hunks) do
    if n < h.base.start then break end
    local old, new = h.base.start, h.head.start
    for _, line in ipairs(h.lines) do
      local c = line:sub(1, 1)
      if c == " " then
        if old == n then return new end
        old, new = old + 1, new + 1
      elseif c == "-" then
        if old == n then return math.max(new - 1, 1) end
        old = old + 1
      elseif c == "+" then
        new = new + 1
      end
    end
    offset = (h.head.start + h.head.count) - (h.base.start + h.base.count)
  end
  return n + offset
end

--- `purr 3/9 · path · M +42 −7 · ✓`
function M.echo_line(s, i)
  local f, pos = s.files[i], 0
  for k, j in ipairs(M.order(s)) do if j == i then pos = k end end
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

--- Open the first step of section `k` (of file `file` when given): the
--- panel's files and overview <CR> on a section.
function M.open_section(k, file)
  for j, p in ipairs(require("purr.guide").steps(M.state.session.sections)) do
    if p.section == k and (not file or p.file == file) then return M.open_step(j) end
  end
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

--- The guide's findings are boxed like comments; this tells them apart.
local is_finding = setmetatable({}, { __mode = "k" })

--- A box's virtual lines for comment or finding `c`.
local function box(c, width)
  local s = M.state.session
  if is_finding[c] then
    return cm().finding_box(c, width, cm().finding_state(s.review, c), cm().is_collapsed(s, c, true))
  end
  return cm().box(c, width, cm().is_collapsed(s, c))
end

--- Comments and findings of file `f` (head path) on `side` of a buffer:
--- { [row] = { below = {c…}, above = {c…} } } plus the base ones placed in
--- the removed blocks (`block.comments`).
local function place_comments(st, f, side, marks, line_count)
  local rows, last = {}, math.max(line_count - 1, 0)
  local function at(row, where, c)
    row = math.max(0, math.min(row, last))
    rows[row] = rows[row] or { below = {}, above = {} }
    table.insert(rows[row][where], c)
  end
  local items = vim.list_extend({}, st.session.review.comments)
  for _, x in ipairs(st.session.guide and st.session.guide.findings or {}) do
    is_finding[x] = true
    table.insert(items, x)
  end
  for _, c in ipairs(items) do
    if c.file == f.path or (is_finding[c] and c.file == f.old_path and side == "base") then
      local n = c.endLine or c.line
      if c.fileLevel then
        at(0, "above", c)
      elseif (c.side or "head") == side then
        at(n - 1, "below", c)
      elseif c.side == "base" and side == "head" then
        local placed = false
        for _, b in ipairs(marks.blocks) do
          if n >= b.first and n <= b.last then
            b.comments = b.comments or {}
            table.insert(b.comments, c)
            placed = true
          end
        end
        if not placed then at(M.base_to_head(f, n) - 1, "below", c) end
      end
    end
  end
  return rows
end

local function box_width(buf)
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
  if not st.on then return end
  cm().set_hl()
  local f = st.session.files[i]
  local n = vim.api.nvim_buf_line_count(buf)
  local marks = M.marks(f, side, n)
  local rows = place_comments(st, f, side, marks, n)
  local function set(row, opts) pcall(vim.api.nvim_buf_set_extmark, buf, M.ns, row, 0, opts) end
  for row, group in pairs(marks.tint) do
    if row <= n - 1 then set(row, { line_hl_group = group, priority = 10 }) end
  end
  local width, ts = math.max(vim.o.columns, 80), vim.bo[buf].tabstop
  local bw = box_width(buf)
  local boxed = {}
  for _, b in ipairs(marks.blocks) do
    local virt = {}
    for k, text in ipairs(b.lines) do
      text = text:gsub("\t", (" "):rep(ts))
      table.insert(virt, { { text .. (" "):rep(math.max(0, width - vim.fn.strdisplaywidth(text))), "PurrRemoved" } })
      for _, c in ipairs(b.comments or {}) do
        if (c.endLine or c.line) == b.first + k - 1 then vim.list_extend(virt, box(c, bw)) end
      end
    end
    if b.comments then boxed[b.row] = true end
    set(b.row, { virt_lines = virt, virt_lines_above = b.above })
  end
  for row, r in pairs(rows) do
    for _, where in ipairs({ "above", "below" }) do
      if #r[where] > 0 then
        local virt = {}
        for _, c in ipairs(r[where]) do vim.list_extend(virt, box(c, bw)) end
        set(row, { virt_lines = virt, virt_lines_above = where == "above" })
        boxed[row] = true
      end
    end
  end
  local list = vim.tbl_keys(boxed)
  table.sort(list)
  vim.b[buf].purr_rows = list
  pcall(function() require("purr.ask").mark(buf, f.path, side) end) -- chat sign
end

--- The comments whose box sits at buffer line `l` (1-based) of `buf`.
function M.comments_at(buf, l)
  local i, side = M.file_of(buf)
  if not i then return {} end
  local st = M.state
  local f = st.session.files[i]
  local n = vim.api.nvim_buf_line_count(buf)
  local marks = M.marks(f, side, n)
  local rows = place_comments(st, f, side, marks, n)
  local out = {}
  local r = rows[l - 1]
  if r then vim.list_extend(out, r.above); vim.list_extend(out, r.below) end
  for _, b in ipairs(marks.blocks) do
    if b.row == l - 1 then vim.list_extend(out, b.comments or {}) end
  end
  return out
end

local section_header -- below, with the guide sections

--- Re-mark every loaded buffer of a changed file (and the section box).
function M.refresh()
  if not M.state then return end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then M.mark(b) end
  end
  local h = M.state.header
  if h and vim.api.nvim_buf_is_valid(h.buf) then section_header(M.state.session, h.p, h.buf) end
end

--- :Purr overlay: the overlay on / off for all buffers (the file keys stay).
function M.toggle()
  local st = M.state
  if not st then return end
  st.on = not st.on
  M.refresh()
  notify("overlay " .. (st.on and "on" or "off"))
end

-- Windows ------------------------------------------------------------------------------

local function eligible(w)
  if not (w and vim.api.nvim_win_is_valid(w)) then return false end
  if vim.api.nvim_win_get_config(w).relative ~= "" then return false end
  if require("purr.panel").is_panel(w) then return false end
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

--- A read-only `git show` buffer for file `f` on `side`.
local function show_buf(s, f, side)
  local rev = side == "base" and s.target.base or (s.target.headOid or s.target.head)
  local path = side == "base" and f.old_path or f.path
  return require("purr.diffview").show_buf({ session = s }, rev, path, side)
end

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
    vim.api.nvim_win_set_buf(w, show_buf(s, f, "base"))
  elseif s.from_disk then
    vim.cmd("hide edit " .. vim.fn.fnameescape(s.top .. "/" .. f.path))
  else
    vim.api.nvim_win_set_buf(w, show_buf(s, f, "head"))
  end
  M.mark(vim.api.nvim_get_current_buf())
  local h = f.hunks[1]
  local l = line or (h and (f.status == "deleted" and h.base.start or math.max(h.head.start, 1))) or 1
  -- the first changed line of the hunk, past its context
  if not line and h and f.status ~= "deleted" then
    local new = h.head.start
    for _, x in ipairs(h.lines) do
      local c = x:sub(1, 1)
      if c == "+" or c == "-" then l = new; break end
      if c ~= "\\" then new = new + 1 end
    end
  end
  pcall(vim.api.nvim_win_set_cursor, w, { math.max(1, math.min(l, vim.api.nvim_buf_line_count(0))), 0 })
  st.current = i
  require("purr.panel").follow()
  if not quiet then M.echo(i) end
end

-- Guide sections: next / prev / viewed by section hunk -------------------------------

M.section_ns = vim.api.nvim_create_namespace("purr.section")

--- The buffer line a step's hunk starts on: its first changed line (base
--- start on a deleted file).
function M.hunk_line(f, j)
  local h = j and f.hunks[j]
  if not h then return 1 end
  if f.status == "deleted" then return math.max(h.base.start, 1) end
  local new = h.head.start
  for _, x in ipairs(h.lines) do
    local c = x:sub(1, 1)
    if c == "+" or c == "-" then return math.max(new, 1) end
    if c ~= "\\" then new = new + 1 end
  end
  return math.max(h.head.start, 1)
end

--- Show the section box of step `p` (n. title, tier, why, check) as virtual
--- lines above its hunk in buffer `buf`, collapsed when the user folded it;
--- clears the last one. `scroll`: put the box at the top of the window.
function section_header(s, p, buf, scroll)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then vim.api.nvim_buf_clear_namespace(b, M.section_ns, 0, -1) end
  end
  M.state.header = { buf = buf, p = p }
  if not M.state.on then return end
  local sec = s.sections[p.section]
  require("purr.diffview").set_highlights()
  cm().set_hl()
  local row = math.max(M.hunk_line(s.files[p.file], p.hunk) - 1, 0)
  M.state.header.row = row
  local virt = cm().section_box(sec, box_width(buf), cm().is_collapsed(s, sec, "s"))
  pcall(vim.api.nvim_buf_set_extmark, buf, M.section_ns, row, 0, { virt_lines = virt, virt_lines_above = true })
  -- the box at the top of the window, the hunk under it (virtual lines
  -- above line 1 only show with topfill)
  if scroll then vim.fn.winrestview({ topline = row + 1, topfill = 999 }) end
end

--- The guide section whose box sits above line `l` (1-based) of `buf`, or nil.
local function section_at(buf, l)
  local h = M.state and M.state.header
  if h and h.buf == buf and h.row == l - 1 then return M.state.session.sections[h.p.section] end
end

--- Open step `k` of guide.steps(s.sections): its file at the hunk, with the
--- section header above it, and echo `purr §2 4/12 · path · …`.
function M.open_step(k)
  local st = M.state
  local s = st.session
  local steps = require("purr.guide").steps(s.sections)
  local p = steps[k]
  M.open_file(p.file, M.hunk_line(s.files[p.file], p.hunk), true)
  st.step = k
  section_header(s, p, vim.api.nvim_get_current_buf(), true)
  local sec = s.sections[p.section]
  M.last_echo = ("purr §%s %d/%d · %s"):format(sec.n or sec.id, k, #steps, M.echo_line(s, p.file):gsub("^purr %d+/%d+ · ", ""))
  if #vim.api.nvim_list_uis() > 0 then vim.api.nvim_echo({ { M.last_echo } }, false, {}) end
end

--- The current step: the last one opened if the cursor's file is its file,
--- else the first step of the cursor's file. nil when neither.
local function current_step(steps)
  local st = M.state
  local cur = M.current()
  if st.step and steps[st.step] and steps[st.step].file == cur then return st.step end
  for k, p in ipairs(steps) do if p.file == cur then return k end end
end

--- The current step of guide.steps (see current_step), or nil.
function M.current_step()
  local st = M.state
  if not (st and st.session.sections) then return nil end
  local steps = require("purr.guide").steps(st.session.sections)
  local k = current_step(steps)
  return k and steps[k], k
end

local function step_sections(dir)
  local steps = require("purr.guide").steps(M.state.session.sections)
  local k = current_step(steps) or (dir > 0 and 0 or #steps + 1)
  if not steps[k + dir] then return notify(dir > 0 and "last section hunk in review order" or "first section hunk in review order") end
  M.open_step(k + dir)
end

--- :Purr viewed in guide order: toggle the current step's section viewed
--- (rolling up to files); marking it opens the next unviewed section.
local function viewed_section()
  local st = M.state
  local s = st.session
  local steps = require("purr.guide").steps(s.sections)
  local k = current_step(steps)
  if not k then return notify("no file of this review here", vim.log.levels.WARN) end
  local sk = steps[k].section
  local review = require("purr.store").read_review(s.top, s.target.key) or s.review
  local hash = model.section_hash(s.sections[sk], s.files)
  local mark = (review.sections or {})[s.sections[sk].id] ~= hash
  model.mark_section(review, s.sections, s.files, sk, mark)
  local ok, err = require("purr.store").write_review(s.top, s.target.key, review)
  if not ok then notify(err, vim.log.levels.ERROR) end
  purr().review_changed(review)
  if not mark then return M.open_step(k) end
  for d = 1, #steps - 1 do
    local j = (k + d - 1) % #steps + 1
    local sec = s.sections[steps[j].section]
    if review.sections[sec.id] ~= model.section_hash(sec, s.files) then return M.open_step(j) end
  end
  notify("all sections viewed")
end

--- The file the current buffer shows, else the last one opened.
function M.current()
  local i = M.file_of(vim.api.nvim_get_current_buf())
  return i or M.state.current
end

--- :Purr next / prev.
function M.step(dir)
  local st = M.state
  if st.session.sections then return step_sections(dir) end
  local order, cur = M.order(st.session), M.current()
  local pos = 0
  for k, i in ipairs(order) do if i == cur then pos = k end end
  if pos == 0 then pos = dir > 0 and 0 or #order + 1 end
  local nxt = order[pos + dir]
  if not nxt then return notify(dir > 0 and "last file in review order" or "first file in review order") end
  M.open_file(nxt)
end

--- :Purr viewed: toggle the current file viewed; marking it opens the next unviewed one.
function M.viewed()
  local st = M.state
  if st.session.sections then return viewed_section() end
  local i = M.current()
  if not i then return notify("no file of this review here", vim.log.levels.WARN) end
  local mark = purr().set_viewed(i)
  if not mark then return M.echo(i) end
  local order = M.order(st.session)
  local pos = 0
  for k, j in ipairs(order) do if j == i then pos = k end end
  for k = 1, #order - 1 do
    local j = order[(pos + k - 1) % #order + 1]
    if st.session.model.files[j].viewed ~= "viewed" then return M.open_file(j) end
  end
  notify("all files viewed")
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
  for _, b in ipairs(M.marks(f, "head", vim.api.nvim_buf_line_count(buf)).blocks) do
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
  local list = M.comments_at(vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1])
  if #list == 0 then return false end
  local comments = vim.tbl_filter(function(c) return not is_finding[c] end, list)
  local findings = vim.tbl_filter(function(c) return is_finding[c] end, list)
  cm().float(ost(), comments, findings)
  return true
end

--- <leader>rh / <leader>rH in a real buffer: collapse or expand the boxes at
--- the line, or all of them.
function M.collapse(all)
  local buf, l = vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1]
  local list = M.comments_at(buf, l)
  local comments = vim.tbl_filter(function(c) return not is_finding[c] end, list)
  local findings = vim.tbl_filter(function(c) return is_finding[c] end, list)
  cm().collapse(M.state.session, comments, findings, all, { section_at(buf, l) })
end

--- ]n / [n in a real buffer.
function M.step_comment(dir)
  local rows = vim.b.purr_rows or {}
  local list = vim.tbl_map(function(r) return r + 1 end, rows)
  local l = model.step(list, vim.api.nvim_win_get_cursor(0)[1], dir)
  if l then vim.api.nvim_win_set_cursor(0, { l, 0 }) end
end

--- :Purr diff from a real buffer: the diff tab at this file and line.
function M.diff()
  local st = M.state
  local i, side = M.file_of(vim.api.nvim_get_current_buf())
  local pos
  if i then
    local f = st.session.files[i]
    pos = { path = f.path, side = side, line = vim.api.nvim_win_get_cursor(0)[1] }
  end
  require("purr.diffview").open(st.session, pos)
end

-- Keys ----------------------------------------------------------------------------------

M.key_actions = {
  next = function() M.step(1) end,
  prev = function() M.step(-1) end,
  viewed = function() M.viewed() end,
  overlay = function() M.toggle() end,
  comment = function() M.comment() end,
  comment_file = function() M.comment(nil, nil, true) end,
  ask = function() purr().command({ "ask" }) end,
  ask_strong = function() purr().command({ "ask" }, { bang = true }) end,
  overview = function() require("purr.panel").show("overview") end,
  diff = function() M.diff() end,
  panel = function() require("purr.panel").toggle() end,
  collapse = function() M.collapse(false) end,
  collapse_all = function() M.collapse(true) end,
}

--- Set the file keys on `buf` (once).
function M.map_keys(buf)
  if vim.b[buf].purr_keys then return end
  vim.b[buf].purr_keys = true
  local fk = purr().config.file_keys
  local function map(mode, lhs, fn, desc)
    if lhs and lhs ~= "" then vim.keymap.set(mode, lhs, fn, { buffer = buf, desc = "purr: " .. desc }) end
  end
  for action, fn in pairs(M.key_actions) do map("n", fk[action], fn, action) end
  map("x", fk.comment, function()
    local a, b = vim.fn.line("v"), vim.fn.line(".")
    vim.cmd("normal! \27")
    M.comment(a, b)
  end, "comment on the selection")
  for _, x in ipairs({ { fk.ask, false }, { fk.ask_strong, true } }) do
    map("x", x[1], function()
      local a, b = vim.fn.line("v"), vim.fn.line(".")
      vim.cmd("normal! \27")
      require("purr.ask").ask({ range = 2, line1 = a, line2 = b, bang = x[2] })
    end, "ask Claude about the selection")
  end
  map("n", fk.next_comment, function() M.step_comment(1) end, "next comment")
  map("n", fk.prev_comment, function() M.step_comment(-1) end, "previous comment")
  vim.keymap.set("n", "<CR>", function()
    if M.state and M.enter() then return "" end
    return "<CR>"
  end, { buffer = buf, expr = true, desc = "purr: comments on this line" })
end

local function unmap_keys(buf)
  if not vim.b[buf].purr_keys then return end
  local fk = purr().config.file_keys
  for action in pairs(M.key_actions) do pcall(vim.keymap.del, "n", fk[action], { buffer = buf }) end
  for _, k in ipairs({ fk.comment, fk.ask, fk.ask_strong }) do pcall(vim.keymap.del, "x", k, { buffer = buf }) end
  for _, k in ipairs({ fk.next_comment, fk.prev_comment, "<CR>" }) do pcall(vim.keymap.del, "n", k, { buffer = buf }) end
  vim.b[buf].purr_keys = nil
  vim.b[buf].purr_rows = nil
end

-- Session --------------------------------------------------------------------------------

--- Start the overlay for session `s`: autocmds on every buffer, mark the loaded ones.
function M.start(s)
  require("purr.diffview").set_highlights()
  M.state = { session = s, on = true }
  local group = vim.api.nvim_create_augroup("purr.overlay", {})
  vim.api.nvim_create_autocmd({ "BufWinEnter", "BufReadPost" }, { group = group, callback = function(ev)
    if M.state then M.mark(ev.buf) end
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
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then
      vim.api.nvim_buf_clear_namespace(b, M.ns, 0, -1)
      vim.api.nvim_buf_clear_namespace(b, M.section_ns, 0, -1)
      unmap_keys(b)
    end
  end
  M.state = nil
end

return M
