-- A PR's GitHub threads: parse (pure), the boxes and lists, and a PR review on the demo repo with a stub gh.
local github = require("purr.github")
local cm = require("purr.comments")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local function c(author, body, at) return { author = { login = author }, body = body, createdAt = at, url = "https://x/" .. author } end
local ANSWER = { data = { repository = { pullRequest = {
  reviewThreads = { nodes = {
    { isResolved = false, isOutdated = false, path = "app/authz.py", line = 4, startLine = 2, originalLine = 4,
      diffSide = "RIGHT", comments = { nodes = { c("alice", "Why a set here?\nA list would keep the order.", "2026-01-02T10:00:00Z"),
        c("bob", "Lookups are hot.", "2026-01-02T11:00:00Z") } } },
    { isResolved = true, isOutdated = false, path = "app/authz.py", line = 9, diffSide = "RIGHT",
      comments = { nodes = { c("carol", "Typo.", "2026-01-01T09:00:00Z") } } },
    { isResolved = false, isOutdated = true, path = "app/repo/notebooks.py", originalLine = 12, diffSide = "RIGHT",
      comments = { nodes = { c("alice", "Stale now.", "2026-01-01T08:00:00Z") } } },
    { isResolved = false, isOutdated = false, path = "app/legacy_acl.py", line = 5, diffSide = "LEFT",
      comments = { nodes = { c("dave", "Who else used this?", "2026-01-01T07:00:00Z") } } },
    { isResolved = false, path = "docs/notebooks.md", comments = { nodes = { c("erin", "On the file.", "2026-01-01T06:00:00Z") } } },
  } },
  comments = { nodes = { c("frank", "Can we ship this week?", "2026-01-03T09:00:00Z") } },
  reviews = { nodes = { { author = { login = "alice" }, body = "", state = "COMMENTED", submittedAt = "2026-01-02T10:00:00Z" },
    { author = { login = "gina" }, body = "Looks right to me.", state = "APPROVED", submittedAt = "2026-01-01T12:00:00Z",
      url = "https://x/r" } } },
} } } }

describe("github.parse", function()
  local gh = assert(github.parse(ANSWER))

  it("reads the threads: lines, ranges, sides, resolved, outdated, file comments", function()
    local t = gh.threads
    assert.equal({ "G1", "G2", "G3", "G4", "G5" }, vim.tbl_map(function(x) return x.id end, t))
    assert.equal({ "app/authz.py", 2, 4, "head", false, false }, { t[1].file, t[1].line, t[1].endLine, t[1].side, t[1].resolved,
      t[1].outdated })
    assert.equal({ { author = "alice", body = "Why a set here?\nA list would keep the order.", at = "2026-01-02T10:00:00Z",
      url = "https://x/alice" }, "bob" }, { t[1].comments[1], t[1].comments[2].author })
    assert.equal({ true, 9, nil }, { t[2].resolved, t[2].line, t[2].endLine })
    assert.equal({ true, 12 }, { t[3].outdated, t[3].line })
    assert.equal({ "base", 5 }, { t[4].side, t[4].line })
    assert.equal({ true, nil }, { t[5].fileLevel, t[5].line })
  end)

  it("reads the conversation in time order, review bodies included, empty ones left out", function()
    assert.equal({ { "gina", "approved" }, { "frank", nil } },
      vim.tbl_map(function(x) return { x.author, x.state } end, gh.conversation))
  end)

  it("reports an answer without a PR", function()
    assert.equal({ nil, "Could not resolve" }, { github.parse({ errors = { { message = "Could not resolve" } } }) })
    assert.equal({ nil, "no pull request in the answer" }, { github.parse({}) })
  end)

  it("lists the unresolved threads as markdown for agents", function()
    assert.equal({ "G1", "G3", "G4", "G5" }, vim.tbl_map(function(x) return x.id end, github.unresolved(gh)))
    assert.equal({ "# Unresolved review threads on GitHub (4)", "", "1. [G1] `app/authz.py:2-4`", "   @alice: Why a set here?",
      "     A list would keep the order.", "   ↳ @bob: Lookups are hot.", "", "2. [G3] `app/repo/notebooks.py:12 (outdated)`",
      "   @alice: Stale now.", "", "3. [G4] `app/legacy_acl.py:5 (base)`", "   @dave: Who else used this?", "",
      "4. [G5] `docs/notebooks.md`", "   @erin: On the file." }, github.markdown(gh))
  end)

  it("draws a box: the author, the replies, a dim line when resolved, one line collapsed", function()
    local function text(virt)
      return vim.tbl_map(function(l) return vim.trim(table.concat(vim.tbl_map(function(ch) return ch[1] end, l))) end, virt)
    end
    assert.equal({ "▎ GitHub · @alice · 1 reply                   G1", "▎ Why a set here?", "▎ A list would keep the order.",
      "▎ ↳ @bob: Lookups are hot." }, text(cm.github_box(gh.threads[1], 50)))
    assert.equal({ "✓ GitHub @carol · resolved  Typo." }, text(cm.github_box(gh.threads[2], 50)))
    assert.equal({ "▎ ▸ GitHub @alice  Why a set here?" }, text(cm.github_box(gh.threads[1], 50, true)))
  end)

  it("lists a file's threads in the panel with the comments and findings", function()
    local o = cm.file_list({ comments = { { id = "c1", file = "app/authz.py", line = 3, type = "note", body = "Mine.",
      status = "open" } } }, {}, "app/authz.py", 40, gh.threads)
    assert.equal({ "github  L2-4  @alice", "  Why a set here?", "  A list would keep the order.", "  ↳ 1 reply", "",
      "note  L3  c1", "  Mine.", "", "github  L9  @carol  resolved", "  Typo." }, o.lines)
    assert.equal(2, o.open)
    assert.equal({ line = 4, side = "head", id = "G1" }, o.rows[1])
  end)
end)

