local git = require("purr.git")

-- Captured from `git diff --unified=0` over a repo with every kind of change
-- (see the file names). Trailing tabs after names with spaces are git's own.
local captured = table.concat({
  "diff --git a/fresh.txt b/fresh.txt",
  "new file mode 100644",
  "index 0000000..92d5444",
  "--- /dev/null",
  "+++ b/fresh.txt",
  "@@ -0,0 +1 @@",
  "+fresh",
  "diff --git a/gone.txt b/gone.txt",
  "deleted file mode 100644",
  "index a85183a..0000000",
  "--- a/gone.txt",
  "+++ /dev/null",
  "@@ -1,2 +0,0 @@",
  "-gone 1",
  "--- not a header, a removed line",
  "diff --git a/img.bin b/img.bin",
  "index 8352675..c5793f9 100644",
  "Binary files a/img.bin and b/img.bin differ",
  "diff --git a/keep.txt b/keep.txt",
  "index c9e9e05..51ac5a1 100644",
  "--- a/keep.txt",
  "+++ b/keep.txt",
  "@@ -2 +2 @@ one",
  "-two",
  "+TWO",
  "@@ -9 +9 @@ eight",
  "-nine",
  "+NINE",
  "@@ -10,0 +11 @@ ten",
  "+eleven",
  "diff --git a/new.bin b/new.bin",
  "new file mode 100644",
  "index 0000000..09f370e",
  "Binary files /dev/null and b/new.bin differ",
  "diff --git a/old_name.txt b/new_name.txt",
  "similarity index 86%",
  "rename from old_name.txt",
  "rename to new_name.txt",
  "index 1e395f2..9901384 100644",
  "--- a/old_name.txt",
  "+++ b/new_name.txt",
  "@@ -8 +8 @@ eta",
  "-theta",
  "+THETA",
  "diff --git a/run.sh b/run.sh",
  "old mode 100644",
  "new mode 100755",
  "diff --git a/sp ace.txt b/sp ace.txt",
  "index 587be6b..1b32298 100644",
  "--- a/sp ace.txt\t",
  "+++ b/sp ace.txt\t",
  "@@ -1,0 +2 @@ x",
  "+y",
  "\\ No newline at end of file",
  "diff --git a/moved.txt b/sub/moved.txt",
  "similarity index 100%",
  "rename from moved.txt",
  "rename to sub/moved.txt",
  'diff --git "a/tab\\there.txt" "b/tab\\there.txt"',
  "new file mode 100644",
  "index 0000000..92d5444",
  "--- /dev/null",
  '+++ "b/tab\\there.txt"',
  "@@ -0,0 +1 @@",
  "+x",
}, "\n") .. "\n"

local function by_path(files)
  local m = {}
  for _, f in ipairs(files) do m[f.path] = f end
  return m
end

describe("git.parse_diff", function()
  local files = git.parse_diff(captured)
  local f = by_path(files)

  it("finds every file in order", function()
    assert.equal({ "fresh.txt", "gone.txt", "img.bin", "keep.txt", "new.bin", "new_name.txt",
      "run.sh", "sp ace.txt", "sub/moved.txt", "tab\there.txt" }, vim.tbl_map(function(x) return x.path end, files))
  end)

  it("reads a new file", function()
    assert.equal("added", f["fresh.txt"].status)
    assert.equal({ { base = { start = 0, count = 0 }, head = { start = 1, count = 1 }, header = "", lines = { "+fresh" } } },
      f["fresh.txt"].hunks)
    assert.equal({ { 1, 1 } }, git.ranges(f["fresh.txt"], "head"))
    assert.equal({}, git.ranges(f["fresh.txt"], "base"))
    assert.equal({ 1, 0 }, { f["fresh.txt"].added, f["fresh.txt"].removed })
  end)

  it("reads a deleted file, and a removed line that looks like a header", function()
    local g = f["gone.txt"]
    assert.equal("deleted", g.status)
    assert.equal("gone.txt", g.old_path)
    assert.equal({ { 1, 2 } }, git.ranges(g, "base"))
    assert.equal({}, git.ranges(g, "head"))
    assert.equal({ 0, 2 }, { g.added, g.removed })
  end)

  it("reads several hunks, including a pure insertion", function()
    local k = f["keep.txt"]
    assert.equal("modified", k.status)
    assert.equal({ { 2, 2 }, { 9, 9 }, { 11, 11 } }, git.ranges(k, "head"))
    assert.equal({ { 2, 2 }, { 9, 9 } }, git.ranges(k, "base"))
    assert.equal({ 3, 2 }, { k.added, k.removed })
  end)

  it("keeps the removed lines of each hunk", function()
    assert.equal({ { "two" }, { "nine" } }, { f["keep.txt"].hunks[1].old, f["keep.txt"].hunks[2].old })
    assert.falsy(f["keep.txt"].hunks[3].old) -- a pure insertion
    assert.equal({ "gone 1", "-- not a header, a removed line" }, f["gone.txt"].hunks[1].old)
  end)

  it("reads binary files", function()
    assert.equal({ true, "modified" }, { f["img.bin"].binary, f["img.bin"].status })
    assert.equal({ true, "added" }, { f["new.bin"].binary, f["new.bin"].status })
    assert.equal({}, f["new.bin"].hunks)
  end)

  it("reads renames, with and without changes", function()
    assert.equal({ "renamed", "old_name.txt" }, { f["new_name.txt"].status, f["new_name.txt"].old_path })
    assert.equal({ { 8, 8 } }, git.ranges(f["new_name.txt"], "head"))
    assert.equal({ "renamed", "moved.txt" }, { f["sub/moved.txt"].status, f["sub/moved.txt"].old_path })
    assert.equal({}, f["sub/moved.txt"].hunks)
  end)

  it("reads a mode change, names with spaces and quoted names", function()
    assert.equal({ "modified", {} }, { f["run.sh"].status, f["run.sh"].hunks })
    assert.equal("sp ace.txt", f["sp ace.txt"].old_path)
    assert.equal({ { 2, 2 } }, git.ranges(f["sp ace.txt"], "head"))
    assert.equal("added", f["tab\there.txt"].status)
  end)

  it("keeps each hunk's body lines and function context", function()
    assert.equal({ "eight", { "-nine", "+NINE" } }, { f["keep.txt"].hunks[2].header, f["keep.txt"].hunks[2].lines })
    assert.equal({ "+y", "\\ No newline at end of file" }, f["sp ace.txt"].hunks[1].lines)
  end)

  it("indexes files by side", function()
    local idx = git.index(files)
    assert.truthy(idx.head["fresh.txt"])
    assert.falsy(idx.base["fresh.txt"])
    assert.truthy(idx.base["gone.txt"])
    assert.falsy(idx.head["gone.txt"])
    assert.equal(idx.head["new_name.txt"], idx.base["old_name.txt"])
  end)
end)

