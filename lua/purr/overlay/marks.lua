-- The pure part of the overlay: what a file's diff draws on a buffer of
-- either side, where its changes are, and line numbers across the sides.
local M = {}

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

return M