-- Headless: the demo PR, a stub gh -----------------------------------------------------------

local purr = require("purr")
local store = require("purr.store")
local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local function git(...) return vim.trim(vim.system({ "git", "-C", dir, ... }, { text = true }):wait().stdout) end
local feature = "feature/notebook-members"
git("checkout", "-q", feature)
git("remote", "add", "origin", dir)
local oid = git("rev-parse", "HEAD")
local bin = vim.fn.tempname()
vim.fn.mkdir(bin, "p")
vim.fn.writefile({
  "#!/usr/bin/env bash",
  'echo "$1 $2" >> "$PURR_STUB/calls"',
  'case "$1 $2" in',
  '  "pr view") cat "$PURR_STUB/pr.json" ;;',
  '  "api graphql") if [ -f "$PURR_STUB/down" ]; then echo "no network" >&2; exit 1; fi; cat "$PURR_STUB/graphql.json" ;;',
  "esac",
}, bin .. "/gh")
vim.fn.setfperm(bin .. "/gh", "rwxr-xr-x")
local path_before = vim.env.PATH
vim.env.PATH = bin .. ":" .. vim.env.PATH
vim.env.PURR_STUB = bin
vim.fn.writefile({ vim.json.encode({ number = 12, title = "Members", body = "Adds members.",
  url = "https://github.com/demo/notebooks/pull/12", author = { login = "demo" }, baseRefName = "main",
  headRefName = feature, headRefOid = oid, state = "OPEN" }) }, bin .. "/pr.json")
vim.fn.writefile({ vim.json.encode(ANSWER) }, bin .. "/graphql.json")
vim.cmd("runtime plugin/purr.lua")
local said = {}
purr.notify = function(m, level) table.insert(said, { m, level }) end
vim.o.columns, vim.o.lines = 200, 50

local function virt_text(buf, l)
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, require("purr.overlay").ns, { l - 1, 0 }, { l - 1, -1 },
    { details = true })) do
    for _, vl in ipairs(m[4].virt_lines or {}) do
      table.insert(out, vim.trim(table.concat(vim.tbl_map(function(ch) return ch[1] end, vl))))
    end
  end
  return out
end

