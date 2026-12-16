-- guide.json: the validator (pure), review order, and the guide in the views
-- (headless on the demo repo with fixtures/demo-guide.json).
local guide = require("purr.guide")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local demo = vim.json.decode(table.concat(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), "\n"))

local function errs(g) return guide.validate(g).errors end
local function warns(g) return guide.validate(g).warnings end
local function with(fn)
  local g = vim.deepcopy(demo)
  fn(g)
  return g
end

-- A diff with one modified file (head lines 10-12 in a hunk), one deleted, one added.
local files = {
  { path = "a.py", old_path = "a.py", status = "modified",
    hunks = { { base = { start = 10, count = 2 }, head = { start = 10, count = 3 } } } },
  { path = "gone.py", old_path = "gone.py", status = "deleted",
    hunks = { { base = { start = 1, count = 4 }, head = { start = 0, count = 0 } } } },
  { path = "new.py", old_path = "new.py", status = "added",
    hunks = { { base = { start = 0, count = 0 }, head = { start = 1, count = 5 } } } },
}
local lens = { head = { ["a.py"] = 40, ["new.py"] = 5 }, base = { ["a.py"] = 39, ["gone.py"] = 4 } }
local ctx = { target = { kind = "branch", branch = "x", headOid = "abcdef1234567890" }, files = files,
  line_count = function(p, side) return lens[side][p] end }
local function g0(extra)
  return vim.tbl_extend("force", { version = 2, target = { kind = "branch", branch = "x" }, summary = "s" }, extra or {})
end
local function finding(extra)
  return vim.tbl_extend("force", { id = "F1", severity = "nit", title = "t", body = "b", file = "a.py", line = 11 }, extra or {})
end
local function diff_errs(g) return guide.check(g, ctx).errors end
local function diff_warns(g) return guide.check(g, ctx).warnings end

describe("guide.validate", function()
  it("accepts the demo guide", function()
    assert.equal({ errors = {}, warnings = {} }, guide.validate(demo))
  end)
  it("requires version, target and summary", function()
    assert.equal({ "summary: required", "target: required", "version: required" }, (function()
      local e = errs({}); table.sort(e); return e end)())
    assert.equal({ "guide: expected object, got list" }, errs({ 1, 2 }))
  end)
  it("checks types and enums", function()
    assert.equal({ "version: must be 2, got 1" }, errs(with(function(g) g.version = 1 end)))
    assert.equal({ "summary: expected string, got number" }, errs(with(function(g) g.summary = 3 end)))
    assert.equal({ 'files[1].tier: must be one of read, skim, trust, got "deep"' },
      errs(with(function(g) g.files[2].tier = "deep" end)))
    assert.equal({ 'findings[0].severity: must be one of required, optional, nit, got "high"' },
      errs(with(function(g) g.findings[1].severity = "high" end)))
    assert.equal({ "findings[0].line: expected a positive integer, got 0" },
      errs(with(function(g) g.findings[1].line = 0 end)))
    assert.equal({ "files[0].path: required" }, errs(with(function(g) g.files[1].path = nil end)))
    assert.equal({ "findings[0].title: required" }, errs(with(function(g) g.findings[1].title = nil end)))
    assert.equal({ "decisions: expected list, got string" }, errs(with(function(g) g.decisions = "x" end)))
  end)
  it("checks the target shape", function()
    assert.equal({ "target.number: required for a pr target" }, errs(with(function(g) g.target = { kind = "pr" } end)))
    assert.equal({ "target.branch: required for a branch target" }, errs(with(function(g) g.target = { kind = "branch" } end)))
  end)
  it("rejects duplicate paths and ids, and a range ending before it starts", function()
    assert.equal({ 'files[1].path: duplicate path "app/handlers/notebooks.py" (also files[0])' },
      errs(with(function(g) g.files[2].path = g.files[1].path end)))
    assert.equal({ 'findings[1].id: duplicate id "F1" (also findings[0])' },
      errs(with(function(g) g.findings[2].id = "F1" end)))
    assert.equal({ "findings[0].endLine: 20 is before line 27" },
      errs(with(function(g) g.findings[1].endLine = 20 end)))
  end)
  it("warns about unknown fields and a wide diagram", function()
    assert.equal({ "files[0].colour: unknown field" }, warns(with(function(g) g.files[1].colour = "red" end)))
    assert.equal({ "diagram: line 2 is 80 columns wide; it wraps past 76" },
      warns(with(function(g) g.diagram = "ok\n" .. ("x"):rep(80) end)))
  end)
  it("reports invalid JSON", function()
    local g, err = guide.decode("{ nope")
    assert.falsy(g)
    assert.matches("^invalid JSON", err)
  end)
end)

