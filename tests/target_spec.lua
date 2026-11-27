local target = require("purr.target")
local purr = require("purr")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("target.parse", function()
  local function p(s) return (target.parse(s)) end
  it("reads no argument, branches and --base", function()
    assert.equal({ kind = "auto" }, p(""))
    assert.equal({ kind = "auto", base = "main" }, p("--base main"))
    assert.equal({ kind = "auto", base = "main" }, p({ "--base=main" }))
    assert.equal({ kind = "branch", branch = "feature/x", base = "dev" }, p("feature/x --base dev"))
  end)

  it("reads PR forms", function()
    assert.equal({ kind = "pr", number = 123 }, p("123"))
    assert.equal({ kind = "pr", number = 123 }, p("#123"))
    assert.equal({ kind = "pr", number = 9, repo = "acme/web.app" }, p("acme/web.app#9"))
    assert.equal({ kind = "pr", number = 9, repo = "acme/web" }, p("https://github.com/acme/web/pull/9/files"))
  end)

  it("rejects bad input", function()
    for _, s in ipairs({ "--base", "--nope", "a b", "12 --base main" }) do
      local spec, err = target.parse(s)
      assert.equal(nil, spec, s)
      assert.truthy(err, s)
    end
  end)
end)

describe("targets on the demo repo", function()
  local dir = vim.fn.tempname()
  local function sh(cmd)
    local res = vim.system(cmd, { cwd = dir, text = true, env = { GIT_CONFIG_GLOBAL = "/dev/null" } }):wait()
    assert(res.code == 0, table.concat(cmd, " ") .. ": " .. (res.stderr or ""))
    return vim.trim(res.stdout)
  end
  local function git(...) return sh({ "git", "-c", "user.name=a", "-c", "user.email=a@b", ... }) end
  assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
  dir = vim.fn.resolve(dir)
  local feature = "feature/notebook-members"
  local main_oid, feature_oid = git("rev-parse", "main"), git("rev-parse", feature)
  local function paths(s) return vim.tbl_map(function(f) return f.path end, s.files) end
  local function by_path(s)
    local m = {}
    for _, f in ipairs(s.files) do m[f.path] = f end
    return m
  end

  it("dirty tree → changes with an edited, a staged and an untracked file", function()
    vim.fn.writefile({ "# edited" }, dir .. "/README.md")
    vim.fn.writefile({ "-- staged" }, dir .. "/migrations/0006_notebooks.sql")
    git("add", "migrations/0006_notebooks.sql")
    vim.fn.writefile({ "notes" }, dir .. "/NOTES.txt")
    local s = assert(purr.prepare(dir, {}))
    assert.equal({ kind = "changes", key = "changes", base = main_oid, baseRef = "HEAD", branch = "main" }, s.target)
    assert.equal({ "NOTES.txt", "README.md", "migrations/0006_notebooks.sql" }, paths(s))
    local f = by_path(s)
    assert.equal({ "added", true }, { f["NOTES.txt"].status, f["NOTES.txt"].untracked })
    assert.equal({ "modified", "modified" }, { f["README.md"].status, f["migrations/0006_notebooks.sql"].status })
    assert.equal(s.target, require("purr.store").read_target(dir, "changes"))
  end)

  it("--base on a dirty tree → the branch so far, committed or not", function()
    git("checkout", "-q", feature)
    local s = assert(purr.prepare(dir, { "--base", "main" }))
    assert.equal({ "branch", "branch-feature-notebook-members", main_oid, "main", nil },
      { s.target.kind, s.target.key, s.target.base, s.target.baseRef, s.target.head })
    assert.contains(paths(s), "NOTES.txt")
    assert.contains(paths(s), "app/authz.py")
    git("checkout", "-q", "--", "README.md")
    git("reset", "-q", "--hard")
    vim.fn.delete(dir .. "/NOTES.txt")
  end)

  it("clean tree on a branch → branch-<slug> against the default branch", function()
    local s = assert(purr.prepare(dir, {}))
    assert.equal({ kind = "branch", key = "branch-feature-notebook-members", branch = feature,
      base = main_oid, baseRef = "main" }, s.target)
    assert.equal(8, #s.files)
    assert.equal("deleted", by_path(s)["app/legacy_acl.py"].status)
  end)

  it("a named branch → its commit, from any checkout", function()
    git("checkout", "-q", "main")
    local s = assert(purr.prepare(dir, { feature }))
    assert.equal({ feature, feature_oid, main_oid }, { s.target.head, s.target.headOid, s.target.base })
    assert.equal(8, #s.files)
    local _, err = purr.prepare(dir, { "nope" })
    assert.matches("unknown branch", err)
  end)

  it("--base for a named branch", function()
    git("branch", "-q", "older", feature .. "~0")
    local s = assert(purr.prepare(dir, { feature, "--base", "older" }))
    assert.equal({ feature_oid, "older", 0 }, { s.target.base, s.target.baseRef, #s.files })
  end)

  describe("PRs with a stub gh", function()
    local bin = vim.fn.tempname()
    vim.fn.mkdir(bin, "p")
    vim.fn.writefile({ "#!/usr/bin/env bash", 'echo "$*" > "$PURR_GH_ARGS"', 'cat "$PURR_GH_PR"' }, bin .. "/gh")
    vim.fn.setfperm(bin .. "/gh", "rwxr-xr-x")
    local path = vim.env.PATH
    vim.env.PATH = bin .. ":" .. path
    vim.env.PURR_GH_ARGS, vim.env.PURR_GH_PR = bin .. "/args", bin .. "/pr.json"
    local function stub(oid)
      vim.fn.writefile({ vim.json.encode({ number = 12, title = "Authorise reads by membership",
        body = "Adds members.\n\nSee docs.", url = "https://github.com/demo/notebooks/pull/12",
        author = { login = "demo" }, baseRefName = "main", headRefName = feature, headRefOid = oid,
        state = "OPEN" }) }, bin .. "/pr.json")
    end
    git("remote", "add", "origin", dir)

    it("checked out → pr-<n> with title and body, fetching a missing base", function()
      stub(feature_oid)
      git("checkout", "-q", feature)
      local s = assert(purr.prepare(dir, { "#12" }))
      assert.equal({}, s.warnings)
      assert.equal({ kind = "pr", key = "pr-12", number = 12, base = main_oid, baseRef = "origin/main",
        head = feature_oid, headOid = feature_oid, branch = feature, title = "Authorise reads by membership",
        body = "Adds members.\n\nSee docs.", url = "https://github.com/demo/notebooks/pull/12", author = "demo",
        state = "open" }, s.target)
      assert.equal(main_oid, git("rev-parse", "origin/main"))
      assert.matches("^pr view 12 %-%-json number,title,body", vim.fn.readfile(bin .. "/args")[1])
      assert.equal(8, #s.files)
    end)

    it("passes the repo of owner/repo#n", function()
      assert(purr.prepare(dir, { "demo/notebooks#12" }))
      assert.matches("%-%-repo demo/notebooks$", vim.fn.readfile(bin .. "/args")[1])
    end)

    it("warns when another commit is checked out, and stops when the head is missing", function()
      git("checkout", "-q", "main")
      local s = assert(purr.prepare(dir, { "12" }))
      assert.equal({ ("checked out %s, PR head is %s; `gh pr checkout 12`"):format(main_oid:sub(1, 7), feature_oid:sub(1, 7)) },
        s.warnings)
      assert.equal(feature_oid, s.target.head)
      stub(("0"):rep(40))
      local none, err = purr.prepare(dir, { "12" })
      assert.equal(nil, none)
      assert.matches("gh pr checkout 12", err)
    end)

    vim.env.PATH = path
    vim.fn.delete(bin, "rf")
  end)

  it(".purr/ lands in the exclude file once and git status stays clean", function()
    local exclude = vim.fn.readfile(sh({ "git", "rev-parse", "--path-format=absolute", "--git-path", "info/exclude" }))
    assert.equal(1, #vim.tbl_filter(function(l) return l == "/.purr/" end, exclude))
    assert.equal(1, vim.fn.isdirectory(dir .. "/.purr/pr-12"))
    assert.equal("", git("status", "--porcelain"))
  end)

  it("bin/purr dir and clean", function()
    local function purr_cli(...)
      local res = vim.system({ root .. "/bin/purr", ... }, { cwd = dir, text = true }):wait()
      return res.code, vim.trim(res.stdout)
    end
    assert.equal({ 0, dir .. "/.purr/pr-5" }, { purr_cli("dir", "5") })
    assert.equal({ 0, dir .. "/.purr/branch-main" }, { purr_cli("dir") })
    assert.equal({ 0, dir .. "/.purr/branch-feature-notebook-members" }, { purr_cli("dir", feature) })
    assert.equal(0, vim.fn.isdirectory(dir .. "/.purr/pr-5"))
    assert.equal({ 0, "removed " .. dir .. "/.purr/pr-12" }, { purr_cli("clean", "12") })
    assert.equal({ 0, "nothing at " .. dir .. "/.purr/pr-12" }, { purr_cli("clean", "12") })
    assert.equal(2, (purr_cli("dir", "--nope")))
  end)

  it(":Purr writes target.json and opens the diff", function()
    git("checkout", "-q", feature)
    local cwd = vim.fn.getcwd()
    vim.fn.chdir(dir)
    vim.cmd("runtime plugin/purr.lua")
    vim.cmd("Purr close")
    vim.cmd("Purr")
    vim.cmd("Purr diff")
    vim.fn.chdir(cwd)
    local st = require("purr.diffview").state
    assert.equal({ "branch-feature-notebook-members", 8 }, { st.session.target.key, #st.model.files })
    assert.contains(vim.api.nvim_buf_get_lines(st.buf, 0, -1, false), "▾ app/legacy_acl.py  +0 −8  deleted")
    require("purr.diffview").close()
    assert.equal("branch", require("purr.store").read_target(dir, "branch-feature-notebook-members").kind)
  end)

  vim.fn.delete(dir, "rf")
end)
