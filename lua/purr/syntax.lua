-- Syntax highlighting and word diff in the diff buffer: parse each file's base and head contents with its treesitter parser and copy the
-- captures onto the diff lines as extmarks, under the add/remove tints; emphasise
-- the changed words of paired removed/added lines. Diff lines keep their
-- `+`/`-`/` ` prefix, so columns shift by one.
local git = require("purr.git")

local M = {}

local ns = vim.api.nvim_create_namespace("purr.syntax")
M.ns = ns

-- below the add/remove tints (110, diffview.lua) and the word diff above them
local SYNTAX_PRIORITY, WORD_PRIORITY = 100, 4200

function M.set_highlights()
  local dv = require("purr.diffview")
  local function get(name) return vim.api.nvim_get_hl(0, { name = name, link = false }) end
  local normal = get("Normal").bg
  -- the bright Added/Removed text colour, lightly mixed in: clearly above the tint
  local function strong(group, diff)
    local c = get(group).fg or get(diff).bg
    if not (vim.o.termguicolors and c) then return nil end
    return normal and dv.blend(c, normal, 0.28) or c
  end
  local add, del = strong("Added", "DiffAdd"), strong("Removed", "DiffDelete")
  vim.api.nvim_set_hl(0, "PurrAddedText", add and { bg = add, default = true } or { link = "DiffText", default = true })
  vim.api.nvim_set_hl(0, "PurrRemovedText", del and { bg = del, default = true } or { link = "DiffText", default = true })
end

-- Syntax ----------------------------------------------------------------------------

--- The treesitter language for `path` (with `lines` for content detection), or nil.
local function lang_for(path, lines)
  local ft = vim.filetype.match({ filename = path, contents = lines })
  local lang = ft and vim.treesitter.language.get_lang(ft) or ft
  if not lang then return nil end
  -- language.add returns nothing on 0.10 (true or nil+error from 0.11), so ask
  -- whether the parser loaded instead of trusting its return value.
  pcall(vim.treesitter.language.add, lang)
  return pcall(vim.treesitter.language.inspect, lang) and lang or nil
end

