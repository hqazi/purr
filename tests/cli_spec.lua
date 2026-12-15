-- The agent API: guide shorthand (expand, merge), purr context, purr guide, purr reply, and an open review that
-- follows what an agent writes (headless on the demo repo).
local guide = require("purr.guide")
local context = require("purr.context")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

-- a modified file with two hunks (the second only removes), a deleted one, an added one
local files = {
  { path = "a.py", old_path = "a.py", status = "modified", added = 3, removed = 2, hunks = {
    { base = { start = 10, count = 2 }, head = { start = 10, count = 3 } },
    { base = { start = 30, count = 2 }, head = { start = 31, count = 0 } } } },
  { path = "gone.py", old_path = "gone.py", status = "deleted", added = 0, removed = 4,
    hunks = { { base = { start = 1, count = 4 }, head = { start = 0, count = 0 } } } },
  { path = "new.py", old_path = "old.py", status = "renamed", added = 1, removed = 1,
    hunks = { { base = { start = 5, count = 1 }, head = { start = 5, count = 1 } } } },
  { path = "img.png", old_path = "img.png", status = "added", binary = true, added = 0, removed = 0, hunks = {} },
}
local t = { kind = "pr", number = 7, title = "Members", key = "pr-7", base = "aaaaaaaaaaaaaaaa", baseRef = "origin/main",
  headOid = "bbbbbbbbbbbbbbbb", head = "bbbbbbbbbbbbbbbb" }

describe("guide.expand", function()
  it("fills version, target and head, and ids where they are missing", function()
    local g, errs = guide.expand({ summary = "s", sections = { { title = "A" }, { id = "s1", title = "B" }, { title = "C" } },
      findings = { { id = "F2" }, {} } }, t, files)
    assert.equal({}, errs)
    assert.equal({ 2, { kind = "pr", number = 7 }, "bbbbbbbbbbbbbbbb" }, { g.version, g.target, g.head })
    assert.equal({ "s2", "s1", "s3" }, vim.tbl_map(function(s) return s.id end, g.sections))
    assert.equal({ "F2", "F3" }, vim.tbl_map(function(f) return f.id end, g.findings))
    local kept = guide.expand({ version = 3, target = { kind = "changes" }, head = "x" }, t, files)
    assert.equal({ 3, { kind = "changes" }, "x" }, { kept.version, kept.target, kept.head })
  end)

  it("turns hunk ids into ranges: head lines, base lines for removals and deleted files", function()
    local g, errs = guide.expand({ sections = { { hunks = { "a.py#1", "gone.py", "new.py#1",
      { file = "a.py", start = 1, ["end"] = 2 } } }, { hunks = { "a.py" } } } }, t, files)
    assert.equal({}, errs)
    assert.equal({ { file = "a.py", start = 10, ["end"] = 12 }, { file = "gone.py", start = 1, ["end"] = 4, side = "base" },
      { file = "new.py", start = 5, ["end"] = 5 }, { file = "a.py", start = 1, ["end"] = 2 } }, g.sections[1].hunks)
    assert.equal({ { file = "a.py", start = 10, ["end"] = 12 }, { file = "a.py", start = 30, ["end"] = 31, side = "base" } },
      g.sections[2].hunks)
  end)

  it("reports ids that name no hunk", function()
    local _, errs = guide.expand({ sections = { { hunks = { "a.py#3", "x.py#1", "old.py#1" } } } }, t, files)
    assert.equal({ "sections[0].hunks[0]: a.py has 2 hunks, no #3", "sections[0].hunks[1]: x.py is not in the diff" }, errs)
  end)

  it("leaves what is not a guide to the checks", function()
    assert.equal({ { 1 }, {} }, { guide.expand({ 1 }, t, files) })
  end)
end)

