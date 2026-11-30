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

describe("model", function()
  local files = git.parse_diff(diff)

  it("build: each file's hash and viewed state from review.json's viewed map", function()
    local m = model.build(files, { ["new.md"] = model.hash(files[2]), ["a.py"] = "old" })
    assert.equal({ "changed", "viewed" }, { m.files[1].viewed, m.files[2].viewed })
    assert.equal({ files[1], model.hash(files[1]) }, { m.files[1].file, m.files[1].hash })
    assert.equal({ nil, nil }, { model.build(files).files[1].viewed, model.build(files, {}).files[2].viewed })
  end)

  it("letters", function()
    assert.equal({ "M", "R", "?" }, { model.letter(files[1]), model.letter(files[2]), model.letter({ untracked = true }) })
  end)

  it("steps through sorted lines", function()
    assert.equal(5, model.step({ 2, 5, 9 }, 2, 1))
    assert.equal(9, model.step({ 2, 5, 9 }, 2, 1, function(l) return l == 5 end))
    assert.equal(nil, model.step({ 2, 5, 9 }, 9, 1))
    assert.equal(2, model.step({ 2, 5, 9 }, 5, -1))
  end)
end)
