-- :Purr prs (the picker rows, then the picker on the demo repo with a stub gh) and the guide offer after opening a PR.
local target = require("purr.target")
local purr = require("purr")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("target.age", function()
  -- 2026-03-10T12:00:00Z
  local now = 1773144000
  it("minutes, hours, days, months", function()
    assert.equal("1m", target.age("2026-03-10T12:00:00Z", now))
    assert.equal("5m", target.age("2026-03-10T11:55:00Z", now))
    assert.equal("3h", target.age("2026-03-10T09:00:00Z", now))
    assert.equal("2d", target.age("2026-03-08T11:00:00Z", now))
    assert.equal("3mo", target.age("2025-12-10T12:00:00Z", now))
    assert.equal("", target.age("nonsense", now))
  end)
end)

describe("target.pr_rows", function()
  local now = 1773144000
  local groups = {
    { label = "review requested", prs = {
      { number = 7, title = "Add members", author = { login = "demo" }, updatedAt = "2026-03-08T11:00:00Z" },
      { number = 9, title = "Fix ACL", author = { login = "sam" }, isDraft = true, updatedAt = "2026-03-10T09:00:00Z" },
    } },
    { label = "yours", prs = {
      { number = 9, title = "Fix ACL", author = { login = "sam" }, updatedAt = "2026-03-10T09:00:00Z" },
      { number = 3, title = "Docs", author = { login = "me" }, updatedAt = "2026-03-10T11:55:00Z" },
    } },
  }
  it("one row per PR, review requested first, a PR in both groups once", function()
    local rows = target.pr_rows(groups, { now = now, open = { [3] = 2, [7] = 1 } })
    assert.equal({
      { number = 7, text = "#7  Add members  · demo · 2d · 1 open comment" },
      { number = 9, text = "#9  Fix ACL  · sam · draft · 3h" },
      { number = 3, text = "#3  Docs  · me · 5m · 2 open comments" },
    }, rows)
  end)
  it("no PRs, no rows", function()
    assert.equal({}, target.pr_rows({ { label = "x", prs = {} } }, { now = now }))
  end)
end)

-- The demo branch as PR #12 behind a stub gh that answers `pr list` and `pr view`.
local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local feature = "feature/notebook-members"
local function git(...) return vim.trim(vim.system({ "git", "-C", dir, ... }, { text = true }):wait().stdout) end
git("checkout", "-q", feature)
git("remote", "add", "origin", dir)
local oid = git("rev-parse", "HEAD")
local bin = vim.fn.tempname()
vim.fn.mkdir(bin, "p")
vim.fn.writefile({
  "#!/usr/bin/env bash",
  'echo "$*" >> "$PURR_GH_LOG"',
  '[ -f "$PURR_GH_FAIL" ] && { echo "not logged in" >&2; exit 4; }',
  'case "$1 $2" in',
  '  "pr list") case "$*" in *review-requested*) cat "$PURR_GH_DIR/requested.json";; *) cat "$PURR_GH_DIR/mine.json";; esac;;',
  '  *) cat "$PURR_GH_DIR/pr.json";;',
  "esac",
}, bin .. "/gh")
vim.fn.setfperm(bin .. "/gh", "rwxr-xr-x")
vim.env.PURR_GH_DIR, vim.env.PURR_GH_LOG, vim.env.PURR_GH_FAIL = bin, bin .. "/log", bin .. "/fail"
local path = vim.env.PATH
vim.env.PATH = bin .. ":" .. path
local function json(name, v) vim.fn.writefile({ vim.json.encode(v) }, bin .. "/" .. name) end
json("requested.json", { { number = 12, title = "Authorise reads by membership", author = { login = "demo" },
  updatedAt = "2026-03-08T11:00:00Z" } })
json("mine.json", { { number = 15, title = "Docs tidy", author = { login = "me" }, updatedAt = "2026-03-10T11:00:00Z" } })
json("pr.json", { number = 12, title = "Authorise reads by membership", body = "Adds members.",
  url = "https://github.com/demo/notebooks/pull/12", author = { login = "demo" }, baseRefName = "main",
  headRefName = feature, headRefOid = oid, state = "OPEN" })

local notes = {}
local notify = vim.notify
vim.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
local select = vim.ui.select
local offered
vim.ui.select = function(items, opts, cb)
  offered = { items = items, opts = opts }
  cb(items[1])
end
vim.cmd("cd " .. vim.fn.fnameescape(dir))
purr.setup({ guide = false })
vim.cmd("runtime plugin/purr.lua")