describe("guide.check_diff", function()
  it("accepts a finding inside a hunk", function()
    assert.equal({ errors = {}, warnings = {} }, guide.check(g0({ findings = { finding() } }), ctx))
  end)
  it("rejects a guide for another target", function()
    assert.equal({ "target: written for branch y, but the open target is branch x" },
      diff_errs(g0({ target = { kind = "branch", branch = "y" } })))
    assert.equal({ "target: written for PR #4, but the open target is branch x" },
      diff_errs(g0({ target = { kind = "pr", number = 4 } })))
  end)
  it("rejects files and findings not in the diff, and lines past the end", function()
    assert.equal({ "files[0].path: b.py is not in the diff" }, diff_errs(g0({ files = { { path = "b.py", tier = "read" } } })))
    assert.equal({ "findings[0].file: b.py is not in the diff" }, diff_errs(g0({ findings = { finding({ file = "b.py" }) } })))
    assert.equal({ "findings[0].line: line 41 is past the end of a.py (40 lines, head side)" },
      diff_errs(g0({ findings = { finding({ line = 41 }) } })))
    assert.equal({ "findings[0].endLine: line 9 is past the end of new.py (5 lines, head side)" },
      diff_errs(g0({ findings = { finding({ file = "new.py", line = 2, endLine = 9 }) } })))
    assert.equal({ "findings[0].side: gone.py does not exist on the head side" },
      diff_errs(g0({ findings = { finding({ file = "gone.py", line = 2 }) } })))
  end)
  it("warns about a finding outside a hunk and an older head", function()
    assert.equal({ "findings[0]: a.py:30 is not inside one diff hunk (head side), so it cannot be an inline GitHub comment" },
      diff_warns(g0({ findings = { finding({ line = 30 }) } })))
    assert.equal({ "head: 0123456 is not the current head abcdef123456: the guide was written for an older version" },
      diff_warns(g0({ head = "0123456" })))
    assert.equal({}, diff_warns(g0({ head = "abcdef1" })))
    assert.equal({}, diff_warns(g0({ findings = { finding({ file = "gone.py", line = 2, side = "base" }) } })))
  end)
end)

describe("guide.order", function()
  it("follows files[]: read first, then unlisted (path order), then skim/trust", function()
    local g = g0({ files = { { path = "gone.py", tier = "trust" }, { path = "new.py", tier = "read" } } })
    assert.equal({ "new.py", "a.py", "gone.py" }, vim.tbl_map(function(f) return f.path end, guide.order(g, files)))
    assert.equal({ "a.py", "gone.py", "new.py" }, vim.tbl_map(function(f) return f.path end, guide.order(nil, files)))
  end)
end)

-- Headless on the demo repo ------------------------------------------------------------

local purr = require("purr")
local ov = require("purr.overlay")
local panel = require("purr.panel")
local store = require("purr.store")
local cm = require("purr.comments")

local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local function git(...)
  local res = vim.system({ "git", ... }, { cwd = dir, text = true }):wait()
  assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
  return vim.trim(res.stdout)
end
git("checkout", "-q", "feature/notebook-members")
vim.cmd("runtime plugin/purr.lua")
local notify = purr.notify
local said = {}
purr.notify = function(msg, level) table.insert(said, { msg, level }) end
local key = "branch-feature-notebook-members"
local gpath = store.dir(dir, key) .. "/guide.json"
vim.fn.mkdir(store.dir(dir, key), "p")
vim.o.columns, vim.o.lines = 200, 50

