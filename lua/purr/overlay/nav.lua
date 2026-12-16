-- Moving through the review: ]] / [[ by change in review order, the guide's
-- steps and their section boxes, and viewed by file or section.
local model = require("purr.model")

local M = {}

M.section_ns = vim.api.nvim_create_namespace("purr.section")

local function ov() return require("purr.overlay") end
local function purr() return require("purr") end
local function cm() return require("purr.comments") end
local function notify(msg, level) purr().notify(msg, level) end

--- Open the first step of section `k` (of file `file` when given): the
--- panel's files and overview <CR> on a section.
function M.open_section(k, file)
  for j, p in ipairs(require("purr.guide").steps(ov().state.session.sections)) do
    if p.section == k and (not file or p.file == file) then return ov().open_step(j) end
  end
end

--- Show the section box of step `p` (n. title, tier, why, check) as virtual
--- lines above its hunk in buffer `buf`, collapsed when the user folded it;
--- clears the last one. `scroll`: put the box at the top of the window.
function M.section_header(s, p, buf, scroll)
  local O = ov()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then vim.api.nvim_buf_clear_namespace(b, M.section_ns, 0, -1) end
  end
  O.state.header = { buf = buf, p = p }
  if not O.state.on then return O.pad() end
  local sec = s.sections[p.section]
  local row = math.max(O.hunk_line(s.files[p.file], p.hunk) - 1, 0)
  O.state.header.row = row
  local virt = O.full(cm().section_box(sec, O.box_width(buf), cm().is_collapsed(s, sec, "s")))
  pcall(vim.api.nvim_buf_set_extmark, buf, M.section_ns, row, 0, { virt_lines = virt, virt_lines_above = true })
  -- the box at the top of the window, the hunk under it (virtual lines
  -- above line 1 only show with topfill)
  if scroll then vim.fn.winrestview({ topline = row + 1, topfill = 999 }) end
  O.pad()
end

--- The guide section whose box sits above line `l` (1-based) of `buf`, or nil.
function M.section_at(buf, l)
  local O = ov()
  local h = O.state and O.state.header
  if h and h.buf == buf and h.row == l - 1 then return O.state.session.sections[h.p.section] end
end

--- Open step `k` of guide.steps(s.sections): its file at the hunk (at
--- `line` when given), with the section header above it, and echo
--- `purr §2 4/12 · path · …`.
function M.open_step(k, line)
  local O = ov()
  local st = O.state
  local s = st.session
  local steps = require("purr.guide").steps(s.sections)
  local p = steps[k]
  O.open_file(p.file, O.hunk_line(s.files[p.file], p.hunk), true)
  st.step = k
  M.section_header(s, p, vim.api.nvim_get_current_buf(), true)
  if line then pcall(vim.api.nvim_win_set_cursor, 0, { math.min(line, vim.api.nvim_buf_line_count(0)), 0 }) end
  local sec = s.sections[p.section]
  O.last_echo = ("purr §%s %d/%d · %s"):format(sec.n or sec.id, k, #steps, O.echo_line(s, p.file):gsub("^purr %d+/%d+ · ", ""))
  if #vim.api.nvim_list_uis() > 0 then vim.api.nvim_echo({ { O.last_echo } }, false, {}) end
end

--- The current step: the last one opened if the cursor's file is its file,
--- else the first step of the cursor's file. nil when neither.
local function current_step(steps)
  local st = ov().state
  local cur = ov().current()
  if st.step and steps[st.step] and steps[st.step].file == cur then return st.step end
  for k, p in ipairs(steps) do if p.file == cur then return k end end
end

--- The current step of guide.steps (see current_step), or nil.
function M.current_step()
  local st = ov().state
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
  return vim.tbl_filter(function(l) return l >= lo and l <= lo + r.count end, ov().change_lines(f, side))
end

--- ]] / [[ in guide order: the next / previous change in the current
--- section hunk, then on into the next / previous one.
local function step_sections(dir)
  local O = ov()
  local s = O.state.session
  local steps = require("purr.guide").steps(s.sections)
  local k = current_step(steps)
  local i, side = O.file_of(vim.api.nvim_get_current_buf())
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
  O.open_step(k + dir, dir < 0 and lines[#lines] or nil)
end

--- :Purr viewed in guide order: toggle the current step's section viewed
--- (rolling up to files); marking it opens the next unviewed section.
local function viewed_section()
  local O = ov()
  local s = O.state.session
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
  if not mark then return O.open_step(k) end
  for d = 1, #steps - 1 do
    local j = (k + d - 1) % #steps + 1
    local sec = s.sections[steps[j].section]
    if review.sections[sec.id] ~= model.section_hash(sec, s.files) then return O.open_step(j) end
  end
  notify("all sections viewed")
end

--- The file the current buffer shows, else the last one opened.
function M.current()
  local O = ov()
  local i = O.file_of(vim.api.nvim_get_current_buf())
  return i or O.state.current
end

--- ]] / [[ (:Purr next / prev): the next / previous change in the file,
--- then on into the next (previous) file in review order; with guide
--- sections, through the sections' hunks in reading order instead.
function M.step_hunk(dir)
  local O = ov()
  local s = O.state.session
  if s.sections then return step_sections(dir) end
  local i, side = O.file_of(vim.api.nvim_get_current_buf())
  if i then
    local l = vim.api.nvim_win_get_cursor(0)[1]
    local lines = O.change_lines(s.files[i], side)
    for k = dir > 0 and 1 or #lines, dir > 0 and #lines or 1, dir do
      if (dir > 0 and lines[k] > l) or (dir < 0 and lines[k] < l) then
        vim.cmd("normal! m'")
        return pcall(vim.api.nvim_win_set_cursor, 0, { math.min(lines[k], vim.api.nvim_buf_line_count(0)), 0 })
      end
    end
  end
  -- `s.files` is in review order
  local pos = i or O.current() or (dir > 0 and 0 or #s.files + 1)
  local nxt = s.files[pos + dir] and pos + dir
  if not nxt then return notify(dir > 0 and "last change in review order" or "first change in review order") end
  local f = s.files[nxt]
  local lines = O.change_lines(f, f.status == "deleted" and "base" or "head")
  O.open_file(nxt, dir > 0 and lines[1] or lines[#lines])
end

--- :Purr viewed: toggle the current file viewed; marking it opens the next unviewed one.
function M.viewed()
  local O = ov()
  local st = O.state
  if st.session.sections then return viewed_section() end
  local i = O.current()
  if not i then return notify("no file of this review here", vim.log.levels.WARN) end
  local mark = purr().set_viewed(i)
  if not mark then return O.echo(i) end
  local n = #st.session.files
  for k = 1, n - 1 do
    local j = (i + k - 1) % n + 1
    if st.session.model.files[j].viewed ~= "viewed" then return O.open_file(j) end
  end
  notify("all files viewed")
end

return M
