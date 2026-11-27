local model = require("purr.model")
local git = require("purr.git")

local diff = [[
diff --git a/a.py b/a.py
index 1..2 100644
--- a/a.py
+++ b/a.py
@@ -2,3 +2,3 @@ def f():
 one
-two
+TWO
 three
\ No newline at end of file
diff --git a/old.md b/new.md
similarity index 100%
rename from old.md
rename to new.md
]]

describe("model.build", function()
  local files = git.parse_diff(diff)
  local m = model.build(files, { viewed = { ["new.md"] = model.hash(files[2]) } })

  it("lays out headers, hunks and lines", function()
    assert.equal({
      "▾ a.py  +1 −1",
      "@@ -2,3 +2,3 @@ def f():",
      " one", "-two", "+TWO", " three", "\\ No newline at end of file", "",
      "▾ old.md → new.md  +0 −0  renamed  ✓ viewed",
      "  Renamed without changes", "",
    }, m.lines)
  end)

  it("maps lines to sides and numbers", function()
    local function r(l) local x = m.rows[l]; return { x.kind, x.old, x.new, x.side } end
    assert.equal({ "file" }, r(1))
    assert.equal({ "ctx", 2, 2, "head" }, r(3))
    assert.equal({ "del", 3, nil, "base" }, r(4))
    assert.equal({ "add", nil, 3, "head" }, r(5))
    assert.equal({ "ctx", 4, 4, "head" }, r(6))
    assert.equal({ { 1, 8 }, { 9, 11 } }, vim.tbl_map(function(e) return { e.start, e.stop } end, m.files))
    assert.equal({ 2 }, m.hunks)
    assert.equal({ "viewed" }, { m.files[2].viewed })
  end)

  it("finds buffer lines and positions back", function()
    assert.equal(5, model.find(m, "a.py", "head", 3))
    assert.equal(4, model.find(m, "a.py", "base", 3))
    assert.equal(3, model.find(m, "a.py", "head", 1))
    assert.equal(9, model.find(m, "old.md", "head", 1))
    assert.equal(nil, model.find(m, "x", "head", 1))
    assert.equal({ path = "a.py", side = "base", line = 3 }, model.position(m, 4))
    assert.equal({ path = "a.py", side = "head", line = 2 }, model.position(m, 1))
  end)

  it("marks a changed diff as changed since viewed", function()
    local m2 = model.build(files, { viewed = { ["a.py"] = "old" } })
    assert.equal("changed", m2.files[1].viewed)
    assert.matches("changed since viewed$", m2.lines[1])
  end)

  it("steps through sorted lines", function()
    assert.equal(5, model.step({ 2, 5, 9 }, 2, 1))
    assert.equal(9, model.step({ 2, 5, 9 }, 2, 1, function(l) return l == 5 end))
    assert.equal(nil, model.step({ 2, 5, 9 }, 9, 1))
    assert.equal(2, model.step({ 2, 5, 9 }, 5, -1))
  end)
end)