--- Highlight extmarks for `lines` as { row (0-based), col, end_col, group }
--- per source line, or nil without a parser or highlights query.
function M.captures(path, lines)
  if not lines or #lines == 0 then return nil end
  local lang = lang_for(path, lines)
  if not lang then return nil end
  local text = table.concat(lines, "\n")
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
  if not ok or not parser then return nil end
  if not pcall(function() parser:parse(true) end) then return nil end
  local out = {}
  parser:for_each_tree(function(tree, lt)
    local q = vim.treesitter.query.get(lt:lang(), "highlights")
    if not q then return end
    for id, node in q:iter_captures(tree:root(), text) do
      local name = q.captures[id]
      if not (name:find("^_") or name == "spell" or name == "nospell" or name == "conceal") then
        local group = "@" .. name .. "." .. lt:lang()
        local sr, sc, er, ec = node:range()
        for r = sr, er do
          local line = lines[r + 1]
          if line then
            local s, e = r == sr and sc or 0, r == er and ec or #line
            if e > s then
              out[r] = out[r] or {}
              table.insert(out[r], { s, math.min(e, #line), group })
            end
          end
        end
      end
    end
  end)
  return out
end

--- Base and head contents of a diff file, from git or disk.
local function contents(st, f)
  local t, top = st.session.target, st.session.top
  local base, head
  if f.status ~= "added" then base = git.show(top, t.base, f.old_path or f.path) end
  if f.status ~= "deleted" then
    if st.from_disk then
      local path = top .. "/" .. f.path
      head = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or nil
    else
      head = git.show(top, t.headOid or t.head, f.path)
    end
  end
  return base, head
end

local function mark(buf, l, col, end_col, group, prio)
  pcall(vim.api.nvim_buf_set_extmark, buf, ns, l, col, { end_col = end_col, hl_group = group,
    priority = prio, strict = false })
end

-- Word diff -------------------------------------------------------------------------

--- Tokens of `s`: word runs, space runs, single other characters.
local function tokens(s)
  local out, i = {}, 1
  while i <= #s do
    local _, e = s:find("^[%w_]+", i)
    if not e then _, e = s:find("^%s+", i) end
    if not e then _, e = s:find("^[\128-\255][\128-\191]*", i) end
    e = e or i
    table.insert(out, s:sub(i, e))
    i = e + 1
  end
  return out
end

--- Changed byte ranges of `a` and `b` (no prefix) as { {s, e} }, 0-based, end
--- exclusive, and the changed share; nil when the lines share too little for
--- emphasis to help.
function M.word_diff(a, b)
  local ta, tb = tokens(a), tokens(b)
  if #ta == 0 or #tb == 0 then return nil end
  local function join(t)
    -- vim.diff works on lines: one token per line (escape newlines just in case)
    return table.concat(vim.tbl_map(function(x) return (x:gsub("\n", " ")) end, t), "\n") .. "\n"
  end
  local hunks = vim.diff(join(ta), join(tb), { result_type = "indices" })
  local function offsets(t)
    local o, pos = {}, 0
    for k, x in ipairs(t) do o[k] = pos; pos = pos + #x end
    o[#t + 1] = pos
    return o
  end
  local oa, ob = offsets(ta), offsets(tb)
  local ra, rb, changed = {}, {}, 0
  for _, h in ipairs(hunks) do
    local sa, ca, sb, cb = unpack(h)
    -- count == 0: insertion after token `start`
    if ca > 0 then
      table.insert(ra, { oa[sa], oa[sa + ca] })
      changed = changed + oa[sa + ca] - oa[sa]
    end
    if cb > 0 then
      table.insert(rb, { ob[sb], ob[sb + cb] })
      changed = changed + ob[sb + cb] - ob[sb]
    end
  end
  local total = #a + #b
  local ratio = total > 0 and changed / total or 1
  if #hunks == 0 or ratio > 0.5 then return nil end
  return ra, rb, ratio
end

local word_span

--- Word diff marks on paired runs of removed then added lines (every span
--- of file entry `e`).
local function word_marks(buf, m, e)
  for _, sp in ipairs(e.spans or { e }) do word_span(buf, m, sp) end
end

word_span = function(buf, m, e)
  local l = e.start
  while l <= e.stop do
    if m.rows[l].kind == "del" then
      local d0 = l
      while m.rows[l] and m.rows[l].kind == "del" do l = l + 1 end
      local a0 = l
      while m.rows[l] and m.rows[l].kind == "add" do l = l + 1 end
      -- pair each removed line with the most similar added line after the
      -- previous pair (bounded, so a huge block stays cheap)
      local next_add = a0
      for d = d0, a0 - 1 do
        local best
        for a = next_add, math.min(l - 1, next_add + 8) do
          local ra, rb, ratio = M.word_diff(m.lines[d]:sub(2), m.lines[a]:sub(2))
          if ra and (not best or ratio < best[4]) then best = { a, ra, rb, ratio } end
          if best and best[4] < 0.25 then break end
        end
        if best then
          for _, r in ipairs(best[2]) do mark(buf, d - 1, r[1] + 1, r[2] + 1, "PurrRemovedText", WORD_PRIORITY) end
          for _, r in ipairs(best[3]) do mark(buf, best[1] - 1, r[1] + 1, r[2] + 1, "PurrAddedText", WORD_PRIORITY) end
          next_add = best[1] + 1
        end
      end
    else
      l = l + 1
    end
  end
end

-- Apply -----------------------------------------------------------------------------

--- Syntax and word diff marks for file entry `i` of the model.
function M.file(st, i)
  local m, e = st.model, st.model.files[i]
  local f = e.file
  if not f.binary and #f.hunks > 0 then
    local base, head = contents(st, f)
    local cap = { base = M.captures(f.old_path or f.path, base), head = M.captures(f.path, head) }
    for _, sp in ipairs(e.spans or { e }) do for l = sp.start, sp.stop do
      local r = m.rows[l]
      local side = r.kind == "del" and "base" or (r.kind == "add" or r.kind == "ctx") and "head"
      local n = side and (side == "base" and r.old or r.new)
      local marks = n and cap[side] and cap[side][n - 1]
      for _, c in ipairs(marks or {}) do mark(st.buf, l - 1, c[1] + 1, c[2] + 1, c[3], SYNTAX_PRIORITY) end
    end end
  end
  word_marks(st.buf, m, e)
end

--- Redo every file's marks after the diff buffer was (re)drawn.
function M.apply(st)
  vim.api.nvim_buf_clear_namespace(st.buf, ns, 0, -1)
  for i in ipairs(st.model.files) do M.file(st, i) end
end

--- Word diff for side-by-side: a removed line on the left (model `L`, buffer
--- `lb`) pairs with the added line beside it on the right (`R`, `rb`).
function M.split_words(lb, L, rb, R)
  for l, r in ipairs(L.rows) do
    if r.kind == "del" and R.rows[l].kind == "add" then
      local ra, rr = M.word_diff(L.lines[l]:sub(2), R.lines[l]:sub(2))
      for _, x in ipairs(ra or {}) do mark(lb, l - 1, x[1] + 1, x[2] + 1, "PurrRemovedText", WORD_PRIORITY) end
      for _, x in ipairs(rr or {}) do mark(rb, l - 1, x[1] + 1, x[2] + 1, "PurrAddedText", WORD_PRIORITY) end
    end
  end
end

return M