describe("guide.merge", function()
  it("replaces entries with the same id or path, adds the rest, replaces other fields", function()
    local base = { summary = "old", decisions = { "d1" }, sections = { { id = "s1", title = "A" } },
      findings = { { id = "F1", title = "x" } }, files = { { path = "a.py", tier = "read" } } }
    local m = guide.merge(base, { summary = "new", decisions = { "d2" }, sections = { { id = "s2", title = "B" } },
      findings = { { id = "F1", title = "y" }, { title = "z" } }, files = { { path = "a.py", tier = "skim" } },
      flows = { { name = "f" } } })
    assert.equal("new", m.summary)
    assert.equal({ "d1", "d2" }, m.decisions)
    assert.equal({ "s1", "s2" }, vim.tbl_map(function(s) return s.id end, m.sections))
    assert.equal({ { id = "F1", title = "y" }, { title = "z" } }, m.findings)
    assert.equal({ { path = "a.py", tier = "skim" } }, m.files)
    assert.equal({ { name = "f" } }, m.flows)
    assert.equal("old", base.summary, "the base is not changed")
  end)
end)

describe("purr context (pure)", function()
  it("lists each file with its status, counts and numbered hunks", function()
    assert.equal({ "M a.py +3 -2  #1 10-12, #2 base 30-31", "D gone.py -4  #1 base 1-4", "R new.py ← old.py +1 -1  #1 5",
      "A img.png binary" }, vim.tbl_map(context.file_line, files))
  end)

  it("says where things are and what state the guide and comments are in", function()
    local l = context.lines({ target = t, files = { files[2] }, dir = "/r/.purr/pr-7", diff = "/r/.purr/pr-7/diff.patch",
      code = nil, guide = { errors = 2, first = "summary: required" }, open = 1, github = 3 })
    assert.equal({ "PR #7 Members", "base aaaaaaaaaaaa (origin/main) → head bbbbbbbbbbbb",
      "code: not on disk; read it with `git show bbbbbbbbbbbb:<path>`", "dir: /r/.purr/pr-7",
      "diff: /r/.purr/pr-7/diff.patch", "guide: invalid, 2 errors (`purr validate`): summary: required",
      "comments: 1 open (`purr comments`)", "github: 3 unresolved threads (`purr comments --github`)",
      'files (1; hunk n of a file is "path#n", head lines unless marked base):', "D gone.py -4  #1 base 1-4" }, l)
    local j = context.json({ target = t, files = { files[1] }, dir = "d", diff = "p", code = "/r", open = 0 })
    assert.equal({ { id = "a.py#1", side = "head", start = 10, ["end"] = 12 }, { id = "a.py#2", side = "base", start = 30,
      ["end"] = 31 } }, j.files[1].hunks)
    assert.equal({ "/r", "bbbbbbbbbbbbbbbb" }, { j.code, j.target.head })
  end)
end)

-- Headless on the demo repo ------------------------------------------------------------

local purr = require("purr")
local store = require("purr.store")
local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
assert(vim.system({ "git", "checkout", "-q", "feature/notebook-members" }, { cwd = dir }):wait().code == 0)
vim.cmd("runtime plugin/purr.lua")
local said = {}
purr.notify = function(msg, level) table.insert(said, { msg, level }) end
local key = "branch-feature-notebook-members"
local kdir = store.dir(dir, key)
local gpath = kdir .. "/guide.json"

local function cli(stdin, ...)
  local res = vim.system({ root .. "/bin/purr", ... }, { cwd = dir, text = true, stdin = stdin }):wait()
  return res.code, res.stdout .. res.stderr
end

local SUBMIT = vim.json.encode({ summary = "Reads go by membership.", sections = {
  { title = "Policy", tier = "read", hunks = { "app/authz.py" } },
  { title = "Old ACL gone", tier = "trust", hunks = { "app/legacy_acl.py#1" } } },
  findings = { { severity = "required", title = "t", body = "b", file = "app/authz.py", line = 3 } } })

