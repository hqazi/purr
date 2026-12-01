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

  it("words reopen a saved target", function()
    assert.equal({ "https://github.com/a/b/pull/3" }, target.words({ kind = "pr", number = 3, url = "https://github.com/a/b/pull/3" }))
    assert.equal({ "3" }, target.words({ kind = "pr", number = 3 }))
    assert.equal({ "x", "--base", "main" }, target.words({ kind = "branch", branch = "x", head = "x", baseRef = "main" }))
    assert.equal({}, target.words({ kind = "branch", branch = "x", baseRef = "main" }))
    assert.equal({}, target.words({ kind = "changes" }))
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
    assert.equal(dir .. "/.purr/branch-feature-notebook-members/wt", s.top)
    require("purr").config.worktree = false
    assert.equal(dir, assert(purr.prepare(dir, { feature })).top)
    require("purr").config.worktree = true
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

    local wt = dir .. "/.purr/pr-12/wt"
    local function wt_head() return vim.trim(vim.fn.system({ "git", "-C", wt, "rev-parse", "HEAD" })) end

    it("another commit checked out → a worktree at the PR head, left in place", function()
      git("checkout", "-q", "main")
      local s = assert(purr.prepare(dir, { "12" }))
      assert.equal({ {}, wt, dir, wt }, { s.warnings, s.top, s.home, s.target.worktree })
      assert.equal(feature_oid, wt_head())
      assert.equal(main_oid, git("rev-parse", "HEAD"))
      assert.equal(s.target, require("purr.store").read_target(dir, "pr-12"))
      assert.equal(8, #s.files)
      assert.equal("", git("status", "--porcelain"))
    end)

    it("moves the worktree when the PR moves, unless it has local changes", function()
      local older = git("commit-tree", feature .. "^{tree}", "-p", feature, "-m", "amended")
      stub(older)
      assert(purr.prepare(dir, { "12" }))
      assert.equal(older, wt_head())
      vim.fn.writefile({ "edited" }, wt .. "/README.md")
      stub(feature_oid)
      local s = assert(purr.prepare(dir, { "12" }))
      assert.equal(older, wt_head())
      assert.matches("local changes, so it stays at " .. older:sub(1, 7), s.warnings[1])
      vim.fn.system({ "git", "-C", wt, "checkout", "--", "README.md" })
      assert(purr.prepare(dir, { "12" }))
      assert.equal(feature_oid, wt_head())
    end)

    it(":Purr in the worktree reopens its review; bin/purr finds .purr/ from there", function()
      local s = assert(purr.prepare(wt .. "/app", {}))
      assert.equal({ "pr-12", wt, dir }, { s.target.key, s.top, s.home })
      local res = vim.system({ root .. "/bin/purr", "dir" }, { cwd = wt, text = true }):wait()
      assert.equal(dir .. "/.purr/pr-12", vim.trim(res.stdout))
    end)

    it("fetches a head that is only on origin, and stops when it can't", function()
      local up = vim.fn.tempname()
      local cl = vim.system({ "git", "clone", "-q", dir, up }, { cwd = dir, text = true }):wait()
      assert(cl.code == 0, cl.stderr)
      vim.fn.writefile({ "new" }, up .. "/NEW.txt")
      local function upgit(...)
        local res = vim.system({ "git", "-c", "user.name=a", "-c", "user.email=a@b", ... }, { cwd = up, text = true }):wait()
        return vim.trim(res.stdout)
      end
      upgit("checkout", "-q", "--detach", feature_oid)
      upgit("add", "NEW.txt")
      upgit("commit", "-qm", "only upstream")
      local new = upgit("rev-parse", "HEAD")
      upgit("update-ref", "refs/pull/12/head", new)
      git("remote", "set-url", "origin", up)
      stub(new)
      local s = assert(purr.prepare(dir, { "12" }))
      assert.equal(new, wt_head())
      assert.contains(vim.tbl_map(function(f) return f.path end, s.files), "NEW.txt")
      stub(("0"):rep(40))
      local none, err = purr.prepare(dir, { "12" })
      assert.equal(nil, none)
      assert.matches("could not be fetched from origin", err)
      git("remote", "set-url", "origin", dir)
      vim.fn.delete(up, "rf")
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
    assert.falsy(git("worktree", "list"):find("pr-12", 1, true))
    assert.equal({ 0, "nothing at " .. dir .. "/.purr/pr-12" }, { purr_cli("clean", "12") })
    assert.equal(2, (purr_cli("dir", "--nope")))
  end)

  it(":Purr writes target.json and opens the first file", function()
    git("checkout", "-q", feature)
    local cwd = vim.fn.getcwd()
    vim.fn.chdir(dir)
    vim.cmd("runtime plugin/purr.lua")
    vim.cmd("Purr close")
    vim.cmd("Purr")
    vim.fn.chdir(cwd)
    local s = require("purr").session
    assert.equal({ "branch-feature-notebook-members", 8 }, { s.target.key, #s.model.files })
    assert.equal(dir .. "/" .. s.files[1].path, vim.api.nvim_buf_get_name(0))
    vim.cmd("Purr close")
    assert.equal("branch", require("purr.store").read_target(dir, "branch-feature-notebook-members").kind)
  end)

  vim.fn.delete(dir, "rf")
end)