local function open()
  said = {}
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr close")
  vim.cmd("silent! only")
  vim.cmd("enew")
  vim.cmd("Purr")
  vim.fn.chdir(cwd)
  return purr.session
end
local function lines(b) return vim.api.nvim_buf_get_lines(b, 0, -1, false) end
-- the panel's lines, with the ▸ current mark shown as a blank
local function tree()
  return vim.tbl_map(function(l) return (l:gsub("^( *)▸", "%1 ")) end, lines(panel.state.pst.tree.buf))
end
--- Open `path` in the code window at `line`.
local function edit(s, path, line)
  for i, f in ipairs(s.files) do
    if f.path == path then ov.open_file(i, line, true) end
  end
  assert.equal(path, vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":."):gsub("^" .. vim.pesc(dir) .. "/", ""))
end
--- The overlay's virtual line texts on 1-based line `l` of the current buffer.
local function virt_text(l)
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ov.ns, { l - 1, 0 }, { l - 1, -1 }, { details = true })) do
    for _, vl in ipairs(m[4].virt_lines or {}) do
      table.insert(out, table.concat(vim.tbl_map(function(c) return c[1] end, vl)))
    end
  end
  return out
end

local function purr_cli(...)
  local res = vim.system({ root .. "/bin/purr", ... }, { cwd = dir, text = true }):wait()
  return res.code, res.stdout .. res.stderr
end

describe("purr validate", function()
  it("fails without a guide, passes on the demo guide, fails on errors", function()
    local code = purr_cli("validate")
    assert.equal(1, code)
    vim.fn.writefile(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), gpath)
    local c2, out = purr_cli("validate")
    assert.equal(0, c2, out)
    assert.matches("^ok: .*guide.json %(0 warnings%)", out)
    local g = vim.deepcopy(demo)
    g.findings[1].line = 999
    vim.fn.writefile({ vim.json.encode(g) }, gpath)
    local c3, out3 = purr_cli("validate")
    assert.equal(1, c3)
    assert.matches("error: findings%[0%]%.line: line 999 is past the end of app/handlers/notebooks.py", out3)
  end)
end)

