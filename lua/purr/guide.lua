-- guide.json (format: docs/agents.md): decode, validate (pure, used by the plugin and
-- `purr validate`), and helpers the views share: review order, tiers,
-- summaries, findings. Paths in messages are 0-based, like jq:
-- `findings[0].line: required`.
local M = {}

M.SEVERITIES = { "required", "optional", "nit" }
M.CONFIDENCES = { "confirmed", "suspected" }
M.TIERS = { "read", "skim", "trust" }
M.SIDES = { "head", "base" }
M.KINDS = { "pr", "branch", "changes" }
M.DIAGRAM_WIDTH = 76
--- Id of the "Other changes" section (hunks no guide section covers).
M.OTHER = "other"

-- Schema ---------------------------------------------------------------------
-- A field is { key, type, required?, enum?, items? (list), fields? (object) }.
-- types: string | int | list | object | any

local step = {
  { "label", "string" }, { "file", "string" }, { "line", "int" }, { "section", "string" }, { "note", "string" },
}

local section_hunk = {
  { "file", "string", required = true },
  { "start", "int", required = true },
  { "end", "int", required = true },
  { "side", "string", enum = M.SIDES },
}

local section = {
  { "id", "string", required = true },
  { "n", "int" },
  { "title", "string", required = true },
  { "tier", "string", required = true, enum = M.TIERS },
  { "tags", "list", items = { "string" } },
  { "why", "list", items = { "string" } },
  { "check", "string" },
  { "hunks", "list", required = true, items = { "object", fields = section_hunk } },
}

local file = {
  { "path", "string", required = true },
  { "tier", "string", required = true, enum = M.TIERS },
  { "summary", "string" },
  { "check", "string" },
}

local finding = {
  { "id", "string", required = true },
  { "severity", "string", required = true, enum = M.SEVERITIES },
  { "confidence", "string", enum = M.CONFIDENCES },
  { "title", "string", required = true },
  { "body", "string", required = true },
  { "suggestion", "string" },
  { "file", "string", required = true },
  { "line", "int", required = true },
  { "endLine", "int" },
  { "side", "string", enum = M.SIDES },
  { "section", "string" },
}

local root = {
  { "version", "int", required = true },
  { "target", "object", required = true, fields = {
    { "kind", "string", required = true, enum = M.KINDS },
    { "number", "int" },
    { "branch", "string" },
    { "repo", "string" },
  } },
  { "head", "string" },
  { "by", "string" },
  { "summary", "string", required = true },
  { "diagram", "string" },
  { "decisions", "list", items = { "string" } },
  { "flows", "list", items = { "object", fields = {
    { "name", "string" }, { "caption", "string" }, { "steps", "list", items = { "object", fields = step } },
  } } },
  { "sections", "list", items = { "object", fields = section } },
  { "files", "list", items = { "object", fields = file } },
  { "findings", "list", items = { "object", fields = finding } },
}

-- Shape checking ---------------------------------------------------------------

local function is_list(v) return type(v) == "table" and vim.islist(v) end
local function is_object(v) return type(v) == "table" and (next(v) == nil or not vim.islist(v)) end
local function type_name(v)
  if is_list(v) and next(v) ~= nil then return "list" end
  if type(v) == "table" then return "object" end
  return type(v)
end
local function join(path, key)
  if type(key) == "number" then return ("%s[%d]"):format(path, key - 1) end
  return path == "" and key or path .. "." .. key
end
local function list(v) return is_list(v) and v or {} end
local function str(v) return type(v) == "string" and v ~= "" end
local function int(v) return type(v) == "number" and v >= 1 and v == math.floor(v) end

local check

