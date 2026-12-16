-- Submit to GitHub on the demo PR with a stub gh.
local purr = require("purr")
local sub = require("purr.submit")
local store = require("purr.store")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("pure", function()
  it("verdicts, type prefixes and the repo", function()
    assert.equal("REQUEST_CHANGES", sub.event(" Changes "))
    assert.equal("APPROVE", sub.event("approve"))
    assert.equal(nil, sub.event("lgtm"))
    assert.equal("request-changes", sub.cycle("comment"))
    assert.equal("approve", sub.cycle("request_changes"))
    assert.equal("**issue:** x", sub.text({ type = "issue", body = "x" }))
    assert.equal("nice", sub.text({ type = "praise", body = "nice" }))
    assert.equal("demo/notebooks", sub.repo({ url = "https://github.com/demo/notebooks/pull/12" }))
  end)

  it("parse reads the verdict and the body back", function()
    local t = { number = 12, title = "T" }
    local lines = sub.render(t, "Looks good.\n\nTwo things.", "approve", { inline = {}, folded = {} })
    assert.equal({ verdict = "approve", text = "Looks good.\n\nTwo things." }, sub.parse(lines))
    assert.equal(nil, sub.parse({ "nothing" }))
  end)
end)

local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local function git(...)
  return vim.trim(vim.system({ "git", "-C", dir, ... }, { text = true }):wait().stdout)
end
local feature = "feature/notebook-members"
git("checkout", "-q", feature)
git("remote", "add", "origin", dir)
local oid = git("rev-parse", "HEAD")

-- stub gh: `pr view` → pr.json, `api …/pulls/12 --jq` → $PURR_GH_HEAD, POST → stdin saved
local bin = vim.fn.tempname()
vim.fn.mkdir(bin, "p")
vim.fn.writefile({
  "#!/usr/bin/env bash",
  'echo "$*" >> "$PURR_STUB/calls"',
  'case "$1 $2" in',
  '  "pr view") cat "$PURR_STUB/pr.json" ;;',
  '  "api --method") cat > "$PURR_STUB/posted.json"; echo \'{"html_url":"https://github.com/demo/notebooks/pull/12#pullrequestreview-1"}\' ;;',
  '  api*) echo "$PURR_GH_HEAD" ;;',
  "esac",
}, bin .. "/gh")
vim.fn.setfperm(bin .. "/gh", "rwxr-xr-x")
vim.env.PATH = bin .. ":" .. vim.env.PATH
vim.env.PURR_STUB = bin
vim.fn.writefile({ vim.json.encode({ number = 12, title = "Authorise reads by membership", body = "Adds members.",
  url = "https://github.com/demo/notebooks/pull/12", author = { login = "demo" }, baseRefName = "main",
  headRefName = feature, headRefOid = oid, state = "OPEN" }) }, bin .. "/pr.json")

local said = {}
purr.notify = function(m) table.insert(said, m) end
vim.cmd("runtime plugin/purr.lua")

local function c(id, t) return vim.tbl_extend("force", { id = id, side = "head", status = "open", at = "x" }, t) end
local comments = {
  c("c1", { file = "app/authz.py", line = 3, type = "issue", body = "Line." }),
  c("c2", { file = "app/authz.py", line = 2, endLine = 4, type = "suggestion", body = "Range." }),
  c("c3", { file = "app/legacy_acl.py", line = 5, side = "base", type = "question", body = "Base." }),
  c("c4", { file = "docs/notebooks.md", line = 3, side = "base", type = "note", body = "Renamed base." }),
  c("c5", { file = "app/repo/notebooks.py", fileLevel = true, type = "note", body = "File." }),
  c("c6", { file = "app/repo/notebooks.py", line = 5, type = "praise", body = "Outside\nthe hunk." }),
  c("c7", { file = "app/authz.py", line = 1, type = "issue", body = "Done.", status = "resolved" }),
}

