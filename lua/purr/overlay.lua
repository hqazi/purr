-- The review view: the diff drawn over any buffer of a changed file, the file
-- keys, and next / previous / viewed in review order. Two layouts: inline
-- (added lines tinted, removed lines as virtual lines) and side by side (the
-- base version in a window on the left, both in diff mode). `marks`,
-- `map_line` and `order` are pure.
local git = require("purr.git")
local model = require("purr.model")

local M = {}

M.ns = vim.api.nvim_create_namespace("purr.overlay")
M.pad_ns = vim.api.nvim_create_namespace("purr.overlay.pad")

M.layouts = { "inline", "side_by_side" }

--- { session, on, layout, current = file index, code_win, split = { head, base, whl } }
--- while a session is active; `split` while the side-by-side windows are open.
M.state = nil

local function purr() return require("purr") end
local function cm() return require("purr.comments") end
local function notify(msg, level) purr().notify(msg, level) end

-- Pure -------------------------------------------------------------------------------

--- Review order: indices into `s.files`, which init.prepare already sorts
--- by guide.order (file order without a guide). With guide sections,
--- ]] / [[ walk guide.steps(s.sections) instead (step_sections).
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

--- The changes of parsed file `f`: each run of removed and added lines,
--- { base = first base line, head = first head line, removed = n, added = n }.
--- A run with no lines on a side starts at the line after it on that side.
function M.changes(f)
  local out = {}
  for _, h in ipairs(f.hunks) do
    local old, new = h.base.count == 0 and h.base.start + 1 or h.base.start,
      h.head.count == 0 and h.head.start + 1 or h.head.start
    local run
    for _, line in ipairs(h.lines) do
      local c = line:sub(1, 1)
      if c == "-" or c == "+" then
        if not run then
          run = { base = old, head = new, removed = 0, added = 0 }
          table.insert(out, run)
        end
        if c == "-" then run.removed, old = run.removed + 1, old + 1 else run.added, new = run.added + 1, new + 1 end
      elseif c ~= "\\" then
        run, old, new = nil, old + 1, new + 1
      end
    end
  end
  return out
end

--- The lines `]]` / `[[` stop at on `side` of `f`: the first line of every
--- change (on the head side, the line after a removal), 1-based, sorted.
function M.change_lines(f, side)
  local out, seen = {}, {}
  for _, r in ipairs(M.changes(f)) do
    local l = math.max(side == "base" and r.base or r.head, 1)
    if not seen[l] then seen[l] = true; table.insert(out, l) end
  end
  table.sort(out)
  return out
end

--- With the overlay off, only where things changed on `side` of `f`: added
--- lines PurrAdded, lines that replace removed ones PurrChanged, and a sign
--- on the line before a removal (`deleted`, 0-based rows). The base side
--- tints its removed lines.
function M.change_marks(f, side, line_count)
  if side == "base" then return { tint = M.marks(f, "base", line_count).tint, deleted = {} } end
  local out, last = { tint = {}, deleted = {} }, math.max(line_count - 1, 0)
  for _, r in ipairs(M.changes(f)) do
    local group = r.removed > 0 and "PurrChanged" or "PurrAdded"
    for l = r.head, r.head + r.added - 1 do out.tint[l - 1] = group end
    if r.added == 0 then out.deleted[math.min(math.max(r.head - 2, 0), last)] = true end
  end
  return out
end

--- The line of `f` on the other side for line `n` on `side` ("head" or
--- "base"), through the hunks: the same line for context; for a line only on
--- `side`, the other side's last line before it (at least 1).
function M.map_line(f, side, n)
  local mine, other = side, side == "base" and "head" or "base"
  local only = side == "base" and "-" or "+"
  -- a range with no lines starts after its line
  local function start(r) return r.count == 0 and r.start + 1 or r.start end
  local offset = 0
  for _, h in ipairs(f.hunks) do
    if n < start(h[mine]) then break end
    local a, b = start(h[mine]), start(h[other])
    for _, line in ipairs(h.lines) do
      local c = line:sub(1, 1)
      if c == " " then
        if a == n then return b end
        a, b = a + 1, b + 1
      elseif c == only then
        if a == n then return math.max(b - 1, 1) end
        a = a + 1
      elseif c ~= "\\" then
        b = b + 1
      end
    end
    offset = (start(h[other]) + h[other].count) - (start(h[mine]) + h[mine].count)
  end
  return n + offset
end

--- Head line for base line `n` of `f`.
function M.base_to_head(f, n) return M.map_line(f, "base", n) end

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

--- The guide's findings and GitHub's threads are boxed like comments; this tells them apart: true for a
--- finding, "g" for a GitHub thread (the `kind` comments.is_collapsed takes).
local is_finding = setmetatable({}, { __mode = "k" })

--- A box's virtual lines for comment or finding `c`.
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

local function box(c, width)
  local s = M.state.session
  if is_finding[c] == "g" then return M.full(cm().github_box(c, width, cm().is_collapsed(s, c, "g"))) end
  if is_finding[c] then
    return M.full(cm().finding_box(c, width, cm().finding_state(s.review, c), cm().is_collapsed(s, c, true)))
  end
  return M.full(cm().box(c, width, cm().is_collapsed(s, c)))
end

--- Is file `f` shown side by side (a base and a head to compare)?
local function split_file(f)
  return M.state.layout == "side_by_side" and f.status ~= "added" and f.status ~= "deleted"
end

--- What the overlay draws on a buffer of file `f`'s `side`: M.marks inline;
--- side by side only the boxes (diff mode draws the changes).
local function file_marks(f, side, line_count)
  if split_file(f) then return { tint = {}, blocks = {} } end
  return M.marks(f, side, line_count)
end

--- Comments and findings of file `f` (head path) on `side` of a buffer:
--- { [row] = { below = {c…}, above = {c…} } } plus, inline, the base ones
--- placed in the removed blocks (`block.comments`). Side by side each side
--- shows its own, file comments on the head side.
local function place_comments(st, f, side, marks, line_count)
  local split = split_file(f)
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
  -- GitHub threads on lines of this head; an outdated one is only listed (panel, overview)
  for _, x in ipairs(st.session.github and st.session.github.threads or {}) do
    if not x.outdated then
      is_finding[x] = "g"
      table.insert(items, x)
    end
  end
  for _, c in ipairs(items) do
    if c.file == f.path or (is_finding[c] and c.file == f.old_path and side == "base") then
      local n = c.endLine or c.line
      if c.fileLevel then
        if not (split and side == "base") then at(0, "above", c) end
      elseif (c.side or "head") == side then
        at(n - 1, "below", c)
      elseif c.side == "base" and side == "head" and not split then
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
  cm().set_hl()
  local marks = file_marks(f, side, n)
  local rows = place_comments(st, f, side, marks, n)
  for row, group in pairs(marks.tint) do
    if row <= n - 1 then set(row, { line_hl_group = group, number_hl_group = group .. "Nr", priority = 10 }) end
  end
  local width, ts = math.max(vim.o.columns, 80), vim.bo[buf].tabstop
  local bw = box_width(buf)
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
  M.pad()
end

--- The comments and findings whose boxes sit at buffer line `l` (1-based)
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
  return vim.list_extend(b.above, b.below)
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
local function show_buf(s, f, side)
  local rev = side == "base" and s.target.base or (s.target.headOid or s.target.head)
  local path = side == "base" and f.old_path or f.path
  return M.show_buf(s, rev, path, side)
end

-- Side by side ---------------------------------------------------------------------------

local function valid(w) return w and vim.api.nvim_win_is_valid(w) end

local base_whl = "DiffAdd:PurrRemoved,DiffChange:PurrRemoved,DiffText:PurrRemovedText,DiffDelete:PurrFiller"
local head_whl = "DiffAdd:PurrAdded,DiffChange:PurrAdded,DiffText:PurrAddedText,DiffDelete:PurrFiller"

--- Back to one window: close the base window, the code window out of diff mode.
local function unsplit()
  local sp = M.state and M.state.split
  if not sp then return end
  M.state.split = nil
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then vim.api.nvim_buf_clear_namespace(b, M.pad_ns, 0, -1) end
  end
  if valid(sp.head) then
    vim.api.nvim_win_call(sp.head, function() vim.cmd("diffoff") end)
    vim.api.nvim_set_option_value("winhighlight", sp.whl, { scope = "local", win = sp.head })
  end
  if valid(sp.base) then pcall(vim.api.nvim_win_close, sp.base, true) end
end

--- Side by side: when window `win` shows the head of a changed file, open (or
--- update) the base window on its left and put both in diff mode; otherwise,
--- if `win` was the head window, back to one window. Inline: one window.
function M.sync_split(win)
  local st = M.state
  if not (st and valid(win)) or st.syncing then return end
  local i, side = M.file_of(vim.api.nvim_win_get_buf(win))
  local f = i and st.session.files[i]
  local sp = st.split
  if not (st.on and f and side == "head" and split_file(f)) then
    if sp and (sp.head == win or not st.on or st.layout ~= "side_by_side") then unsplit() end
    return
  end
  if sp and (sp.head ~= win or not valid(sp.base)) then unsplit(); sp = nil end
  st.syncing = true
  local base = show_buf(st.session, f, "base")
  if sp then
    if vim.api.nvim_win_get_buf(sp.base) ~= base then vim.api.nvim_win_set_buf(sp.base, base) end
  else
    sp = { head = win, whl = vim.api.nvim_get_option_value("winhighlight", { scope = "local", win = win }) }
    sp.base = vim.api.nvim_open_win(base, false, { split = "left", win = win })
    vim.w[sp.base].purr_base = true
    st.split = sp
    local whl = sp.whl ~= "" and (sp.whl .. ",") or ""
    vim.api.nvim_set_option_value("winhighlight", base_whl, { scope = "local", win = sp.base })
    vim.api.nvim_set_option_value("winhighlight", whl .. head_whl, { scope = "local", win = win })
  end
  for _, w in ipairs({ sp.base, sp.head }) do
    vim.api.nvim_win_call(w, function() vim.cmd("diffthis") end)
  end
  st.syncing = false
  M.mark(base)
  M.pad()
end

--- Side by side: pad the virtual lines (boxes, summaries, the section box)
--- of each side with empty ones on the other, at the matching line, so the
--- two windows stay aligned.
function M.pad()
  local sp = M.state and M.state.split
  if not (sp and valid(sp.head) and valid(sp.base)) then return end
  local bufs = { head = vim.api.nvim_win_get_buf(sp.head), base = vim.api.nvim_win_get_buf(sp.base) }
  local i = M.file_of(bufs.head)
  if not i then return end
  local f = M.state.session.files[i]
  -- virtual line counts by head line (0-based) and above/below
  local counts = { head = {}, base = {} }
  for side, b in pairs(bufs) do
    vim.api.nvim_buf_clear_namespace(b, M.pad_ns, 0, -1)
    for _, x in ipairs(vim.api.nvim_buf_get_extmarks(b, -1, 0, -1, { details = true, type = "virt_lines" })) do
      local d = x[4]
      local row = side == "head" and x[2] or (M.map_line(f, "base", x[2] + 1) - 1)
      local k = row .. (d.virt_lines_above and "a" or "b")
      counts[side][k] = (counts[side][k] or 0) + #(d.virt_lines or {})
    end
  end
  for side, b in pairs(bufs) do
    local other = side == "head" and "base" or "head"
    local last = vim.api.nvim_buf_line_count(b) - 1
    for k, n in pairs(counts[other]) do
      local missing = n - (counts[side][k] or 0)
      if missing > 0 then
        local row, above = tonumber(k:sub(1, -2)), k:sub(-1) == "a"
        if side == "base" then row = M.map_line(f, "head", row + 1) - 1 end
        local virt = {}
        for _ = 1, missing do table.insert(virt, { { "", "Normal" } }) end
        pcall(vim.api.nvim_buf_set_extmark, b, M.pad_ns, math.max(0, math.min(row, last)), 0,
          { virt_lines = virt, virt_lines_above = above })
      end
    end
  end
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
  if not M.state.on then return M.pad() end
  local sec = s.sections[p.section]
  M.set_highlights()
  cm().set_hl()
  local row = math.max(M.hunk_line(s.files[p.file], p.hunk) - 1, 0)
  M.state.header.row = row
  local virt = M.full(cm().section_box(sec, box_width(buf), cm().is_collapsed(s, sec, "s")))
  pcall(vim.api.nvim_buf_set_extmark, buf, M.section_ns, row, 0, { virt_lines = virt, virt_lines_above = true })
  -- the box at the top of the window, the hunk under it (virtual lines
  -- above line 1 only show with topfill)
  if scroll then vim.fn.winrestview({ topline = row + 1, topfill = 999 }) end
  M.pad()
end

--- The guide section whose box sits above line `l` (1-based) of `buf`, or nil.
local function section_at(buf, l)
  local h = M.state and M.state.header
  if h and h.buf == buf and h.row == l - 1 then return M.state.session.sections[h.p.section] end
end

--- Open step `k` of guide.steps(s.sections): its file at the hunk (at
--- `line` when given), with the section header above it, and echo
--- `purr §2 4/12 · path · …`.
function M.open_step(k, line)
  local st = M.state
  local s = st.session
  local steps = require("purr.guide").steps(s.sections)
  local p = steps[k]
  M.open_file(p.file, M.hunk_line(s.files[p.file], p.hunk), true)
  st.step = k
  section_header(s, p, vim.api.nvim_get_current_buf(), true)
  if line then pcall(vim.api.nvim_win_set_cursor, 0, { math.min(line, vim.api.nvim_buf_line_count(0)), 0 }) end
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

--- The lines ]] / [[ stop at in step `p` on `side`: change_lines of its
--- file inside its hunk (none for a file without hunks).
local function step_lines(s, p, side)
  local f = s.files[p.file]
  local h = p.hunk and f.hunks[p.hunk]
  if not h then return {} end
  local r = h[side]
  local lo = r.count == 0 and r.start + 1 or r.start
  return vim.tbl_filter(function(l) return l >= lo and l <= lo + r.count end, M.change_lines(f, side))
end

--- ]] / [[ in guide order: the next / previous change in the current
--- section hunk, then on into the next / previous one.
local function step_sections(dir)
  local s = M.state.session
  local steps = require("purr.guide").steps(s.sections)
  local k = current_step(steps)
  local i, side = M.file_of(vim.api.nvim_get_current_buf())
  if k and i == steps[k].file then
    local l = vim.api.nvim_win_get_cursor(0)[1]
    local lines = step_lines(s, steps[k], side)
    for n = dir > 0 and 1 or #lines, dir > 0 and #lines or 1, dir do
      if (dir > 0 and lines[n] > l) or (dir < 0 and lines[n] < l) then
        vim.cmd("normal! m'")
        return pcall(vim.api.nvim_win_set_cursor, 0, { math.min(lines[n], vim.api.nvim_buf_line_count(0)), 0 })
      end
    end
  end
  k = k or (dir > 0 and 0 or #steps + 1)
  local p = steps[k + dir]
  if not p then return notify(dir > 0 and "last change in review order" or "first change in review order") end
  local f = s.files[p.file]
  local lines = step_lines(s, p, f.status == "deleted" and "base" or "head")
  M.open_step(k + dir, dir < 0 and lines[#lines] or nil)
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
  local review = require("purr.store").read_review(s.home, s.target.key) or s.review
  local hash = model.section_hash(s.sections[sk], s.files)
  local mark = (review.sections or {})[s.sections[sk].id] ~= hash
  model.mark_section(review, s.sections, s.files, sk, mark)
  local ok, err = require("purr.store").write_review(s.home, s.target.key, review)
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

--- ]] / [[ (:Purr next / prev): the next / previous change in the file,
--- then on into the next (previous) file in review order; with guide
--- sections, through the sections' hunks in reading order instead.
function M.step_hunk(dir)
  local st = M.state
  local s = st.session
  if s.sections then return step_sections(dir) end
  local i, side = M.file_of(vim.api.nvim_get_current_buf())
  if i then
    local l = vim.api.nvim_win_get_cursor(0)[1]
    local lines = M.change_lines(s.files[i], side)
    for k = dir > 0 and 1 or #lines, dir > 0 and #lines or 1, dir do
      if (dir > 0 and lines[k] > l) or (dir < 0 and lines[k] < l) then
        vim.cmd("normal! m'")
        return pcall(vim.api.nvim_win_set_cursor, 0, { math.min(lines[k], vim.api.nvim_buf_line_count(0)), 0 })
      end
    end
  end
  local order, cur = M.order(s), i or M.current()
  local pos = 0
  for k, j in ipairs(order) do if j == cur then pos = k end end
  if pos == 0 then pos = dir > 0 and 0 or #order + 1 end
  local nxt = order[pos + dir]
  if not nxt then return notify(dir > 0 and "last change in review order" or "first change in review order") end
  local f = s.files[nxt]
  local lines = M.change_lines(f, f.status == "deleted" and "base" or "head")
  M.open_file(nxt, dir > 0 and lines[1] or lines[#lines])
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
  local list = M.comments_at(vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1])
  if #list == 0 then return false end
  local comments = vim.tbl_filter(function(c) return not is_finding[c] end, list)
  local findings = vim.tbl_filter(function(c) return is_finding[c] == true end, list)
  local threads = vim.tbl_filter(function(c) return is_finding[c] == "g" end, list)
  cm().float(ost(), comments, findings, threads)
  return true
end

--- The box nearest line `l` of `buf`: the first one under the line, else
--- the one right above it (the section box, a file comment, a removed
--- block's), else the last one under the line before. { item, kind } or nil;
--- `kind` as comments.is_collapsed takes it.
function M.box_near(buf, l)
  local function pick(x) return x and { item = x, kind = is_finding[x] or nil } end
  local here = boxes_at(buf, l)
  if here.below[1] then return pick(here.below[1]) end
  local sec = section_at(buf, l)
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

-- Keys ----------------------------------------------------------------------------------

M.key_actions = {
  viewed = function() M.viewed() end,
  overlay = function() M.toggle() end,
  comment = function() M.comment() end,
  comment_file = function() M.comment(nil, nil, true) end,
  ask = function() purr().command({ "ask" }) end,
  ask_strong = function() purr().command({ "ask" }, { bang = true }) end,
  overview = function() require("purr.overview").toggle() end,
  layout = function() M.set_layout() end,
  panel = function() require("purr.panel").toggle() end,
  collapse = function() M.collapse(false) end,
  collapse_all = function() M.collapse(true) end,
  next_hunk = function() M.step_hunk(1) end,
  prev_hunk = function() M.step_hunk(-1) end,
  next_comment = function() M.step_comment(1) end,
  prev_comment = function() M.step_comment(-1) end,
  help = function() M.help() end,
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
  { "overview", "the overview / back to the review" },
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
    M.comment(a, b)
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
    if M.state and M.enter() then return end
    vim.cmd(("normal! %d\r"):format(vim.v.count1))
  end, "comments on this line")
end

local function unmap_keys(buf)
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

-- Session --------------------------------------------------------------------------------

--- Start the overlay for session `s`: autocmds on every buffer, mark the loaded ones.
function M.start(s)
  M.set_highlights()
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
    if sp and (w == sp.base or w == sp.head) then vim.schedule(unsplit) end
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
  unsplit()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then
      vim.api.nvim_buf_clear_namespace(b, M.ns, 0, -1)
      vim.api.nvim_buf_clear_namespace(b, M.section_ns, 0, -1)
      unmap_keys(b)
    end
  end
  M.state = nil
end

-- Highlights ---------------------------------------------------------------------

local hl = require("purr.hl")

M.blend = hl.blend

--- The backgrounds of the diff tints from the theme's own colours:
--- `colors` = { normal = Normal's bg, add / del / change = the colour of an
--- added / removed / changed line, termguicolors = bool }. A colour that is
--- nil leaves its groups out (they link to the Diff* groups); without
--- 'termguicolors' there is nothing to mix.
function M.tint_spec(colors)
  if not colors.termguicolors then return {} end
  local function mix(c, alpha)
    return c and M.blend(c, colors.normal, alpha) or nil
  end
  local out = {}
  local function put(name, c, alpha) out[name] = mix(c, alpha) end
  put("PurrAdded", colors.add, 0.18)
  put("PurrAddedText", colors.add, 0.35)
  put("PurrAddedNr", colors.add, 0.30)
  put("PurrRemoved", colors.del, 0.18)
  put("PurrRemovedText", colors.del, 0.35)
  put("PurrRemovedNr", colors.del, 0.30)
  put("PurrChanged", colors.change, 0.18)
  put("PurrChangedNr", colors.change, 0.30)
  return out
end

--- The theme colours `tint_spec` mixes: foregrounds that every theme defines
--- strongly, then the Diff groups, then the diagnostic colours.
function M.theme_colors()
  return {
    normal = hl.normal_bg(),
    termguicolors = vim.o.termguicolors,
    add = hl.first("fg", { "Added", "DiffAdd" }) or hl.first("bg", { "DiffAdd" }) or hl.first("fg", { "DiagnosticOk" }),
    del = hl.first("fg", { "Removed", "DiffDelete" }) or hl.first("bg", { "DiffDelete" }) or hl.first("fg", { "DiagnosticError" }),
    change = hl.first("fg", { "Changed", "DiffChange" }) or hl.first("bg", { "DiffChange" }) or hl.first("fg", { "DiagnosticWarn" }),
  }
end

function M.set_highlights()
  local function set(name, spec, link)
    spec = (next(spec) or not link) and spec or { link = link }
    spec.default = true
    vim.api.nvim_set_hl(0, name, spec)
  end
  local t = M.tint_spec(M.theme_colors())
  set("PurrAdded", { bg = t.PurrAdded }, "DiffAdd")
  set("PurrChanged", { bg = t.PurrChanged }, "DiffChange")
  set("PurrDeletedSign", { fg = hl.get("DiagnosticError").fg }, "DiffDelete")
  set("PurrRemoved", { bg = t.PurrRemoved }, "DiffDelete")
  set("PurrAddedText", { bg = t.PurrAddedText }, "DiffText")
  set("PurrRemovedText", { bg = t.PurrRemovedText }, "DiffText")
  -- number column of a tinted line
  set("PurrAddedNr", { bg = t.PurrAddedNr }, "LineNr")
  set("PurrRemovedNr", { bg = t.PurrRemovedNr }, "LineNr")
  set("PurrChangedNr", { bg = t.PurrChangedNr }, "LineNr")
  local fill = hl.tint(hl.get("Normal").fg, 0.04)
  set("PurrFiller", fill and { fg = hl.get("NonText").fg, bg = fill } or {}, "NonText")
  vim.api.nvim_set_hl(0, "PurrSectionWhy", { link = "Normal", default = true })
  vim.api.nvim_set_hl(0, "PurrSectionCheck", { link = "DiagnosticInfo", default = true })
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("purr.overlay.hl", {}),
  callback = function() M.set_highlights() end,
})

return M