local function check_value(v, path, spec, out)
  local t = spec.items and "list" or spec[2] or spec[1]
  local function err(msg) table.insert(out.errors, path .. ": " .. msg) end
  if t == "any" then return end
  if t == "string" then
    if type(v) ~= "string" then return err("expected string, got " .. type_name(v)) end
    if spec.required and not v:match("%S") then return err("must not be empty") end
    if spec.enum and not vim.tbl_contains(spec.enum, v) then
      return err(("must be one of %s, got %q"):format(table.concat(spec.enum, ", "), v))
    end
  elseif t == "int" then
    if not int(v) then
      return err("expected a positive integer, got " .. (type(v) == "number" and tostring(v) or type_name(v)))
    end
  elseif t == "list" then
    if not is_list(v) then return err("expected list, got " .. type_name(v)) end
    for i, item in ipairs(v) do check_value(item, join(path, i), spec.items, out) end
  elseif t == "object" then
    if not is_object(v) then return err("expected object, got " .. type_name(v)) end
    check(v, path, spec.fields, out)
  end
end

check = function(obj, path, fields, out)
  local known = {}
  for _, f in ipairs(fields) do
    known[f[1]] = true
    local v = obj[f[1]]
    if v == nil then
      if f.required then table.insert(out.errors, join(path, f[1]) .. ": required") end
    else
      check_value(v, join(path, f[1]), f, out)
    end
  end
  local unknown = {}
  for k in pairs(obj) do
    if not known[k] then table.insert(unknown, tostring(k)) end
  end
  table.sort(unknown)
  for _, k in ipairs(unknown) do table.insert(out.warnings, join(path, k) .. ": unknown field") end
end

--- Validate the shape of a decoded guide (no diff needed).
--- Returns { errors = {..}, warnings = {..} }.
function M.validate(g)
  local out = { errors = {}, warnings = {} }
  if not is_object(g) then
    table.insert(out.errors, "guide: expected object, got " .. type_name(g))
    return out
  end
  check(g, "", root, out)
  local function err(p, msg) table.insert(out.errors, p .. ": " .. msg) end
  if g.version ~= nil and g.version ~= 2 then err("version", "must be 2, got " .. tostring(g.version)) end
  local t = g.target
  if is_object(t) then
    if t.kind == "pr" and t.number == nil then err("target.number", "required for a pr target") end
    if t.kind == "branch" and t.branch == nil then err("target.branch", "required for a branch target") end
  end
  if type(g.diagram) == "string" then
    for i, line in ipairs(vim.split(g.diagram, "\n", { plain = true })) do
      local w = vim.fn.strdisplaywidth(line)
      if w > M.DIAGRAM_WIDTH then
        table.insert(out.warnings, ("diagram: line %d is %d columns wide; it wraps past %d"):format(i, w, M.DIAGRAM_WIDTH))
      end
    end
  end
  local paths, ids, sids, ns = {}, {}, {}, {}
  for i, sc in ipairs(list(g.sections)) do
    local p = join("sections", i)
    if is_object(sc) then
      if str(sc.id) then
        if sc.id == M.OTHER then
          err(p .. ".id", ("%q is reserved for Other changes"):format(sc.id))
        elseif sids[sc.id] then
          err(p .. ".id", ("duplicate id %q (also %s)"):format(sc.id, sids[sc.id]))
        else
          sids[sc.id] = p
        end
      end
      if int(sc.n) then
        if ns[sc.n] then table.insert(out.warnings, ("%s.n: %d is also used by %s"):format(p, sc.n, ns[sc.n])) else ns[sc.n] = p end
      end
      if is_list(sc.hunks) and #sc.hunks == 0 then err(p .. ".hunks", "must not be empty") end
      for j, h in ipairs(list(sc.hunks)) do
        if is_object(h) and int(h.start) and int(h["end"]) and h["end"] < h.start then
          err(join(join(p, "hunks"), j) .. ".end", ("%d is before start %d"):format(h["end"], h.start))
        end
      end
    end
  end
  local function section_ref(p, v)
    if str(v) and not sids[v] then err(p .. ".section", ("no section with id %q"):format(v)) end
  end
  for i, fl in ipairs(list(g.flows)) do
    for j, s in ipairs(is_object(fl) and list(fl.steps) or {}) do
      if is_object(s) then section_ref(join(join(join("flows", i), "steps"), j), s.section) end
    end
  end
  for i, f in ipairs(list(g.files)) do
    if is_object(f) and str(f.path) then
      if paths[f.path] then
        err(join("files", i) .. ".path", ("duplicate path %q (also %s)"):format(f.path, paths[f.path]))
      else
        paths[f.path] = join("files", i)
      end
    end
  end
  for i, f in ipairs(list(g.findings)) do
    local p = join("findings", i)
    if is_object(f) then
      if str(f.id) then
        if ids[f.id] then err(p .. ".id", ("duplicate id %q (also %s)"):format(f.id, ids[f.id])) else ids[f.id] = p end
      end
      if int(f.line) and int(f.endLine) and f.endLine < f.line then
        err(p .. ".endLine", ("%d is before line %d"):format(f.endLine, f.line))
      end
      section_ref(p, f.section)
    end
  end
  return out