describe("PR submit with a stub gh", function()
  purr.setup({ guide = false })
  purr.close()
  purr.open({ "#12" }, dir) -- gh pr view runs in the background
  vim.wait(5000, function() return purr.session ~= nil end)
  local s = assert(purr.session)
  store.write_review(dir, "pr-12", { viewed = {}, dismissed = {}, comments = vim.deepcopy(comments) })

  it("the payload: line, range, base side, rename, file-level and outside-hunk", function()
    local files = require("purr.git").diff(dir, s.target.base, s.target.headOid, 3)
    local p, parts = sub.payload(s.target, comments, files, "Overall fine.", "REQUEST_CHANGES")
    assert.equal({ oid, "REQUEST_CHANGES" }, { p.commit_id, p.event })
    assert.equal({
      { path = "app/authz.py", line = 3, side = "RIGHT", body = "**issue:** Line." },
      { path = "app/authz.py", start_line = 2, start_side = "RIGHT", line = 4, side = "RIGHT", body = "**suggestion:** Range." },
      { path = "app/legacy_acl.py", line = 5, side = "LEFT", body = "**question:** Base." },
      { path = "docs/notebooks.md", line = 3, side = "LEFT", body = "**note:** Renamed base." },
    }, p.comments)
    assert.equal(table.concat({ "Overall fine.", "", "Comments outside the diff:", "",
      "- `app/repo/notebooks.py (file)` — **note:** File.",
      "- `app/repo/notebooks.py:5` — Outside", "  the hunk." }, "\n"), p.body)
    assert.equal(2, #parts.folded)
    assert.equal({ nil, "request-changes needs a review body" }, { sub.payload(s.target, {}, files, "", "REQUEST_CHANGES") })
  end)

  it(":Purr submit opens the submit buffer; the head moved on GitHub → nothing posted", function()
    vim.cmd("Purr submit")
    local b = assert(sub.buf, "submit buffer")
    local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
    assert.equal("Verdict: comment", lines[2])
    assert.truthy(vim.tbl_contains(lines, "COMMENTS  4 inline · 2 in the body (file-level or outside a changed hunk)"))
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Tab>", true, false, true), "mx", false)
    assert.equal("Verdict: request-changes", vim.api.nvim_buf_get_lines(b, 1, 2, false)[1])
    sub.confirm = function() return true end
    vim.env.PURR_GH_HEAD = string.rep("f", 40)
    local url, err = sub.post(b)
    assert.equal(nil, url)
    assert.matches("head moved", err)
    assert.equal(0, vim.fn.filereadable(bin .. "/posted.json"))
  end)

  it("posts one review and marks the posted comments resolved", function()
    vim.env.PURR_GH_HEAD = oid
    local b = sub.buf
    vim.api.nvim_buf_set_lines(b, 1, 2, false, { "Verdict: comment" })
    local body = vim.fn.index(vim.api.nvim_buf_get_lines(b, 0, -1, false), "Body (markdown, up to the COMMENTS line):")
    vim.api.nvim_buf_set_lines(b, body + 1, body + 2, false, { "Thanks." })
    vim.api.nvim_buf_call(b, function() vim.cmd("write") end)
    local posted = vim.json.decode(table.concat(vim.fn.readfile(bin .. "/posted.json"), "\n"))
    assert.equal({ "COMMENT", 4, oid }, { posted.event, #posted.comments, posted.commit_id })
    assert.matches("^Thanks%.\n\nComments outside the diff:", posted.body)
    local calls = vim.fn.readfile(bin .. "/calls")
    assert.equal("api --method POST repos/demo/notebooks/pulls/12/reviews --input -", calls[#calls])
    assert.equal("api repos/demo/notebooks/pulls/12 --jq .head.sha", calls[#calls - 1])
    local url = "https://github.com/demo/notebooks/pull/12#pullrequestreview-1"
    for _, x in ipairs(store.read_review(dir, "pr-12").comments) do
      if x.id == "c7" then
        assert.equal({ "resolved", nil }, { x.status, x.posted })
      else
        assert.equal({ "resolved", url }, { x.status, x.posted }, x.id)
      end
    end
    assert.truthy(vim.tbl_contains(said, "review posted: " .. url))
    vim.wait(50, function() return sub.buf == nil end)
    assert.equal(nil, sub.buf)
  end)

  it("is off for branch and changes targets", function()
    assert(purr.open({ feature }, dir))
    said = {}
    vim.cmd("Purr submit")
    assert.matches("branch review, not a PR", said[1])
    assert.equal(nil, sub.buf)
    vim.cmd("Purr close")
  end)
end)
