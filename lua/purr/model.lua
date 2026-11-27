-- The diff buffer's model (pure): parsed files → buffer lines,
-- with a row per line saying what it shows, and the way back from a file line
-- to a buffer line.
local M = {}

--- Hash of a file's diff, stored as its viewed mark: a file whose diff changes
--- after it was viewed shows as unviewed again.
function M.hash(f)
  local parts = { f.status, f.old_path or "", f.path, f.binary and "binary" or "" }
  for _, h in ipairs(f.hunks) do
    table.insert(parts, ("@@ %d,%d %d,%d"):format(h.base.start, h.base.count, h.head.start, h.head.count))
    vim.list_extend(parts, h.lines)
  end
  return vim.fn.sha256(table.concat(parts, "\n"))
end

--- Status letter: A M D R, or ? for untracked.
function M.letter(f)
  if f.untracked then return "?" end
  return ({ added = "A", deleted = "D", renamed = "R" })[f.status] or "M"
end

--- The file header (without the fold marker) as { { text, kind } } parts;
--- kind is "path", "added", "removed", "tag", "viewed" or "changed".
--- `viewed` is nil, "viewed" or "changed" (viewed, then the diff changed).
function M.header_parts(f, viewed)
  local name = f.status == "renamed" and (f.old_path .. " → " .. f.path) or f.path
  local parts = { { name, "path" }, { "  " }, { "+" .. f.added, "added" }, { " " }, { "−" .. f.removed, "removed" } }
  local tag = f.untracked and "untracked" or ({ added = "added", deleted = "deleted", renamed = "renamed" })[f.status]
  if tag then vim.list_extend(parts, { { "  " }, { tag, "tag" } }) end
  if viewed == "viewed" then
    vim.list_extend(parts, { { "  " }, { "✓ viewed", "viewed" } })
  elseif viewed == "changed" then
    vim.list_extend(parts, { { "  " }, { "changed since viewed", "changed" } })
  end
  return parts
end

function M.header(f, viewed)
  return table.concat(vim.tbl_map(function(p) return p[1] end, M.header_parts(f, viewed)))
end

--- Hash of a section (guide.sections entry) over `files`: its viewed mark.
function M.section_hash(sec, files)
  local parts = { sec.id }
  for _, p in ipairs(sec.parts) do
    local f = files[p.file]
    table.insert(parts, f.path)
    for _, j in ipairs(p.hunks) do
      local h = f.hunks[j]
      table.insert(parts, ("@@ %d,%d %d,%d"):format(h.base.start, h.base.count, h.head.start, h.head.count))
      vim.list_extend(parts, h.lines)
    end
  end
  return vim.fn.sha256(table.concat(parts, "\n"))
end

--- The section header (without the fold marker) as { { text, kind } } parts
--- (kinds as header_parts, plus "title").
function M.section_parts(sec, viewed)
  local title = (sec.n and (sec.n .. ". ") or "") .. sec.title
  local parts = { { title, "title" } }
  local tags = vim.list_extend({ sec.tier }, sec.tags or {})
  if #tags > 0 then vim.list_extend(parts, { { "  " }, { table.concat(tags, " · "), "tag" } }) end
  if viewed == "viewed" then
    vim.list_extend(parts, { { "  " }, { "✓ viewed", "viewed" } })
  elseif viewed == "changed" then
    vim.list_extend(parts, { { "  " }, { "changed since viewed", "changed" } })
  end
  return parts
end

--- The short file header under a section: path (`old → new`) and status tag.
function M.short_parts(f)
  local name = f.status == "renamed" and (f.old_path .. " → " .. f.path) or f.path
  local parts = { { name, "path" } }
  local tag = f.untracked and "untracked" or ({ added = "added", deleted = "deleted", renamed = "renamed" })[f.status]
  if tag then vim.list_extend(parts, { { "  " }, { tag, "tag" } }) end
  return parts
end

local function text(parts) return table.concat(vim.tbl_map(function(p) return p[1] end, parts)) end