end

--- The target of a guide matches the open target `t` (target.json)?
local function same_target(gt, t)
  if gt.kind ~= t.kind then return false end
  if t.kind == "pr" then return gt.number == t.number end
  if t.kind == "branch" then return gt.branch == t.branch end
  return true
end

local function describe(t)
  if t.kind == "pr" then return "PR #" .. tostring(t.number) end
  if t.kind == "branch" then return "branch " .. tostring(t.branch) end
  return "uncommitted changes"
end

--- The diff rules of the guide format (docs/agents.md), on top of validate(). Pure: the caller supplies
--- ctx = {
---   target = target.json (kind, number, branch, headOid),
---   files = parsed diff (git.diff, 3 lines of context),
---   line_count = function(path, side) -> lines, or nil if missing on that side,
--- }
--- Returns { errors, warnings }. Tolerates a malformed guide.
function M.check_diff(g, ctx)
  local out = { errors = {}, warnings = {} }
  local function err(p, msg) table.insert(out.errors, p .. ": " .. msg) end
  local function warn(p, msg) table.insert(out.warnings, p .. ": " .. msg) end
  if not is_object(g) then return out end
  local git = require("purr.git")
  local idx = git.index(ctx.files)
  local t = ctx.target

  if is_object(g.target) and str(g.target.kind) and not same_target(g.target, t) then
    err("target", ("written for %s, but the open target is %s"):format(describe(g.target), describe(t)))
  end
  if str(g.head) and t.headOid and not vim.startswith(t.headOid, g.head) then
    warn("head", ("%s is not the current head %s: the guide was written for an older version")
      :format(g.head:sub(1, 12), t.headOid:sub(1, 12)))
  end

  local function in_diff(path) return idx.head[path] or idx.base[path] end
  for i, f in ipairs(list(g.files)) do
    if is_object(f) and str(f.path) and not in_diff(f.path) then
      err(join("files", i) .. ".path", f.path .. " is not in the diff")
    end
  end

  local function check_line(p, path, side, n, key)
    local count = ctx.line_count(path, side)
    if not count then
      err(p .. ".side", ("%s does not exist on the %s side"):format(path, side))
      return false
    end
    if n > count then
      err(p .. "." .. key, ("line %d is past the end of %s (%d lines, %s side)"):format(n, path, count, side))
      return false
    end
    return true
  end

  for i, sc in ipairs(list(g.sections)) do
    for j, h in ipairs(is_object(sc) and list(sc.hunks) or {}) do
      local p = join(join(join("sections", i), "hunks"), j)
      if is_object(h) and str(h.file) and int(h.start) and int(h["end"]) and h["end"] >= h.start then
        local side = h.side == "base" and "base" or "head"
        local f = idx[side][h.file]
        if not in_diff(h.file) then
          err(p .. ".file", h.file .. " is not in the diff")
        elseif not f then
          err(p .. ".side", ("%s is %s; use side %q"):format(h.file, side == "base" and "added" or "deleted",
            side == "base" and "head" or "base"))
        elseif check_line(p, h.file, side, h["end"], "end") and #M.hunks_in(f, side, h.start, h["end"]) == 0 then
          err(p, ("%s:%d-%d (%s side) misses every diff hunk of the file"):format(h.file, h.start, h["end"], side))
        end
      end
    end
  end

  for i, fd in ipairs(list(g.findings)) do
    local p = join("findings", i)
    if is_object(fd) and str(fd.file) and int(fd.line) then
      local side = fd.side == "base" and "base" or "head"
      local last = int(fd.endLine) and fd.endLine or fd.line
      if not in_diff(fd.file) then
        err(p .. ".file", fd.file .. " is not in the diff")
      elseif check_line(p, fd.file, side, fd.line, "line") and (last == fd.line or check_line(p, fd.file, side, last, "endLine")) then
        local f = idx[side][fd.file]
        if not (f and git.in_hunk(f, side, fd.line, last)) then
          local range = last == fd.line and tostring(fd.line) or fd.line .. "-" .. last
          warn(p, ("%s:%s is not inside one diff hunk (%s side), so it cannot be an inline GitHub comment")
            :format(fd.file, range, side))
        end
      end
    end
  end
  return out