describe("git.in_hunk", function()
  local k = by_path(git.parse_diff(captured))["keep.txt"]
  it("accepts ranges inside one hunk and rejects the rest", function()
    assert.truthy(git.in_hunk(k, "head", 9, 9))
    assert.falsy(git.in_hunk(k, "head", 3, 3))
    assert.falsy(git.in_hunk(k, "head", 9, 11)) -- spans two hunks
    assert.falsy(git.in_hunk(k, "base", 11, 11))
  end)
end)

describe("git calls", function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local env = { GIT_CONFIG_GLOBAL = "/dev/null", GIT_CONFIG_NOSYSTEM = "1" }
  local function sh(cmd)
    local res = vim.system(cmd, { cwd = dir, env = env }):wait()
    assert(res.code == 0, table.concat(cmd, " ") .. ": " .. (res.stderr or ""))
  end
  sh({ "git", "init", "-q", "-b", "main", "." })
  sh({ "git", "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "root" })
  vim.fn.writefile({ "a", "b", "c" }, dir .. "/three.txt")
  vim.fn.writefile({ "a", "b" }, dir .. "/two.txt", "b") -- no final newline
  sh({ "git", "add", "-A" })
  sh({ "git", "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "-m", "files" })

  it("counts lines at a revision", function()
    assert.equal(3, git.line_count(dir, "HEAD", "three.txt"))
    assert.equal(2, git.line_count(dir, "HEAD", "two.txt"))
    assert.equal(nil, git.line_count(dir, "HEAD~1", "three.txt"))
  end)

  it("diffs two revisions", function()
    local files = assert(git.diff(dir, "HEAD~1", "HEAD", 0))
    assert.equal(2, #files)
    assert.equal({ { 1, 3 } }, git.ranges(files[1], "head"))
  end)

  it("resolves revisions, the top level and the default branch", function()
    assert.matches("^%x+$", git.rev_parse(dir, "main"))
    assert.equal(nil, (git.rev_parse(dir, "nope")))
    assert.equal(vim.fn.resolve(dir), vim.fn.resolve((git.toplevel(dir))))
    assert.equal("main", git.default_branch(dir))
    assert.equal("main", git.current_branch(dir))
  end)

  it("diffs the working tree with untracked files as added, skipping .purr/", function()
    assert.falsy(git.dirty(dir))
    vim.fn.writefile({ "a", "B", "c" }, dir .. "/three.txt")
    vim.fn.writefile({ "new" }, dir .. "/new file.txt")
    vim.fn.mkdir(dir .. "/.purr/changes", "p")
    vim.fn.writefile({ "{}" }, dir .. "/.purr/changes/target.json")
    assert.truthy(git.dirty(dir))
    local files = assert(git.diff(dir, "HEAD"))
    assert.equal({ "new file.txt", "three.txt" }, vim.tbl_map(function(f) return f.path end, files))
    assert.equal({ "added", true, { "+new" } }, { files[1].status, files[1].untracked, files[1].hunks[1].lines })
    assert.equal({ " a", "-b", "+B", " c" }, files[2].hunks[1].lines)
    -- the raw text (for the chat agent) has the same files, untracked included
    local text = assert(git.diff_text(dir, "HEAD"))
    local paths = vim.tbl_map(function(f) return f.path end, git.parse_diff(text))
    table.sort(paths)
    assert.equal({ "new file.txt", "three.txt" }, paths)
    assert.falsy(text:find(".purr", 1, true))
    -- the async variants answer the same, without blocking
    local got = {}
    git.changed_paths_async(dir, "HEAD", nil, function(p) got.wt = p end)
    git.changed_paths_async(dir, "HEAD~1", "HEAD", function(p) got.revs = p end)
    git.changed_paths_async(dir, "nope", nil, function(p, err) got.bad = { p, err } end)
    git.dirty_async(dir, function(d) got.dirty = d end)
    assert.truthy(vim.wait(5000, function() return got.wt and got.revs and got.bad and got.dirty ~= nil end))
    assert.equal(git.changed_paths(dir, "HEAD"), got.wt)
    assert.equal({ "three.txt", "two.txt" }, got.revs)
    assert.equal(nil, got.bad[1])
    assert.matches("^git diff", got.bad[2])
    assert.equal(true, got.dirty)
    vim.fn.delete(dir .. "/new file.txt")
    vim.fn.delete(dir .. "/three.txt")
    assert.truthy(git.dirty(dir)) -- a deletion
    sh({ "git", "checkout", "--", "three.txt" })
    assert.falsy(git.dirty(dir)) -- .purr/ alone is not a change
  end)

  vim.fn.delete(dir, "rf")
end)