--- :Purr prs, then wait for gh's answer and, when a PR was picked, for its session.
local function prs()
  offered, notes = nil, {}
  vim.cmd("Purr prs")
  vim.wait(5000, function() return offered ~= nil or #notes > 0 end)
  if offered then vim.wait(5000, function() return purr.session ~= nil end) end
end

describe(":Purr prs on the demo repo with a stub gh", function()
  it("lists both groups in one select, review requested first, and opens the chosen PR", function()
    prs()
    local texts = vim.tbl_map(function(r) return r.text end, offered.items)
    assert.matches("^#12  Authorise reads by membership  · demo · ", texts[1])
    assert.matches("^#15  Docs tidy  · me · ", texts[2])
    assert.equal(2, #texts)
    local log = table.concat(vim.fn.readfile(bin .. "/log"), "\n")
    assert.matches("pr list %-%-json number,title,author,headRefName,isDraft,updatedAt,reviewDecision %-%-search review%-requested:@me", log)
    assert.matches("pr list %-%-json [%w,]+ %-%-author @me", log)
    assert.equal("pr-12", purr.session.target.key)
    purr.close()
  end)

  it("shows the open comments of a PR that already has a review", function()
    local store = require("purr.store")
    store.write_review(dir, "pr-12", { viewed = {}, dismissed = {}, comments = { { id = "c1", file = "app/authz.py",
      line = 3, side = "head", type = "issue", status = "open", body = "x", at = "x" } } })
    prs()
    assert.matches("· 1 open comment$", offered.items[1].text)
    purr.close()
  end)

  it("gh failing says why and offers nothing", function()
    vim.fn.writefile({}, bin .. "/fail")
    prs()
    vim.fn.delete(bin .. "/fail")
    assert.equal(nil, offered)
    assert.matches("gh pr list: not logged in", notes[#notes].msg)
  end)

  it("no PRs: a note, no select", function()
    json("requested.json", {})
    json("mine.json", {})
    prs()
    assert.equal(nil, offered)
    assert.matches("no open PRs", notes[#notes].msg)
  end)
end)

describe("gh and fetch in the background", function()
  json("requested.json", { { number = 12, title = "Authorise reads by membership", author = { login = "demo" },
    updatedAt = "2026-03-08T11:00:00Z" } })
  json("mine.json", { { number = 15, title = "Docs tidy", author = { login = "me" }, updatedAt = "2026-03-10T11:00:00Z" } })
  -- note when the background part of a PR open is done
  local fetch_pr, fetched = target.fetch_pr, nil
  target.fetch_pr = function(top, spec, cb)
    fetch_pr(top, spec, function(...)
      cb(...)
      fetched = true
    end)
  end
  local function settle() vim.wait(5000, function() return fetched end) end
  local purr_notify = purr.notify
  purr.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end

  it("pr_list_async gives the same groups as pr_list", function()
    local got
    target.pr_list_async(dir, function(groups, err) got = { groups, err } end)
    assert.equal(nil, got, "not called before gh answers")
    vim.wait(5000, function() return got ~= nil end)
    assert.equal({ assert(target.pr_list(dir)), nil }, got)
    assert.equal({ "review requested", "yours" }, vim.tbl_map(function(g) return g.label end, got[1]))
  end)

  it("pr_list_async reports gh failing, once", function()
    vim.fn.writefile({}, bin .. "/fail")
    local calls = {}
    target.pr_list_async(dir, function(groups, err) table.insert(calls, { groups, err }) end)
    vim.wait(5000, function() return #calls > 0 end)
    vim.wait(100, function() return false end, 10)
    vim.fn.delete(bin .. "/fail")
    assert.equal(1, #calls)
    assert.equal(nil, calls[1][1])
    assert.matches("gh pr list: not logged in", calls[1][2])
  end)

  it(":Purr 12 returns at once and the session starts when gh has answered", function()
    purr.close()
    notes, fetched = {}, nil
    vim.cmd("Purr 12")
    assert.equal(nil, purr.session)
    assert.matches("fetching PR #12", notes[1].msg)
    settle()
    assert.equal("pr-12", purr.session.target.key)
    purr.close()
  end)

  it("a second :Purr <pr> while one is fetching is ignored, with a note", function()
    notes, fetched = {}, nil
    vim.cmd("Purr 12")
    vim.cmd("Purr 15")
    assert.matches("already fetching PR #12", notes[#notes].msg)
    settle()
    assert.equal("pr-12", purr.session.target.key)
    purr.close()
  end)

  it("an answer that arrives after another session opened is dropped", function()
    notes, fetched = {}, nil
    vim.cmd("Purr 12")
    purr.open({ feature })
    local key = purr.session.target.key
    settle()
    assert.equal(key, purr.session.target.key)
    assert.equal("branch", purr.session.target.kind)
    purr.close()
  end)

  it("gh pr view failing says why and opens nothing", function()
    notes, fetched = {}, nil
    vim.fn.writefile({}, bin .. "/fail")
    vim.cmd("Purr 12")
    settle()
    vim.fn.delete(bin .. "/fail")
    assert.equal(nil, purr.session)
    assert.matches("gh pr view: not logged in", notes[#notes].msg)
  end)

  it("prepare_async: a branch is resolved at once, without gh", function()
    local got
    assert.equal(nil, purr.prepare_async(dir, { feature }, function(s, err) got = { s, err } end))
    assert.equal(feature, got[1].target.branch)
  end)

  it("a PR whose base is missing fetches it from origin", function()
    git("update-ref", "-d", "refs/remotes/origin/main")
    local done
    target.fetch_pr(dir, { kind = "pr", number = 12 }, function(pr, err) done = { pr, err } end)
    vim.wait(5000, function() return done ~= nil end)
    assert.equal(12, done[1].number)
    assert.truthy(git("rev-parse", "--verify", "--quiet", "origin/main") ~= "")
    local t = assert(target.resolve_pr(dir, done[1]))
    assert.equal({ "pr-12", oid }, { t.key, t.headOid })
  end)

  target.fetch_pr = fetch_pr
  purr.notify = purr_notify
end)

describe("the guide offer after opening a PR", function()
  local gen = require("purr.guidegen")
  local start = gen.start
  local started
  local model
  gen.start = function(m) started, model = (started or 0) + 1, m end
  local choice = "Write a guide with opus"
  vim.ui.select = function(items, opts, cb)
    offered = { items = items, opts = opts }
    cb(choice, choice and vim.fn.index(items, choice) + 1 or nil)
  end
  --- Open PR `n` (the demo branch under another number) with option `guide`.
  local function open(n, guide, guide_model)
    json("pr.json", { number = n, title = "PR " .. n, body = "", url = "https://github.com/demo/notebooks/pull/" .. n,
      author = { login = "demo" }, baseRefName = "main", headRefName = feature, headRefOid = oid, state = "OPEN" })
    purr.setup({ guide = guide, guide_model = guide_model })
    purr.close()
    offered, started, model = nil, nil, nil
    purr.open({ tostring(n) })
    vim.wait(5000, function() return purr.session ~= nil end)
    vim.wait(100, function() return false end, 10)
  end

  it("ask: offers once, and writes the guide on yes", function()
    open(21, "ask")
    assert.equal({ "Write a guide with opus", "Write a guide with sonnet", "Write a guide with haiku", "Not now" },
      offered.items)
    assert.equal({ 1, "opus" }, { started, model })
    open(21, "ask")
    assert.equal({ nil, nil }, { offered, started }, "not asked again for the same review")
  end)

  it("offers guide_model first, and writes with the model picked", function()
    choice = "Write a guide with haiku"
    open(26, "ask", "sonnet")
    assert.equal({ "Write a guide with sonnet", "Write a guide with opus", "Write a guide with haiku", "Not now" },
      offered.items)
    assert.equal({ 1, "haiku" }, { started, model })
    choice = "Write a guide with opus"
  end)

  it("a no, or an Escape, does nothing", function()
    choice = "Not now"
    open(22, "ask")
    assert.equal({ true, nil }, { offered ~= nil, started })
    choice = nil
    open(27, "ask")
    assert.equal({ true, nil }, { offered ~= nil, started })
    choice = "Write a guide with opus"
  end)

  it("auto starts the guide without asking; false does nothing", function()
    open(23, "auto")
    assert.equal({ nil, 1 }, { offered, started })
    open(24, false)
    assert.equal({ nil, nil }, { offered, started })
  end)

  it("a PR that has a guide is not offered one", function()
    vim.fn.mkdir(dir .. "/.purr/pr-25", "p")
    vim.fn.writefile(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), dir .. "/.purr/pr-25/guide.json")
    open(25, "ask")
    assert.equal({ nil, nil }, { offered, started })
  end)

  it("a branch or the working tree is not offered one", function()
    purr.setup({ guide = "ask" })
    purr.close()
    offered, started = nil, nil
    purr.open({})
    vim.wait(100, function() return false end, 10)
    assert.equal({ nil, nil }, { offered, started })
  end)

  gen.start = start
end)

purr.close()
vim.notify = notify
vim.ui.select = select
vim.env.PATH = path
vim.fn.delete(bin, "rf")