end

--- Decode JSON text. Returns guide or nil, error message.
function M.decode(text)
  local ok, g = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  if not ok then return nil, "invalid JSON: " .. tostring(g):gsub("^.-:%d+: ", "") end
  return g
end

--- validate + check_diff on decoded `g`. Returns { errors, warnings }.
function M.check(g, ctx)
  local res = M.validate(g)
  local d = M.check_diff(g, ctx)
  vim.list_extend(res.errors, d.errors)
  vim.list_extend(res.warnings, d.warnings)
  return res
end

--- Decode and check guide JSON `text` for target `t` in `top` with diff
--- `files`, reading line counts from git or the working tree. Returns guide
--- (nil when invalid) and { errors, warnings }.
function M.check_text(top, t, files, text)
  local g, derr = M.decode(text)
  if not g then return nil, { errors = { "guide.json: " .. derr }, warnings = {} } end
  return M.check_guide(top, t, files, g)
end

--- check_text on a decoded guide `g`.
function M.check_guide(top, t, files, g)
  local git = require("purr.git")
  local function line_count(p, side)
    if side == "base" then return git.line_count(top, t.base, p) end
    if t.head then return git.line_count(top, t.headOid or t.head, p) end
    if vim.fn.filereadable(top .. "/" .. p) == 0 then return nil end
    return #vim.fn.readfile(top .. "/" .. p)
  end
  local res = M.check(g, { target = t, files = files, line_count = line_count })
  return #res.errors == 0 and g or nil, res
end

-- Submitting (purr guide, :Purr guide) ------------------------------------------------

--- A guide's `target` for target.json `t`.
function M.target_of(t)
  if t.kind == "pr" then return { kind = "pr", number = t.number } end
  if t.kind == "branch" then return { kind = "branch", branch = t.branch } end
  return { kind = "changes" }
end

--- The id of diff hunk `j` of file `f`, as `purr context` prints it: "path#j".
function M.hunk_id(f, j) return (f.status == "deleted" and f.old_path or f.path) .. "#" .. j end

--- The side and line range a diff hunk covers: its head lines, or its base
--- lines when it only removes (and in a deleted file).
function M.hunk_range(f, h)
  if f.status == "deleted" or h.head.count == 0 then
    return "base", h.base.start, h.base.start + math.max(h.base.count, 1) - 1
  end
  return "head", h.head.start, h.head.start + h.head.count - 1
end

local LISTS_BY_ID = { sections = "id", findings = "id", files = "path" }

