-- `purr context` (docs/agents.md): what an agent needs to know about a review before it writes a guide or
-- addresses comments, in a few lines: the target, where the code and the diff are, the state of the guide and
-- the comments, and every file changed with its hunks numbered the way `purr guide` takes them ("path#n").
-- Pure: cli.lua gathers the facts.
local guide = require("purr.guide")

local M = {}

local STATUS = { added = "A", deleted = "D", modified = "M", renamed = "R" }

local function short(oid) return oid and oid:sub(1, 12) end

--- The hunks of diff file `f`: { { id, side, start, end } }.
function M.hunks(f)
  local out = {}
  for j, h in ipairs(f.hunks or {}) do
    local side, s, e = guide.hunk_range(f, h)
    table.insert(out, { id = guide.hunk_id(f, j), side = side, start = s, ["end"] = e })
  end
  return out
end

--- One line per file: "M path +3 -1  #1 10-14, #2 base 30-31".
function M.file_line(f)
  local name = f.status == "deleted" and f.old_path or f.path
  if f.status == "renamed" then name = ("%s ← %s"):format(f.path, f.old_path) end
  local parts = { STATUS[f.status] or "M", name }
  if f.binary then
    table.insert(parts, "binary")
  else
    if f.added > 0 then table.insert(parts, "+" .. f.added) end
    if f.removed > 0 then table.insert(parts, "-" .. f.removed) end
  end
  local hs = {}
  for j, h in ipairs(M.hunks(f)) do
    local range = h.start == h["end"] and tostring(h.start) or (h.start .. "-" .. h["end"])
    table.insert(hs, ("#%d %s%s"):format(j, h.side == "base" and "base " or "", range))
  end
  local line = table.concat(parts, " ")
  if #hs > 0 then line = line .. "  " .. table.concat(hs, ", ") end
  return line
end

--- The target in one line.
function M.title(t)
  if t.kind == "pr" then return ("PR #%s %s"):format(t.number, t.title or "") end
  if t.kind == "branch" then return "branch " .. t.branch end
  return "uncommitted changes" .. (t.branch and (" on " .. t.branch) or "")
end

--- What the guide's state says: "none", "ok", or "invalid".
local function guide_line(gs)
  if not gs then return "guide: none (write one and submit it with `purr guide`)" end
  if gs.errors > 0 then
    return ("guide: invalid, %d error%s (`purr validate`): %s"):format(gs.errors, gs.errors == 1 and "" or "s", gs.first)
  end
  return ("guide: %d section%s, %d finding%s"):format(gs.sections, gs.sections == 1 and "" or "s", gs.findings,
    gs.findings == 1 and "" or "s")
end

--- The guide's state from guide.load's result: nil (none) or { errors, first, sections, findings }.
function M.guide_state(g, res)
  if not res then return nil end
  if #res.errors > 0 then return { errors = #res.errors, first = res.errors[1] } end
  return { errors = 0, sections = #(g.sections or {}), findings = #(g.findings or {}) }
end

--- The context as lines. ctx = { target (target.json), files (parsed diff), dir, diff (path of diff.patch),
--- code (where the head's files are: a path, or nil when only `git show` has them), guide (M.guide_state),
--- open (open comments), github (unresolved GitHub threads, or nil when not fetched) }.
function M.lines(ctx)
  local t = ctx.target
  local out = { M.title(t) }
  local head = t.headOid and short(t.headOid) or "working tree"
  table.insert(out, ("base %s (%s) → head %s"):format(short(t.base) or "?", t.baseRef or "?", head))
  if ctx.code then
    table.insert(out, "code: " .. ctx.code)
  else
    table.insert(out, ("code: not on disk; read it with `git show %s:<path>`"):format(short(t.headOid)))
  end
  table.insert(out, "dir: " .. ctx.dir)
  table.insert(out, "diff: " .. ctx.diff)
  table.insert(out, guide_line(ctx.guide))
  table.insert(out, ("comments: %d open%s"):format(ctx.open, ctx.open > 0 and " (`purr comments`)" or ""))
  if ctx.github then
    table.insert(out, ("github: %d unresolved thread%s%s"):format(ctx.github, ctx.github == 1 and "" or "s",
      ctx.github > 0 and " (`purr comments --github`)" or ""))
  end
  table.insert(out, ("files (%d; hunk n of a file is \"path#n\", head lines unless marked base):"):format(#ctx.files))
  for _, f in ipairs(ctx.files) do table.insert(out, M.file_line(f)) end
  return out
end

--- The context as a table, for --json.
function M.json(ctx)
  local t = ctx.target
  local files = {}
  for _, f in ipairs(ctx.files) do
    table.insert(files, { path = f.status == "deleted" and f.old_path or f.path,
      old_path = f.status == "renamed" and f.old_path or nil, status = f.status, binary = f.binary or nil,
      added = f.added, removed = f.removed, hunks = M.hunks(f) })
  end
  return {
    target = { kind = t.kind, key = t.key, number = t.number, branch = t.branch, title = t.title, url = t.url,
      base = t.base, baseRef = t.baseRef, head = t.headOid },
    code = ctx.code, dir = ctx.dir, diff = ctx.diff, guide = ctx.guide, open = ctx.open, github = ctx.github,
    files = files,
  }
end

return M
