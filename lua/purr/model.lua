-- Viewed marks (pure): file and section hashes, the files' viewed state, and
-- stepping through a sorted list of lines.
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

--- The files' viewed state: { files = { { file, hash, viewed } } }, `viewed`
--- being nil, "viewed" or "changed" (viewed, then the diff changed) from
--- review.json's `viewed` map.
function M.build(files, viewed)
  local out = { files = {} }
  for _, f in ipairs(files) do
    local hash, v = M.hash(f), (viewed or {})[f.path]
    table.insert(out.files, { file = f, hash = hash, viewed = v and (v == hash and "viewed" or "changed") or nil })
  end
  return out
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