--- Merge guide `part` into guide `base` (pure, both decoded): `sections`,
--- `findings` and `files` replace the entry with the same id (path) or are
--- added; `flows` and `decisions` are added; any other field replaces.
function M.merge(base, part)
  local out = vim.deepcopy(base)
  for k, v in pairs(part) do
    local key = LISTS_BY_ID[k]
    if (key or k == "flows" or k == "decisions") and is_list(v) and is_list(out[k]) then
      for _, item in ipairs(v) do
        local at
        for i, old in ipairs(key and out[k] or {}) do
          if is_object(old) and is_object(item) and item[key] ~= nil and old[key] == item[key] then at = i end
        end
        if at then out[k][at] = item else table.insert(out[k], item) end
      end
    else
      out[k] = v
    end
  end
  return out
end

--- Expand the shorthand a submitted guide may use into the guide.json format
--- (docs/agents.md). Pure. Fills `version`, `target` and `head` (target.json
--- `t`) when missing; gives sections without an id `s<n>` and findings
--- without one `F<n>`; and turns a section hunk given as a string, "path#j"
--- (diff hunk j of the file, numbered as `purr context` prints them) or
--- "path" (every hunk of the file), into { file, start, end, side }.
--- Returns the guide (a copy) and a list of errors for references that name
--- no hunk. Leaves what it does not recognise for M.check to report.
function M.expand(g, t, files)
  if not is_object(g) then return g, {} end
  g = vim.deepcopy(g)
  local errors = {}
  if g.version == nil then g.version = 2 end
  if g.target == nil then g.target = M.target_of(t) end
  if g.head == nil and t.headOid then g.head = t.headOid end
  local function fill_ids(items, prefix)
    local used, n = {}, 0
    for _, x in ipairs(items) do
      if is_object(x) and str(x.id) then
        used[x.id] = true
        n = math.max(n, tonumber(x.id:match("^" .. prefix .. "(%d+)$")) or 0)
      end
    end
    for _, x in ipairs(items) do
      if is_object(x) and x.id == nil then
        repeat n = n + 1 until not used[prefix .. n]
        x.id = prefix .. n
      end
    end
  end
  fill_ids(list(g.sections), "s")
  fill_ids(list(g.findings), "F")
  local idx = require("purr.git").index(files)
  for i, sc in ipairs(list(g.sections)) do
    if is_object(sc) and is_list(sc.hunks) then
      local hunks = {}
      for j, h in ipairs(sc.hunks) do
        if type(h) ~= "string" then
          table.insert(hunks, h)
        else
          local path, n = h:match("^(.-)#(%d+)$")
          path = path or h
          local f = idx.head[path] or idx.base[path]
          local p = join(join(join("sections", i), "hunks"), j)
          if not f then
            table.insert(errors, ("%s: %s is not in the diff"):format(p, path))
          elseif n and not f.hunks[tonumber(n)] then
            table.insert(errors, ("%s: %s has %d hunk%s, no #%s"):format(p, path, #f.hunks, #f.hunks == 1 and "" or "s", n))
          else
            for k, dh in ipairs(f.hunks) do
              if not n or k == tonumber(n) then
                local side, s, e = M.hunk_range(f, dh)
                local file = side == "base" and f.old_path or f.path
                table.insert(hunks, { file = file, start = s, ["end"] = e, side = side == "base" and "base" or nil })
              end
            end
          end
        end
      end
      sc.hunks = hunks
    end
  end
  return g, errors
end

--- A guide submitted as JSON `text` (purr guide, :Purr guide) for target `t`
--- in `top` with diff `files`: decoded, merged into `opts.base` (the current
--- guide) when given, expanded (M.expand) and checked. Returns the guide to
--- write (nil when there are errors) and { errors, warnings }.
function M.submit(top, t, files, text, opts)
  opts = opts or {}
  local g, derr = M.decode(text)
  if not g then return nil, { errors = { derr }, warnings = {} } end
  if opts.base and is_object(g) then g = M.merge(opts.base, g) end
  local xerrors
  g, xerrors = M.expand(g, t, files)
  local res
  g, res = M.check_guide(top, t, files, g)
  res.errors = vim.list_extend(xerrors, res.errors)
  if #res.errors > 0 then g = nil end
  return g, res
end

--- A guide as JSON text, the way purr writes guide.json.
function M.encode(g)
  return (vim.json.encode(g):gsub("\\/", "/"))
end

--- Read `.purr/<key>/guide.json` for target `t` in `top` with diff `files`.
--- Returns guide (nil when absent or invalid), result ({ errors, warnings },
--- nil when there is no guide file).
function M.load(top, t, files)
  local path = require("purr.store").dir(top, t.key) .. "/guide.json"
  local fh = io.open(path, "r")
  if not fh then return nil, nil end
  local text = fh:read("*a")
  fh:close()
  return M.check_text(top, t, files, text)
end

-- Helpers for the views (assume a valid guide) ------------------------------------

--- The guide's `files[]` entry for a diff file (by head or old path), or nil.
function M.entry(g, f)
  if not g then return nil end
  for _, e in ipairs(g.files or {}) do
    if e.path == f.path or e.path == f.old_path then return e end
  end
end

--- Tier of diff file `f`: read | skim | trust, or nil when the guide does not list it.
function M.tier(g, f)
  local e = M.entry(g, f)
  return e and e.tier
end

--- Review order: the diff files (git.diff entries, path order)
--- sorted as the guide's `files[]` lists them, tier `read` first, then files
--- the guide does not list (path order), then `skim`/`trust`. Without a
--- guide, `files` unchanged. Returns a new list; both views use it.
function M.order(g, files)
  if not (g and g.files and #g.files > 0) then return { unpack(files) } end
  local rank = {}
  for i, e in ipairs(g.files) do rank[e.path] = i end
  local keyed = {}
  for i, f in ipairs(files) do
    local r = rank[f.path] or rank[f.old_path]
    local e = r and g.files[r]
    local group = not e and 2 or (e.tier == "read" and 1 or 3)
    table.insert(keyed, { f = f, group = group, r = r or 0, i = i })
  end
  table.sort(keyed, function(a, b)
    if a.group ~= b.group then return a.group < b.group end
    if a.r ~= b.r then return a.r < b.r end
    return a.i < b.i
  end)
  return vim.tbl_map(function(k) return k.f end, keyed)
end

--- The group a file goes under: "read" ("To read") or "other" ("Skim or trust").
function M.group(g, f)
  local tier = M.tier(g, f)
  return (tier == "skim" or tier == "trust") and "other" or "read"
end

local severity_rank = { required = 1, optional = 2, nit = 3 }

--- Findings ranked by severity, keeping guide order within a severity.
function M.sorted_findings(g)
  local l = {}
  for i, f in ipairs(g and g.findings or {}) do l[i] = { f = f, i = i } end
  table.sort(l, function(a, b)
    local sa, sb = severity_rank[a.f.severity], severity_rank[b.f.severity]
    if sa ~= sb then return sa < sb end
    return a.i < b.i
  end)
  return vim.tbl_map(function(x) return x.f end, l)
end

--- Findings on diff file `f` (by head or old path), guide order.
function M.findings_for(g, f)
  return vim.tbl_filter(function(x) return x.file == f.path or x.file == f.old_path end, g and g.findings or {})
end

--- The comment a finding was promoted to (review.comments with `finding = id`).
function M.promoted(review, id)
  for _, c in ipairs(review.comments or {}) do
    if c.finding == id then return c end
  end
end

--- Is the finding still open (not dismissed, not promoted)?
function M.open(review, f)
  return not (review.dismissed or {})[f.id] and not M.promoted(review, f.id)
end

-- Sections ---------------------------------------------------------------

--- Indexes of the diff hunks of `f` whose lines on `side` overlap [s, e].
function M.hunks_in(f, side, s, e)
  local out = {}
  for j, h in ipairs(f.hunks) do
    local r = h[side == "base" and "base" or "head"]
    if r.count > 0 and r.start <= e and r.start + r.count - 1 >= s then table.insert(out, j) end
  end
  return out
end

--- The reading order of a valid guide with `sections` over the diff `files`
--- (git.diff entries, in the order the views show them). Returns nil without
--- sections, else a list of
---   { id, n, title, tier, tags, why, check, other = true?, group = "read"|"other",
---     parts = { { file = i (index into files), hunks = { j, ... } } } }
--- in display order: `read` sections, then `skim`/`trust`, each in guide
--- order, then "Other changes" (id M.OTHER) for the hunks (and files without
--- hunks) no section covers, in `files` order. A diff hunk can be in several
--- sections. Parts follow the order the section names the files; hunks
--- within a part are in diff order.
function M.sections(g, files)
  if not (g and g.sections and #g.sections > 0) then return nil end
  local idx = require("purr.git").index(files)
  local pos = {}
  for i, f in ipairs(files) do pos[f] = i end
  local covered, read, other = {}, {}, {}
  for _, sc in ipairs(g.sections) do
    local parts, by_file = {}, {}
    for _, h in ipairs(sc.hunks) do
      local side = h.side == "base" and "base" or "head"
      local f = idx[side][h.file]
      local i = f and pos[f]
      if i then
        local part = by_file[i]
        if not part then
          part = { file = i, hunks = {}, set = {} }
          by_file[i] = part
          table.insert(parts, part)
        end
        for _, j in ipairs(M.hunks_in(f, side, h.start, h["end"])) do
          part.set[j] = true
          covered[i .. ":" .. j] = true
        end
      end
    end
    for _, part in ipairs(parts) do
      for j in pairs(part.set) do table.insert(part.hunks, j) end
      table.sort(part.hunks)
      part.set = nil
    end
    local s = { id = sc.id, n = sc.n, title = sc.title, tier = sc.tier, tags = sc.tags, why = sc.why,
      check = sc.check, parts = vim.tbl_filter(function(p) return #p.hunks > 0 end, parts) }
    s.group = sc.tier == "read" and "read" or "other"
    table.insert(s.group == "read" and read or other, s)
  end
  local rest = {}
  for i, f in ipairs(files) do
    local part = { file = i, hunks = {} }
    for j in ipairs(f.hunks) do
      if not covered[i .. ":" .. j] then table.insert(part.hunks, j) end
    end
    if #part.hunks > 0 or #f.hunks == 0 then table.insert(rest, part) end
  end
  local out = vim.list_extend(read, other)
  if #rest > 0 then
    table.insert(out, { id = M.OTHER, title = "Other changes", other = true, group = "other", parts = rest })
  end
  return out
end

--- Section hunks in reading order, for next/prev in real files:
--- { { section = k, file = i, hunk = j? } } over M.sections'
--- result (`hunk` is nil for a file without hunks). A file can come up more
--- than once.
function M.steps(secs)
  local out = {}
  for k, s in ipairs(secs or {}) do
    for _, p in ipairs(s.parts) do
      if #p.hunks == 0 then table.insert(out, { section = k, file = p.file }) end
      for _, j in ipairs(p.hunks) do table.insert(out, { section = k, file = p.file, hunk = j }) end
    end
  end
  return out
end

--- Findings in section `s` (M.sections entry) over `files`: those naming it,
--- and those whose line lies in one of its hunks.
function M.findings_in(g, s, files)
  local out = {}
  for _, fd in ipairs(g and g.findings or {}) do
    local hit = fd.section == s.id
    for _, p in ipairs(s.parts) do
      local f = files[p.file]
      if not hit and (fd.file == f.path or fd.file == f.old_path) then
        local side = fd.side == "base" and "base" or "head"
        for _, j in ipairs(p.hunks) do
          local r = f.hunks[j][side]
          if r.count > 0 and fd.line >= r.start and fd.line < r.start + r.count then hit = true end
        end
      end
    end
    if hit then table.insert(out, fd) end
  end
  return out
end

return M