describe("purr context and purr guide", function()
  it("context prints the review and writes the diff", function()
    local code, out = cli(nil, "context")
    assert.equal(0, code, out)
    local l = vim.split(out, "\n", { trimempty = true })
    assert.equal("branch feature/notebook-members", l[1])
    assert.equal("code: " .. dir, l[3])
    assert.equal("guide: none (write one and submit it with `purr guide`)", l[6])
    assert.contains(l, "D app/legacy_acl.py -8  #1 base 1-8")
    assert.contains(l, "R docs/notebooks.md ← docs/api.md +4 -4  #1 2-18")
    assert.truthy(vim.uv.fs_stat(kdir .. "/diff.patch"), "diff.patch written")
    local _, json = cli(nil, "context", "--json")
    assert.equal("app/authz.py#1", vim.json.decode(json).files[1].hunks[1].id)
  end)

  it("guide rejects a bad submission and writes nothing", function()
    local code, out = cli('{"summary": "s", "sections": [{"title": "x", "tier": "read", "hunks": ["app/authz.py#9"]}]}',
      "guide")
    assert.equal(1, code)
    assert.matches("error: sections%[0%]%.hunks%[0%]: app/authz.py has 1 hunk, no #9", out)
    assert.matches("nothing written", out)
    assert.falsy(vim.uv.fs_stat(gpath))
    assert.equal(2, (cli("", "guide")))
  end)

  it("guide writes the expanded guide; --check writes nothing; --merge adds findings", function()
    local code, out = cli(SUBMIT, "guide", "--check")
    assert.equal(0, code, out)
    assert.matches("^ok, not written %(%-%-check%): 2 sections, 1 findings", out)
    assert.falsy(vim.uv.fs_stat(gpath))
    code, out = cli(SUBMIT, "guide")
    assert.equal(0, code, out)
    assert.matches("^ok: .*guide.json %(2 sections, 1 findings, 0 warnings%)", out)
    local g = vim.json.decode(store.read_text(gpath))
    assert.equal({ kind = "branch", branch = "feature/notebook-members" }, g.target)
    assert.equal({ { file = "app/legacy_acl.py", start = 1, ["end"] = 8, side = "base" } }, g.sections[2].hunks)
    assert.equal(0, (cli(nil, "validate")))
    code, out = cli('{"findings": [{"severity": "nit", "title": "n", "body": "b", "file": "app/authz.py", "line": 5}]}',
      "guide", "--merge")
    assert.equal(0, code, out)
    assert.equal({ "F1", "F2" }, vim.tbl_map(function(f) return f.id end,
      vim.json.decode(store.read_text(gpath)).findings))
    assert.matches("guide: 2 sections, 2 findings", select(2, cli(nil, "context")))
  end)
end)

describe("an open review follows the agent", function()
  local function open()
    local cwd = vim.fn.getcwd()
    vim.fn.chdir(dir)
    vim.cmd("Purr close")
    vim.cmd("silent! only")
    vim.cmd("enew")
    vim.cmd("Purr")
    vim.fn.chdir(cwd)
    return purr.session
  end
  local function said_changed()
    for _, m in ipairs(said) do if m[1]:find("changed outside Neovim") then return m[1] end end
  end

  it("a guide submitted from the shell shows up", function()
    vim.fn.delete(gpath)
    local s = open()
    assert.falsy(s.guide)
    said = {}
    assert.equal(0, (cli(SUBMIT, "guide")))
    assert.truthy(vim.wait(3000, function() return purr.session.guide ~= nil end), "the guide is loaded")
    assert.equal("Reads go by membership.", purr.session.guide.summary)
    assert.equal("the guide changed outside Neovim: review refreshed", said_changed())
  end)

  it("a reply from the shell shows up; the session's own writes don't refresh", function()
    local s = purr.session
    local review = store.read_review(dir, key)
    table.insert(review.comments, { id = "c1", file = "app/authz.py", line = 3, side = "head", type = "question",
      body = "Why?", status = "open", at = "x" })
    require("purr.comments").save(dir, s.target, review)
    purr.review_changed(review)
    said = {}
    vim.wait(400)
    assert.falsy(said_changed(), "our own write")
    local code, out = cli(nil, "reply", "c1", "Because", "members.")
    assert.equal(0, code, out)
    assert.equal("replied to c1 (app/authz.py:3)\n", out)
    assert.truthy(vim.wait(3000, function() return purr.session.review.comments[1].reply ~= nil end), "reloaded")
    assert.equal({ "Because members.", "open" }, { purr.session.review.comments[1].reply,
      purr.session.review.comments[1].status })
    assert.equal("the comments changed outside Neovim: review refreshed", said_changed())
    assert.contains(vim.fn.readfile(kdir .. "/comments.md"), "   ↳ your reply: Because members.")
    assert.equal(1, (cli(nil, "reply", "c1")), "a reply needs a note")
    vim.cmd("Purr close")
    vim.cmd("silent! only")
    vim.cmd("enew")
  end)
end)