describe("a PR review with GitHub threads", function()
  purr.setup({ guide = false })
  purr.close()
  purr.open({ "#12" }, dir) -- gh pr view runs in the background
  vim.wait(5000, function() return purr.session ~= nil end)
  local s = assert(purr.session)

  it("opens on the overview, in a float over the review", function()
    local overview = require("purr.overview")
    assert.truthy(overview.is_open())
    assert.equal({ "editor", 1 }, { vim.api.nvim_win_get_config(0).relative, #vim.api.nvim_list_tabpages() })
    assert.matches("^PR #12 · Members", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
  end)

  it("folds DESCRIPTION in the float when there is a guide; <CR> on it opens the fold", function()
    local overview = require("purr.overview")
    overview.close()
    local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
    s.guide = vim.json.decode(table.concat(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), "\n"))
    overview.open()
    local d = require("purr.panel").state.pst.overview.content.desc
    assert.equal("DESCRIPTION", vim.api.nvim_buf_get_lines(0, d[1] - 1, d[1], false)[1])
    assert.equal(d[1], vim.fn.foldclosed(d[1]), "folded")
    vim.api.nvim_win_set_cursor(0, { d[1], 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.equal({ -1, true }, { vim.fn.foldclosed(d[1]), overview.is_open() })
    s.guide = nil
    overview.close()
  end)

  it("fetches them in the background, keeps a copy and draws them on their lines", function()
    assert.truthy(vim.wait(5000, function() return s.github ~= nil end), "fetched")
    assert.equal(5, #s.github.threads)
    assert.truthy(github.read(dir, "pr-12"), "github.json kept")
    require("purr.overview").close()
    vim.cmd("edit " .. dir .. "/app/authz.py")
    local buf = vim.api.nvim_get_current_buf()
    local v = virt_text(buf, 4)
    assert.equal("▎ GitHub · @alice · 1 reply", (v[1]:gsub("%s+G1$", "")))
    assert.matches("^✓ GitHub @carol · resolved", virt_text(buf, 9)[1])
  end)

  it("<CR> on the box opens the whole thread", function()
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    assert.truthy(require("purr.overlay").enter())
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    assert.equal({ "GitHub G1 · open · app/authz.py:2-4", "  @alice  2026-01-02", "    Why a set here?",
      "    A list would keep the order.", "  @bob  2026-01-02", "    Lookups are hot." }, lines)
    vim.cmd("close")
  end)

  it("the overview lists the unresolved threads and the conversation", function()
    local o = require("purr.overview").build(require("purr.panel").state.pst, 100)
    local at = vim.fn.index(o.lines, "ON GITHUB (4 unresolved threads, 2 comments)")
    assert.truthy(at >= 0, vim.inspect(o.lines))
    assert.equal({ "  @alice  app/authz.py:2-4  Why a set here?", "  @alice  app/repo/notebooks.py:12 (outdated)  Stale now.",
      "  @dave  app/legacy_acl.py:5 (base)  Who else used this?", "  @erin  docs/notebooks.md  On the file.",
      "  @gina  approved: Looks right to me.", "  @frank  Can we ship this week?" }, vim.list_slice(o.lines, at + 2, at + 7))
    assert.equal({ file = "app/authz.py", line = 4, side = "head" }, o.jumps[at + 2])
  end)

  it("purr comments --github and purr context give them to agents; the copy when gh fails", function()
    local function cli(...)
      local r = vim.system({ root .. "/bin/purr", ... }, { cwd = dir, text = true }):wait()
      return r.code, r.stdout, r.stderr
    end
    local code, out = cli("comments", "--github")
    assert.equal(0, code)
    assert.equal("# Unresolved review threads on GitHub (4)", vim.split(out, "\n")[1])
    local _, json = cli("comments", "--github", "--json")
    assert.equal({ "G1", "G3", "G4", "G5" }, vim.tbl_map(function(x) return x.id end, vim.json.decode(json)))
    vim.fn.writefile({}, bin .. "/down")
    local c2, out2, err2 = cli("comments", "--github")
    assert.equal(0, c2)
    assert.matches("no network; showing the copy from", err2)
    assert.matches("^# Unresolved review threads", out2)
    local _, ctx = cli("context", "12")
    assert.truthy(ctx:find("github: 4 unresolved threads (`purr comments --github`)", 1, true), ctx)
  end)

  it("a failed fetch keeps the last copy and says so", function()
    said = {}
    vim.cmd("Purr refresh")
    assert.truthy(vim.wait(5000, function() return #said > 0 end))
    assert.matches("^GitHub threads: gh api graphql: no network", said[#said][1])
    assert.equal(5, #purr.session.github.threads)
    vim.fn.delete(bin .. "/down")
    vim.cmd("Purr close")
    vim.cmd("silent! tabonly")
    vim.cmd("silent! only")
    vim.cmd("enew")
    vim.env.PATH = path_before
  end)
end)