describe("the demo guide in real files", function()
  -- files[] order; guide sections are in sections_spec.lua
  local nosec = vim.deepcopy(demo)
  nosec.sections = nil
  vim.fn.writefile({ vim.json.encode(nosec) }, gpath)
  local s = open()

  it("orders the panel's tree by the guide, grouped", function()
    local t = tree()
    assert.equal({ "0 of 8 files viewed" }, { t[2] })
    assert.equal({ "Overview", "To read", "  M notebooks.py ●2 app/handlers", "  A authz.py app",
      "  M notebooks.py ●1 app/repo", "  A 0007_notebook_members.sql ●1 migrations", "  A test_notebooks_authz.py tests",
      "Skim or trust", "  D legacy_acl.py app · skim", "  R notebooks.md ●1 docs · skim",
      "  M api_types.py app/generated · trust" }, vim.list_slice(t, 5))
    assert.equal("app/handlers/notebooks.py", s.files[1].path)
  end)

  it("shows a file's summary and check above its first line", function()
    local function joined() return table.concat(vim.tbl_map(function(l) return (l:gsub("^  ▏ ", "")) end, virt_text(1)), " ") end
    edit(s, "app/authz.py", 1)
    assert.equal("New read policy: team admins, or members of the notebook.", joined())
    edit(s, "app/handlers/notebooks.py", 1)
    assert.matches("%? Does every read path", joined())
  end)

  it("shows a finding inline under its last line", function()
    local v = virt_text(29)
    assert.matches("^ ▎ AI F1 · required", v[1])
    assert.matches("search_notebooks returns every", v[2])
    -- the box's background runs to the window's edge, like the line tints
    assert.equal(math.max(vim.o.columns, 80), vim.fn.strdisplaywidth(v[1]))
  end)

  it("]n stops on findings", function()
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    ov.step_comment(1)
    assert.equal(12, vim.api.nvim_win_get_cursor(0)[1]) -- F4, handlers line 12
  end)

  it("promotes a finding to a comment, and it persists", function()
    vim.api.nvim_win_set_cursor(0, { 29, 0 })
    assert.truthy(ov.enter())
    vim.api.nvim_feedkeys("p", "mx", false)
    assert.truthy(cm.writing)
    assert.equal("search_notebooks returns every notebook of the team",
      vim.api.nvim_buf_get_lines(cm.writing.buf, 0, 1, false)[1])
    cm.writing.save()
    local review = store.read_review(dir, key)
    assert.equal({ "c1", "F1", "issue", "app/handlers/notebooks.py", 27, 29 }, { review.comments[1].id,
      review.comments[1].finding, review.comments[1].type, review.comments[1].file, review.comments[1].line,
      review.comments[1].endLine })
    local v = table.concat(virt_text(29), "\n")
    assert.matches("\n ✗ AI F1 · required · → c1", v)
    assert.matches("you · issue", v)
  end)

  it("dismisses a finding with x in the float, and it persists", function()
    edit(s, "migrations/0007_notebook_members.sql", 13) -- F2 is on lines 10-13
    assert.truthy(ov.enter())
    vim.api.nvim_feedkeys("x", "mx", false)
    assert.truthy(store.read_review(dir, key).dismissed.F2)
    assert.matches("^ ✗ AI F2 · required · dismissed", virt_text(13)[1])
  end)

  it("keeps promote and dismiss across a reopen; counts open findings", function()
    s = open()
    edit(s, "migrations/0007_notebook_members.sql", 13)
    assert.matches("dismissed", virt_text(13)[1])
    -- F2 dismissed: migrations has no count left; F1 promoted: handlers counts the comment
    assert.contains(tree(), "  A 0007_notebook_members.sql migrations")
    assert.contains(tree(), "  M notebooks.py ●2 app/handlers")
  end)

  it("shows the AI sections in the overview; <CR> on a finding opens its line", function()
    vim.cmd("Purr overview")
    local w = vim.api.nvim_get_current_win()
    local o = lines(vim.api.nvim_win_get_buf(w))
    for _, want in ipairs({ "AI OVERVIEW  by claude-sonnet / demo fixture", "DECISIONS FOR YOU", "FINDINGS (5)", "FLOW  GET /notebooks/{id} · one read, authorised by membership",
      "TO READ", "SKIM OR TRUST", "COMMITS (1)" }) do
      assert.contains(o, want)
    end
    assert.contains(o, "  required  F2  Shared notebooks lose their readers, and the data is dropped  0007_notebook_members.sql:10  (dismissed)")
    assert.contains(o, "  [ ] app/generated/api_types.py  trust")
    for l, x in ipairs(o) do
      if x:find("^  optional  F4") then vim.api.nvim_win_set_cursor(w, { l, 0 }) end
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "mx", false)
    assert.falsy(require("purr.overview").is_open(), "the float closed")
    assert.falsy(vim.api.nvim_win_is_valid(w))
    assert.equal({ "app/handlers/notebooks.py", 12 }, { s.files[ov.current()].path, vim.api.nvim_win_get_cursor(0)[1] })
  end)
end)

describe("a guide that does not apply", function()
  it("opens without an invalid guide and says why", function()
    local g = vim.deepcopy(demo)
    g.files[1].tier = "maybe"
    vim.fn.writefile({ vim.json.encode(g) }, gpath)
    local s = open()
    assert.falsy(s.guide)
    assert.equal("▾ app/", tree()[6])
    assert.matches('^guide.json is invalid, opening without it: files%[0%]%.tier: must be one of', said[1][1])
    assert.equal(vim.log.levels.ERROR, said[1][2])
  end)
  it("rejects a guide for another target", function()
    local g = vim.deepcopy(demo)
    g.target = { kind = "pr", number = 7 }
    vim.fn.writefile({ vim.json.encode(g) }, gpath)
    local s = open()
    assert.falsy(s.guide)
    assert.matches("target: written for PR #7, but the open target is branch feature/notebook%-members", said[1][1])
    vim.cmd("Purr close")
  end)
end)

vim.fn.delete(dir, "rf")
purr.notify = notify