--- Build the buffer from parsed files (git.diff). `opts.viewed` is review.json's
--- viewed map. With `opts.sections` (guide.sections) the buffer is in guide
--- order: per section a header row, then its hunks under short file headers
--- (`opts.section_viewed` = review.json's sections map). Returns
---   { lines, rows, files, hunks, heads, sections, parts, width }
--- rows[l] = { kind = "section"|"file"|"hunk"|"ctx"|"add"|"del"|"meta"|"blank",
---             file = i, hunk = j?, old = n?, new = n?, side = "head"|"base"?,
---             section = k? }
--- files[i] = { file, hash, viewed, start, stop, spans = { { start, stop } } }:
--- start/stop = the first span; spans = every place the file shows (one in
--- file order; stop includes the blank line there).
--- sections[k] = { sec, hash, viewed, start, stop, heads = { line of each
--- part's short header } } (guide order only).
--- hunks / heads = buffer lines of hunk / file headers in order; parts[l] =
--- { prefix bytes, header parts } for header lines; width = digits of the
--- largest line number.
function M.build(files, opts)
  opts = opts or {}
  local viewed = opts.viewed or {}
  local m = { lines = {}, rows = {}, files = {}, hunks = {}, heads = {}, sections = {}, parts = {}, width = 1 }
  local maxn = 0
  local function add(t, row)
    table.insert(m.lines, t)
    table.insert(m.rows, row)
    return #m.lines
  end
  local function state(v, hash) return v and (v == hash and "viewed" or "changed") or nil end
  for i, f in ipairs(files) do
    local hash = M.hash(f)
    m.files[i] = { file = f, hash = hash, viewed = state(viewed[f.path], hash), spans = {} }
  end
  local function body(i, hunks, extra)
    local f = files[i]
    local function row(t) return vim.tbl_extend("force", t, extra) end
    if f.binary then
      add("  Binary file not shown", row({ kind = "meta", file = i }))
    elseif #f.hunks == 0 then
      add(f.status == "renamed" and "  Renamed without changes" or "  No content changes", row({ kind = "meta", file = i }))
    end
    for _, j in ipairs(hunks) do
      local h = f.hunks[j]
      local l = add(("@@ -%d,%d +%d,%d @@%s"):format(h.base.start, h.base.count, h.head.start, h.head.count,
        h.header ~= "" and (" " .. h.header) or ""), row({ kind = "hunk", file = i, hunk = j }))
      table.insert(m.hunks, l)
      local old, new = h.base.start, h.head.start
      for _, line in ipairs(h.lines) do
        local c = line:sub(1, 1)
        if c == "+" then
          add(line, row({ kind = "add", file = i, hunk = j, new = new, side = "head" }))
          new = new + 1
        elseif c == "-" then
          add(line, row({ kind = "del", file = i, hunk = j, old = old, side = "base" }))
          old = old + 1
        elseif c == "\\" then
          add(line, row({ kind = "meta", file = i, hunk = j }))
        else
          add(line, row({ kind = "ctx", file = i, hunk = j, old = old, new = new, side = "head" }))
          old, new = old + 1, new + 1
        end
      end
      maxn = math.max(maxn, old, new)
    end
  end
  local function span(i, s, e)
    local fe = m.files[i]
    table.insert(fe.spans, { start = s, stop = e })
    if not fe.start then fe.start, fe.stop = s, e end
  end

  if opts.sections then
    local sv = opts.section_viewed or {}
    for k, sec in ipairs(opts.sections) do
      local hash = M.section_hash(sec, files)
      local se = { sec = sec, hash = hash, viewed = state(sv[sec.id], hash), heads = {} }
      local first = sec.parts[1] and sec.parts[1].file
      se.start = add("▾ " .. text(M.section_parts(sec, se.viewed)), { kind = "section", section = k, file = first })
      m.parts[se.start] = { #"▾ ", M.section_parts(sec, se.viewed) }
      for _, p in ipairs(sec.parts) do
        local s = add("  " .. text(M.short_parts(files[p.file])), { kind = "file", file = p.file, section = k })
        m.parts[s] = { 2, M.short_parts(files[p.file]) }
        table.insert(m.heads, s)
        table.insert(se.heads, s)
        body(p.file, p.hunks, { section = k })
        span(p.file, s, #m.lines)
      end
      se.stop = add("", { kind = "blank", file = sec.parts[#sec.parts] and sec.parts[#sec.parts].file, section = k })
      m.sections[k] = se
    end
  else
    for i, f in ipairs(files) do
      local e = m.files[i]
      local s = add("▾ " .. M.header(f, e.viewed), { kind = "file", file = i })
      m.parts[s] = { #"▾ ", M.header_parts(f, e.viewed) }
      table.insert(m.heads, s)
      local all = {}
      for j in ipairs(f.hunks) do all[j] = j end
      body(i, all, {})
      span(i, s, add("", { kind = "blank", file = i }))
    end
  end
  m.width = #tostring(maxn)
  return m
end

--- Side-by-side: the unified model `m` as two aligned models, base
--- on the left, head on the right, the same number of lines. Headers, hunk
--- headers and context show on both; a run of removed lines pairs line by line
--- with the added lines after it, and the shorter side gets filler rows
--- ({ kind = "fill" }). Left context rows are on the base side. Each model has
--- the fields of `build` plus `layout = "base"|"head"`.
function M.split(m)
  local L = { lines = {}, rows = {}, layout = "base" }
  local R = { lines = {}, rows = {}, layout = "head" }
  local first, last = {}, {} -- unified line -> split line (start / end of its run)
  local function push(lt, lr, rt, rr)
    table.insert(L.lines, lt); table.insert(L.rows, lr)
    table.insert(R.lines, rt); table.insert(R.rows, rr)
    return #L.lines
  end
  local l = 1
  while l <= #m.rows do
    local r = m.rows[l]
    if r.kind == "del" or r.kind == "add" then
      local dels, adds = {}, {}
      while m.rows[l] and m.rows[l].kind == "del" do table.insert(dels, l); l = l + 1 end
      while m.rows[l] and m.rows[l].kind == "add" do table.insert(adds, l); l = l + 1 end
      local fill = { kind = "fill", file = r.file, hunk = r.hunk, section = r.section }
      local s0
      for k = 1, math.max(#dels, #adds) do
        local d, a = dels[k], adds[k]
        local s = push(d and m.lines[d] or "", d and m.rows[d] or fill, a and m.lines[a] or "", a and m.rows[a] or fill)
        s0 = s0 or s
      end
      for _, x in ipairs(vim.list_extend(dels, adds)) do first[x], last[x] = s0, #L.lines end
    else
      local lr = r.kind == "ctx" and vim.tbl_extend("force", r, { side = "base" }) or r
      local s = push(m.lines[l], lr, m.lines[l], r)
      first[l], last[l] = s, s
      l = l + 1
    end
  end
  for _, x in ipairs({ L, R }) do
    x.width = m.width
    x.hunks = vim.tbl_map(function(h) return first[h] end, m.hunks)
    x.heads = vim.tbl_map(function(h) return first[h] end, m.heads)
    x.parts = {}
    for h, p in pairs(m.parts) do x.parts[first[h]] = p end
    x.files = vim.tbl_map(function(e)
      local spans = vim.tbl_map(function(sp) return { start = first[sp.start], stop = last[sp.stop] } end, e.spans)
      return vim.tbl_extend("force", e, { spans = spans, start = e.start and first[e.start], stop = e.stop and last[e.stop] })
    end, m.files)
    x.sections = vim.tbl_map(function(se)
      return vim.tbl_extend("force", se, { start = first[se.start], stop = last[se.stop],
        heads = vim.tbl_map(function(h) return first[h] end, se.heads) })
    end, m.sections)
  end
  return L, R
end

--- Toggle section `k` of `secs` (guide.sections over `files`) viewed in
--- `review` (review.json: `sections[id]` = section_hash), and roll up: a file
--- is viewed (`viewed[path]` = its hash) when every section covering it is,
--- and not viewed once one of them is unmarked. `mark` = true / false.
function M.mark_section(review, secs, files, k, mark)
  review.sections = review.sections or {}
  review.viewed = review.viewed or {}
  local sec = secs[k]
  review.sections[sec.id] = mark and M.section_hash(sec, files) or nil
  for _, p in ipairs(sec.parts) do
    local all = mark
    for _, other in ipairs(secs) do
      for _, q in ipairs(other.parts) do
        if all and q.file == p.file and review.sections[other.id] ~= M.section_hash(other, files) then all = false end
      end
    end
    local f = files[p.file]
    review.viewed[f.path] = all and M.hash(f) or nil
  end
  return review
end

--- The file entry with `path` (head name, or base name for `side = "base"`).
function M.file_index(m, path)
  for i, e in ipairs(m.files) do
    if e.file.path == path or e.file.old_path == path then return i end
  end
end

--- Buffer line showing `line` of `path` on `side`; else the next line of
--- that file shown in the diff; else the file header. nil if not in the diff.
function M.find(m, path, side, line)
  local i = M.file_index(m, path)
  if not i then return nil end
  local e = m.files[i]
  if not e.start then return nil end
  local key = side == "base" and "old" or "new"
  local after
  for _, sp in ipairs(e.spans) do
    for l = sp.start, sp.stop do
      local r = m.rows[l]
      local n = r.file == i and r[key]
      if n and (r.side == side or r.kind == "ctx") then
        if n == line then return l end
        if n > line and (not after or n < after[2]) then after = { l, n } end
      end
    end
  end
  return after and after[1] or e.start
end

--- The real file position a buffer line stands for: { path, side, line }.
--- Removed lines are on the base side; headers, hunk headers and meta lines
--- take the next numbered line of their file (head side unless the file is deleted).
function M.position(m, lnum)
  local r = m.rows[lnum]
  if not r then return nil end
  local f = m.files[r.file].file
  local function pos(row)
    if row.side == "base" or f.status == "deleted" then
      return { path = f.old_path, side = "base", line = row.old or 1 }
    end
    return { path = f.path, side = "head", line = row.new or 1 }
  end
  if r.side then return pos(r) end
  for l = lnum + 1, #m.rows do
    local x = m.rows[l]
    if x.file ~= r.file or x.kind == "section" then break end
    if x.side then return pos(x) end
  end
  return pos({})
end

--- Next (dir = 1) or previous (dir = -1) entry of the sorted `list` of buffer
--- lines from `lnum`, skipping those `skip(l)` rejects. nil at the end.
function M.step(list, lnum, dir, skip)
  local a, b, s = 1, #list, 1
  if dir < 0 then a, b, s = #list, 1, -1 end
  for k = a, b, s do
    local l = list[k]
    if (dir > 0 and l > lnum or dir < 0 and l < lnum) and not (skip and skip(l)) then return l end
  end
end

return M
